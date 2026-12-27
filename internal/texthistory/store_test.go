package texthistory

import (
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
