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
	"unsafe"

	"github.com/ebitengine/purego"
)

const (
	kCFPropertyListXMLFormatV1 = 100
	kCFStringEncodingUTF8      = 0x08000100
	kCFNumberSInt64Type        = 4
	kCFNumberFloat64Type       = 6
)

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

	batCFDictionaryGetValue   func(dict, key uintptr) uintptr
	batCFNumberGetValue       func(num uintptr, theType int64, valuePtr unsafe.Pointer) uint8
	batCFBooleanGetValue      func(b uintptr) uint8
	batCFStringCreateWithCStr func(alloc uintptr, cstr *byte, enc uint32) uintptr
	batCFStringGetCString     func(s uintptr, buf *byte, size int64, enc uint32) uint8
	batCFGetTypeID            func(cf uintptr) uint64
	batCFNumberGetTypeID      func() uint64
	batCFBooleanGetTypeID     func() uint64
	batCFDictionaryGetTypeID  func() uint64
	batCFStringGetTypeID      func() uint64

	batCFNumberTypeID     uint64
	batCFBooleanTypeID    uint64
	batCFDictionaryTypeID uint64
	batCFStringTypeID     uint64

	keyBatInstalled       uintptr
	keyBatCurrentCap      uintptr
	keyBatIsCharging      uintptr
	keyBatExtConnected    uintptr
	keyBatFullyCharged    uintptr
	keyBatCycleCount      uintptr
	keyBatVoltage         uintptr
	keyBatInstantAmperage uintptr
	keyBatTemperature     uintptr
	keyBatData            uintptr
	keyBatDesignCap       uintptr
	keyBatRawMaxCap       uintptr
	keyBatNominalCap      uintptr
	keyBatAdapterDetails  uintptr
	keyBatWatts           uintptr
	keyBatName            uintptr
	keyBatChargerData     uintptr
	keyBatNotCharging     uintptr
	keyBatPowerTelemetry  uintptr
	keyBatSystemLoad      uintptr
	keyBatBatteryPower    uintptr
)

func batCFStr(s string) uintptr {
	b := append([]byte(s), 0)
	return batCFStringCreateWithCStr(0, &b[0], kCFStringEncodingUTF8)
}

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

		purego.RegisterLibFunc(&batCFDictionaryGetValue, cf, "CFDictionaryGetValue")
		purego.RegisterLibFunc(&batCFNumberGetValue, cf, "CFNumberGetValue")
		purego.RegisterLibFunc(&batCFBooleanGetValue, cf, "CFBooleanGetValue")
		purego.RegisterLibFunc(&batCFStringCreateWithCStr, cf, "CFStringCreateWithCString")
		purego.RegisterLibFunc(&batCFStringGetCString, cf, "CFStringGetCString")
		purego.RegisterLibFunc(&batCFGetTypeID, cf, "CFGetTypeID")
		purego.RegisterLibFunc(&batCFNumberGetTypeID, cf, "CFNumberGetTypeID")
		purego.RegisterLibFunc(&batCFBooleanGetTypeID, cf, "CFBooleanGetTypeID")
		purego.RegisterLibFunc(&batCFDictionaryGetTypeID, cf, "CFDictionaryGetTypeID")
		purego.RegisterLibFunc(&batCFStringGetTypeID, cf, "CFStringGetTypeID")

		batCFNumberTypeID = batCFNumberGetTypeID()
		batCFBooleanTypeID = batCFBooleanGetTypeID()
		batCFDictionaryTypeID = batCFDictionaryGetTypeID()
		batCFStringTypeID = batCFStringGetTypeID()

		keyBatInstalled = batCFStr("BatteryInstalled")
		keyBatCurrentCap = batCFStr("CurrentCapacity")
		keyBatIsCharging = batCFStr("IsCharging")
		keyBatExtConnected = batCFStr("ExternalConnected")
		keyBatFullyCharged = batCFStr("FullyCharged")
		keyBatCycleCount = batCFStr("CycleCount")
		keyBatVoltage = batCFStr("Voltage")
		keyBatInstantAmperage = batCFStr("InstantAmperage")
		keyBatTemperature = batCFStr("Temperature")
		keyBatData = batCFStr("BatteryData")
		keyBatDesignCap = batCFStr("DesignCapacity")
		keyBatRawMaxCap = batCFStr("AppleRawMaxCapacity")
		keyBatNominalCap = batCFStr("NominalChargeCapacity")
		keyBatAdapterDetails = batCFStr("AdapterDetails")
		keyBatWatts = batCFStr("Watts")
		keyBatName = batCFStr("Name")
		keyBatChargerData = batCFStr("ChargerData")
		keyBatNotCharging = batCFStr("NotChargingReason")
		keyBatPowerTelemetry = batCFStr("PowerTelemetryData")
		keyBatSystemLoad = batCFStr("SystemLoad")
		keyBatBatteryPower = batCFStr("BatteryPower")
	})
	return batteryIOErr
}

func cfDictInt(dict, key uintptr) int {
	v := batCFDictionaryGetValue(dict, key)
	if v == 0 || batCFGetTypeID(v) != batCFNumberTypeID {
		return 0
	}
	var n int64
	if batCFNumberGetValue(v, kCFNumberSInt64Type, unsafe.Pointer(&n)) != 0 {
		return int(n)
	}
	var f float64
	if batCFNumberGetValue(v, kCFNumberFloat64Type, unsafe.Pointer(&f)) != 0 {
		return int(f)
	}
	return 0
}

func cfDictBool(dict, key uintptr) (bool, bool) {
	v := batCFDictionaryGetValue(dict, key)
	if v == 0 {
		return false, false
	}
	tid := batCFGetTypeID(v)
	if tid == batCFBooleanTypeID {
		return batCFBooleanGetValue(v) != 0, true
	}
	if tid == batCFNumberTypeID {
		var n int64
		if batCFNumberGetValue(v, kCFNumberSInt64Type, unsafe.Pointer(&n)) != 0 {
			return n != 0, true
		}
	}
	return false, false
}

func cfDictString(dict, key uintptr) string {
	v := batCFDictionaryGetValue(dict, key)
	if v == 0 || batCFGetTypeID(v) != batCFStringTypeID {
		return ""
	}
	var buf [512]byte
	if batCFStringGetCString(v, &buf[0], int64(len(buf)), kCFStringEncodingUTF8) == 0 {
		return ""
	}
	n := 0
	for n < len(buf) && buf[n] != 0 {
		n++
	}
	return string(buf[:n])
}

func cfDictSubdict(dict, key uintptr) uintptr {
	v := batCFDictionaryGetValue(dict, key)
	if v == 0 || batCFGetTypeID(v) != batCFDictionaryTypeID {
		return 0
	}
	return v
}

func readLiveInfoIOKit() (LiveInfo, error) {
	if err := loadBatteryIOKit(); err != nil {
		return LiveInfo{}, err
	}
	matching := batIOServiceMatching("AppleSmartBattery")
	if matching == 0 {
		return LiveInfo{}, errors.New("IOServiceMatching(AppleSmartBattery) returned nil")
	}
	svc := batIOServiceGetMatchingService(0, matching)
	if svc == 0 {
		return LiveInfo{Present: false}, nil
	}
	defer batIOObjectRelease(svc)

	var props uintptr
	if kr := batIORegistryEntryCreateCFProperties(svc, &props, 0, 0); kr != 0 || props == 0 {
		return LiveInfo{}, fmt.Errorf("IORegistryEntryCreateCFProperties: 0x%x", uint32(kr))
	}
	defer batCFRelease(props)

	if batCFGetTypeID(props) != batCFDictionaryTypeID {
		return LiveInfo{Present: false}, nil
	}
	if installed, ok := cfDictBool(props, keyBatInstalled); ok && !installed {
		return LiveInfo{Present: false}, nil
	}

	isCharging, _ := cfDictBool(props, keyBatIsCharging)
	extConnected, _ := cfDictBool(props, keyBatExtConnected)
	fullyCharged, _ := cfDictBool(props, keyBatFullyCharged)

	info := LiveInfo{
		Present:           true,
		Percent:           cfDictInt(props, keyBatCurrentCap),
		IsCharging:        isCharging,
		ExternalConnected: extConnected,
		FullyCharged:      fullyCharged,
		CycleCount:        cfDictInt(props, keyBatCycleCount),
		VoltageMV:         cfDictInt(props, keyBatVoltage),
		AmperageMA:        cfDictInt(props, keyBatInstantAmperage),
	}

	if bd := cfDictSubdict(props, keyBatData); bd != 0 {
		info.DesignCapacity = cfDictInt(bd, keyBatDesignCap)
		info.MaxCapacity = cfDictInt(bd, keyBatRawMaxCap)
		if info.MaxCapacity == 0 {
			info.MaxCapacity = cfDictInt(bd, keyBatNominalCap)
		}
		if info.Percent == 0 {
			info.Percent = cfDictInt(bd, keyBatCurrentCap)
		}
	}
	if info.DesignCapacity > 0 && info.MaxCapacity > 0 {
		info.HealthPercent = int(math.Round(float64(info.MaxCapacity) * 100.0 / float64(info.DesignCapacity)))
	}

	if ad := cfDictSubdict(props, keyBatAdapterDetails); ad != 0 {
		info.AdapterWatts = cfDictInt(ad, keyBatWatts)
		info.AdapterName = cfDictString(ad, keyBatName)
	}
	if cd := cfDictSubdict(props, keyBatChargerData); cd != 0 {
		info.NotChargingReason = cfDictInt(cd, keyBatNotCharging)
	}
	if pt := cfDictSubdict(props, keyBatPowerTelemetry); pt != 0 {
		sysMW := cfDictInt(pt, keyBatSystemLoad)
		if sysMW > 0 {
			info.SystemWatts = float64(sysMW) / 1000.0
		}
		batMW := cfDictInt(pt, keyBatBatteryPower)
		if batMW != 0 {
			info.BatteryWatts = float64(batMW) / 1000.0
		}
	}
	if info.BatteryWatts == 0 && info.VoltageMV > 0 && info.AmperageMA != 0 {
		info.BatteryWatts = (float64(info.VoltageMV) / 1000.0) * (float64(info.AmperageMA) / 1000.0)
	}

	if tempC, ok := ReadTemperatureC(); ok {
		info.TemperatureC = tempC
	} else if rawTemp := cfDictInt(props, keyBatTemperature); rawTemp > 0 {
		info.TemperatureC = float64(rawTemp) / 100.0
	}

	return info, nil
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
	if info, err := readLiveInfoIOKit(); err == nil {
		return info, nil
	}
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
	return parseLiveInfoFromPlist(out)
}

func parseLiveInfoFromPlist(out []byte) (LiveInfo, error) {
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
