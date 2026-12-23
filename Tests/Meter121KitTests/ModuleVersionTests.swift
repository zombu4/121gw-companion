import XCTest
@testable import Meter121Kit

/// Our BLE112 module firmware's version, read from the end of its state (ble-module src/att.c load_state); the same
/// cases as the companion's tests/test_module_version.py.
final class ModuleVersionTests: XCTestCase {
    let counters = [UInt8](repeating: 0, count: 2 * 12)

    func testFormat2() {
        XCTAssertEqual(BluetoothModule.moduleVersion([2, 0, 0x13, 15, 0x18, 0, 1, 12] + counters + Array("M-1.00".utf8)), "M-1.00")
    }

    func testFormat1HasNone() {
        XCTAssertEqual(BluetoothModule.moduleVersion([1, 0, 0x13, 15, 0x18, 0, 1, 12] + counters), "")
    }

    func testShortOrUnknown() {
        XCTAssertNil(BluetoothModule.moduleVersion([]))
        XCTAssertNil(BluetoothModule.moduleVersion([2, 0, 0, 0, 0, 0, 1, 12] + counters + Array("M-1".utf8)))
        XCTAssertNil(BluetoothModule.moduleVersion([3] + [UInt8](repeating: 0, count: 40)))
    }

    func testShownOnlyForOurModule() {
        XCTAssertEqual(BluetoothModule.own.text(version: "M-1.00"), "BLE112 (old revision) with our module firmware, M-1.00")
        XCTAssertEqual(BluetoothModule.own.text(version: ""), "BLE112 (old revision) with our module firmware, before M-1.00")
        XCTAssertEqual(BluetoothModule.own.text(version: nil), BluetoothModule.own.text)
        XCTAssertEqual(BluetoothModule.old.text(version: "M-1.00"), BluetoothModule.old.text)
    }
}
