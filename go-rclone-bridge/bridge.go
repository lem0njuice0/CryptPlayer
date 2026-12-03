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

	// Register required backends (Google Drive, crypt, alias).
	_ "github.com/rclone/rclone/backend/alias"
	_ "github.com/rclone/rclone/backend/crypt"
	_ "github.com/rclone/rclone/backend/drive"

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
	Finalize()
}

// LoadConfig loads the provided rclone.conf text into rclone.
func (e *Engine) LoadConfig(confContent string) error {
	return SetConfig(confContent)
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

// StopServer stops the loopback HTTP streaming server.
func (e *Engine) StopServer() {
	StopLocalServer()
}

// ServerAddr returns the bound loopback address (e.g. "127.0.0.1:51234") or "".
func (e *Engine) ServerAddr() string {
	return GetServerAddr()
}

// ServerRunning reports whether the local HTTP streaming server is active.
func (e *Engine) ServerRunning() bool {
	return IsServerRunning()
}
