// Package gesture provides macOS native mouse gesture capture, overlay
// rendering, accessibility trust checks, and keyboard shortcut synthesis.
package gesture

// AppInfo identifies a running macOS application.
type AppInfo struct {
	BundleID string
	Name     string
}

// NativeConfig configures gesture capture and overlay rendering in Swift.
type NativeConfig struct {
	Threshold         float64
	IdleCancelMs      int
	ShowTrail         bool
	ShowHUD           bool
	TrailColor        string
	TrailWidth        float64
	ExcludedBundleIDs []string
}

// Event represents a pointer gesture event emitted from the native event tap.
// Kind is one of "start", "move", "end", "cancel", "wheel_up", or "wheel_down".
type Event struct {
	Kind     string
	X        float64
	Y        float64
	BundleID string
}

// Service is the native macOS gesture and input service.
//
//mygo:native
type Service interface {
	IsTrusted() bool
	PromptTrust() bool
	OpenAccessibilitySettings() error
	FrontmostApp() AppInfo
	RunningApps() []AppInfo
	AppIconPNG(bundleID string) []byte
	SetConfig(cfg NativeConfig)
	Start(onEvent func(Event)) error
	Stop()
	UpdateHUD(label string, detail string, matched bool)
	FlashHUD(label string, detail string, matched bool)
	SendShortcut(key string, cmd, opt, ctrl, shift bool) error
	PerformSystemAction(action string) error
}
