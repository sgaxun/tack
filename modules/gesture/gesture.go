// Package gesture provides macOS native mouse gesture capture, overlay
// rendering, accessibility trust checks, and keyboard shortcut synthesis.
package gesture

// AppInfo identifies a running macOS application.
type AppInfo struct {
	BundleID string
	Name     string
}

// MouseDeviceInfo describes a connected physical mouse detected by macOS IOHIDManager.
type MouseDeviceInfo struct {
	Product         string
	VendorID        int
	ProductID       int
	Transport       string
	IsLogitech      bool
	LogiHIDPPReady  bool
	LogiPermDenied  bool
	LogiSpecialCIDs []int
}

// MouseProfileNative bridges per-device mouse scroll and button settings to Swift.
type MouseProfileNative struct {
	Product          string
	ReverseScroll    bool
	ScrollSpeed      float64
	SmoothScroll     bool
	ButtonsEnabled   bool
	InterceptButtons []int
	DivertLogiCIDs   []int
}

// NativeConfig configures gesture capture and overlay rendering in Swift.
type NativeConfig struct {
	GesturesEnabled   bool
	LayoutIsland      bool
	LayoutEdges       bool
	DockMinimize      bool
	LayoutShake       bool
	DockPreview       bool
	MissionControlPro bool
	LayoutGap         int
	LayoutExcluded    []string
	Threshold         float64
	IdleCancelMs      int
	ShowTrail         bool
	ShowHUD           bool
	TrailColor        string
	TrailWidth        float64
	ExcludedBundleIDs   []string
	ButtonsEnabled      bool
	InterceptMiddle     bool
	InterceptBack       bool
	InterceptForward    bool
	DivertLogiModeShift bool
	ReverseScroll           bool
	ScrollSpeed             float64
	SmoothScroll            bool
	DefaultInterceptButtons []int
	DefaultDivertLogiCIDs   []int
	MouseProfiles           []MouseProfileNative
	SwitcherHotkeyKey   string
	SwitcherHotkeyCmd   bool
	SwitcherHotkeyOpt   bool
	SwitcherHotkeyCtrl           bool
	SwitcherHotkeyShift          bool
	SwitcherShortcutMode         string
	SwitcherFilterCurrentScreen  bool
	KeyboardBacklightHotkeyKey   string
	KeyboardBacklightHotkeyCmd   bool
	KeyboardBacklightHotkeyOpt   bool
	KeyboardBacklightHotkeyCtrl  bool
	KeyboardBacklightHotkeyShift bool
	ScreenCleanHotkeyKey         string
	ScreenCleanHotkeyCmd         bool
	ScreenCleanHotkeyOpt         bool
	ScreenCleanHotkeyCtrl        bool
	ScreenCleanHotkeyShift       bool
	KeyboardLockHotkeyKey        string
	KeyboardLockHotkeyCmd        bool
	KeyboardLockHotkeyOpt        bool
	KeyboardLockHotkeyCtrl       bool
	KeyboardLockHotkeyShift      bool
	PinnedApps                   []AppInfo
	RunningAppOrder     []string
}

// Event represents a pointer gesture event emitted from the native event tap.
// Kind is one of "start", "move", "end", "cancel", "wheel_up", "wheel_down",
// "button_middle", "button_back", "button_forward", "button_logi_mode_shift",
// "switcher_pin_toggle", "switcher_pin_left", or "switcher_pin_right".
type Event struct {
	Kind     string
	X        float64
	Y        float64
	BundleID string
	Extra    string
}

// Service is the native macOS gesture and input service.
//
//mygo:native
type Service interface {
	IsTrusted() bool
	PromptTrust() bool
	OpenAccessibilitySettings() error
	IsInputMonitoringTrusted() bool
	RequestInputMonitoring() bool
	OpenInputMonitoringSettings() error
	IsScreenRecordingTrusted() bool
	OpenScreenRecordingSettings() error
	OpenDisplaySettings() error
	LogiDeviceStatus() string
	ReconnectLogiDevices()
	ConnectedMice() []MouseDeviceInfo
	RefreshMice()
	FrontmostApp() AppInfo
	RunningApps() []AppInfo
	AppIconPNG(bundleID string) []byte
	SFSymbolBadgePNG(symbol, bgHex string) []byte
	TrayBatteryPNG(percent int, state string) []byte
	SetConfig(cfg NativeConfig)
	Start(onEvent func(Event)) error
	Stop()
	UpdateHUD(label string, detail string, matched bool)
	FlashHUD(label string, detail string, matched bool)
	ShowInputHUD(sourceID string, shortLabel string, fullName string, position string)
	SendShortcut(key string, cmd, opt, ctrl, shift bool) error
	PerformSystemAction(action string) error

	SetBLEConfig(cfg BLEConfig) error
	GetBLEStatus() (BLEStatus, error)
	StartBLEScan() error
	StopBLEScan() error
	GetBLEScannedDevices() ([]BLEDeviceInfo, error)
	SetBLEPassword(password string) error
	ClearBLEPassword() error
	HasBLEPassword() (bool, error)
	LockScreenNow() error
	CurrentWiFiSSID() string
	LocationAuthStatus() string
	OpenLocationSettings() error

	SetAuxEventHandler(onEvent func(Event))
	SetMonitorReader(read func() MonitorSensors)
	SetSystemMonitorEnabled(enabled bool)
	ConfigureMenuBar(options MenuBarOptions, onIcon func([]byte, []MenuBarColumn))
	MenuOptionDown() bool
	ToggleControlCenter(trayX, trayY, trayW, trayH float64, page string) error
	UpdateControlCenter(state ControlCenterState) error
	HideControlCenter() error
	IsControlCenterVisible() bool

	SetKeepAwake(active bool, mode string, durationMin int) error
	GetKeepAwakeStatus() (KeepAwakeStatus, error)

	SetScreenClean(active bool) error
	SetKeyboardLock(active bool) error
	GetCleanLockStatus() (CleanLockStatus, error)

	GetDisplays() ([]DisplayInfo, error)
	SetDisplayBrightness(displayID uint32, level float64) error
	SetDisplayVolume(displayID uint32, level float64) error
	SetDisplayMode(displayID uint32, modeIndex int) error
	SetMainDisplay(displayID uint32) error
	SetDisplayEnabled(displayID uint32, enabled bool) error
	SetDisplayArrangement(items []DisplayArrangementItem) error
	GetSystemVisualState() (SystemVisualState, error)
	SetDarkMode(enabled bool) error
	SetNightShift(enabled bool) error
	SetTrueTone(enabled bool) error
	SetAutoBrightness(enabled bool) error
	SetKeyboardBacklightOff(off bool) error
	SetSyncExternalBrightness(enabled bool) error
	SetBrightnessKeyMode(mode string) error
	DisplayWallpaperPNG(displayID uint32) []byte

	SetBluetoothDeviceSettings(cfg BluetoothDeviceSettings) error
	GetBluetoothDevices() ([]BluetoothDeviceBattery, error)
	ConnectBluetoothDevice(deviceID string) error
	DisconnectBluetoothDevice(deviceID string) error
	SetBluetoothAudioOutput(deviceID string) error
	PreviewBluetoothHUD() error

	BatteryDaemonStatus() string
	RegisterBatteryDaemon() (string, error)
	UnregisterBatteryDaemon() error
	OpenLoginItemsSettings() error

	PowerUISupported() bool
	PowerUIGetChargeLimit() (int, error)
	PowerUISetChargeLimit(limit int) error
	PowerUITemporarilyFullCharge() error

	SetHoldComboConfig(cfg HoldComboConfigNative)
	SetHoldComboPaused(paused bool)
	SetGesturePadHovered(hovered bool)
}

// HoldComboRuleNative describes a single hold-key combo rule bridged to Swift.
type HoldComboRuleNative struct {
	DeviceProduct string
	TriggerKey    string
	ComboKey      string
	ActionType    string // "media" | "shortcut" | "system"
	Action        string
	Repeat        bool
}

// HoldComboConfigNative configures the native hold-key combo engine.
type HoldComboConfigNative struct {
	ThresholdMs       int
	ExcludedBundleIDs []string
	Rules             []HoldComboRuleNative
}

type BluetoothDeviceBattery struct {
	ID                   string
	Name                 string
	Kind                 string // "mac" | "airpods" | "headphones" | "keyboard" | "mouse" | "trackpad" | "speaker" | "bluetooth"
	Connected            bool
	BatteryPercent       int // -1 if unknown
	BatteryLeft          int // -1 if unknown
	BatteryRight         int // -1 if unknown
	BatteryCase          int // -1 if unknown
	IsCharging           bool
	OnACPower            bool
	IsAudioDevice        bool
	IsCurrentAudioOutput bool
}

type BluetoothDeviceSettings struct {
	ShowConnectHUD         bool
	LowBatteryAlertEnabled bool
	LowBatteryThreshold    int
	HiddenDeviceIDs        []string
}

type DisplayModeInfo struct {
	ModeIndex int
	Width     int
	Height    int
	RefreshHz float64
	HiDPI     bool
	IsCurrent bool
}

type DisplayInfo struct {
	DisplayID      uint32
	UUID           string
	Name           string
	IsBuiltIn      bool
	IsMain         bool
	Enabled        bool
	OriginX        int
	OriginY        int
	Width          int
	Height         int
	RefreshHz      float64
	HiDPI          bool
	Brightness     float64
	BrightnessMode string // "native" | "ddc" | "software"
	Volume         float64
	SupportsVolume bool
	Modes          []DisplayModeInfo
}

type SystemVisualState struct {
	DarkMode             bool
	NightShift           bool
	TrueTone             bool
	AutoBrightness       bool
	KeyboardBacklightOff bool
}

type DisplayArrangementItem struct {
	DisplayID uint32
	OriginX   int
	OriginY   int
	IsMain    bool
}

type DisplayPresetSummary struct {
	ID   string
	Name string
}

type KeepAwakeStatus struct {
	Active       bool
	Mode         string
	DurationMin  int
	RemainingSec int
}

type CleanLockStatus struct {
	ScreenCleanActive  bool
	KeyboardLockActive bool
}

type BLEConfig struct {
	Enabled                bool
	DeviceID               string
	DeviceName             string
	ExtraDeviceIDs         []string
	ExtraDeviceNames       []string
	MultiDeviceLockMode    string
	SafeWiFiSSIDs          []string
	LockRSSI               int
	UnlockRSSI             int
	MinRSSI                int
	LockDelaySeconds       int
	NoSignalTimeoutSeconds int
	WakeOnProximity        bool
	WakeWithoutUnlock      bool
	PauseMediaOnLock       bool
	UseScreensaverToLock   bool
	TurnOffDisplayOnLock   bool
	PassiveMode            bool
}

type BLEDeviceInfo struct {
	ID           string
	Name         string
	RSSI         int
	Manufacturer string
	Model        string
	IsSelected   bool
}

type BLEStatus struct {
	BluetoothState  string
	Enabled         bool
	DeviceID        string
	DeviceName      string
	RSSI            int
	SignalMode      string
	ProximityState  string
	Scanning        bool
	HasPassword     bool
	LastUpdatedUnix int64
}

type InputSourceInfo struct {
	ID              string
	Name            string
	SettingsAppPath string
}

// MenuBarColumn describes the actual rendered width in points. Stacked
// columns contain two consecutive items, with the first one on top.
type MenuBarColumn struct {
	Width   int
	Stacked bool
}

type MenuBarOptions struct {
	Items []string
	Compact bool
	Seconds int
	Icon    []byte
	Battery []byte
	Percent string
}

type MonitorSensors struct {
	CPUC, GPUC     float64
	FanRPM, FanMax []int
}

type ControlCenterState struct {
	BLEEnabled        bool
	BLEDeviceName     string
	BLERSSI           int
	BLESignalMode     string
	BLEProximityState string
	BLEBluetoothState string
	InputLocked       bool
	InputMode         string // "off" | "lock" | "per_app"
	InputSourceName   string
	InputSourceID     string
	InputSources      []InputSourceInfo
	GestureEnabled    bool
	UpdateAvailable       bool
	UpdateVersion         string
	AppVersion            string
	KeepAwakeActive       bool
	KeepAwakeMode         string
	KeepAwakeDurationMin  int
	KeepAwakeRemainingSec int
	Displays              []DisplayInfo
	DarkMode              bool
	NightShift            bool
	TrueTone              bool
	AutoBrightness         bool
	KeyboardBacklightOff   bool
	SyncExternalBrightness bool
	DisplayPresets         []DisplayPresetSummary
	ShowBluetoothDevices   bool
	BluetoothDevices       []BluetoothDeviceBattery
	ScreenCleanActive      bool
	KeyboardLockActive     bool
	BatteryPresent         bool
	BatteryControlEnabled  bool
	BatteryHelperInstalled bool
	BatteryPercent         int
	BatteryChargeLimit     int
	BatteryIsCharging      bool
	BatteryExternalConnected bool
	BatteryTopUp           bool
	BatteryCalibrationPhase string
	BatteryWatts           float64
	BatterySystemWatts     float64
	BatteryHealthPercent         int
	BatteryCycleCount            int
	BatteryTemperatureC          float64
	BatteryCalibrationDue        bool
	BatteryDaysSinceCalibration  int
	SectionOrder                 []string
	HiddenSections               []string
}
