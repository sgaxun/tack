//go:build darwin

package keymap

import (
	"testing"
	"time"
)

func TestListKeyboardsIOKit(t *testing.T) {
	devs, err := listKeyboardsIOKit()
	if err != nil {
		t.Fatalf("listKeyboardsIOKit: %v", err)
	}
	for _, d := range devs {
		if d.Product == "" || d.Product == "(null)" {
			t.Fatalf("unexpected empty/null product: %+v", d)
		}
		if d.VendorID == 0x2717 && d.ProductID == 0x32b8 {
			t.Fatalf("expected Xiaomi remote to be filtered out: %+v", d)
		}
	}
	// Verify sort order: BuiltIn first, then alphabetical.
	for i := 1; i < len(devs); i++ {
		prev, cur := devs[i-1], devs[i]
		if !prev.BuiltIn && cur.BuiltIn {
			t.Fatalf("expected BuiltIn keyboards sorted first: %+v", devs)
		}
		if prev.BuiltIn == cur.BuiltIn && prev.Product > cur.Product {
			t.Fatalf("expected alphabetical order within BuiltIn=%v: %q > %q", prev.BuiltIn, prev.Product, cur.Product)
		}
	}
}

func TestWatchKeyboardsStartStop(t *testing.T) {
	stop := make(chan struct{})
	if err := WatchKeyboards(stop, func() {}); err != nil {
		t.Fatalf("WatchKeyboards: %v", err)
	}
	time.Sleep(50 * time.Millisecond)
	close(stop)
}

func BenchmarkListKeyboards(b *testing.B) {
	// Warm up sync.Once so benchmark measures steady-state IOKit enumeration.
	if _, err := listKeyboardsIOKit(); err != nil {
		b.Fatalf("listKeyboardsIOKit: %v", err)
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := ListKeyboards(); err != nil {
			b.Fatalf("ListKeyboards: %v", err)
		}
	}
}
