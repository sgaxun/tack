//go:build darwin

package battery

import (
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"math"
	"sync"
	"unsafe"

	"github.com/ebitengine/purego"
)

const (
	kSMCUserClientOpen  = 0
	kSMCUserClientClose = 1
	kSMCHandleYPCEvent  = 2

	kSMCReadKey    = 5
	kSMCWriteKey   = 6
	kSMCGetKeyInfo = 9
)

type smcKeyDataVers struct {
	Major    uint8
	Minor    uint8
	Build    uint8
	Reserved uint8
	Release  uint16
}

type smcKeyDataPLimit struct {
	Version   uint16
	Length    uint16
	CPUPLimit uint32
	GPUPLimit uint32
	MemPLimit uint32
}

type smcKeyDataKeyInfo struct {
	DataSize       uint32
	DataType       uint32
	DataAttributes uint8
}

// smcKeyData matches AppleSMC's 80-byte SMCKeyData_t structure on arm64/amd64.
type smcKeyData struct {
	Key        uint32
	Vers       smcKeyDataVers
	PLimitData smcKeyDataPLimit
	KeyInfo    smcKeyDataKeyInfo
	Result     uint8
	Status     uint8
	Data8      uint8
	Data32     uint32
	Bytes      [32]byte
}

// SMCCapabilities describes the AppleSMC charge-limit and discharge keys
// supported on the current Mac.
type SMCCapabilities struct {
	LimitBackend     string // "CHLS", "CH0J", "CHTE", "CH0B", "BCLM", ""
	DischargeBackend string // "CHIE", "CH0I", ""
	MagSafeLED       bool   // "ACLC" (1-byte writable)
}

// SMCKeyMeta describes the metadata and current value of an AppleSMC key.
type SMCKeyMeta struct {
	Key      string `json:"key"`
	Size     int    `json:"size"`
	Type     string `json:"type,omitempty"`
	Attr     uint8  `json:"attr"`
	Writable bool   `json:"writable"`
	BytesHex string `json:"bytesHex,omitempty"`
	Error    string `json:"error,omitempty"`
}

var (
	smcOnce sync.Once
	smcErr  error
	smcMu   sync.Mutex

	ioServiceGetMatchingService func(mainPort uint32, matching uintptr) uint32
	ioServiceMatching           func(name string) uintptr
	ioServiceOpen               func(service uint32, owningTask uint32, connType uint32, connect *uint32) int32
	ioServiceClose              func(connect uint32) int32
	ioObjectRelease             func(object uint32) int32
	ioConnectCallStructMethod   func(connection uint32, selector uint32, inputStruct unsafe.Pointer, inputStructCnt uintptr, outputStruct unsafe.Pointer, outputStructCnt *uintptr) int32
	machTaskSelfPtr             uintptr
)

func loadSMC() error {
	smcOnce.Do(func() {
		if unsafe.Sizeof(smcKeyData{}) != 80 {
			smcErr = fmt.Errorf("unexpected smcKeyData size %d (want 80)", unsafe.Sizeof(smcKeyData{}))
			return
		}
		iokit, err := purego.Dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", purego.RTLD_LAZY|purego.RTLD_GLOBAL)
		if err != nil {
			smcErr = err
			return
		}
		libsys, err := purego.Dlopen("/usr/lib/libSystem.B.dylib", purego.RTLD_LAZY|purego.RTLD_GLOBAL)
		if err != nil {
			smcErr = err
			return
		}
		sym, err := purego.Dlsym(libsys, "mach_task_self_")
		if err != nil {
			smcErr = err
			return
		}
		machTaskSelfPtr = sym

		purego.RegisterLibFunc(&ioServiceGetMatchingService, iokit, "IOServiceGetMatchingService")
		purego.RegisterLibFunc(&ioServiceMatching, iokit, "IOServiceMatching")
		purego.RegisterLibFunc(&ioServiceOpen, iokit, "IOServiceOpen")
		purego.RegisterLibFunc(&ioServiceClose, iokit, "IOServiceClose")
		purego.RegisterLibFunc(&ioObjectRelease, iokit, "IOObjectRelease")
		purego.RegisterLibFunc(&ioConnectCallStructMethod, iokit, "IOConnectCallStructMethod")
	})
	return smcErr
}

func machTaskSelf() uint32 {
	if machTaskSelfPtr == 0 {
		return 0
	}
	return *(*uint32)(unsafe.Pointer(machTaskSelfPtr))
}

func fourCC(s string) uint32 {
	if len(s) != 4 {
		return 0
	}
	return uint32(s[0])<<24 | uint32(s[1])<<16 | uint32(s[2])<<8 | uint32(s[3])
}

func fromFourCC(v uint32) string {
	return string([]byte{
		byte((v >> 24) & 0xff),
		byte((v >> 16) & 0xff),
		byte((v >> 8) & 0xff),
		byte(v & 0xff),
	})
}

func openSMC() (uint32, error) {
	if err := loadSMC(); err != nil {
		return 0, err
	}
	matching := ioServiceMatching("AppleSMC")
	if matching == 0 {
		return 0, errors.New("IOServiceMatching(AppleSMC) returned nil")
	}
	svc := ioServiceGetMatchingService(0, matching)
	if svc == 0 {
		return 0, errors.New("AppleSMC service not found")
	}
	defer ioObjectRelease(svc)

	var conn uint32
	if kr := ioServiceOpen(svc, machTaskSelf(), 0, &conn); kr != 0 {
		return 0, fmt.Errorf("IOServiceOpen(AppleSMC) failed: 0x%x", uint32(kr))
	}
	return conn, nil
}

func callSMC(conn uint32, input *smcKeyData) (smcKeyData, error) {
	var output smcKeyData
	inSize := unsafe.Sizeof(*input)
	outSize := unsafe.Sizeof(output)
	kr := ioConnectCallStructMethod(conn, kSMCHandleYPCEvent, unsafe.Pointer(input), inSize, unsafe.Pointer(&output), &outSize)
	if kr != 0 {
		return output, fmt.Errorf("SMC call failed: kr=0x%x", uint32(kr))
	}
	if output.Result != 0 {
		return output, fmt.Errorf("SMC key result=%d", output.Result)
	}
	return output, nil
}

// ReadSMCKey reads a single AppleSMC key's raw bytes and 4-char data type.
func ReadSMCKey(key string) ([]byte, string, error) {
	smcMu.Lock()
	defer smcMu.Unlock()

	conn, err := openSMC()
	if err != nil {
		return nil, "", err
	}
	defer ioServiceClose(conn)

	return readSMCKeyConn(conn, key)
}

func readSMCKeyConn(conn uint32, key string) ([]byte, string, error) {
	code := fourCC(key)
	if code == 0 {
		return nil, "", fmt.Errorf("invalid SMC key %q", key)
	}
	infoIn := smcKeyData{
		Key:   code,
		Data8: kSMCGetKeyInfo,
	}
	infoOut, err := callSMC(conn, &infoIn)
	if err != nil {
		return nil, "", err
	}
	size := int(infoOut.KeyInfo.DataSize)
	if size <= 0 || size > 32 {
		return nil, "", fmt.Errorf("SMC key %s has unsupported size %d", key, size)
	}

	readIn := smcKeyData{
		Key:   code,
		Data8: kSMCReadKey,
	}
	readIn.KeyInfo.DataSize = infoOut.KeyInfo.DataSize
	readOut, err := callSMC(conn, &readIn)
	if err != nil {
		return nil, "", err
	}
	out := make([]byte, size)
	copy(out, readOut.Bytes[:size])
	return out, fromFourCC(infoOut.KeyInfo.DataType), nil
}

// WriteSMCKey writes raw bytes to an AppleSMC key (requires root privileges).
func WriteSMCKey(key string, data []byte) error {
	smcMu.Lock()
	defer smcMu.Unlock()

	conn, err := openSMC()
	if err != nil {
		return err
	}
	defer ioServiceClose(conn)

	return writeSMCKeyConn(conn, key, data)
}

func writeSMCKeyConn(conn uint32, key string, data []byte) error {
	code := fourCC(key)
	if code == 0 {
		return fmt.Errorf("invalid SMC key %q", key)
	}
	infoIn := smcKeyData{
		Key:   code,
		Data8: kSMCGetKeyInfo,
	}
	infoOut, err := callSMC(conn, &infoIn)
	if err != nil {
		return err
	}
	size := int(infoOut.KeyInfo.DataSize)
	if len(data) != size {
		return fmt.Errorf("SMC key %s expects %d bytes, got %d", key, size, len(data))
	}

	writeIn := smcKeyData{
		Key:   code,
		Data8: kSMCWriteKey,
	}
	writeIn.KeyInfo.DataSize = infoOut.KeyInfo.DataSize
	copy(writeIn.Bytes[:], data)
	_, err = callSMC(conn, &writeIn)
	return err
}

// ReadMonitorSensors batches read-only telemetry on one short-lived connection.
// Missing temperature sensors return zero. A stopped fan is a valid reading.
func ReadMonitorSensors() (cpu, gpu float64, rpm, limits []int) {
	smcMu.Lock()
	defer smcMu.Unlock()
	conn, err := openSMC()
	if err != nil {
		return
	}
	defer ioServiceClose(conn)
	read := func(key string) float64 {
		b, typ, err := readSMCKeyConn(conn, key)
		if err == nil {
			return sensorValue(b, typ)
		}
		return -1
	}
	average := func(keys ...string) float64 {
		var sum, n float64
		for _, key := range keys {
			if v := read(key); v > 0 && v < 130 {
				sum += v
				n++
			}
		}
		if n == 0 {
			return 0
		}
		return sum / n
	}
	cpu = average("Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X", "Tp0b", "TC0P")
	gpu = average("Tg05", "Tg0D", "Tg0L", "Tg0T", "TG0P")
	count := read("FNum")
	for i := 0; i < 8 && float64(i) < count; i++ {
		key := fmt.Sprintf("F%d", i)
		if v := read(key + "Ac"); v >= 0 && v < 30000 {
			rpm = append(rpm, int(math.Round(v)))
			limits = append(limits, int(math.Round(read(key+"Mx"))))
		}
	}
	return
}

func sensorValue(b []byte, typ string) float64 {
	switch {
	case len(b) == 4 && typ == "flt ":
		return float64(math.Float32frombits(binary.LittleEndian.Uint32(b)))
	case len(b) == 2 && typ == "sp78":
		return float64(int16(binary.BigEndian.Uint16(b))) / 256
	case len(b) == 2 && typ == "fpe2":
		return float64(binary.BigEndian.Uint16(b)) / 4
	case len(b) == 1 && typ == "ui8 ":
		return float64(b[0])
	}
	return -1
}

// ReadTemperatureC reads the battery temperature sensor (TB0T) in Celsius.
func ReadTemperatureC() (float64, bool) {
	raw, dtype, err := ReadSMCKey("TB0T")
	if err != nil || len(raw) < 4 || dtype != "flt " {
		return 0, false
	}
	bits := binary.LittleEndian.Uint32(raw[:4])
	val := float64(math.Float32frombits(bits))
	if math.IsNaN(val) || val < -20 || val > 120 {
		return 0, false
	}
	return val, true
}

func inspectSMCKeyConn(conn uint32, key string) SMCKeyMeta {
	meta := SMCKeyMeta{Key: key}
	code := fourCC(key)
	if code == 0 {
		meta.Error = "invalid key"
		return meta
	}
	infoIn := smcKeyData{
		Key:   code,
		Data8: kSMCGetKeyInfo,
	}
	infoOut, err := callSMC(conn, &infoIn)
	if err != nil {
		meta.Error = err.Error()
		return meta
	}
	meta.Size = int(infoOut.KeyInfo.DataSize)
	meta.Type = fromFourCC(infoOut.KeyInfo.DataType)
	meta.Attr = infoOut.KeyInfo.DataAttributes
	meta.Writable = (meta.Attr & 0x40) != 0

	if meta.Size > 0 && meta.Size <= 32 {
		readIn := smcKeyData{
			Key:   code,
			Data8: kSMCReadKey,
		}
		readIn.KeyInfo.DataSize = infoOut.KeyInfo.DataSize
		if readOut, rerr := callSMC(conn, &readIn); rerr == nil {
			meta.BytesHex = hex.EncodeToString(readOut.Bytes[:meta.Size])
		} else {
			meta.Error = rerr.Error()
		}
	}
	return meta
}

// InspectSMCKeys inspects a list of AppleSMC keys (requires root for protected keys).
func InspectSMCKeys(keys []string) []SMCKeyMeta {
	smcMu.Lock()
	defer smcMu.Unlock()

	conn, err := openSMC()
	if err != nil {
		out := make([]SMCKeyMeta, 0, len(keys))
		for _, k := range keys {
			out = append(out, SMCKeyMeta{Key: k, Error: err.Error()})
		}
		return out
	}
	defer ioServiceClose(conn)

	out := make([]SMCKeyMeta, 0, len(keys))
	for _, k := range keys {
		out = append(out, inspectSMCKeyConn(conn, k))
	}
	return out
}

// ProbeCapabilities inspects AppleSMC to determine which writable charge-limit
// and force-discharge keys are present on this Mac.
func ProbeCapabilities() SMCCapabilities {
	smcMu.Lock()
	defer smcMu.Unlock()

	conn, err := openSMC()
	if err != nil {
		return SMCCapabilities{}
	}
	defer ioServiceClose(conn)

	var caps SMCCapabilities
	for _, key := range []string{"CHLS", "CH0J", "CHTE", "CH0B", "BCLM"} {
		m := inspectSMCKeyConn(conn, key)
		if m.Error == "" && m.Size > 0 && m.Writable {
			caps.LimitBackend = key
			break
		}
	}
	for _, key := range []string{"CHIE", "CH0I"} {
		m := inspectSMCKeyConn(conn, key)
		if m.Error == "" && m.Size > 0 && m.Writable {
			caps.DischargeBackend = key
			break
		}
	}
	m := inspectSMCKeyConn(conn, "ACLC")
	caps.MagSafeLED = (m.Error == "" && m.Size == 1 && m.Writable)
	return caps
}

// ApplyMagSafeLED writes the target MagSafe LED state code to AppleSMC key ACLC.
func ApplyMagSafeLED(caps SMCCapabilities, code byte) error {
	if !caps.MagSafeLED {
		if code == MagSafeCodeSystem {
			return nil
		}
		return errors.New("MagSafe LED SMC key (ACLC) not supported")
	}
	smcMu.Lock()
	defer smcMu.Unlock()

	conn, err := openSMC()
	if err != nil {
		return err
	}
	defer ioServiceClose(conn)

	return writeSMCKeyConn(conn, "ACLC", []byte{code})
}

// ApplyChargeControl writes the appropriate AppleSMC keys for the desired mode.
func ApplyChargeControl(caps SMCCapabilities, mode string, limit, delta int, inhibit bool) error {
	smcMu.Lock()
	defer smcMu.Unlock()

	conn, err := openSMC()
	if err != nil {
		return err
	}
	defer ioServiceClose(conn)

	// 1. Handle force-discharge key first.
	wantDischarge := (mode == ModeForceDischarge)
	switch caps.DischargeBackend {
	case "CHIE":
		val := byte(0x00)
		if wantDischarge {
			val = 0x08
		}
		if err := writeSMCKeyConn(conn, "CHIE", []byte{val}); err != nil {
			return err
		}
	case "CH0I":
		val := byte(0x00)
		if wantDischarge {
			val = 0x01
		}
		if err := writeSMCKeyConn(conn, "CH0I", []byte{val}); err != nil {
			return err
		}
	default:
		if wantDischarge {
			return errors.New("no supported force-discharge SMC key (CHIE/CH0I)")
		}
	}

	// 2. Handle charge-limit / inhibit key.
	switch caps.LimitBackend {
	case "CHLS":
		m := inspectSMCKeyConn(conn, "CHLS")
		if mode == ModeNormal {
			if m.Size == 1 {
				return writeSMCKeyConn(conn, "CHLS", []byte{100})
			}
			return writeSMCKeyConn(conn, "CHLS", []byte{100, 0, 0})
		}
		if limit < 50 {
			limit = 50
		}
		if limit > 100 {
			limit = 100
		}
		if delta < 0 {
			delta = 0
		}
		if delta > 20 {
			delta = 20
		}
		if m.Size == 1 {
			return writeSMCKeyConn(conn, "CHLS", []byte{byte(limit)})
		}
		return writeSMCKeyConn(conn, "CHLS", []byte{byte(limit), byte(delta), byte(delta)})

	case "CH0J":
		val := byte(0x00)
		if mode != ModeNormal && inhibit {
			val = 0x01
		}
		return writeSMCKeyConn(conn, "CH0J", []byte{val})

	case "CHTE":
		if mode == ModeNormal || !inhibit {
			return writeSMCKeyConn(conn, "CHTE", []byte{0, 0, 0, 0})
		}
		return writeSMCKeyConn(conn, "CHTE", []byte{1, 0, 0, 0})

	case "CH0B":
		val := byte(0x00)
		if mode != ModeNormal && inhibit {
			val = 0x02
		}
		_ = writeSMCKeyConn(conn, "CH0B", []byte{val})
		return writeSMCKeyConn(conn, "CH0C", []byte{val})

	case "BCLM":
		if mode == ModeNormal {
			return writeSMCKeyConn(conn, "BCLM", []byte{100})
		}
		return writeSMCKeyConn(conn, "BCLM", []byte{byte(limit)})

	default:
		// On macOS 26.4+/27+, charge limits are handled via PowerUI while CHIE
		// handles force discharge above.
		return nil
	}
}
