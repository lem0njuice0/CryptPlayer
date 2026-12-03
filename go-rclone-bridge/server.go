package librclone

import (
	"context"
	"errors"
	"fmt"
	"io"
	"mime"
	"net"
	"net/http"
	"net/url"
	"path"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/rclone/rclone/fs"
)

type cachedObject struct {
	obj       fs.Object
	expiresAt time.Time
}

type localStreamServer struct {
	remoteName string
	rcloneFs   fs.Fs
	listener   net.Listener
	httpServer *http.Server

	objMu    sync.RWMutex
	objCache map[string]cachedObject
}

var (
	serverMu     sync.Mutex
	activeServer *localStreamServer
)

// StartLocalServer starts a local loopback-only HTTP streaming server serving
// decrypted files from remoteName (e.g. "gdrive-crypt:" or "gdrive-crypt").
//
// Security invariant: addr MUST bind to 127.0.0.1 (e.g. "127.0.0.1:0" for an
// ephemeral free port, or "127.0.0.1:18080"). Any non-loopback host is rejected.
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

	// Ensure rclone is initialized.
	Initialize()

	// Stop any existing server first so we never leak sockets.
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

	srv := &localStreamServer{
		remoteName: remoteName,
		rcloneFs:   rcloneFs,
		listener:   ln,
		objCache:   make(map[string]cachedObject),
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/health", srv.handleHealth)
	mux.HandleFunc("/", srv.handleStream)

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

// StopLocalServer gracefully shuts down the active loopback HTTP server if running.
func StopLocalServer() {
	serverMu.Lock()
	srv := activeServer
	activeServer = nil
	serverMu.Unlock()

	if srv == nil {
		return
	}

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	_ = srv.httpServer.Shutdown(ctx)
	_ = srv.listener.Close()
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

// IsServerRunning returns true if the loopback server is currently active.
func IsServerRunning() bool {
	serverMu.Lock()
	defer serverMu.Unlock()
	return activeServer != nil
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

func (s *localStreamServer) handleHealth(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusOK)
	_, _ = fmt.Fprintf(w, `{"status":"ok","remote":%q,"addr":%q}`, s.remoteName, s.listener.Addr().String())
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

func (s *localStreamServer) handleStream(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		w.Header().Set("Allow", "GET, HEAD")
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	rawPath := r.URL.EscapedPath()
	decodedPath, err := url.PathUnescape(rawPath)
	if err != nil {
		decodedPath = r.URL.Path
	}
	relPath := strings.TrimPrefix(decodedPath, "/")
	if relPath == "" {
		http.Error(w, "file path required", http.StatusBadRequest)
		return
	}

	ctx := r.Context()
	obj, err := s.lookupObject(ctx, relPath)
	if err != nil {
		if errors.Is(err, fs.ErrorObjectNotFound) {
			http.Error(w, "not found", http.StatusNotFound)
			return
		}
		http.Error(w, fmt.Sprintf("failed to open object: %v", err), http.StatusBadGateway)
		return
	}

	size := obj.Size()
	modTime := obj.ModTime(ctx)
	contentType := detectContentType(ctx, obj, relPath)

	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Last-Modified", modTime.UTC().Format(http.TimeFormat))
	w.Header().Set("Cache-Control", "no-store")

	if r.Method == http.MethodHead {
		if size >= 0 {
			w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
		}
		w.WriteHeader(http.StatusOK)
		return
	}

	rangeHeader := r.Header.Get("Range")
	if rangeHeader != "" && size > 0 {
		start, end, ok := parseSingleByteRange(rangeHeader, size)
		if !ok {
			w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", size))
			http.Error(w, "requested range not satisfiable", http.StatusRequestedRangeNotSatisfiable)
			return
		}

		rc, err := obj.Open(ctx, &fs.RangeOption{Start: start, End: end})
		if err != nil {
			http.Error(w, fmt.Sprintf("failed to open range stream: %v", err), http.StatusBadGateway)
			return
		}
		defer rc.Close()

		contentLen := end - start + 1
		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, size))
		w.Header().Set("Content-Length", strconv.FormatInt(contentLen, 10))
		w.WriteHeader(http.StatusPartialContent)

		_, _ = io.CopyN(w, rc, contentLen)
		return
	}

	rc, err := obj.Open(ctx)
	if err != nil {
		http.Error(w, fmt.Sprintf("failed to open stream: %v", err), http.StatusBadGateway)
		return
	}
	defer rc.Close()

	if size >= 0 {
		w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
	}
	w.WriteHeader(http.StatusOK)
	_, _ = io.Copy(w, rc)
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
