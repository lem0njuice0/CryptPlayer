// Package librclone provides a thin gomobile-compatible bridge around
// github.com/rclone/rclone/librclone/librclone and an embedded loopback-only
// HTTP streaming server for on-the-fly decryption and playback on iOS.
package librclone

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime/debug"
	"strings"
	"sync"
	"time"

	// Register pure-Go cloud & virtual backends (Google Drive, OneDrive, Dropbox,
	// S3/R2/B2, WebDAV, SMB, SFTP, pCloud, Box, MEGA, plus crypt/alias/union/combine/chunker/compress).
	_ "github.com/rclone/rclone/backend/alias"
	_ "github.com/rclone/rclone/backend/b2"
	_ "github.com/rclone/rclone/backend/box"
	_ "github.com/rclone/rclone/backend/chunker"
	_ "github.com/rclone/rclone/backend/combine"
	_ "github.com/rclone/rclone/backend/compress"
	_ "github.com/rclone/rclone/backend/crypt"
	_ "github.com/rclone/rclone/backend/drive"
	_ "github.com/rclone/rclone/backend/dropbox"
	_ "github.com/rclone/rclone/backend/mega"
	_ "github.com/rclone/rclone/backend/onedrive"
	_ "github.com/rclone/rclone/backend/pcloud"
	_ "github.com/rclone/rclone/backend/s3"
	_ "github.com/rclone/rclone/backend/sftp"
	_ "github.com/rclone/rclone/backend/smb"
	_ "github.com/rclone/rclone/backend/union"
	_ "github.com/rclone/rclone/backend/webdav"

	// Register core RC endpoints (operations/list, operations/stat, sync/*, config/*).
	_ "github.com/rclone/rclone/fs/config"
	_ "github.com/rclone/rclone/fs/operations"
	_ "github.com/rclone/rclone/fs/sync"

	"github.com/rclone/rclone/fs"
	"github.com/rclone/rclone/fs/cache"
	"github.com/rclone/rclone/fs/config"
	"github.com/rclone/rclone/fs/object"
	rcbridge "github.com/rclone/rclone/librclone/librclone"
)

const (
	// Cap Go heap usage for iOS Jetsam safety while leaving headroom for
	// smooth video streaming prefetch buffers without frequent GC pauses.
	iosMemoryLimitBytes = 128 << 20 // 128 MiB
	iosGCPercent        = 100
)

var (
	initMu      sync.Mutex
	initialized bool
	memConfig   = newMemConfigStorage()
)

// Initialize initializes the embedded rclone engine with iOS-friendly memory
// limits and installs the in-memory configuration storage.
// Safe to call multiple times; subsequent calls are no-ops until Finalize is called.
func Initialize() {
	initMu.Lock()
	defer initMu.Unlock()

	if initialized {
		return
	}

	debug.SetMemoryLimit(iosMemoryLimitBytes)
	debug.SetGCPercent(iosGCPercent)

	// Clean up any legacy plaintext config file left by older versions.
	_ = os.Remove(filepath.Join(os.TempDir(), "drivemount_rclone.conf"))

	rcbridge.Initialize()
	config.SetData(memConfig)
	initialized = true
}

// finalizeEngine stops any running local streaming server, wipes the in-memory
// configuration, and shuts down the embedded rclone engine.
// Kept unexported so gomobile does not emit a Java static `finalize()` method
// colliding with `java.lang.Object.finalize()`.
func finalizeEngine() {
	StopLocalServer()

	initMu.Lock()
	defer initMu.Unlock()

	memConfig.Clear()
	_ = os.Remove(filepath.Join(os.TempDir(), "drivemount_rclone.conf"))

	if !initialized {
		return
	}
	cache.Clear()
	rcbridge.Finalize()
	initialized = false
	debug.FreeOSMemory()
}

// SetConfig loads rclone.conf contents directly into memory without writing
// any plaintext file to disk.
func SetConfig(confContent string) error {
	initMu.Lock()
	defer initMu.Unlock()

	if !initialized {
		debug.SetMemoryLimit(iosMemoryLimitBytes)
		debug.SetGCPercent(iosGCPercent)
		rcbridge.Initialize()
		initialized = true
	}

	// Ensure any legacy plaintext file is removed.
	_ = os.Remove(filepath.Join(os.TempDir(), "drivemount_rclone.conf"))

	memConfig.LoadFromString(confContent)
	config.SetData(memConfig)

	// Clear cached Fs instances so updated remotes and OAuth tokens take effect immediately.
	cache.Clear()
	return nil
}

// ClearConfig wipes in-memory config and clears rclone Fs caches.
func ClearConfig() {
	StopLocalServer()

	initMu.Lock()
	defer initMu.Unlock()

	memConfig.Clear()
	cache.Clear()
	debug.FreeOSMemory()
}

// ExportConfig serializes the current in-memory rclone.conf (including any
// refreshed OAuth tokens) so the host app can persist it back to Keychain.
func ExportConfig() string {
	out, err := memConfig.Serialize()
	if err != nil {
		return ""
	}
	return out
}

// ConfigRevision returns the current revision of the in-memory config.
func ConfigRevision() int64 {
	return memConfig.Revision()
}

// RPC executes an rclone Remote Control (RC) method (e.g. "operations/list",
// "config/listremotes") with a JSON input payload and returns the JSON response.
func RPC(method string, inputJSON string) (string, error) {
	if method == "" {
		return "", errors.New("RPC method must not be empty")
	}
	if inputJSON == "" {
		inputJSON = "{}"
	}

	Initialize()

	out, status := rcbridge.RPC(method, inputJSON)
	if status < 200 || status >= 300 {
		var rcErr struct {
			Error string `json:"error"`
		}
		if json.Unmarshal([]byte(out), &rcErr) == nil && rcErr.Error != "" {
			return out, fmt.Errorf("rclone RPC %s failed (status %d): %s", method, status, rcErr.Error)
		}
		return out, fmt.Errorf("rclone RPC %s failed (status %d): %s", method, status, out)
	}
	return out, nil
}

// RPCResult wraps the JSON output, HTTP-style status code, and error message
// as a pointer-returnable struct so gomobile generates a clean Swift signature
// without Objective-C `ret0_` out-pointers.
type RPCResult struct {
	Output       string
	ErrorMessage string
	Status       int
}

// Engine is an Objective-C/Swift-friendly object facade exposing all bridge
// operations with collision-free Objective-C selector names.
type Engine struct{}

// NewEngine returns a new Engine facade instance and initializes rclone.
func NewEngine() *Engine {
	Initialize()
	return &Engine{}
}

// BootEngine initializes the embedded rclone engine.
func (e *Engine) BootEngine() {
	Initialize()
}

// ShutdownEngine finalizes the embedded rclone engine and stops the local server.
func (e *Engine) ShutdownEngine() {
	finalizeEngine()
}

// LoadConfig loads the provided rclone.conf text into memory.
func (e *Engine) LoadConfig(confContent string) error {
	return SetConfig(confContent)
}

// WipeConfig clears the in-memory rclone configuration and stops the local server.
func (e *Engine) WipeConfig() {
	ClearConfig()
}

// ExportConfig returns the current in-memory rclone.conf text.
func (e *Engine) ExportConfig() string {
	return ExportConfig()
}

// ConfigRevision returns the current in-memory configuration revision counter.
func (e *Engine) ConfigRevision() int64 {
	return ConfigRevision()
}

// InvokeRPC invokes an rclone RC method and returns a structured RPCResult.
func (e *Engine) InvokeRPC(method string, inputJSON string) *RPCResult {
	if method == "" {
		return &RPCResult{
			Output:       "",
			ErrorMessage: "RPC method must not be empty",
			Status:       400,
		}
	}
	if inputJSON == "" {
		inputJSON = "{}"
	}

	Initialize()

	out, status := rcbridge.RPC(method, inputJSON)
	if status < 200 || status >= 300 {
		var rcErr struct {
			Error string `json:"error"`
		}
		errMsg := out
		if json.Unmarshal([]byte(out), &rcErr) == nil && rcErr.Error != "" {
			errMsg = rcErr.Error
		}
		return &RPCResult{
			Output:       out,
			ErrorMessage: fmt.Sprintf("rclone RPC %s failed (status %d): %s", method, status, errMsg),
			Status:       status,
		}
	}
	return &RPCResult{
		Output:       out,
		ErrorMessage: "",
		Status:       status,
	}
}

// StartServer starts the loopback-only HTTP streaming server for remoteName.
func (e *Engine) StartServer(remoteName string, addr string) error {
	return StartLocalServer(remoteName, addr)
}

// StopServer stops the loopback HTTP streaming server and frees streaming buffers.
func (e *Engine) StopServer() {
	StopLocalServer()
}

// ServerAddr returns the bound loopback address (e.g. "127.0.0.1:51234") or "".
func (e *Engine) ServerAddr() string {
	return GetServerAddr()
}

// ServerToken returns the random per-session authentication token for the
// loopback HTTP streaming server, or "" if the server is not running.
func (e *Engine) ServerToken() string {
	return GetServerToken()
}

// ServerRunning reports whether the local HTTP streaming server is active.
func (e *Engine) ServerRunning() bool {
	return IsServerRunning()
}

// InvalidateCache clears cached object metadata and decrypted streaming chunks.
func (e *Engine) InvalidateCache() {
	InvalidateServerCache()
}

// IsConfigEncrypted reports whether confContent is encrypted with rclone (RCLONE_ENCRYPT_V0).
func (e *Engine) IsConfigEncrypted(confContent string) bool {
	return IsEncryptedRcloneConfig(confContent)
}

// DecryptConfig decrypts an RCLONE_ENCRYPT_V0 rclone.conf string in memory
// and returns an RPCResult (Output holds decrypted plaintext on status 200).
func (e *Engine) DecryptConfig(confContent string, password string) *RPCResult {
	plain, err := DecryptRcloneConfig(confContent, password)
	if err != nil {
		return &RPCResult{
			Output:       "",
			ErrorMessage: err.Error(),
			Status:       400,
		}
	}
	return &RPCResult{
		Output:       plain,
		ErrorMessage: "",
		Status:       200,
	}
}

// SetPrefetchChunks sets how many ahead chunks (0..2) are prefetched during streaming.
func (e *Engine) SetPrefetchChunks(count int) {
	SetPrefetchDepth(count)
}

// UploadFile streams a local file directly into remoteName at remotePath using
// rclone's Fs.Put (encrypting on-the-fly for crypt remotes with minimal memory).
func (e *Engine) UploadFile(remoteName string, remotePath string, localPath string) error {
	remoteName = strings.TrimSpace(remoteName)
	remotePath = strings.TrimPrefix(strings.TrimSpace(remotePath), "/")
	if remoteName == "" || remotePath == "" || localPath == "" {
		return errors.New("remoteName, remotePath, and localPath must not be empty")
	}
	if !strings.Contains(remoteName, ":") {
		remoteName += ":"
	}

	Initialize()

	f, err := os.Open(localPath)
	if err != nil {
		return fmt.Errorf("failed to open local file: %w", err)
	}
	defer f.Close()

	st, err := f.Stat()
	if err != nil {
		return fmt.Errorf("failed to stat local file: %w", err)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Minute)
	defer cancel()

	rcloneFs, err := fs.NewFs(ctx, remoteName)
	if err != nil {
		return fmt.Errorf("failed to open remote %q: %w", remoteName, err)
	}

	info := object.NewStaticObjectInfo(remotePath, st.ModTime(), st.Size(), true, nil, rcloneFs)
	if _, err := rcloneFs.Put(ctx, f, info); err != nil {
		return fmt.Errorf("upload failed: %w", err)
	}

	InvalidateServerCache()
	return nil
}
