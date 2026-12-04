package librclone

import (
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"strings"

	"golang.org/x/crypto/nacl/secretbox"
)

const rcloneEncryptV0Header = "RCLONE_ENCRYPT_V0:"

// IsEncryptedRcloneConfig reports whether confContent is an rclone-encrypted
// configuration file (RCLONE_ENCRYPT_V0 format).
func IsEncryptedRcloneConfig(confContent string) bool {
	cleaned := strings.TrimPrefix(confContent, "\ufeff")
	for _, rawLine := range strings.Split(cleaned, "\n") {
		line := strings.TrimSpace(rawLine)
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";") {
			continue
		}
		return line == rcloneEncryptV0Header
	}
	return false
}

// DecryptRcloneConfig decrypts an RCLONE_ENCRYPT_V0 encrypted rclone.conf
// entirely in memory using the user's configuration password (RCLONE_CONFIG_PASS).
func DecryptRcloneConfig(confContent string, password string) (string, error) {
	if !IsEncryptedRcloneConfig(confContent) {
		return confContent, nil
	}
	if password == "" {
		return "", errors.New("設定ファイルの復号パスワードを入力してください")
	}

	cleaned := strings.TrimPrefix(confContent, "\ufeff")
	var b64Builder strings.Builder
	seenHeader := false
	for _, rawLine := range strings.Split(cleaned, "\n") {
		line := strings.TrimSpace(rawLine)
		if !seenHeader {
			if line == rcloneEncryptV0Header {
				seenHeader = true
			}
			continue
		}
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";") {
			continue
		}
		b64Builder.WriteString(line)
	}

	raw, err := base64.StdEncoding.DecodeString(b64Builder.String())
	if err != nil {
		return "", errors.New("暗号化 rclone.conf の Base64 デコードに失敗しました")
	}
	if len(raw) < 24+secretbox.Overhead {
		return "", errors.New("暗号化 rclone.conf の形式が不正です")
	}

	var nonce [24]byte
	copy(nonce[:], raw[:24])
	key := sha256.Sum256([]byte(password))

	plaintext, ok := secretbox.Open(nil, raw[24:], &nonce, &key)
	if !ok {
		return "", errors.New("復号パスワードが正しくありません")
	}
	return string(plaintext), nil
}
