//go:build darwin

package keymap

import (
	"encoding/json"
	"errors"
	"fmt"
	"os/exec"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"

	"github.com/ebitengine/purego"
)

const (
	kCFStringEncodingUTF8 = 0x08000100
	kCFNumberSInt64Type   = 4
)

var (
	hidIOOnce sync.Once
	hidIOErr  error

	cfStringCreateWithCString func(alloc uintptr, cstr *byte, enc uint32) uintptr
	cfStringGetCString        func(s uintptr, buf *byte, size int64, enc uint32) uint8
	cfNumberCreate            func(alloc uintptr, theType int64, valuePtr unsafe.Pointer) uintptr
	cfNumberGetValue          func(num uintptr, theType int64, valuePtr unsafe.Pointer) uint8
	cfBooleanGetValue         func(b uintptr) uint8
	cfGetTypeID               func(cf uintptr) uint64
	cfStringGetTypeID         func() uint64
	cfNumberGetTypeID         func() uint64
	cfBooleanGetTypeID        func() uint64
	cfDictionaryCreate        func(alloc uintptr, keys, values *uintptr, numValues int64, keyCB, valCB uintptr) uintptr
	cfSetGetCount             func(s uintptr) int64
	cfSetGetValues            func(s uintptr, values *uintptr)
	cfRelease                 func(cf uintptr)
	cfRunLoopGetCurrent       func() uintptr
	cfRunLoopRun              func()
	cfRunLoopStop             func(rl uintptr)
	cfRunLoopWakeUp           func(rl uintptr)

	hidManagerCreate                        func(alloc uintptr, options uint32) uintptr
	hidManagerSetDeviceMatching             func(mgr, matching uintptr)
	hidManagerOpen                          func(mgr uintptr, options uint32) int32
	hidManagerClose                         func(mgr uintptr, options uint32) int32
	hidManagerCopyDevices                   func(mgr uintptr) uintptr
	hidManagerScheduleWithRunLoop           func(mgr, rl, mode uintptr)
	hidManagerUnscheduleFromRunLoop       func(mgr, rl, mode uintptr)
	hidManagerRegisterDeviceMatchingCallback func(mgr, cb, ctx uintptr)
	hidManagerRegisterDeviceRemovalCallback  func(mgr, cb, ctx uintptr)
	hidDeviceGetProperty                    func(dev, key uintptr) uintptr

	cfDictKeyCB        uintptr
	cfDictValCB        uintptr
	cfRunLoopDefaultMode uintptr
	cfStringTypeID     uint64
	cfNumberTypeID     uint64
	cfBooleanTypeID    uint64

	keyVendorID  uintptr
	keyProductID uintptr
	keyTransport uintptr
	keyProduct   uintptr
	keyBuiltIn   uintptr

	hidDeviceCallbackPtr uintptr
	hidWatcherMu         sync.Mutex
	hidWatchers          = make(map[uintptr]func())
	hidWatcherNextID     atomic.Uintptr
)

func loadHIDIOKit() error {
	hidIOOnce.Do(func() {
		cf, err := purego.Dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", purego.RTLD_LAZY|purego.RTLD_GLOBAL)
		if err != nil {
			hidIOErr = err
			return
		}
		iokit, err := purego.Dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", purego.RTLD_LAZY|purego.RTLD_GLOBAL)
		if err != nil {
			hidIOErr = err
			return
		}

		purego.RegisterLibFunc(&cfStringCreateWithCString, cf, "CFStringCreateWithCString")
		purego.RegisterLibFunc(&cfStringGetCString, cf, "CFStringGetCString")
		purego.RegisterLibFunc(&cfNumberCreate, cf, "CFNumberCreate")
		purego.RegisterLibFunc(&cfNumberGetValue, cf, "CFNumberGetValue")
		purego.RegisterLibFunc(&cfBooleanGetValue, cf, "CFBooleanGetValue")
		purego.RegisterLibFunc(&cfGetTypeID, cf, "CFGetTypeID")
		purego.RegisterLibFunc(&cfStringGetTypeID, cf, "CFStringGetTypeID")
		purego.RegisterLibFunc(&cfNumberGetTypeID, cf, "CFNumberGetTypeID")
		purego.RegisterLibFunc(&cfBooleanGetTypeID, cf, "CFBooleanGetTypeID")
		purego.RegisterLibFunc(&cfDictionaryCreate, cf, "CFDictionaryCreate")
		purego.RegisterLibFunc(&cfSetGetCount, cf, "CFSetGetCount")
		purego.RegisterLibFunc(&cfSetGetValues, cf, "CFSetGetValues")
		purego.RegisterLibFunc(&cfRelease, cf, "CFRelease")
		purego.RegisterLibFunc(&cfRunLoopGetCurrent, cf, "CFRunLoopGetCurrent")
		purego.RegisterLibFunc(&cfRunLoopRun, cf, "CFRunLoopRun")
		purego.RegisterLibFunc(&cfRunLoopStop, cf, "CFRunLoopStop")
		purego.RegisterLibFunc(&cfRunLoopWakeUp, cf, "CFRunLoopWakeUp")

		purego.RegisterLibFunc(&hidManagerCreate, iokit, "IOHIDManagerCreate")
		purego.RegisterLibFunc(&hidManagerSetDeviceMatching, iokit, "IOHIDManagerSetDeviceMatching")
		purego.RegisterLibFunc(&hidManagerOpen, iokit, "IOHIDManagerOpen")
		purego.RegisterLibFunc(&hidManagerClose, iokit, "IOHIDManagerClose")
		purego.RegisterLibFunc(&hidManagerCopyDevices, iokit, "IOHIDManagerCopyDevices")
		purego.RegisterLibFunc(&hidManagerScheduleWithRunLoop, iokit, "IOHIDManagerScheduleWithRunLoop")
		purego.RegisterLibFunc(&hidManagerUnscheduleFromRunLoop, iokit, "IOHIDManagerUnscheduleFromRunLoop")
		purego.RegisterLibFunc(&hidManagerRegisterDeviceMatchingCallback, iokit, "IOHIDManagerRegisterDeviceMatchingCallback")
		purego.RegisterLibFunc(&hidManagerRegisterDeviceRemovalCallback, iokit, "IOHIDManagerRegisterDeviceRemovalCallback")
		purego.RegisterLibFunc(&hidDeviceGetProperty, iokit, "IOHIDDeviceGetProperty")

		if addr, err := purego.Dlsym(cf, "kCFTypeDictionaryKeyCallBacks"); err != nil {
			hidIOErr = fmt.Errorf("dlsym kCFTypeDictionaryKeyCallBacks: %w", err)
			return
		} else {
			cfDictKeyCB = addr
		}
		if addr, err := purego.Dlsym(cf, "kCFTypeDictionaryValueCallBacks"); err != nil {
			hidIOErr = fmt.Errorf("dlsym kCFTypeDictionaryValueCallBacks: %w", err)
			return
		} else {
			cfDictValCB = addr
		}
		if addr, err := purego.Dlsym(cf, "kCFRunLoopDefaultMode"); err != nil {
			hidIOErr = fmt.Errorf("dlsym kCFRunLoopDefaultMode: %w", err)
			return
		} else {
			cfRunLoopDefaultMode = *(*uintptr)(unsafe.Pointer(addr))
		}

		cfStringTypeID = cfStringGetTypeID()
		cfNumberTypeID = cfNumberGetTypeID()
		cfBooleanTypeID = cfBooleanGetTypeID()

		keyVendorID = cfstr("VendorID")
		keyProductID = cfstr("ProductID")
		keyTransport = cfstr("Transport")
		keyProduct = cfstr("Product")
		keyBuiltIn = cfstr("Built-In")

		hidDeviceCallbackPtr = purego.NewCallback(func(ctx uintptr, _ int32, _ uintptr, _ uintptr) {
			hidWatcherMu.Lock()
			fn := hidWatchers[ctx]
			hidWatcherMu.Unlock()
			if fn != nil {
				fn()
			}
		})
	})
	return hidIOErr
}

func cfstr(s string) uintptr {
	b := append([]byte(s), 0)
	return cfStringCreateWithCString(0, &b[0], kCFStringEncodingUTF8)
}

func cfnum(v int64) uintptr {
	return cfNumberCreate(0, kCFNumberSInt64Type, unsafe.Pointer(&v))
}

func cfPropString(dev, key uintptr) string {
	v := hidDeviceGetProperty(dev, key)
	if v == 0 || cfGetTypeID(v) != cfStringTypeID {
		return ""
	}
	var buf [512]byte
	if cfStringGetCString(v, &buf[0], int64(len(buf)), kCFStringEncodingUTF8) == 0 {
		return ""
	}
	n := 0
	for n < len(buf) && buf[n] != 0 {
		n++
	}
	return string(buf[:n])
}

func cfPropInt(dev, key uintptr) int {
	v := hidDeviceGetProperty(dev, key)
	if v == 0 || cfGetTypeID(v) != cfNumberTypeID {
		return 0
	}
	var n int64
	if cfNumberGetValue(v, kCFNumberSInt64Type, unsafe.Pointer(&n)) == 0 {
		return 0
	}
	return int(n)
}

func cfPropBool(dev, key uintptr) bool {
	v := hidDeviceGetProperty(dev, key)
	if v == 0 {
		return false
	}
	tid := cfGetTypeID(v)
	if tid == cfBooleanTypeID {
		return cfBooleanGetValue(v) != 0
	}
	if tid == cfNumberTypeID {
		var n int64
		if cfNumberGetValue(v, kCFNumberSInt64Type, unsafe.Pointer(&n)) != 0 {
			return n != 0
		}
	}
	return false
}

func createKeyboardMatchingDict() uintptr {
	kPage := cfstr("DeviceUsagePage")
	kUsage := cfstr("DeviceUsage")
	vPage := cfnum(1)
	vUsage := cfnum(6)
	defer cfRelease(kPage)
	defer cfRelease(kUsage)
	defer cfRelease(vPage)
	defer cfRelease(vUsage)
	keys := [2]uintptr{kPage, kUsage}
	vals := [2]uintptr{vPage, vUsage}
	return cfDictionaryCreate(0, &keys[0], &vals[0], 2, cfDictKeyCB, cfDictValCB)
}

func registerHIDWatcher(fn func()) uintptr {
	id := hidWatcherNextID.Add(1)
	hidWatcherMu.Lock()
	hidWatchers[id] = fn
	hidWatcherMu.Unlock()
	return id
}

func unregisterHIDWatcher(id uintptr) {
	hidWatcherMu.Lock()
	delete(hidWatchers, id)
	hidWatcherMu.Unlock()
}

// KeyboardDevice describes a connected HID keyboard reported by IOKit/hidutil.
type KeyboardDevice struct {
	Product   string
	VendorID  int
	ProductID int
	Transport string
	BuiltIn   bool
}

// ListKeyboards returns currently connected HID keyboard services, with built-in
// keyboards sorted first.
func ListKeyboards() ([]KeyboardDevice, error) {
	devs, err := listKeyboardsIOKit()
	if err == nil {
		return devs, nil
	}
	out, cmdErr := exec.Command("/usr/bin/hidutil", "list", "--matching", `{"DeviceUsagePage":1,"DeviceUsage":6}`).Output()
	if cmdErr != nil {
		return nil, fmt.Errorf("iokit (%v) and hidutil list: %w", err, cmdErr)
	}
	return parseHidutilServices(string(out)), nil
}

func listKeyboardsIOKit() ([]KeyboardDevice, error) {
	if err := loadHIDIOKit(); err != nil {
		return nil, err
	}
	mgr := hidManagerCreate(0, 0)
	if mgr == 0 {
		return nil, errors.New("IOHIDManagerCreate returned nil")
	}
	defer cfRelease(mgr)

	match := createKeyboardMatchingDict()
	if match == 0 {
		return nil, errors.New("CFDictionaryCreate returned nil")
	}
	hidManagerSetDeviceMatching(mgr, match)
	cfRelease(match)

	if kr := hidManagerOpen(mgr, 0); kr != 0 {
		return nil, fmt.Errorf("IOHIDManagerOpen: 0x%x", uint32(kr))
	}
	defer hidManagerClose(mgr, 0)

	set := hidManagerCopyDevices(mgr)
	if set == 0 {
		return nil, nil
	}
	defer cfRelease(set)

	n := cfSetGetCount(set)
	if n <= 0 {
		return nil, nil
	}
	ptrs := make([]uintptr, n)
	cfSetGetValues(set, &ptrs[0])

	seen := make(map[string]struct{}, n)
	var devs []KeyboardDevice
	for _, dev := range ptrs {
		if dev == 0 {
			continue
		}
		vid := cfPropInt(dev, keyVendorID)
		pid := cfPropInt(dev, keyProductID)
		if vid == 0x2717 && pid == 0x32b8 {
			// Skip Xiaomi Bluetooth Remote 2 Pro (not a physical keyboard)
			continue
		}
		product := strings.TrimSpace(cfPropString(dev, keyProduct))
		if product == "" || product == "(null)" {
			continue
		}
		if _, dup := seen[product]; dup {
			continue
		}
		seen[product] = struct{}{}

		devs = append(devs, KeyboardDevice{
			Product:   product,
			VendorID:  vid,
			ProductID: pid,
			Transport: strings.TrimSpace(cfPropString(dev, keyTransport)),
			BuiltIn:   cfPropBool(dev, keyBuiltIn),
		})
	}

	sort.SliceStable(devs, func(i, j int) bool {
		if devs[i].BuiltIn != devs[j].BuiltIn {
			return devs[i].BuiltIn
		}
		return devs[i].Product < devs[j].Product
	})
	return devs, nil
}

// WatchKeyboards watches for HID keyboard attach/detach events on a dedicated
// CFRunLoop and invokes onChange (debounced ~300ms). It stops cleanly when stop closes.
func WatchKeyboards(stop <-chan struct{}, onChange func()) error {
	if err := loadHIDIOKit(); err != nil {
		return err
	}
	if onChange == nil {
		onChange = func() {}
	}

	ready := make(chan error, 1)
	go func() {
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()

		rl := cfRunLoopGetCurrent()
		if rl == 0 {
			ready <- errors.New("CFRunLoopGetCurrent returned nil")
			return
		}
		mgr := hidManagerCreate(0, 0)
		if mgr == 0 {
			ready <- errors.New("IOHIDManagerCreate returned nil")
			return
		}
		defer cfRelease(mgr)

		match := createKeyboardMatchingDict()
		if match == 0 {
			ready <- errors.New("CFDictionaryCreate returned nil")
			return
		}
		hidManagerSetDeviceMatching(mgr, match)
		cfRelease(match)

		var (
			debMu sync.Mutex
			timer *time.Timer
		)
		trigger := func() {
			debMu.Lock()
			defer debMu.Unlock()
			if timer != nil {
				timer.Stop()
			}
			timer = time.AfterFunc(300*time.Millisecond, func() {
				select {
				case <-stop:
					return
				default:
					onChange()
				}
			})
		}

		id := registerHIDWatcher(trigger)
		defer unregisterHIDWatcher(id)

		hidManagerRegisterDeviceMatchingCallback(mgr, hidDeviceCallbackPtr, id)
		hidManagerRegisterDeviceRemovalCallback(mgr, hidDeviceCallbackPtr, id)
		hidManagerScheduleWithRunLoop(mgr, rl, cfRunLoopDefaultMode)
		if kr := hidManagerOpen(mgr, 0); kr != 0 {
			hidManagerUnscheduleFromRunLoop(mgr, rl, cfRunLoopDefaultMode)
			ready <- fmt.Errorf("IOHIDManagerOpen: 0x%x", uint32(kr))
			return
		}

		done := make(chan struct{})
		defer close(done)
		if stop != nil {
			go func() {
				select {
				case <-stop:
				case <-done:
					return
				}
				for {
					cfRunLoopStop(rl)
					cfRunLoopWakeUp(rl)
					select {
					case <-done:
						return
					case <-time.After(10 * time.Millisecond):
					}
				}
			}()
		}

		ready <- nil
		select {
		case <-stop:
		default:
			cfRunLoopRun()
		}

		debMu.Lock()
		if timer != nil {
			timer.Stop()
		}
		debMu.Unlock()

		hidManagerUnscheduleFromRunLoop(mgr, rl, cfRunLoopDefaultMode)
		hidManagerClose(mgr, 0)
	}()

	return <-ready
}

func parseHidutilServices(raw string) []KeyboardDevice {
	lines := strings.Split(raw, "\n")
	inServices := false
	headerIdx := -1
	var colProduct, colUserClass int

	for i, line := range lines {
		trimmed := strings.TrimSpace(line)
		if trimmed == "Services:" {
			inServices = true
			continue
		}
		if trimmed == "Devices:" {
			break
		}
		if inServices && strings.HasPrefix(trimmed, "VendorID") {
			headerIdx = i
			colProduct = strings.Index(line, "Product")
			// Find the second "Product" occurrence (after ProductID)
			if pidIdx := strings.Index(line, "ProductID"); pidIdx >= 0 {
				if restIdx := strings.Index(line[pidIdx+len("ProductID"):], "Product"); restIdx >= 0 {
					colProduct = pidIdx + len("ProductID") + restIdx
				}
			}
			colUserClass = strings.Index(line, "UserClass")
			break
		}
	}
	if headerIdx < 0 || colProduct < 0 || colUserClass <= colProduct {
		return nil
	}

	seen := make(map[string]struct{})
	var devs []KeyboardDevice
	for _, line := range lines[headerIdx+1:] {
		trimmed := strings.TrimSpace(line)
		if trimmed == "" || trimmed == "Devices:" {
			if trimmed == "Devices:" {
				break
			}
			continue
		}
		fields := strings.Fields(line)
		if len(fields) < 7 {
			continue
		}
		vid, _ := strconv.ParseInt(fields[0], 0, 64)
		pid, _ := strconv.ParseInt(fields[1], 0, 64)
		if vid == 0x2717 && pid == 0x32b8 {
			// Skip Xiaomi Bluetooth Remote 2 Pro (not a physical keyboard)
			continue
		}
		transport := fields[6]
		if len(line) <= colProduct {
			continue
		}
		tail := strings.TrimSpace(line[colProduct:])
		// Last two tokens are always UserClass (no spaces) and Built-In (0/1).
		lastSpace := strings.LastIndexAny(tail, " \t")
		if lastSpace < 0 {
			continue
		}
		builtIn := strings.TrimSpace(tail[lastSpace:]) == "1"
		beforeBuiltIn := strings.TrimSpace(tail[:lastSpace])
		userClassSpace := strings.LastIndexAny(beforeBuiltIn, " \t")
		if userClassSpace < 0 {
			continue
		}
		product := strings.TrimSpace(beforeBuiltIn[:userClassSpace])
		if product == "" || product == "(null)" {
			continue
		}
		if _, dup := seen[product]; dup {
			continue
		}
		seen[product] = struct{}{}

		devs = append(devs, KeyboardDevice{
			Product:   product,
			VendorID:  int(vid),
			ProductID: int(pid),
			Transport: transport,
			BuiltIn:   builtIn,
		})
	}

	sort.SliceStable(devs, func(i, j int) bool {
		if devs[i].BuiltIn != devs[j].BuiltIn {
			return devs[i].BuiltIn
		}
		return devs[i].Product < devs[j].Product
	})
	return devs
}

// ApplyDeviceMapping writes UserKeyMapping for the matching Product name.
func ApplyDeviceMapping(product string, rules []Rule) error {
	product = strings.TrimSpace(product)
	if product == "" {
		return nil
	}
	payload, err := BuildHIDMappingJSON(rules)
	if err != nil {
		return err
	}
	matchJSON, err := json.Marshal(map[string]string{"Product": product})
	if err != nil {
		return err
	}
	cmd := exec.Command("/usr/bin/hidutil", "property", "--matching", string(matchJSON), "--set", string(payload))
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("hidutil property %q: %w (%s)", product, err, strings.TrimSpace(string(out)))
	}
	return nil
}

// ResetDeviceMapping clears UserKeyMapping for the matching Product name.
func ResetDeviceMapping(product string) error {
	return ApplyDeviceMapping(product, nil)
}

// ApplyAll applies or resets UserKeyMapping for all configured devices.
func ApplyAll(cfg Config) error {
	cfg = NormalizeConfig(cfg)
	var firstErr error
	for _, d := range cfg.Devices {
		var err error
		if d.Enabled {
			err = ApplyDeviceMapping(d.Product, d.Rules)
		} else {
			err = ResetDeviceMapping(d.Product)
		}
		if err != nil && firstErr == nil {
			firstErr = err
		}
	}
	return firstErr
}
