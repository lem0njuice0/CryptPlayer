package librclone

import (
	"container/list"
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"mime"
	"net"
	"net/http"
	"net/url"
	"path"
	"runtime/debug"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/rclone/rclone/fs"
)

const (
	// 2 MiB blocks match AVPlayer's typical streaming range sizes so each
	// playback range completes in a single upstream Drive request (no serial RTT
	// splitting), while background prefetching keeps the next block ready at 0ms.
	streamChunkSize       = 2 * 1024 * 1024
	maxChunkCacheBytes    = 24 * 1024 * 1024 // 24 MiB cap (12 chunks)
	maxCachedRangeRequest = 4 * 1024 * 1024  // Use chunk cache + prefetch for ranges <= 4 MiB
	copyBufferSize        = 64 * 1024
)

var copyBufPool = sync.Pool{
	New: func() any {
		buf := make([]byte, copyBufferSize)
		return &buf
	},
}

type cachedObject struct {
	obj       fs.Object
	expiresAt time.Time
}

type chunkKey struct {
	relPath    string
	modUnix    int64
	size       int64
	chunkIndex int64
}

type chunkEntry struct {
	key  chunkKey
	data []byte
}

type inflightChunk struct {
	done chan struct{}
	data []byte
	err  error
}

// lruChunkCache is a bounded in-memory LRU cache with singleflight deduplication
// so concurrent range probes for the same block trigger only one upstream read.
type lruChunkCache struct {
	mu       sync.Mutex
	maxBytes int64
	curBytes int64
	ll       *list.List
	items    map[chunkKey]*list.Element
	inflight map[chunkKey]*inflightChunk
}

func newLRUChunkCache(maxBytes int64) *lruChunkCache {
	return &lruChunkCache{
		maxBytes: maxBytes,
		ll:       list.New(),
		items:    make(map[chunkKey]*list.Element),
		inflight: make(map[chunkKey]*inflightChunk),
	}
}

func (c *lruChunkCache) hasOrInflight(key chunkKey) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	if _, ok := c.items[key]; ok {
		return true
	}
	_, ok := c.inflight[key]
	return ok
}

func (c *lruChunkCache) getOrFetch(
	ctx context.Context,
	key chunkKey,
	fetch func() ([]byte, error),
) ([]byte, error) {
	c.mu.Lock()
	if elem, ok := c.items[key]; ok {
		c.ll.MoveToFront(elem)
		data := elem.Value.(*chunkEntry).data
		c.mu.Unlock()
		return data, nil
	}
	if call, ok := c.inflight[key]; ok {
		c.mu.Unlock()
		select {
		case <-call.done:
			return call.data, call.err
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}

	call := &inflightChunk{done: make(chan struct{})}
	c.inflight[key] = call
	c.mu.Unlock()

	// Run upstream fetch on an independent context so one client's seek cancel
	// cannot abort an inflight fetch shared with another waiting request.
	data, err := fetch()

	c.mu.Lock()
	call.data = data
	call.err = err
	close(call.done)
	delete(c.inflight, key)

	if err == nil && len(data) > 0 && int64(len(data)) <= c.maxBytes {
		c.putLocked(key, data)
	}
	c.mu.Unlock()

	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	default:
		return data, err
	}
}

func (c *lruChunkCache) putLocked(key chunkKey, data []byte) {
	if elem, ok := c.items[key]; ok {
		c.ll.MoveToFront(elem)
		old := elem.Value.(*chunkEntry)
		c.curBytes -= int64(len(old.data))
		old.data = data
		c.curBytes += int64(len(data))
	} else {
		elem := c.ll.PushFront(&chunkEntry{key: key, data: data})
		c.items[key] = elem
		c.curBytes += int64(len(data))
	}

	for c.curBytes > c.maxBytes && c.ll.Len() > 0 {
		back := c.ll.Back()
		if back == nil {
			break
		}
		entry := c.ll.Remove(back).(*chunkEntry)
		delete(c.items, entry.key)
		c.curBytes -= int64(len(entry.data))
		// Drop reference safely without mutating backing array in-place while
		// concurrent HTTP handlers may still be writing from this slice.
		entry.data = nil
	}
}

func (c *lruChunkCache) purge() {
	c.mu.Lock()
	defer c.mu.Unlock()

	for elem := c.ll.Front(); elem != nil; elem = elem.Next() {
		entry := elem.Value.(*chunkEntry)
		entry.data = nil
	}
	c.ll.Init()
	c.items = make(map[chunkKey]*list.Element)
	c.curBytes = 0
}

type localStreamServer struct {
	remoteName string
	authToken  string
	rcloneFs   fs.Fs
	listener   net.Listener
	httpServer *http.Server

	rootCtx    context.Context
	rootCancel context.CancelFunc

	objMu       sync.RWMutex
	objCache    map[string]cachedObject
	chunkCache  *lruChunkCache
	prefetchSem chan struct{}
}

var (
	serverMu      sync.Mutex
	activeServer  *localStreamServer
	prefetchDepth atomic.Int32
)

func init() {
	prefetchDepth.Store(2)
}

// SetPrefetchDepth dynamically adjusts the number of ahead chunks (0..2)
// prefetched during playback (e.g. 2 on Wi-Fi, 1 on cellular data saver).
func SetPrefetchDepth(depth int) {
	if depth < 0 {
		depth = 0
	} else if depth > 2 {
		depth = 2
	}
	prefetchDepth.Store(int32(depth))
}

func generateSessionToken() (string, error) {
	var b [32]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return hex.EncodeToString(b[:]), nil
}

// StartLocalServer starts a local loopback-only HTTP streaming server serving
// decrypted files from remoteName (e.g. "gdrive-crypt:" or "gdrive-crypt").
//
// Security invariants:
// 1. addr MUST bind to 127.0.0.1 only. Any non-loopback host is rejected.
// 2. Every request MUST present a per-session random 256-bit auth token.
func StartLocalServer(remoteName string, addr string) error {
	remoteName = strings.TrimSpace(remoteName)
	if remoteName == "" {
		return errors.New("remoteName must not be empty")
	}
	if !strings.Contains(remoteName, ":") {
		remoteName += ":"
	}

	normalizedAddr, err := normalizeLoopbackAddr(addr)
	if err != nil {
		return err
	}

	token, err := generateSessionToken()
	if err != nil {
		return fmt.Errorf("failed to generate session token: %w", err)
	}

	// Ensure rclone is initialized.
	Initialize()

	// Stop any existing server first so we never leak sockets or cached plaintext.
	StopLocalServer()

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	rcloneFs, err := fs.NewFs(ctx, remoteName)
	if err != nil {
		return fmt.Errorf("failed to open remote %q: %w", remoteName, err)
	}

	ln, err := net.Listen("tcp4", normalizedAddr)
	if err != nil {
		return fmt.Errorf("failed to listen on %s: %w", normalizedAddr, err)
	}

	rootCtx, rootCancel := context.WithCancel(context.Background())

	srv := &localStreamServer{
		remoteName:  remoteName,
		authToken:   token,
		rcloneFs:    rcloneFs,
		listener:    ln,
		rootCtx:     rootCtx,
		rootCancel:  rootCancel,
		objCache:    make(map[string]cachedObject),
		chunkCache:  newLRUChunkCache(maxChunkCacheBytes),
		prefetchSem: make(chan struct{}, 2),
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/health/", srv.handleHealth)
	mux.HandleFunc("/s/", srv.handleStream)
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "forbidden", http.StatusForbidden)
	})

	srv.httpServer = &http.Server{
		Handler:           mux,
		ReadHeaderTimeout: 15 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	serverMu.Lock()
	activeServer = srv
	serverMu.Unlock()

	go func() {
		_ = srv.httpServer.Serve(ln)
	}()

	return nil
}

// StopLocalServer gracefully shuts down the active loopback HTTP server and
// wipes all in-memory decrypted chunk buffers.
func StopLocalServer() {
	serverMu.Lock()
	srv := activeServer
	activeServer = nil
	serverMu.Unlock()

	if srv == nil {
		return
	}

	if srv.rootCancel != nil {
		srv.rootCancel()
	}

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	_ = srv.httpServer.Shutdown(ctx)
	_ = srv.listener.Close()

	srv.chunkCache.purge()
	srv.objMu.Lock()
	srv.objCache = make(map[string]cachedObject)
	srv.objMu.Unlock()

	debug.FreeOSMemory()
}

// GetServerAddr returns the active loopback address (e.g. "127.0.0.1:54321"),
// or an empty string if the server is not running.
func GetServerAddr() string {
	serverMu.Lock()
	defer serverMu.Unlock()
	if activeServer == nil || activeServer.listener == nil {
		return ""
	}
	return activeServer.listener.Addr().String()
}

// GetServerToken returns the active session token, or "" if not running.
func GetServerToken() string {
	serverMu.Lock()
	defer serverMu.Unlock()
	if activeServer == nil {
		return ""
	}
	return activeServer.authToken
}

// IsServerRunning returns true if the loopback server is currently active.
func IsServerRunning() bool {
	serverMu.Lock()
	defer serverMu.Unlock()
	return activeServer != nil
}

// InvalidateServerCache clears cached fs.Object metadata and decrypted chunks
// after mutating operations (upload, rename, move, delete).
func InvalidateServerCache() {
	serverMu.Lock()
	srv := activeServer
	serverMu.Unlock()
	if srv == nil {
		return
	}
	srv.chunkCache.purge()
	srv.objMu.Lock()
	srv.objCache = make(map[string]cachedObject)
	srv.objMu.Unlock()
}

func normalizeLoopbackAddr(addr string) (string, error) {
	addr = strings.TrimSpace(addr)
	if addr == "" || addr == ":0" {
		return "127.0.0.1:0", nil
	}
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return "", fmt.Errorf("invalid listen address %q: %w", addr, err)
	}
	if host != "127.0.0.1" {
		return "", fmt.Errorf("refusing to bind to non-loopback host %q; only 127.0.0.1 is allowed", host)
	}
	if port == "" {
		port = "0"
	}
	return net.JoinHostPort("127.0.0.1", port), nil
}

func (s *localStreamServer) verifyToken(candidate string) bool {
	if len(candidate) != len(s.authToken) {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(candidate), []byte(s.authToken)) == 1
}

func (s *localStreamServer) handleHealth(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	token := strings.TrimPrefix(r.URL.Path, "/health/")
	if !s.verifyToken(token) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte(`{"status":"ok"}`))
}

func (s *localStreamServer) lookupObject(ctx context.Context, relPath string) (fs.Object, error) {
	now := time.Now()

	s.objMu.RLock()
	if entry, ok := s.objCache[relPath]; ok && now.Before(entry.expiresAt) {
		s.objMu.RUnlock()
		return entry.obj, nil
	}
	s.objMu.RUnlock()

	obj, err := s.rcloneFs.NewObject(ctx, relPath)
	if err != nil {
		return nil, err
	}

	s.objMu.Lock()
	// Keep cache bounded in size for iOS memory hygiene.
	if len(s.objCache) > 64 {
		for k, v := range s.objCache {
			if now.After(v.expiresAt) {
				delete(s.objCache, k)
			}
		}
		if len(s.objCache) > 64 {
			s.objCache = make(map[string]cachedObject)
		}
	}
	s.objCache[relPath] = cachedObject{
		obj:       obj,
		expiresAt: now.Add(2 * time.Minute),
	}
	s.objMu.Unlock()

	return obj, nil
}

func sanitizeRelativePath(raw string) (string, bool) {
	if raw == "" || strings.ContainsRune(raw, '\x00') || strings.ContainsRune(raw, '\\') {
		return "", false
	}
	segments := strings.Split(raw, "/")
	for _, seg := range segments {
		if seg == ".." || seg == "." {
			return "", false
		}
	}
	return strings.TrimPrefix(raw, "/"), true
}

func (s *localStreamServer) handleStream(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		w.Header().Set("Allow", "GET, HEAD")
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	// Expected URL shape: /s/<token>/<percent-encoded relative path>
	rawEscaped := strings.TrimPrefix(r.URL.EscapedPath(), "/s/")
	slashIdx := strings.IndexByte(rawEscaped, '/')
	if slashIdx <= 0 {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	token := rawEscaped[:slashIdx]
	if !s.verifyToken(token) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}

	encodedRelPath := rawEscaped[slashIdx+1:]
	decodedPath, err := url.PathUnescape(encodedRelPath)
	if err != nil {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	relPath, ok := sanitizeRelativePath(decodedPath)
	if !ok || relPath == "" {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}

	ctx := r.Context()
	obj, err := s.lookupObject(ctx, relPath)
	if err != nil {
		if errors.Is(err, fs.ErrorObjectNotFound) {
			http.Error(w, "not found", http.StatusNotFound)
			return
		}
		http.Error(w, "upstream error", http.StatusBadGateway)
		return
	}

	size := obj.Size()
	modTime := obj.ModTime(ctx)
	contentType := detectContentType(ctx, obj, relPath)

	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Last-Modified", modTime.UTC().Format(http.TimeFormat))
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")

	if r.Method == http.MethodHead {
		if size >= 0 {
			w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
		}
		w.WriteHeader(http.StatusOK)
		return
	}

	rangeHeader := r.Header.Get("Range")
	if rangeHeader != "" && size > 0 {
		start, end, valid := parseSingleByteRange(rangeHeader, size)
		if !valid {
			w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", size))
			http.Error(w, "requested range not satisfiable", http.StatusRequestedRangeNotSatisfiable)
			return
		}

		contentLen := end - start + 1
		if contentLen <= maxCachedRangeRequest {
			s.serveCachedRange(ctx, w, obj, relPath, modTime.Unix(), size, start, end)
			return
		}

		rc, err := obj.Open(ctx, &fs.RangeOption{Start: start, End: end})
		if err != nil {
			http.Error(w, "upstream error", http.StatusBadGateway)
			return
		}
		defer rc.Close()

		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, size))
		w.Header().Set("Content-Length", strconv.FormatInt(contentLen, 10))
		w.WriteHeader(http.StatusPartialContent)

		bufPtr := copyBufPool.Get().(*[]byte)
		defer copyBufPool.Put(bufPtr)
		_, _ = io.CopyBuffer(w, io.LimitReader(rc, contentLen), *bufPtr)
		return
	}

	rc, err := obj.Open(ctx)
	if err != nil {
		http.Error(w, "upstream error", http.StatusBadGateway)
		return
	}
	defer rc.Close()

	if size >= 0 {
		w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
	}
	w.WriteHeader(http.StatusOK)

	bufPtr := copyBufPool.Get().(*[]byte)
	defer copyBufPool.Put(bufPtr)
	_, _ = io.CopyBuffer(w, rc, *bufPtr)
}

func (s *localStreamServer) serveCachedRange(
	ctx context.Context,
	w http.ResponseWriter,
	obj fs.Object,
	relPath string,
	modUnix int64,
	size int64,
	start int64,
	end int64,
) {
	firstChunk := start / streamChunkSize
	lastChunk := end / streamChunkSize
	totalChunks := (size + streamChunkSize - 1) / streamChunkSize

	// Pre-fetch the first chunk before writing headers so upstream errors can still
	// return a proper HTTP 502 status instead of a truncated 206 response.
	firstData, err := s.fetchChunk(ctx, obj, relPath, modUnix, size, firstChunk)
	if err != nil {
		http.Error(w, "upstream error", http.StatusBadGateway)
		return
	}

	// Trigger background prefetch of the next chunk(s) during actual playback
	// (skip tiny 2-byte AVPlayer probe requests like bytes=0-1).
	contentLen := end - start + 1
	depth := int(prefetchDepth.Load())
	if contentLen > 64*1024 && depth > 0 {
		for step := 1; step <= depth; step++ {
			target := lastChunk + int64(step)
			if target < totalChunks {
				s.prefetchChunkAsync(obj, relPath, modUnix, size, target)
			}
		}
	}

	w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, size))
	w.Header().Set("Content-Length", strconv.FormatInt(contentLen, 10))
	w.WriteHeader(http.StatusPartialContent)

	for idx := firstChunk; idx <= lastChunk; idx++ {
		var chunkData []byte
		if idx == firstChunk {
			chunkData = firstData
		} else {
			chunkData, err = s.fetchChunk(ctx, obj, relPath, modUnix, size, idx)
			if err != nil {
				return
			}
		}

		chunkStart := idx * streamChunkSize
		sliceStart := int64(0)
		if start > chunkStart {
			sliceStart = start - chunkStart
		}
		sliceEnd := int64(len(chunkData))
		if end-chunkStart+1 < sliceEnd {
			sliceEnd = end - chunkStart + 1
		}
		if sliceStart >= sliceEnd || sliceStart < 0 || sliceEnd > int64(len(chunkData)) {
			return
		}
		if _, err := w.Write(chunkData[sliceStart:sliceEnd]); err != nil {
			return
		}
	}
}

func (s *localStreamServer) prefetchChunkAsync(
	obj fs.Object,
	relPath string,
	modUnix int64,
	size int64,
	chunkIdx int64,
) {
	key := chunkKey{
		relPath:    relPath,
		modUnix:    modUnix,
		size:       size,
		chunkIndex: chunkIdx,
	}
	if s.chunkCache.hasOrInflight(key) {
		return
	}
	// Limit concurrent background prefetches to 2 so rapid seeking never floods upstream.
	select {
	case s.prefetchSem <- struct{}{}:
	default:
		return
	}
	go func() {
		defer func() { <-s.prefetchSem }()
		ctx, cancel := context.WithTimeout(s.rootCtx, 30*time.Second)
		defer cancel()
		_, _ = s.fetchChunk(ctx, obj, relPath, modUnix, size, chunkIdx)
	}()
}

func (s *localStreamServer) fetchChunk(
	ctx context.Context,
	obj fs.Object,
	relPath string,
	modUnix int64,
	size int64,
	chunkIdx int64,
) ([]byte, error) {
	key := chunkKey{
		relPath:    relPath,
		modUnix:    modUnix,
		size:       size,
		chunkIndex: chunkIdx,
	}

	return s.chunkCache.getOrFetch(ctx, key, func() ([]byte, error) {
		fetchCtx, cancel := context.WithTimeout(s.rootCtx, 30*time.Second)
		defer cancel()

		chunkStart := chunkIdx * streamChunkSize
		chunkEnd := chunkStart + streamChunkSize - 1
		if chunkEnd >= size {
			chunkEnd = size - 1
		}
		expectedLen := chunkEnd - chunkStart + 1

		rc, err := obj.Open(fetchCtx, &fs.RangeOption{Start: chunkStart, End: chunkEnd})
		if err != nil {
			return nil, err
		}
		defer rc.Close()

		data, err := io.ReadAll(io.LimitReader(rc, expectedLen))
		if err != nil {
			return nil, err
		}
		return data, nil
	})
}

func detectContentType(ctx context.Context, obj fs.Object, relPath string) string {
	ext := strings.ToLower(path.Ext(relPath))
	switch ext {
	case ".mp4", ".m4v":
		return "video/mp4"
	case ".mov":
		return "video/quicktime"
	case ".mkv":
		return "video/x-matroska"
	case ".webm":
		return "video/webm"
	case ".mp3":
		return "audio/mpeg"
	case ".m4a":
		return "audio/mp4"
	case ".flac":
		return "audio/flac"
	case ".wav":
		return "audio/wav"
	case ".aac":
		return "audio/aac"
	case ".ogg":
		return "audio/ogg"
	case ".pdf":
		return "application/pdf"
	case ".png":
		return "image/png"
	case ".jpg", ".jpeg":
		return "image/jpeg"
	case ".heic":
		return "image/heic"
	case ".webp":
		return "image/webp"
	case ".gif":
		return "image/gif"
	case ".txt", ".md", ".json", ".log", ".csv":
		return "text/plain; charset=utf-8"
	}

	if ext != "" {
		if mt := mime.TypeByExtension(ext); mt != "" {
			return mt
		}
	}
	if mt := fs.MimeType(ctx, obj); mt != "" {
		return mt
	}
	return "application/octet-stream"
}

// parseSingleByteRange parses RFC 7233 single byte range headers:
// "bytes=start-end", "bytes=start-", or "bytes=-suffix".
func parseSingleByteRange(header string, size int64) (int64, int64, bool) {
	if !strings.HasPrefix(header, "bytes=") {
		return 0, 0, false
	}
	spec := strings.TrimSpace(strings.TrimPrefix(header, "bytes="))
	// Only take the first range if multiple ranges are requested.
	if commaIdx := strings.IndexByte(spec, ','); commaIdx >= 0 {
		spec = strings.TrimSpace(spec[:commaIdx])
	}
	dashIdx := strings.IndexByte(spec, '-')
	if dashIdx < 0 {
		return 0, 0, false
	}

	startStr := strings.TrimSpace(spec[:dashIdx])
	endStr := strings.TrimSpace(spec[dashIdx+1:])

	var start, end int64
	var err error

	if startStr == "" {
		// Suffix range: bytes=-N
		suffix, err := strconv.ParseInt(endStr, 10, 64)
		if err != nil || suffix <= 0 {
			return 0, 0, false
		}
		if suffix >= size {
			start = 0
		} else {
			start = size - suffix
		}
		end = size - 1
	} else {
		start, err = strconv.ParseInt(startStr, 10, 64)
		if err != nil || start < 0 || start >= size {
			return 0, 0, false
		}
		if endStr == "" {
			end = size - 1
		} else {
			end, err = strconv.ParseInt(endStr, 10, 64)
			if err != nil || end < start {
				return 0, 0, false
			}
			if end >= size {
				end = size - 1
			}
		}
	}

	return start, end, true
}
