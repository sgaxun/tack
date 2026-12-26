//go:build darwin

package main

import (
	"fmt"
	"os"
	"path/filepath"

	"github.com/ebitengine/purego"
)

func runOCRWorker() int {
	var sym uintptr
	var candidates []string
	if exe, err := os.Executable(); err == nil && exe != "" {
		candidates = append(candidates, filepath.Join(filepath.Dir(exe), "..", "Frameworks", "libCapture.dylib"))
	}
	candidates = append(candidates, "libCapture.dylib")

	for _, path := range candidates {
		handle, err := purego.Dlopen(path, purego.RTLD_LAZY|purego.RTLD_GLOBAL)
		if err != nil || handle == 0 {
			continue
		}
		if addr, err := purego.Dlsym(handle, "tack_capture_run_ocr_worker"); err == nil && addr != 0 {
			sym = addr
			break
		}
	}

	if sym == 0 {
		if addr, err := purego.Dlsym(purego.RTLD_DEFAULT, "tack_capture_run_ocr_worker"); err == nil && addr != 0 {
			sym = addr
		}
	}

	if sym == 0 {
		fmt.Fprintln(os.Stderr, "ocr-worker: failed to locate tack_capture_run_ocr_worker in libCapture.dylib")
		return 1
	}

	var fn func() int32
	purego.RegisterFunc(&fn, sym)
	return int(fn())
}
