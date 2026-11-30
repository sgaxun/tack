// Package tis reads and switches the macOS input sources through the
// Text Input Sources (TIS) API of Carbon, called with purego: the app needs
// no cgo, and no accessibility permission either.
package tis

import (
	"errors"
	"fmt"
	"sync"
	"unsafe"

	"github.com/ebitengine/purego"
)

const (
	kCFStringEncodingUTF8 = 0x08000100
	// TISCategoryKeyboardInputSource is the category of the layouts and input
	// methods a user can type with.
	categoryKeyboard = "TISCategoryKeyboardInputSource"
)

// Source is one installed input source.
type Source struct {
	ID         string // e.g. com.apple.keylayout.ABC, or com.tencent.inputmethod.wetype.pinyin
	Name       string // the localized name, e.g. 微信输入法
	Category   string
	Selectable bool
	Enabled    bool
	Selected   bool
}

func (s Source) Keyboard() bool { return s.Category == categoryKeyboard }

var (
	once sync.Once
	mu   sync.Mutex
	err  error

	cfStringCreateWithCString func(alloc uintptr, cstr *byte, enc uint32) uintptr
	cfStringGetCString        func(s uintptr, buf *byte, size int64, enc uint32) uint8
	cfArrayGetCount           func(a uintptr) int64
	cfArrayGetValueAtIndex    func(a uintptr, i int64) uintptr
	cfBooleanGetValue         func(b uintptr) uint8
	cfRelease                 func(p uintptr)

	tisCreateInputSourceList  func(props uintptr, includeAll uint8) uintptr
	tisGetInputSourceProperty func(src uintptr, key uintptr) uintptr
	tisSelectInputSource      func(src uintptr) int32
	tisCopyCurrent            func() uintptr

	keyID, keyName, keyCategory, keySelectable, keyEnabled, keySelected uintptr
)

func load() error {
	if _, err := purego.Dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
		purego.RTLD_LAZY|purego.RTLD_GLOBAL); err != nil {
		return err
	}
	carbon, err := purego.Dlopen("/System/Library/Frameworks/Carbon.framework/Carbon",
		purego.RTLD_LAZY|purego.RTLD_GLOBAL)
	if err != nil {
		return err
	}
	purego.RegisterLibFunc(&cfStringCreateWithCString, carbon, "CFStringCreateWithCString")
	purego.RegisterLibFunc(&cfStringGetCString, carbon, "CFStringGetCString")
	purego.RegisterLibFunc(&cfArrayGetCount, carbon, "CFArrayGetCount")
	purego.RegisterLibFunc(&cfArrayGetValueAtIndex, carbon, "CFArrayGetValueAtIndex")
	purego.RegisterLibFunc(&cfBooleanGetValue, carbon, "CFBooleanGetValue")
	purego.RegisterLibFunc(&cfRelease, carbon, "CFRelease")
	purego.RegisterLibFunc(&tisCreateInputSourceList, carbon, "TISCreateInputSourceList")
	purego.RegisterLibFunc(&tisGetInputSourceProperty, carbon, "TISGetInputSourceProperty")
	purego.RegisterLibFunc(&tisSelectInputSource, carbon, "TISSelectInputSource")
	purego.RegisterLibFunc(&tisCopyCurrent, carbon, "TISCopyCurrentKeyboardInputSource")

	symbol := func(name string) uintptr {
		addr, e := purego.Dlsym(carbon, name)
		if e != nil || addr == 0 {
			err = fmt.Errorf("dlsym %s: %w", name, e)
			return 0
		}
		// The kTISProperty… symbols are variables holding a CFStringRef.
		return *(*uintptr)(unsafe.Pointer(addr))
	}
	keyID = symbol("kTISPropertyInputSourceID")
	keyName = symbol("kTISPropertyLocalizedName")
	keyCategory = symbol("kTISPropertyInputSourceCategory")
	keySelectable = symbol("kTISPropertyInputSourceIsSelectCapable")
	keyEnabled = symbol("kTISPropertyInputSourceIsEnabled")
	keySelected = symbol("kTISPropertyInputSourceIsSelected")
	return err
}

func setup() error {
	once.Do(func() { err = load() })
	return err
}

func cfstr(s string) uintptr {
	b := append([]byte(s), 0)
	return cfStringCreateWithCString(0, &b[0], kCFStringEncodingUTF8)
}

func goString(cf uintptr) string {
	if cf == 0 {
		return ""
	}
	var buf [512]byte
	if cfStringGetCString(cf, &buf[0], int64(len(buf)), kCFStringEncodingUTF8) == 0 {
		return ""
	}
	n := 0
	for n < len(buf) && buf[n] != 0 {
		n++
	}
	return string(buf[:n])
}

func prop(src, key uintptr) uintptr {
	if src == 0 || key == 0 {
		return 0
	}
	return tisGetInputSourceProperty(src, key)
}

func boolean(src, key uintptr) bool {
	v := prop(src, key)
	return v != 0 && cfBooleanGetValue(v) != 0
}

// sourcesLocked lists the sources and the references they were built from.
// The caller releases the list once it is done: the list owns the sources, so
// the references are only valid until then.
func sourcesLocked() ([]Source, []uintptr, func(), error) {
	if err := setup(); err != nil {
		return nil, nil, func() {}, err
	}
	list := tisCreateInputSourceList(0, 0)
	if list == 0 {
		return nil, nil, func() {}, errors.New("TISCreateInputSourceList returned nothing")
	}
	release := func() { cfRelease(list) }
	n := cfArrayGetCount(list)
	out := make([]Source, 0, n)
	refs := make([]uintptr, 0, n)
	for i := int64(0); i < n; i++ {
		ref := cfArrayGetValueAtIndex(list, i)
		out = append(out, Source{
			ID:         goString(prop(ref, keyID)),
			Name:       goString(prop(ref, keyName)),
			Category:   goString(prop(ref, keyCategory)),
			Selectable: boolean(ref, keySelectable),
			Enabled:    boolean(ref, keyEnabled),
			Selected:   boolean(ref, keySelected),
		})
		refs = append(refs, ref)
	}
	return out, refs, release, nil
}

// List returns every installed input source.
func List() ([]Source, error) {
	mu.Lock()
	defer mu.Unlock()
	s, _, release, err := sourcesLocked()
	defer release()
	return s, err
}

// Keyboard returns the input sources the user can pick and type with: the
// keyboard layouts and the input methods.
func Keyboard() ([]Source, error) {
	all, err := List()
	if err != nil {
		return nil, err
	}
	out := make([]Source, 0, len(all))
	for _, s := range all {
		if s.Keyboard() && s.Selectable {
			out = append(out, s)
		}
	}
	return out, nil
}

// Current returns the ID of the input source that is selected now.
func Current() (string, error) {
	mu.Lock()
	defer mu.Unlock()
	if err := setup(); err != nil {
		return "", err
	}
	src := tisCopyCurrent()
	if src == 0 {
		return "", errors.New("no current input source")
	}
	defer cfRelease(src)
	return goString(prop(src, keyID)), nil
}

// Select makes the input source with this ID the current one.
func Select(id string) error {
	mu.Lock()
	defer mu.Unlock()
	sources, refs, release, err := sourcesLocked()
	if err != nil {
		return err
	}
	defer release()
	for i, s := range sources {
		if s.ID == id && s.Selectable {
			if status := tisSelectInputSource(refs[i]); status != 0 {
				return fmt.Errorf("TISSelectInputSource(%s): OSStatus %d", id, status)
			}
			return nil
		}
	}
	return fmt.Errorf("input source %q not found", id)
}

// Name returns the localized name of an input source, or its ID when it is
// not installed any more.
func Name(id string) string {
	if sources, err := List(); err == nil {
		for _, s := range sources {
			if s.ID == id {
				return s.Name
			}
		}
	}
	return id
}
