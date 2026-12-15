package battery

import "testing"

func TestSensorValue(t *testing.T) {
	for _, tc := range []struct {
		typ  string
		raw  []byte
		want float64
	}{
		{"flt ", []byte{0, 0, 0, 0}, 0},
		{"flt ", []byte{0, 0, 0x60, 0x42}, 56},
		{"sp78", []byte{50, 128}, 50.5},
		{"fpe2", []byte{0x24, 0x20}, 2312},
		{"ui8 ", []byte{2}, 2},
		{"flt ", []byte{1}, -1},
		{"bad ", nil, -1},
	} {
		if got := sensorValue(tc.raw, tc.typ); got != tc.want {
			t.Errorf("%q %x: got %v, want %v", tc.typ, tc.raw, got, tc.want)
		}
	}
}

func TestReadBatteryPlistIOKit(t *testing.T) {
	out, err := readBatteryPlistIOKit()
	if err != nil {
		t.Fatalf("readBatteryPlistIOKit: %v", err)
	}
	info, err := ReadLiveInfo()
	if err != nil {
		t.Fatalf("ReadLiveInfo: %v", err)
	}
	if len(out) > 0 && !info.Present {
		t.Fatalf("expected Present=true when AppleSmartBattery plist is non-empty")
	}
	if info.Present && (info.Percent < 0 || info.Percent > 100 || info.VoltageMV <= 0) {
		t.Fatalf("unexpected battery info: %+v", info)
	}
}

func TestIsBatteryInstalled(t *testing.T) {
	if isBatteryInstalled(map[string]any{"BatteryInstalled": false}) {
		t.Fatal("expected BatteryInstalled=false to return false")
	}
	if !isBatteryInstalled(map[string]any{"BatteryInstalled": true}) {
		t.Fatal("expected BatteryInstalled=true to return true")
	}
	if !isBatteryInstalled(map[string]any{"CurrentCapacity": 80}) {
		t.Fatal("expected missing BatteryInstalled to default to true")
	}
}
