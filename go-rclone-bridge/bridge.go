// Package librclone provides a thin gomobile-compatible bridge around
// github.com/rclone/rclone/librclone/librclone and an embedded loopback-only
// HTTP streaming server for on-the-fly decryption and playback on iOS.
package librclone

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"

	// Register required backends (Google Drive, crypt, alias, local).
	_ "github.com/rclone/rclone/backend/alias"
	_ "github.com/rclone/rclone/backend/crypt"
	_ "github.com/rclone/rclone/backend/drive"
	_ "github.com/rclone/rclone/backend/local"

	// Register core RC endpoints (operations/list, operations/stat, sync/*, config/*).
	_ "github.com/rclone/rclone/fs/config"
	_ "github.com/rclone/rclone/fs/operations"
	_ "github.com/rclone/rclone/fs/sync"

	"github.com/rclone/rclone/fs/cache"
	"github.com/rclone/rclone/fs/config"
	"github.com/rclone/rclone/fs/config/configfile"
	rcbridge "github.com/rclone/rclone/librclone/librclone"
)

var (
	initMu      sync.Mutex
	initialized bool
	configPath  string
)

// Initialize initializes the embedded rclone engine.
// Safe to call multiple times; subsequent calls are no-ops until Finalize is called.
func Initialize() {
	initMu.Lock()
	defer initMu.Unlock()

	if initialized {
		return
	}
	rcbridge.Initialize()
	initialized = true
}

// Finalize stops any running local streaming server, removes the temporary
// runtime config file, and shuts down the embedded rclone engine.
func Finalize() {
	StopLocalServer()

	initMu.Lock()
	defer initMu.Unlock()

	if configPath != "" {
		_ = os.Remove(configPath)
		configPath = ""
	}
	if !initialized {
		return
	}
	cache.Clear()
	rcbridge.Finalize()
	initialized = false
}

// SetConfig writes rclone.conf contents to a private 0600 file inside the app
// sandbox temporary directory and loads it into rclone's active configuration.
func SetConfig(confContent string) error {
	initMu.Lock()
	defer initMu.Unlock()

	if !initialized {
		rcbridge.Initialize()
		initialized = true
	}

	tmpDir := os.TempDir()
	if err := os.MkdirAll(tmpDir, 0o700); err != nil {
		return fmt.Errorf("failed to prepare config directory: %w", err)
	}

	targetPath := filepath.Join(tmpDir, "drivemount_rclone.conf")
	if err := os.WriteFile(targetPath, []byte(confContent), 0o600); err != nil {
		return fmt.Errorf("failed to write rclone config: %w", err)
	}

	if err := config.SetConfigPath(targetPath); err != nil {
		return fmt.Errorf("failed to set rclone config path: %w", err)
	}
	configfile.Install()
	configPath = targetPath

	// Clear cached Fs instances so updated remotes and OAuth tokens take effect immediately.
	cache.Clear()
	return nil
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

	initMu.Lock()
	if !initialized {
		rcbridge.Initialize()
		initialized = true
	}
	initMu.Unlock()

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

// Engine is an Objective-C/Swift-friendly object facade exposing all bridge
// operations as methods so Swift automatically bridges Go errors to `throws`.
type Engine struct{}

// NewEngine returns a new Engine facade instance.
func NewEngine() *Engine {
	return &Engine{}
}

// Initialize initializes the embedded rclone engine.
func (e *Engine) Initialize() {
	Initialize()
}

// Shutdown finalizes the embedded rclone engine and stops the local server.
func (e *Engine) Shutdown() {
	Finalize()
}

// SetConfig loads the provided rclone.conf text into rclone.
func (e *Engine) SetConfig(confContent string) error {
	return SetConfig(confContent)
}

// CallRPC invokes an rclone RC method and returns its JSON string result.
func (e *Engine) CallRPC(method string, inputJSON string) (string, error) {
	return RPC(method, inputJSON)
}

// StartLocalServer starts the loopback-only HTTP streaming server for remoteName.
func (e *Engine) StartLocalServer(remoteName string, addr string) error {
	return StartLocalServer(remoteName, addr)
}

// StopLocalServer stops the loopback HTTP streaming server.
func (e *Engine) StopLocalServer() {
	StopLocalServer()
}

// GetServerAddr returns the bound loopback address (e.g. "127.0.0.1:51234") or "".
func (e *Engine) GetServerAddr() string {
	return GetServerAddr()
}

// IsServerRunning reports whether the local HTTP streaming server is active.
func (e *Engine) IsServerRunning() bool {
	return IsServerRunning()
}
