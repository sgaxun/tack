// Package capture hosts the native screenshot, pin and shelf windows.
package capture

import "context"

type Options struct {
	Directory    string
	Format       string
	Prefix       string
	ShelfMode    string
	ShelfDisplay string
	ShelfCorner  string
	Quality      int
	Scale        int
	Opacity      int
	Duration     int
	Capacity     int
	Border            bool
	Sound             bool
	DoubleLeftAction  string
	SingleRightAction string
	DoubleRightAction string
	Crosshair         bool
	Magnifier    bool
	Cursor       bool
	Hint         bool
	Shadow       bool
	PinBorder    bool
	PinShadow    bool
	Rounded      bool
	DoubleClose  bool
	Restore      bool
	Reverse      bool
	Hover        bool
	RemoveOnDrop bool
}

type TranslateSection struct {
	ID          string
	Title       string
	Body        string
	IsStreaming bool
	IsError     bool
	Strategy    string
	Collapsed   bool
	Idle        bool
}

type TranslateEvent struct {
	Kind       string
	SessionID  string
	Text       string
	SourceLang string
	TargetLang string
	HistoryID  string
	ServiceID  string
	Strategy   string
}

type TranslatePanelPrefs struct {
	SelectionWindowLocation string
	InputWindowLocation     string
	PinStaysInSpace         bool
	FontSize                float64
}

//mygo:native
//mygo:mainthread
type Service interface {
	Configure(options Options)
	Run(action string)
	Displays() []string
	Shutdown()

	SetTranslateHandler(handler func(TranslateEvent))
	ConfigureTranslatePanel(prefs TranslatePanelPrefs)
	OpenTranslatePanel(sessionID, text, sourceLang, targetLang string, focusInput bool)
	SetTranslateMeta(sessionID, detectedLang, resolvedTarget, historyID string, starred bool)
	UpdateTranslateSections(sessionID string, sections []TranslateSection)
	GrabSelectedText(ctx context.Context) (string, error)
	KeychainGet(account string) (string, error)
	KeychainSet(account, value string) error
	KeychainDelete(account string) error
	AppleTranslateAvailable() bool
	AppleTranslate(ctx context.Context, text, sourceLang, targetLang string) (string, error)
	SpeakOffline(text, lang string, rate float64)
	PlayAudioData(data []byte) error
	StopSpeaking()
	DetectLanguage(text string) string
	LookupDictionary(text string) string
	CopyText(text string)
}
