package texthistory

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"sync"
)

// ResultItem represents a single translation or post-processing result in a history entry.
type ResultItem struct {
	ServiceID   string `json:"serviceID"`
	ServiceName string `json:"serviceName"`
	Text        string `json:"text"`
	IsError     bool   `json:"isError"`
}

// Entry represents a unified OCR / translation history record.
type Entry struct {
	ID         string       `json:"id"`
	CreatedAt  int64        `json:"createdAt"`
	Kind       string       `json:"kind"` // "ocr" | "translate" | "ocr_translate"
	Starred    bool         `json:"starred"`
	SourceText string       `json:"sourceText"`
	RawText    string       `json:"rawText"`
	SourceLang string       `json:"sourceLang"`
	TargetLang string       `json:"targetLang"`
	Results    []ResultItem `json:"results"`
}

var storeMu sync.Mutex

// Load reads history entries from path. A missing or empty file returns an empty slice and nil error.
func Load(path string) ([]Entry, error) {
	storeMu.Lock()
	defer storeMu.Unlock()
	return loadUnlocked(path)
}

func loadUnlocked(path string) ([]Entry, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		if os.IsNotExist(err) {
			return []Entry{}, nil
		}
		return nil, err
	}
	if len(bytes.TrimSpace(data)) == 0 {
		return []Entry{}, nil
	}
	var entries []Entry
	if err := json.Unmarshal(data, &entries); err != nil {
		return nil, err
	}
	if entries == nil {
		return []Entry{}, nil
	}
	for i := range entries {
		if entries[i].Results == nil {
			entries[i].Results = []ResultItem{}
		}
	}
	return entries, nil
}

// Save atomically writes entries to path, ensuring the parent directory exists.
func Save(path string, entries []Entry) error {
	storeMu.Lock()
	defer storeMu.Unlock()
	return saveUnlocked(path, entries)
}

func saveUnlocked(path string, entries []Entry) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	normalized := make([]Entry, len(entries))
	for i, e := range entries {
		if e.Results == nil {
			e.Results = []ResultItem{}
		}
		normalized[i] = e
	}
	data, err := json.MarshalIndent(normalized, "", "  ")
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".text_history.*.tmp")
	if err != nil {
		return err
	}
	tmpPath := tmp.Name()
	cleanup := true
	defer func() {
		if cleanup {
			_ = os.Remove(tmpPath)
		}
	}()
	if _, err := tmp.Write(data); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmpPath, path); err != nil {
		return err
	}
	cleanup = false
	return nil
}

// ToggleStar toggles the Starred flag on the entry matching id and persists the change.
func ToggleStar(path, id string) ([]Entry, error) {
	storeMu.Lock()
	defer storeMu.Unlock()
	entries, err := loadUnlocked(path)
	if err != nil {
		return nil, err
	}
	changed := false
	for i := range entries {
		if entries[i].ID == id {
			entries[i].Starred = !entries[i].Starred
			changed = true
			break
		}
	}
	if changed {
		if err := saveUnlocked(path, entries); err != nil {
			return nil, err
		}
	}
	return entries, nil
}

// Delete removes the entry matching id and persists the change.
func Delete(path, id string) ([]Entry, error) {
	storeMu.Lock()
	defer storeMu.Unlock()
	entries, err := loadUnlocked(path)
	if err != nil {
		return nil, err
	}
	out := make([]Entry, 0, len(entries))
	changed := false
	for _, e := range entries {
		if e.ID == id {
			changed = true
			continue
		}
		out = append(out, e)
	}
	if changed {
		if err := saveUnlocked(path, out); err != nil {
			return nil, err
		}
	}
	return out, nil
}

// Clear removes entries from the store. When keepStarred is true, starred entries are preserved.
func Clear(path string, keepStarred bool) ([]Entry, error) {
	storeMu.Lock()
	defer storeMu.Unlock()
	entries, err := loadUnlocked(path)
	if err != nil {
		return nil, err
	}
	out := make([]Entry, 0)
	if keepStarred {
		for _, e := range entries {
			if e.Starred {
				out = append(out, e)
			}
		}
	}
	if err := saveUnlocked(path, out); err != nil {
		return nil, err
	}
	return out, nil
}

// Filter returns entries matching query (across SourceText, RawText, and Results) and starredOnly.
func Filter(entries []Entry, query string, starredOnly bool) []Entry {
	q := strings.ToLower(strings.TrimSpace(query))
	out := make([]Entry, 0, len(entries))
	for _, e := range entries {
		if starredOnly && !e.Starred {
			continue
		}
		if q != "" && !entryMatchesQuery(e, q) {
			continue
		}
		out = append(out, e)
	}
	return out
}

func entryMatchesQuery(e Entry, q string) bool {
	if strings.Contains(strings.ToLower(e.SourceText), q) {
		return true
	}
	if strings.Contains(strings.ToLower(e.RawText), q) {
		return true
	}
	for _, r := range e.Results {
		if strings.Contains(strings.ToLower(r.Text), q) || strings.Contains(strings.ToLower(r.ServiceName), q) {
			return true
		}
	}
	return false
}
