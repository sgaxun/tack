package texthistory

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func sampleEntries() []Entry {
	return []Entry{
		{
			ID:         "1",
			CreatedAt:  1700000300,
			Kind:       "ocr",
			Starred:    false,
			SourceText: "Hello World",
			RawText:    "Hello\nWorld",
			Results:    []ResultItem{},
		},
		{
			ID:         "2",
			CreatedAt:  1700000200,
			Kind:       "ocr_translate",
			Starred:    true,
			SourceText: "Good morning",
			RawText:    "Good morning",
			SourceLang: "en",
			TargetLang: "zh-Hans",
			Results: []ResultItem{
				{
					ServiceID:   "deepl",
					ServiceName: "DeepL",
					Text:        "早上好",
					IsError:     false,
				},
			},
		},
		{
			ID:         "3",
			CreatedAt:  1700000100,
			Kind:       "translate",
			Starred:    false,
			SourceText: "Quick brown fox",
			RawText:    "Quick brown fox",
			SourceLang: "en",
			TargetLang: "ja",
			Results: []ResultItem{
				{
					ServiceID:   "openai",
					ServiceName: "OpenAI",
					Text:        "素早い茶色の狐",
					IsError:     false,
				},
			},
		},
	}
}

func TestLoadMissingReturnsEmpty(t *testing.T) {
	path := filepath.Join(t.TempDir(), "nonexistent", "text_history.json")
	got, err := Load(path)
	if err != nil {
		t.Fatalf("Load missing file returned error: %v", err)
	}
	if len(got) != 0 {
		t.Fatalf("expected 0 entries, got %d", len(got))
	}
}

func TestSaveAndLoadRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "nested", "dir", "text_history.json")
	want := sampleEntries()
	if err := Save(path, want); err != nil {
		t.Fatalf("Save failed: %v", err)
	}
	if _, err := os.Stat(path); err != nil {
		t.Fatalf("saved file missing: %v", err)
	}
	got, err := Load(path)
	if err != nil {
		t.Fatalf("Load failed: %v", err)
	}
	if len(got) != len(want) {
		t.Fatalf("len(got) = %d, want %d", len(got), len(want))
	}
	if got[1].Results[0].Text != "早上好" || got[1].SourceLang != "en" || got[1].TargetLang != "zh-Hans" {
		t.Fatalf("round-trip mismatch: %+v", got[1])
	}
}

func TestToggleStar(t *testing.T) {
	path := filepath.Join(t.TempDir(), "text_history.json")
	if err := Save(path, sampleEntries()); err != nil {
		t.Fatalf("Save failed: %v", err)
	}
	got, err := ToggleStar(path, "1")
	if err != nil {
		t.Fatalf("ToggleStar failed: %v", err)
	}
	if !got[0].Starred {
		t.Fatalf("expected entry 1 to be starred")
	}
	got, err = ToggleStar(path, "1")
	if err != nil {
		t.Fatalf("ToggleStar 2 failed: %v", err)
	}
	if got[0].Starred {
		t.Fatalf("expected entry 1 to be unstarred")
	}
}

func TestDelete(t *testing.T) {
	path := filepath.Join(t.TempDir(), "text_history.json")
	if err := Save(path, sampleEntries()); err != nil {
		t.Fatalf("Save failed: %v", err)
	}
	got, err := Delete(path, "2")
	if err != nil {
		t.Fatalf("Delete failed: %v", err)
	}
	if len(got) != 2 {
		t.Fatalf("expected 2 entries after delete, got %d", len(got))
	}
	for _, e := range got {
		if e.ID == "2" {
			t.Fatalf("deleted entry 2 still present")
		}
	}
}

func TestClearKeepStarred(t *testing.T) {
	path := filepath.Join(t.TempDir(), "text_history.json")
	if err := Save(path, sampleEntries()); err != nil {
		t.Fatalf("Save failed: %v", err)
	}
	got, err := Clear(path, true)
	if err != nil {
		t.Fatalf("Clear(keepStarred=true) failed: %v", err)
	}
	if len(got) != 1 || got[0].ID != "2" {
		t.Fatalf("expected only starred entry 2 to remain, got %+v", got)
	}

	got, err = Clear(path, false)
	if err != nil {
		t.Fatalf("Clear(keepStarred=false) failed: %v", err)
	}
	if len(got) != 0 {
		t.Fatalf("expected 0 entries after Clear(keepStarred=false), got %d", len(got))
	}
}

func TestFilter(t *testing.T) {
	entries := sampleEntries()

	starred := Filter(entries, "", true)
	if len(starred) != 1 || starred[0].ID != "2" {
		t.Fatalf("expected only entry 2 for starredOnly, got %+v", starred)
	}

	bySource := Filter(entries, "BROWN", false)
	if len(bySource) != 1 || bySource[0].ID != "3" {
		t.Fatalf("expected entry 3 for source query, got %+v", bySource)
	}

	byRaw := Filter(entries, "hello\nworld", false)
	if len(byRaw) != 1 || byRaw[0].ID != "1" {
		t.Fatalf("expected entry 1 for rawText query, got %+v", byRaw)
	}

	byResult := Filter(entries, "早上好", false)
	if len(byResult) != 1 || byResult[0].ID != "2" {
		t.Fatalf("expected entry 2 for result text query, got %+v", byResult)
	}
}

func TestRecordTranslationAndMaxEntries(t *testing.T) {
	path := filepath.Join(t.TempDir(), "text_history.json")

	recorded, err := RecordTranslation(path, Entry{
		SourceText: "hello",
		SourceLang: "en",
		TargetLang: "zh-Hans",
		Results: []ResultItem{
			{ServiceID: "apple", ServiceName: "系统翻译", Text: "你好"},
		},
	})
	if err != nil {
		t.Fatalf("RecordTranslation failed: %v", err)
	}
	if recorded.ID == "" || recorded.CreatedAt <= 0 || recorded.Kind != "translate" {
		t.Fatalf("unexpected recorded defaults: %+v", recorded)
	}

	// Seed 1000 entries where the oldest is starred, then record one more.
	seed := make([]Entry, maxEntries)
	for i := range seed {
		seed[i] = Entry{
			ID:        "seed-" + string(rune('a'+i%26)),
			CreatedAt: int64(2000 - i),
			Kind:      "ocr",
		}
	}
	seed[maxEntries-1].ID = "oldest-starred"
	seed[maxEntries-1].Starred = true
	if err := Save(path, seed); err != nil {
		t.Fatalf("Save seed failed: %v", err)
	}

	if _, err := RecordTranslation(path, Entry{ID: "newest", SourceText: "new"}); err != nil {
		t.Fatalf("RecordTranslation over cap failed: %v", err)
	}
	got, err := Load(path)
	if err != nil {
		t.Fatalf("Load failed: %v", err)
	}
	if len(got) != maxEntries {
		t.Fatalf("expected %d entries, got %d", maxEntries, len(got))
	}
	if got[0].ID != "newest" {
		t.Fatalf("expected newest entry first, got %s", got[0].ID)
	}
	foundStarred := false
	for _, e := range got {
		if e.ID == "oldest-starred" {
			foundStarred = true
			break
		}
	}
	if !foundStarred {
		t.Fatalf("expected starred entry to be preserved when trimming")
	}
}

func TestUpgradeOCRToTranslate(t *testing.T) {
	path := filepath.Join(t.TempDir(), "text_history.json")
	if err := Save(path, sampleEntries()); err != nil {
		t.Fatalf("Save failed: %v", err)
	}

	if _, ok, err := UpgradeOCRToTranslate(path, "", "en", "zh-Hans", nil); err != nil || ok {
		t.Fatalf("expected empty id to return (false, nil), got ok=%v err=%v", ok, err)
	}
	if _, ok, err := UpgradeOCRToTranslate(path, "missing", "en", "zh-Hans", nil); err != nil || ok {
		t.Fatalf("expected missing id to return (false, nil), got ok=%v err=%v", ok, err)
	}

	updated, ok, err := UpgradeOCRToTranslate(path, "1", "en", "zh-Hans", []ResultItem{
		{ServiceID: "apple", ServiceName: "系统翻译", Text: "你好世界"},
	})
	if err != nil || !ok {
		t.Fatalf("UpgradeOCRToTranslate failed: ok=%v err=%v", ok, err)
	}
	if updated.Kind != "ocr_translate" || updated.SourceLang != "en" || updated.TargetLang != "zh-Hans" || len(updated.Results) != 1 {
		t.Fatalf("unexpected upgraded entry: %+v", updated)
	}

	reloaded, err := Load(path)
	if err != nil {
		t.Fatalf("Load failed: %v", err)
	}
	if reloaded[0].Kind != "ocr_translate" || reloaded[0].Results[0].Text != "你好世界" {
		t.Fatalf("persisted upgrade mismatch: %+v", reloaded[0])
	}
}

func TestRecordOCRDedupAndEmpty(t *testing.T) {
	path := filepath.Join(t.TempDir(), "text_history.json")

	// Whitespace-only is ignored.
	empty, err := RecordOCR(path, "  \n\t ", "  ")
	if err != nil {
		t.Fatalf("RecordOCR empty returned error: %v", err)
	}
	if empty.ID != "" {
		t.Fatalf("expected empty Entry for whitespace-only OCR, got %+v", empty)
	}

	first, err := RecordOCR(path, "  First OCR  ", "First\nOCR")
	if err != nil {
		t.Fatalf("RecordOCR 1 failed: %v", err)
	}
	if first.Kind != "ocr" || first.SourceText != "First OCR" || first.RawText != "First\nOCR" || first.CreatedAt < millisThreshold {
		t.Fatalf("unexpected first OCR entry: %+v", first)
	}

	// Consecutive identical sourceText deduplicates, preserving ID.
	deduped, err := RecordOCR(path, "First OCR", "")
	if err != nil {
		t.Fatalf("RecordOCR dedup failed: %v", err)
	}
	if deduped.ID != first.ID || deduped.RawText != "First OCR" {
		t.Fatalf("expected deduped ID %q and fallback rawText, got %+v", first.ID, deduped)
	}

	second, err := RecordOCR(path, "Second OCR", "Second OCR")
	if err != nil {
		t.Fatalf("RecordOCR 2 failed: %v", err)
	}
	if second.ID == first.ID {
		t.Fatal("expected distinct ID for different OCR text")
	}

	loaded, err := Load(path)
	if err != nil {
		t.Fatalf("Load failed: %v", err)
	}
	if len(loaded) != 2 || loaded[0].ID != second.ID || loaded[1].ID != first.ID {
		t.Fatalf("unexpected loaded entries after RecordOCR: %+v", loaded)
	}
}

func TestJournalReplayAndCompaction(t *testing.T) {
	path := filepath.Join(t.TempDir(), "text_history.json")
	jPath := journalPath(path)

	// Record 10 entries -> should live in journal, not compacted yet.
	var firstID string
	for i := 0; i < 10; i++ {
		ent, err := RecordOCR(path, fmt.Sprintf("ocr-%d", i), "")
		if err != nil {
			t.Fatalf("RecordOCR %d failed: %v", i, err)
		}
		if i == 0 {
			firstID = ent.ID
		}
	}
	if _, err := os.Stat(jPath); err != nil {
		t.Fatalf("expected journal file to exist before compaction: %v", err)
	}

	// Mutate via UpgradeOCRToTranslate, UpsertResult, ToggleStar.
	if _, ok, err := UpgradeOCRToTranslate(path, firstID, "en", "zh-Hans", nil); err != nil || !ok {
		t.Fatalf("UpgradeOCRToTranslate failed: ok=%v err=%v", ok, err)
	}
	if _, ok, err := UpsertResult(path, firstID, ResultItem{ServiceID: "apple", Text: "译文"}); err != nil || !ok {
		t.Fatalf("UpsertResult failed: ok=%v err=%v", ok, err)
	}
	if _, err := ToggleStar(path, firstID); err != nil {
		t.Fatalf("ToggleStar failed: %v", err)
	}

	// Append a corrupt trailing line to simulate mid-write crash, then clear in-memory cache to force disk replay.
	f, err := os.OpenFile(jPath, os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		t.Fatalf("open journal failed: %v", err)
	}
	_, _ = f.WriteString(`{"op":"prepend","entry":{"id":"truncated`)
	_ = f.Close()

	storeMu.Lock()
	delete(storeCache, filepath.Clean(path))
	storeMu.Unlock()

	loaded, err := Load(path)
	if err != nil {
		t.Fatalf("Load replay failed: %v", err)
	}
	if len(loaded) != 10 {
		t.Fatalf("expected 10 entries after replay, got %d", len(loaded))
	}
	last := loaded[9]
	if last.ID != firstID || last.Kind != "ocr_translate" || !last.Starred || len(last.Results) != 1 || last.Results[0].Text != "译文" {
		t.Fatalf("unexpected replayed entry: %+v", last)
	}

	// Push total journal ops to exactly 50 (13 existing + 37 more) to trigger automatic compaction.
	for i := 10; i < 47; i++ {
		if _, err := RecordOCR(path, fmt.Sprintf("ocr-%d", i), ""); err != nil {
			t.Fatalf("RecordOCR %d failed: %v", i, err)
		}
	}
	if _, err := os.Stat(jPath); !os.IsNotExist(err) {
		t.Fatalf("expected journal file to be removed after compaction, got err=%v", err)
	}
	if _, err := os.Stat(path); err != nil {
		t.Fatalf("expected main file to exist after compaction: %v", err)
	}
}

func TestTimestampNormalization(t *testing.T) {
	path := filepath.Join(t.TempDir(), "text_history.json")
	// Write a legacy seconds-based entry directly to disk.
	legacyJSON := `[{"id":"legacy","createdAt":1700000000,"kind":"ocr","starred":false,"sourceText":"hi","rawText":"hi","sourceLang":"","targetLang":"","results":[]}]`
	if err := os.WriteFile(path, []byte(legacyJSON), 0o644); err != nil {
		t.Fatalf("WriteFile failed: %v", err)
	}

	got, err := Load(path)
	if err != nil {
		t.Fatalf("Load failed: %v", err)
	}
	if len(got) != 1 || got[0].CreatedAt != 1700000000000 {
		t.Fatalf("expected normalized ms timestamp 1700000000000, got %+v", got)
	}
}

func BenchmarkHistoryRecord1000(b *testing.B) {
	for i := 0; i < b.N; i++ {
		b.StopTimer()
		path := filepath.Join(b.TempDir(), "text_history.json")
		b.StartTimer()
		for j := 0; j < 1000; j++ {
			if _, err := RecordTranslation(path, Entry{
				SourceText: fmt.Sprintf("source-%d", j),
				SourceLang: "en",
				TargetLang: "zh-Hans",
				Results: []ResultItem{
					{ServiceID: "apple", ServiceName: "系统翻译", Text: "译文"},
				},
			}); err != nil {
				b.Fatalf("RecordTranslation failed: %v", err)
			}
		}
	}
}
