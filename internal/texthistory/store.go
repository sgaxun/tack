package texthistory

import (
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const maxEntries = 1000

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

func newEntryID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err == nil {
		b[6] = (b[6] & 0x0f) | 0x40
		b[8] = (b[8] & 0x3f) | 0x80
		return fmt.Sprintf("%s-%s-%s-%s-%s",
			hex.EncodeToString(b[0:4]),
			hex.EncodeToString(b[4:6]),
			hex.EncodeToString(b[6:8]),
			hex.EncodeToString(b[8:10]),
			hex.EncodeToString(b[10:16]),
		)
	}
	return fmt.Sprintf("entry-%d", time.Now().UnixNano())
}

func trimEntries(entries []Entry, limit int) []Entry {
	if limit <= 0 || len(entries) <= limit {
		return entries
	}
	excess := len(entries) - limit
	// Remove oldest non-starred entries from the tail first so starred entries are preserved.
	remove := make([]bool, len(entries))
	for i := len(entries) - 1; i >= 0 && excess > 0; i-- {
		if !entries[i].Starred {
			remove[i] = true
			excess--
		}
	}
	if excess > 0 {
		for i := len(entries) - 1; i >= 0 && excess > 0; i-- {
			if !remove[i] {
				remove[i] = true
				excess--
			}
		}
	}
	out := make([]Entry, 0, limit)
	for i, e := range entries {
		if !remove[i] {
			out = append(out, e)
		}
	}
	return out
}

// RecordTranslation prepends a translation history entry, enforces maxEntries, and persists atomically.
func RecordTranslation(path string, entry Entry) (Entry, error) {
	storeMu.Lock()
	defer storeMu.Unlock()

	if strings.TrimSpace(entry.ID) == "" {
		entry.ID = newEntryID()
	}
	if entry.CreatedAt <= 0 {
		entry.CreatedAt = time.Now().UnixMilli()
	}
	if strings.TrimSpace(entry.Kind) == "" {
		entry.Kind = "translate"
	}
	if entry.Results == nil {
		entry.Results = []ResultItem{}
	}

	entries, err := loadUnlocked(path)
	if err != nil {
		return Entry{}, err
	}
	next := make([]Entry, 0, len(entries)+1)
	next = append(next, entry)
	next = append(next, entries...)
	next = trimEntries(next, maxEntries)

	if err := saveUnlocked(path, next); err != nil {
		return Entry{}, err
	}
	return entry, nil
}

// UpgradeOCRToTranslate upgrades an existing OCR history entry to "ocr_translate" with translation results.
// Returns (Entry{}, false, nil) if historyID is empty or not found.
func UpgradeOCRToTranslate(path, historyID, sourceLang, targetLang string, results []ResultItem) (Entry, bool, error) {
	historyID = strings.TrimSpace(historyID)
	if historyID == "" {
		return Entry{}, false, nil
	}

	storeMu.Lock()
	defer storeMu.Unlock()

	entries, err := loadUnlocked(path)
	if err != nil {
		return Entry{}, false, err
	}
	for i := range entries {
		if entries[i].ID == historyID {
			entries[i].Kind = "ocr_translate"
			entries[i].SourceLang = sourceLang
			entries[i].TargetLang = targetLang
			if results == nil {
				entries[i].Results = []ResultItem{}
			} else {
				cp := make([]ResultItem, len(results))
				copy(cp, results)
				entries[i].Results = cp
			}
			if err := saveUnlocked(path, entries); err != nil {
				return Entry{}, false, err
			}
			return entries[i], true, nil
		}
	}
	return Entry{}, false, nil
}

// UpsertResult updates or appends a single service ResultItem on an existing history entry.
func UpsertResult(path, historyID string, item ResultItem) (Entry, bool, error) {
	historyID = strings.TrimSpace(historyID)
	if historyID == "" {
		return Entry{}, false, nil
	}

	storeMu.Lock()
	defer storeMu.Unlock()

	entries, err := loadUnlocked(path)
	if err != nil {
		return Entry{}, false, err
	}
	for i := range entries {
		if entries[i].ID == historyID {
			updated := false
			for j := range entries[i].Results {
				if entries[i].Results[j].ServiceID == item.ServiceID {
					entries[i].Results[j] = item
					updated = true
					break
				}
			}
			if !updated {
				entries[i].Results = append(entries[i].Results, item)
			}
			if err := saveUnlocked(path, entries); err != nil {
				return Entry{}, false, err
			}
			return entries[i], true, nil
		}
	}
	return Entry{}, false, nil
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
