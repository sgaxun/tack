import XCTest
@testable import Gesture

final class BluetoothDevicesTests: XCTestCase {
    func testNormalizeDeviceNameCollapsesWhitespaceAndNBSP() {
        XCTAssertEqual(
            BluetoothDevicesController.normalizeDeviceName("  OpenFit\u{00A0} by   Shokz  "),
            "openfit by shokz"
        )
        XCTAssertEqual(
            BluetoothDevicesController.normalizeDeviceName("HHKB\tBLE"),
            "hhkb ble"
        )
    }

    func testParseAccessoryPowerSourcesClassicHeadsetAndBLEDevices() {
        let descriptions: [[String: Any]] = [
            // Internal battery should be ignored
            [
                "Name": "InternalBattery-0",
                "Transport Type": "Internal",
                "Type": "InternalBattery",
                "Current Capacity": 80,
                "Max Capacity": 100,
                "Is Present": 1,
            ],
            // Classic BT headset with Part Identifier = Single
            [
                "Name": "OpenFit by Shokz",
                "Transport Type": "Bluetooth",
                "Part Identifier": "Single",
                "Current Capacity": 60,
                "Max Capacity": 100,
                "Is Charging": 0,
                "Is Present": 1,
            ],
            // BLE HID mouse omitting "Is Present"
            [
                "Name": "MX Anywhere 3S",
                "Transport Type": "Bluetooth LE",
                "Current Capacity": 60,
                "Max Capacity": 100,
            ],
            // BLE HID keyboard omitting "Is Present"
            [
                "Name": "HHKB BLE",
                "Transport Type": "Bluetooth LE",
                "Current Capacity": 50,
                "Max Capacity": 100,
            ],
            // Disconnected / absent entry should be ignored
            [
                "Name": "Ghost Device",
                "Transport Type": "Bluetooth",
                "Current Capacity": 99,
                "Max Capacity": 100,
                "Is Present": 0,
            ],
        ]

        let parsed = BluetoothDevicesController.parseAccessoryPowerSources(descriptions)

        XCTAssertEqual(
            parsed["openfit by shokz"],
            AccessoryPowerInfo(percent: 60, left: -1, right: -1, casePercent: -1, isCharging: false)
        )
        XCTAssertEqual(
            parsed["mx anywhere 3s"],
            AccessoryPowerInfo(percent: 60, left: -1, right: -1, casePercent: -1, isCharging: false)
        )
        XCTAssertEqual(
            parsed["hhkb ble"],
            AccessoryPowerInfo(percent: 50, left: -1, right: -1, casePercent: -1, isCharging: false)
        )
        XCTAssertNil(parsed["internalbattery-0"])
        XCTAssertNil(parsed["ghost device"])
    }

    func testParseAccessoryPowerSourcesAirPodsGroupAndCombinedParts() {
        let groupID = "AD014CA0-7720-423E-8931-CEED85CCE953"
        let descriptions: [[String: Any]] = [
            [
                "Name": "AirPods Pro充电盒",
                "Transport Type": "Bluetooth LE",
                "Group Identifier": groupID,
                "Part Identifier": "Case",
                "Current Capacity": 95,
                "Max Capacity": 100,
                "Is Charging": 1,
                "Is Present": 1,
            ],
            [
                "Name": "AirPods Pro",
                "Transport Type": "Bluetooth LE",
                "Group Identifier": groupID,
                "Part Identifier": "Combined",
                "Current Capacity": 88,
                "Max Capacity": 100,
                "Is Charging": 1,
                "Is Present": 1,
                "Combined Parts": [
                    [
                        "Part Identifier": "Left",
                        "Current Capacity": 88,
                        "Max Capacity": 100,
                        "Is Charging": 1,
                    ],
                    [
                        "Part Identifier": "Right",
                        "Current Capacity": 92,
                        "Max Capacity": 100,
                        "Is Charging": 0,
                    ],
                ],
            ],
        ]

        let parsed = BluetoothDevicesController.parseAccessoryPowerSources(descriptions)

        XCTAssertEqual(
            parsed["airpods pro"],
            AccessoryPowerInfo(percent: 88, left: 88, right: 92, casePercent: 95, isCharging: true)
        )
        XCTAssertNil(parsed["airpods pro充电盒"])
    }
}
