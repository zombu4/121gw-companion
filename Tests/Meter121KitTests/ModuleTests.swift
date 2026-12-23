import XCTest
@testable import Meter121Kit

/// Our BLE112 module firmware's settings, its file checks and the meter's FB answer to key code 0xBD; the same cases
/// as the companion's tests/test_module_page.py (Settings, Files, FollowFrame).

/// A settings record as ble-module src/flash.c set_store writes it.
private func settingsRecord(_ number: Int, _ baud: UInt8, power: UInt8 = 15, name: String = "121GW", torn: Bool = false) -> [UInt8] {
    let raw = Array(name.utf8)
    var r: [UInt8] = [24, 1, UInt8(number & 0xFF), UInt8(number >> 8), power, baud, UInt8(raw.count)]
    r += raw + [UInt8](repeating: 0, count: 18 - raw.count) + [0, 0, 0]
    let c = Frames.crc16(r) ^ (torn ? 0x0101 : 0)
    return r + [UInt8(c & 0xFF), UInt8(c >> 8), 0, 0] + Module.mark
}

private func image(_ records: [(Int, [UInt8])] = [], p63: UInt8 = 0xFF) -> [UInt8] {
    var f = [UInt8](repeating: 0, count: Module.page62)
        + [UInt8](repeating: 0xFF, count: Module.flashSize - Module.page62)
    for (slot, rec) in records {
        f.replaceSubrange((Module.page62 + slot * Module.recordSize)..<(Module.page62 + (slot + 1) * Module.recordSize), with: rec)
    }
    f.replaceSubrange(Module.page63..., with: [UInt8](repeating: p63, count: Module.flashSize - Module.page63))
    return f
}

final class ModuleSettingsTests: XCTestCase {
    func testCRCCheckValue() {
        XCTAssertEqual(Frames.crc16(Array("123456789".utf8)), 0x29B1)
    }

    func testEncodeDecode() throws {
        XCTAssertEqual(try Module.encodeSettings(power: 15, speed: 115_200, name: "121GW"), [15, 1] + Array("121GW".utf8))
        XCTAssertEqual(try Module.encodeSettings(power: nil, speed: 19_200, name: "A"), [0xFF, 0] + Array("A".utf8))
        XCTAssertEqual(try Module.decodeSettings([0xFF, 1] + Array("Bench".utf8)),
                       Module.Settings(power: nil, speed: 115_200, name: "Bench"))
    }

    func testRefusedValues() {
        let bad: [(Int?, Int, String)] = [(16, 19_200, "x"), (3, 57_600, "x"), (3, 19_200, ""),
                                          (3, 19_200, String(repeating: "x", count: 19)), (3, 19_200, "caf\u{e9}"),
                                          (3, 19_200, "a\nb")]
        for (power, speed, name) in bad {
            XCTAssertThrowsError(try Module.encodeSettings(power: power, speed: speed, name: name), "\(power ?? -1) \(speed) \(name)") {
                XCTAssertTrue($0 is ModuleError)
            }
        }
        for raw: [UInt8] in [[], [3, 2, 0x78], [16, 0, 0x78], [3, 0]] {
            XCTAssertThrowsError(try Module.decodeSettings(raw))
        }
    }

    func testRefusedSettingsText() {
        XCTAssertEqual(Module.settingsRefused("write failed"),
                       "the module refused the settings (write failed); its codes: 0x0D the settings have a wrong length, "
                       + "0x80 a value is out of its range")
    }

    func testState() throws {
        let raw: [UInt8] = [2, 1, 0x13, 15, 103 - 60, 0, 1, 12, 5, 0] + [UInt8](repeating: 0, count: 22) + Array("M-1.00".utf8)
        let s = try Module.parseState(raw)
        XCTAssertEqual(s.speed, 115_200)
        XCTAssertEqual(s.rssi, -60)
        XCTAssertEqual(s.endText, "ended by the phone or computer")
        XCTAssertEqual(s.version, "M-1.00")
        XCTAssertEqual(s.counters[0], Module.Counter(name: "waits that ran out", count: 5))
        XCTAssertNil(try Module.parseState([2, 0, 0, 15, 0x80, 0, 0, 0] + Array("M-1.00".utf8)).rssi)
        XCTAssertThrowsError(try Module.parseState([1, 0, 0, 0, 0, 0, 0, 0]))
    }
}

final class ModuleFilesTests: XCTestCase {
    func testRecords() {
        XCTAssertEqual(Module.recordGood(settingsRecord(1, 0)), 1)
        XCTAssertEqual(Module.recordGood(settingsRecord(1, 1)), 2)
        XCTAssertEqual(Module.recordGood(settingsRecord(1, 1, torn: true)), 0)
        XCTAssertEqual(Module.recordGood(settingsRecord(1, 1, power: 16)), 0)
    }

    func testOurImage() {
        XCTAssertTrue(Module.isOurImage(image([(0, settingsRecord(1, 1))])))
        XCTAssertTrue(Module.isOurImage(image([(0, settingsRecord(1, 0, torn: true)), (1, settingsRecord(2, 1))])))
        XCTAssertFalse(Module.isOurImage(image([(0, settingsRecord(1, 0, torn: true))])))
        XCTAssertFalse(Module.isOurImage(image()))
    }

    func testInstallCheck() throws {
        let backup = image(p63: 0x5A)                            // the module's page 63: address and lock bits
        let ours = image([(0, settingsRecord(1, 1))])                    // tools/mkimage.py leaves page 63 0xFF
        let made = try Module.installCheck(ours, backup: backup)
        XCTAssertEqual(made.kind, Module.InstallKind.image)
        XCTAssertEqual(made.send[..<Module.page63], ours[..<Module.page63])
        XCTAssertEqual(made.send[Module.page63...], backup[Module.page63...])
        let restore = try Module.installCheck(backup, backup: backup)
        XCTAssertEqual(restore.kind, .restore)
        XCTAssertEqual(restore.send, backup)
        XCTAssertThrowsError(try Module.installCheck(image(p63: 0x33), backup: backup))      // a backup of another module
        XCTAssertThrowsError(try Module.installCheck(Array(ours.dropLast()), backup: backup))
        XCTAssertThrowsError(try Module.installCheck(ours, backup: Array(backup[..<100])))
    }

    func testRan() {
        XCTAssertTrue(Module.ran(before: 0x0305, after: 0x0401))
        XCTAssertTrue(Module.ran(before: 0xFF05, after: 0x0001))
        XCTAssertFalse(Module.ran(before: 0x0305, after: 0x0301))
        XCTAssertFalse(Module.ran(before: 0x0305, after: 0x0501))
    }
}

final class FollowFrameTests: XCTestCase {
    func testFB() {
        let r = Reassembler()
        XCTAssertEqual(r.feed([0x01, 0xFB, 0x01, 0xFA, 0x02] as [UInt8]).map(\.kind), [.follow])
    }

    func testFBCut() {
        let r = Reassembler()
        XCTAssertEqual(r.feed([0xFB] as [UInt8]), [])
        XCTAssertEqual(r.feed([0x01, 0xFA] as [UInt8]).map(\.kind), [.follow])
    }

    func testFBWrong() {
        let r = Reassembler()
        XCTAssertEqual(r.feed([0xFB, 0x02, 0xF9, 0xFB, 0x01, 0xFB] as [UInt8]).map(\.kind), [])
    }
}
