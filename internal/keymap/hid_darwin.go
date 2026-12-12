//go:build darwin

package keymap

import (
	"encoding/json"
	"fmt"
	"os/exec"
	"sort"
	"strconv"
	"strings"
)

// KeyboardDevice describes a connected HID keyboard reported by hidutil.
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
	out, err := exec.Command("/usr/bin/hidutil", "list", "--matching", `{"DeviceUsagePage":1,"DeviceUsage":6}`).Output()
	if err != nil {
		return nil, fmt.Errorf("hidutil list: %w", err)
	}
	return parseHidutilServices(string(out)), nil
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
