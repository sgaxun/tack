//go:build darwin

package battery

import (
	"bytes"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"math"
	"os/exec"
	"strconv"
	"strings"
	"sync"

	"github.com/ebitengine/purego"
)

const kCFPropertyListXMLFormatV1 = 100

var (
	batteryIOOnce sync.Once
	batteryIOErr  error

	batIOServiceMatching                func(name string) uintptr
	batIOServiceGetMatchingService      func(mainPort uint32, matching uintptr) uint32
	batIORegistryEntryCreateCFProperties func(entry uint32, props *uintptr, allocator uintptr, options uint32) int32
	batIOObjectRelease                  func(obj uint32) int32

	batCFPropertyListCreateData func(allocator, plist uintptr, format int64, options uint64, errOut *uintptr) uintptr
	batCFDataGetLength          func(data uintptr) int64
	batCFDataGetBytes           func(data uintptr, location, length int64, buf *byte)
	batCFRelease                func(cf uintptr)
)

func loadBatteryIOKit() error {
	batteryIOOnce.Do(func() {
		iokit, err := purego.Dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", purego.RTLD_LAZY|purego.RTLD_GLOBAL)
		if err != nil {
			batteryIOErr = err
			return
		}
		cf, err := purego.Dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", purego.RTLD_LAZY|purego.RTLD_GLOBAL)
		if err != nil {
			batteryIOErr = err
			return
		}
		purego.RegisterLibFunc(&batIOServiceMatching, iokit, "IOServiceMatching")
		purego.RegisterLibFunc(&batIOServiceGetMatchingService, iokit, "IOServiceGetMatchingService")
		purego.RegisterLibFunc(&batIORegistryEntryCreateCFProperties, iokit, "IORegistryEntryCreateCFProperties")
		purego.RegisterLibFunc(&batIOObjectRelease, iokit, "IOObjectRelease")
		purego.RegisterLibFunc(&batCFPropertyListCreateData, cf, "CFPropertyListCreateData")
		purego.RegisterLibFunc(&batCFDataGetLength, cf, "CFDataGetLength")
		purego.RegisterLibFunc(&batCFDataGetBytes, cf, "CFDataGetBytes")
		purego.RegisterLibFunc(&batCFRelease, cf, "CFRelease")
	})
	return batteryIOErr
}

func readBatteryPlistIOKit() ([]byte, error) {
	if err := loadBatteryIOKit(); err != nil {
		return nil, err
	}
	matching := batIOServiceMatching("AppleSmartBattery")
	if matching == 0 {
		return nil, errors.New("IOServiceMatching(AppleSmartBattery) returned nil")
	}
	svc := batIOServiceGetMatchingService(0, matching)
	if svc == 0 {
		return nil, nil
	}
	defer batIOObjectRelease(svc)

	var props uintptr
	if kr := batIORegistryEntryCreateCFProperties(svc, &props, 0, 0); kr != 0 || props == 0 {
		return nil, fmt.Errorf("IORegistryEntryCreateCFProperties: 0x%x", uint32(kr))
	}
	defer batCFRelease(props)

	var cfErr uintptr
	data := batCFPropertyListCreateData(0, props, kCFPropertyListXMLFormatV1, 0, &cfErr)
	if cfErr != 0 {
		batCFRelease(cfErr)
	}
	if data == 0 {
		return nil, errors.New("CFPropertyListCreateData returned nil")
	}
	defer batCFRelease(data)

	n := batCFDataGetLength(data)
	if n <= 0 {
		return nil, errors.New("empty CFData from AppleSmartBattery")
	}
	out := make([]byte, n)
	batCFDataGetBytes(data, 0, n, &out[0])
	return out, nil
}

// ReadLiveInfo reads current battery and adapter telemetry via IOKit + AppleSMC.
func isBatteryInstalled(d map[string]any) bool {
	if raw, ok := d["BatteryInstalled"]; ok {
		return asBool(raw)
	}
	return true
}

func ReadLiveInfo() (LiveInfo, error) {
	out, err := readBatteryPlistIOKit()
	if err == nil && len(out) == 0 {
		return LiveInfo{Present: false}, nil
	}
	if err != nil {
		cmd := exec.Command("/usr/sbin/ioreg", "-r", "-c", "AppleSmartBattery", "-a")
		out, err = cmd.Output()
		if err != nil {
			return LiveInfo{}, fmt.Errorf("ioreg AppleSmartBattery: %w", err)
		}
	}
	root, err := parsePlist(out)
	if err != nil {
		return LiveInfo{}, fmt.Errorf("parse AppleSmartBattery plist: %w", err)
	}
	var d map[string]any
	switch v := root.(type) {
	case map[string]any:
		d = v
	case []any:
		if len(v) == 0 {
			return LiveInfo{Present: false}, nil
		}
		var ok bool
		d, ok = v[0].(map[string]any)
		if !ok {
			return LiveInfo{Present: false}, nil
		}
	default:
		return LiveInfo{Present: false}, nil
	}
	if !isBatteryInstalled(d) {
		return LiveInfo{Present: false}, nil
	}

	info := LiveInfo{
		Present:           true,
		Percent:           asInt(d["CurrentCapacity"]),
		IsCharging:        asBool(d["IsCharging"]),
		ExternalConnected: asBool(d["ExternalConnected"]),
		FullyCharged:      asBool(d["FullyCharged"]),
		CycleCount:        asInt(d["CycleCount"]),
		VoltageMV:         asInt(d["Voltage"]),
		AmperageMA:        asInt(d["InstantAmperage"]),
	}

	if bd, ok := d["BatteryData"].(map[string]any); ok {
		info.DesignCapacity = asInt(bd["DesignCapacity"])
		info.MaxCapacity = asInt(bd["AppleRawMaxCapacity"])
		if info.MaxCapacity == 0 {
			info.MaxCapacity = asInt(bd["NominalChargeCapacity"])
		}
		if info.Percent == 0 {
			info.Percent = asInt(bd["CurrentCapacity"])
		}
	}
	if info.DesignCapacity > 0 && info.MaxCapacity > 0 {
		info.HealthPercent = int(math.Round(float64(info.MaxCapacity) * 100.0 / float64(info.DesignCapacity)))
	}

	if ad, ok := d["AdapterDetails"].(map[string]any); ok {
		info.AdapterWatts = asInt(ad["Watts"])
		info.AdapterName, _ = ad["Name"].(string)
	}
	if cd, ok := d["ChargerData"].(map[string]any); ok {
		info.NotChargingReason = asInt(cd["NotChargingReason"])
	}
	if pt, ok := d["PowerTelemetryData"].(map[string]any); ok {
		sysMW := asInt(pt["SystemLoad"])
		if sysMW > 0 {
			info.SystemWatts = float64(sysMW) / 1000.0
		}
		batMW := asInt(pt["BatteryPower"])
		if batMW != 0 {
			info.BatteryWatts = float64(batMW) / 1000.0
		}
	}
	if info.BatteryWatts == 0 && info.VoltageMV > 0 && info.AmperageMA != 0 {
		info.BatteryWatts = (float64(info.VoltageMV) / 1000.0) * (float64(info.AmperageMA) / 1000.0)
	}

	if tempC, ok := ReadTemperatureC(); ok {
		info.TemperatureC = tempC
	} else if rawTemp := asInt(d["Temperature"]); rawTemp > 0 {
		info.TemperatureC = float64(rawTemp) / 100.0
	}

	return info, nil
}

func asInt(v any) int {
	switch x := v.(type) {
	case int64:
		return int(x)
	case int:
		return x
	case float64:
		return int(x)
	default:
		return 0
	}
}

func asBool(v any) bool {
	b, _ := v.(bool)
	return b
}

func parsePlist(data []byte) (any, error) {
	dec := xml.NewDecoder(bytes.NewReader(data))
	for {
		tok, err := dec.Token()
		if err != nil {
			return nil, err
		}
		if se, ok := tok.(xml.StartElement); ok && se.Name.Local == "plist" {
			for {
				t, err := dec.Token()
				if err != nil {
					return nil, err
				}
				if child, ok := t.(xml.StartElement); ok {
					return parsePlistValue(dec, child)
				}
			}
		}
	}
}

func parsePlistValue(dec *xml.Decoder, start xml.StartElement) (any, error) {
	switch start.Name.Local {
	case "dict":
		m := make(map[string]any)
		var curKey string
		hasKey := false
		for {
			tok, err := dec.Token()
			if err != nil {
				return nil, err
			}
			switch t := tok.(type) {
			case xml.StartElement:
				if t.Name.Local == "key" {
					s, err := readElemText(dec, t.Name.Local)
					if err != nil {
						return nil, err
					}
					curKey = s
					hasKey = true
				} else {
					val, err := parsePlistValue(dec, t)
					if err != nil {
						return nil, err
					}
					if hasKey {
						m[curKey] = val
						hasKey = false
					}
				}
			case xml.EndElement:
				if t.Name.Local == "dict" {
					return m, nil
				}
			}
		}

	case "array":
		var arr []any
		for {
			tok, err := dec.Token()
			if err != nil {
				return nil, err
			}
			switch t := tok.(type) {
			case xml.StartElement:
				val, err := parsePlistValue(dec, t)
				if err != nil {
					return nil, err
				}
				arr = append(arr, val)
			case xml.EndElement:
				if t.Name.Local == "array" {
					return arr, nil
				}
			}
		}

	case "integer":
		s, err := readElemText(dec, "integer")
		if err != nil {
			return nil, err
		}
		n, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64)
		if err != nil {
			u, uerr := strconv.ParseUint(strings.TrimSpace(s), 10, 64)
			if uerr == nil {
				return int64(u), nil
			}
			return int64(0), nil
		}
		return n, nil

	case "real":
		s, err := readElemText(dec, "real")
		if err != nil {
			return nil, err
		}
		f, _ := strconv.ParseFloat(strings.TrimSpace(s), 64)
		return f, nil

	case "string", "date":
		return readElemText(dec, start.Name.Local)

	case "true":
		_ = skipElem(dec, "true")
		return true, nil

	case "false":
		_ = skipElem(dec, "false")
		return false, nil

	default:
		_ = skipElem(dec, start.Name.Local)
		return nil, nil
	}
}

func readElemText(dec *xml.Decoder, name string) (string, error) {
	var b strings.Builder
	for {
		tok, err := dec.Token()
		if err != nil {
			return "", err
		}
		switch t := tok.(type) {
		case xml.CharData:
			b.Write(t)
		case xml.EndElement:
			if t.Name.Local == name {
				return b.String(), nil
			}
		}
	}
}

func skipElem(dec *xml.Decoder, name string) error {
	depth := 1
	for depth > 0 {
		tok, err := dec.Token()
		if err != nil {
			if err == io.EOF {
				return nil
			}
			return err
		}
		switch tok.(type) {
		case xml.StartElement:
			depth++
		case xml.EndElement:
			depth--
		}
	}
	return nil
}
