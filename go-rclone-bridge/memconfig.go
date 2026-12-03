package librclone

import (
	"fmt"
	"strings"
	"sync"
	"sync/atomic"

	"github.com/rclone/rclone/fs/config"
)

// Compile-time check that memConfigStorage satisfies rclone's config.Storage.
var _ config.Storage = (*memConfigStorage)(nil)

// memConfigStorage implements rclone's config.Storage entirely in memory so
// sensitive OAuth tokens and crypt keys are never written to disk in plaintext.
type memConfigStorage struct {
	mu           sync.RWMutex
	sectionOrder []string
	sections     map[string]*memSection
	revision     atomic.Int64
}

type memSection struct {
	keyOrder []string
	values   map[string]string
}

func newMemConfigStorage() *memConfigStorage {
	return &memConfigStorage{
		sections: make(map[string]*memSection),
	}
}

// LoadFromString parses INI-formatted rclone.conf text into memory.
func (s *memConfigStorage) LoadFromString(content string) {
	s.mu.Lock()
	defer s.mu.Unlock()

	// Strip UTF-8 BOM if present (common in Windows-edited rclone.conf files).
	content = strings.TrimPrefix(content, "\ufeff")

	s.sectionOrder = nil
	s.sections = make(map[string]*memSection)

	var current *memSection
	lines := strings.Split(content, "\n")
	for _, rawLine := range lines {
		line := strings.TrimSpace(rawLine)
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";") {
			continue
		}
		if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
			name := strings.TrimSpace(line[1 : len(line)-1])
			if name == "" {
				current = nil
				continue
			}
			sec, exists := s.sections[name]
			if !exists {
				sec = &memSection{values: make(map[string]string)}
				s.sections[name] = sec
				s.sectionOrder = append(s.sectionOrder, name)
			}
			current = sec
			continue
		}
		if current == nil {
			continue
		}
		if eqIdx := strings.IndexByte(line, '='); eqIdx > 0 {
			key := strings.TrimSpace(line[:eqIdx])
			val := strings.TrimSpace(line[eqIdx+1:])
			if key == "" {
				continue
			}
			if _, exists := current.values[key]; !exists {
				current.keyOrder = append(current.keyOrder, key)
			}
			current.values[key] = val
		}
	}

	s.revision.Add(1)
}

// Clear wipes all in-memory configuration sections and keys.
func (s *memConfigStorage) Clear() {
	s.mu.Lock()
	defer s.mu.Unlock()

	for secName, sec := range s.sections {
		for k := range sec.values {
			sec.values[k] = ""
			delete(sec.values, k)
		}
		sec.keyOrder = nil
		delete(s.sections, secName)
	}
	s.sectionOrder = nil
	s.sections = make(map[string]*memSection)
	s.revision.Add(1)
}

// Revision returns a monotonically increasing counter bumped whenever the
// in-memory config changes (including OAuth token refreshes by rclone).
func (s *memConfigStorage) Revision() int64 {
	return s.revision.Load()
}

// GetSectionList returns a slice of strings with names for all the sections.
func (s *memConfigStorage) GetSectionList() []string {
	s.mu.RLock()
	defer s.mu.RUnlock()

	out := make([]string, len(s.sectionOrder))
	copy(out, s.sectionOrder)
	return out
}

// HasSection returns true if section exists in the config.
func (s *memConfigStorage) HasSection(section string) bool {
	s.mu.RLock()
	defer s.mu.RUnlock()

	_, ok := s.sections[section]
	return ok
}

// DeleteSection removes the named section and all its keys.
func (s *memConfigStorage) DeleteSection(section string) {
	s.mu.Lock()
	defer s.mu.Unlock()

	if sec, ok := s.sections[section]; ok {
		for k := range sec.values {
			sec.values[k] = ""
			delete(sec.values, k)
		}
		delete(s.sections, section)
		for i, name := range s.sectionOrder {
			if name == section {
				s.sectionOrder = append(s.sectionOrder[:i], s.sectionOrder[i+1:]...)
				break
			}
		}
		s.revision.Add(1)
	}
}

// GetKeyList returns the keys in this section.
func (s *memConfigStorage) GetKeyList(section string) []string {
	s.mu.RLock()
	defer s.mu.RUnlock()

	sec, ok := s.sections[section]
	if !ok {
		return nil
	}
	out := make([]string, len(sec.keyOrder))
	copy(out, sec.keyOrder)
	return out
}

// GetValue returns the key in section with a found flag.
func (s *memConfigStorage) GetValue(section string, key string) (string, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	sec, ok := s.sections[section]
	if !ok {
		return "", false
	}
	val, found := sec.values[key]
	return val, found
}

// SetValue sets the key in section to value.
func (s *memConfigStorage) SetValue(section string, key string, value string) {
	s.mu.Lock()
	defer s.mu.Unlock()

	sec, ok := s.sections[section]
	if !ok {
		sec = &memSection{values: make(map[string]string)}
		s.sections[section] = sec
		s.sectionOrder = append(s.sectionOrder, section)
	}
	if _, exists := sec.values[key]; !exists {
		sec.keyOrder = append(sec.keyOrder, key)
	}
	sec.values[key] = value
	s.revision.Add(1)
}

// DeleteKey removes the key in section.
func (s *memConfigStorage) DeleteKey(section string, key string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()

	sec, ok := s.sections[section]
	if !ok {
		return false
	}
	if _, exists := sec.values[key]; !exists {
		return false
	}
	sec.values[key] = ""
	delete(sec.values, key)
	for i, k := range sec.keyOrder {
		if k == key {
			sec.keyOrder = append(sec.keyOrder[:i], sec.keyOrder[i+1:]...)
			break
		}
	}
	s.revision.Add(1)
	return true
}

// Load is a no-op because config is managed in memory via LoadFromString.
func (s *memConfigStorage) Load() error {
	return nil
}

// Save bumps revision so the host app can detect OAuth token refreshes and
// persist the updated config back to iOS Keychain without touching disk.
func (s *memConfigStorage) Save() error {
	s.revision.Add(1)
	return nil
}

// Serialize formats the entire in-memory configuration back into INI format.
func (s *memConfigStorage) Serialize() (string, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	var b strings.Builder
	for i, secName := range s.sectionOrder {
		sec, ok := s.sections[secName]
		if !ok {
			continue
		}
		if i > 0 {
			b.WriteByte('\n')
		}
		fmt.Fprintf(&b, "[%s]\n", secName)
		for _, k := range sec.keyOrder {
			if v, exists := sec.values[k]; exists {
				fmt.Fprintf(&b, "%s = %s\n", k, v)
			}
		}
	}
	return b.String(), nil
}
