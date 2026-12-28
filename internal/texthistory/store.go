package texthistory

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const (
	maxEntries              = 1000
	journalCompactThreshold = 50
	millisThreshold         = int64(1_000_000_000_000)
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

type fileStat struct {
	exists  bool
	modTime time.Time
	size    int64
}

type cachedStore struct {
	entries    []Entry
	mainStat   fileStat
	jourStat   fileStat
	journalOps int
}

type journalOp struct {
	Op         string       `json:"op"`
	Entry      *Entry       `json:"entry,omitempty"`
	ID         string       `json:"id,omitempty"`
	SourceLang string       `json:"sourceLang,omitempty"`
	TargetLang string       `json:"targetLang,omitempty"`
	Results    []ResultItem `json:"results,omitempty"`
	Result     *ResultItem  `json:"result,omitempty"`
}

var (
	storeMu    sync.Mutex
	storeCache = make(map[string]*cachedStore)
)

func journalPath(path string) string {
	return path + ".journal"
}

func statFile(path string) fileStat {
	info, err := os.Stat(path)
	if err != nil {
		return fileStat{}
	}
	return fileStat{
		exists:  true,
		modTime: info.ModTime(),
		size:    info.Size(),
	}
}

func (a fileStat) equal(b fileStat) bool {
	if a.exists != b.exists {
		return false
	}
	if !a.exists {
		return true
	}
	return a.size == b.size && a.modTime.Equal(b.modTime)
}

func normalizeTimestamp(ts int64) int64 {
	if ts > 0 && ts < millisThreshold {
		return ts * 1000
	}
	return ts
}

func normalizeEntry(e Entry) Entry {
	e.CreatedAt = normalizeTimestamp(e.CreatedAt)
	if e.Results == nil {
		e.Results = []ResultItem{}
	} else {
		cp := make([]ResultItem, len(e.Results))
		copy(cp, e.Results)
		e.Results = cp
	}
	return e
}

func cloneEntries(entries []Entry) []Entry {
	out := make([]Entry, len(entries))
	for i, e := range entries {
		out[i] = normalizeEntry(e)
	}
	return out
}

func applyJournalOp(entries []Entry, op journalOp) ([]Entry, int, bool) {
	switch op.Op {
	case "prepend":
		if op.Entry == nil {
			return entries, -1, false
		}
		ent := normalizeEntry(*op.Entry)
		next := make([]Entry, 0, len(entries)+1)
		next = append(next, ent)
		next = append(next, entries...)
		next = trimEntries(next, maxEntries)
		return next, 0, true

	case "replace_first":
		if op.Entry == nil {
			return entries, -1, false
		}
		ent := normalizeEntry(*op.Entry)
		if len(entries) > 0 && entries[0].Kind == "ocr" && entries[0].SourceText == ent.SourceText {
			entries[0] = ent
			return entries, 0, true
		}
		next := make([]Entry, 0, len(entries)+1)
		next = append(next, ent)
		next = append(next, entries...)
		next = trimEntries(next, maxEntries)
		return next, 0, true

	case "upgrade_ocr":
		for i := range entries {
			if entries[i].ID == op.ID {
				entries[i].Kind = "ocr_translate"
				entries[i].SourceLang = op.SourceLang
				entries[i].TargetLang = op.TargetLang
				if op.Results == nil {
					entries[i].Results = []ResultItem{}
				} else {
					cp := make([]ResultItem, len(op.Results))
					copy(cp, op.Results)
					entries[i].Results = cp
				}
				return entries, i, true
			}
		}
		return entries, -1, false

	case "upsert_result":
		if op.Result == nil {
			return entries, -1, false
		}
		item := *op.Result
		for i := range entries {
			if entries[i].ID == op.ID {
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
				return entries, i, true
			}
		}
		return entries, -1, false

	case "toggle_star":
		for i := range entries {
			if entries[i].ID == op.ID {
				entries[i].Starred = !entries[i].Starred
				return entries, i, true
			}
		}
		return entries, -1, false

	default:
		return entries, -1, false
	}
}

func readMainFileUnlocked(path string) ([]Entry, error) {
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
		entries[i] = normalizeEntry(entries[i])
	}
	return entries, nil
}

func replayJournalUnlocked(path string, entries []Entry) ([]Entry, int, error) {
	jPath := journalPath(path)
	f, err := os.Open(jPath)
	if err != nil {
		if os.IsNotExist(err) {
			return entries, 0, nil
		}
		return entries, 0, err
	}
	defer f.Close()

	reader := bufio.NewReaderSize(f, 64*1024)
	ops := 0
	for {
		line, err := reader.ReadBytes('\n')
		if len(bytes.TrimSpace(line)) > 0 {
			var op journalOp
			if uErr := json.Unmarshal(line, &op); uErr == nil {
				var changed bool
				entries, _, changed = applyJournalOp(entries, op)
				if changed {
					ops++
				}
			}
			// Malformed/truncated trailing lines (e.g. from a mid-write crash) are safely skipped.
		}
		if err != nil {
			if err == io.EOF {
				break
			}
			return entries, ops, err
		}
	}
	return entries, ops, nil
}

func getOrLoadCachedUnlocked(path string) (*cachedStore, error) {
	clean := filepath.Clean(path)
	mStat := statFile(clean)
	jStat := statFile(journalPath(clean))

	if c, ok := storeCache[clean]; ok {
		if c.mainStat.equal(mStat) && c.jourStat.equal(jStat) {
			return c, nil
		}
	}

	entries, err := readMainFileUnlocked(clean)
	if err != nil {
		return nil, err
	}
	entries, ops, err := replayJournalUnlocked(clean, entries)
	if err != nil {
		return nil, err
	}

	c := &cachedStore{
		entries:    entries,
		mainStat:   mStat,
		jourStat:   jStat,
		journalOps: ops,
	}
	storeCache[clean] = c
	return c, nil
}

func compactUnlocked(path string, c *cachedStore) error {
	clean := filepath.Clean(path)
	if err := writeMainFileUnlocked(clean, c.entries); err != nil {
		return err
	}
	_ = os.Remove(journalPath(clean))
	c.mainStat = statFile(clean)
	c.jourStat = fileStat{}
	c.journalOps = 0
	return nil
}

func appendJournalOrCompactUnlocked(path string, c *cachedStore, op journalOp) error {
	if c.journalOps+1 >= journalCompactThreshold {
		return compactUnlocked(path, c)
	}

	clean := filepath.Clean(path)
	dir := filepath.Dir(clean)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}

	line, err := json.Marshal(op)
	if err != nil {
		return err
	}
	line = append(line, '\n')

	jPath := journalPath(clean)
	f, err := os.OpenFile(jPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return err
	}
	_, wErr := f.Write(line)
	info, sErr := f.Stat()
	cErr := f.Close()
	if wErr != nil {
		return wErr
	}
	if cErr != nil {
		return cErr
	}

	c.journalOps++
	if sErr == nil {
		c.jourStat = fileStat{
			exists:  true,
			modTime: info.ModTime(),
			size:    info.Size(),
		}
	} else {
		c.jourStat = statFile(jPath)
	}
	return nil
}

// Load reads history entries from path (replaying any uncompacted journal).
// A missing or empty file returns an empty slice and nil error.
func Load(path string) ([]Entry, error) {
	storeMu.Lock()
	defer storeMu.Unlock()
	c, err := getOrLoadCachedUnlocked(path)
	if err != nil {
		return nil, err
	}
	return cloneEntries(c.entries), nil
}

// Save atomically writes entries to path, removes any pending journal, and updates the memory cache.
func Save(path string, entries []Entry) error {
	storeMu.Lock()
	defer storeMu.Unlock()
	clean := filepath.Clean(path)
	normalized := cloneEntries(entries)
	if err := writeMainFileUnlocked(clean, normalized); err != nil {
		return err
	}
	_ = os.Remove(journalPath(clean))
	storeCache[clean] = &cachedStore{
		entries:    normalized,
		mainStat:   statFile(clean),
		jourStat:   fileStat{},
		journalOps: 0,
	}
	return nil
}

func writeMainFileUnlocked(path string, entries []Entry) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	normalized := cloneEntries(entries)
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
	c, err := getOrLoadCachedUnlocked(path)
	if err != nil {
		return nil, err
	}
	op := journalOp{Op: "toggle_star", ID: id}
	next, _, changed := applyJournalOp(c.entries, op)
	if changed {
		c.entries = next
		if err := appendJournalOrCompactUnlocked(path, c, op); err != nil {
			return nil, err
		}
	}
	return cloneEntries(c.entries), nil
}

// Delete removes the entry matching id and compacts the store back to path.
func Delete(path, id string) ([]Entry, error) {
	storeMu.Lock()
	defer storeMu.Unlock()
	c, err := getOrLoadCachedUnlocked(path)
	if err != nil {
		return nil, err
	}
	out := make([]Entry, 0, len(c.entries))
	changed := false
	for _, e := range c.entries {
		if e.ID == id {
			changed = true
			continue
		}
		out = append(out, e)
	}
	if changed {
		c.entries = out
		if err := compactUnlocked(path, c); err != nil {
			return nil, err
		}
	}
	return cloneEntries(c.entries), nil
}

// Clear removes entries from the store and compacts back to path.
// When keepStarred is true, starred entries are preserved.
func Clear(path string, keepStarred bool) ([]Entry, error) {
	storeMu.Lock()
	defer storeMu.Unlock()
	c, err := getOrLoadCachedUnlocked(path)
	if err != nil {
		return nil, err
	}
	out := make([]Entry, 0)
	if keepStarred {
		for _, e := range c.entries {
			if e.Starred {
				out = append(out, e)
			}
		}
	}
	c.entries = out
	if err := compactUnlocked(path, c); err != nil {
		return nil, err
	}
	return cloneEntries(c.entries), nil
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

// RecordOCR records an OCR history entry, deduplicating consecutive identical OCR entries
// (matching Swift TextHistoryStore.recordOCR) and persisting via the O(1) journal.
// Empty/whitespace-only sourceText returns (Entry{}, nil) without writing.
func RecordOCR(path, sourceText, rawText string) (Entry, error) {
	trimmedSource := strings.TrimSpace(sourceText)
	if trimmedSource == "" {
		return Entry{}, nil
	}
	trimmedRaw := strings.TrimSpace(rawText)
	effectiveRaw := trimmedRaw
	if effectiveRaw == "" {
		effectiveRaw = trimmedSource
	}

	storeMu.Lock()
	defer storeMu.Unlock()

	c, err := getOrLoadCachedUnlocked(path)
	if err != nil {
		return Entry{}, err
	}

	now := time.Now().UnixMilli()
	var op journalOp
	var entry Entry
	if len(c.entries) > 0 && c.entries[0].Kind == "ocr" && c.entries[0].SourceText == trimmedSource {
		entry = Entry{
			ID:         c.entries[0].ID,
			CreatedAt:  now,
			Kind:       "ocr",
			Starred:    c.entries[0].Starred,
			SourceText: trimmedSource,
			RawText:    effectiveRaw,
			SourceLang: "",
			TargetLang: "",
			Results:    []ResultItem{},
		}
		op = journalOp{Op: "replace_first", Entry: &entry}
	} else {
		entry = Entry{
			ID:         newEntryID(),
			CreatedAt:  now,
			Kind:       "ocr",
			Starred:    false,
			SourceText: trimmedSource,
			RawText:    effectiveRaw,
			Results:    []ResultItem{},
		}
		op = journalOp{Op: "prepend", Entry: &entry}
	}

	next, _, _ := applyJournalOp(c.entries, op)
	c.entries = next
	if err := appendJournalOrCompactUnlocked(path, c, op); err != nil {
		return Entry{}, err
	}
	return normalizeEntry(entry), nil
}

// RecordTranslation prepends a translation history entry, enforces maxEntries, and persists via journal.
func RecordTranslation(path string, entry Entry) (Entry, error) {
	if strings.TrimSpace(entry.ID) == "" {
		entry.ID = newEntryID()
	}
	if entry.CreatedAt <= 0 {
		entry.CreatedAt = time.Now().UnixMilli()
	} else {
		entry.CreatedAt = normalizeTimestamp(entry.CreatedAt)
	}
	if strings.TrimSpace(entry.Kind) == "" {
		entry.Kind = "translate"
	}
	entry = normalizeEntry(entry)

	storeMu.Lock()
	defer storeMu.Unlock()

	c, err := getOrLoadCachedUnlocked(path)
	if err != nil {
		return Entry{}, err
	}

	op := journalOp{Op: "prepend", Entry: &entry}
	next, _, _ := applyJournalOp(c.entries, op)
	c.entries = next
	if err := appendJournalOrCompactUnlocked(path, c, op); err != nil {
		return Entry{}, err
	}
	return normalizeEntry(entry), nil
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

	c, err := getOrLoadCachedUnlocked(path)
	if err != nil {
		return Entry{}, false, err
	}

	var cp []ResultItem
	if results == nil {
		cp = []ResultItem{}
	} else {
		cp = make([]ResultItem, len(results))
		copy(cp, results)
	}

	op := journalOp{
		Op:         "upgrade_ocr",
		ID:         historyID,
		SourceLang: sourceLang,
		TargetLang: targetLang,
		Results:    cp,
	}
	next, idx, changed := applyJournalOp(c.entries, op)
	if !changed {
		return Entry{}, false, nil
	}
	c.entries = next
	if err := appendJournalOrCompactUnlocked(path, c, op); err != nil {
		return Entry{}, false, err
	}
	return normalizeEntry(c.entries[idx]), true, nil
}

// UpsertResult updates or appends a single service ResultItem on an existing history entry.
func UpsertResult(path, historyID string, item ResultItem) (Entry, bool, error) {
	historyID = strings.TrimSpace(historyID)
	if historyID == "" {
		return Entry{}, false, nil
	}

	storeMu.Lock()
	defer storeMu.Unlock()

	c, err := getOrLoadCachedUnlocked(path)
	if err != nil {
		return Entry{}, false, err
	}

	op := journalOp{
		Op:     "upsert_result",
		ID:     historyID,
		Result: &item,
	}
	next, idx, changed := applyJournalOp(c.entries, op)
	if !changed {
		return Entry{}, false, nil
	}
	c.entries = next
	if err := appendJournalOrCompactUnlocked(path, c, op); err != nil {
		return Entry{}, false, err
	}
	return normalizeEntry(c.entries[idx]), true, nil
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
