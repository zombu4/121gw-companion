// Our firmware of the BLE112 module (ble-module): its state and settings characteristics, the meter's answers for the
// module (key codes 0xB3, 0xBC, 0xBD; STATUS 120 and 125 of page Ld) and the checks of a module firmware file
// (companion module.py).
//
// The meter side is firmware F-1.51 built with BLE_BAUD_PROBE = 1 (ble/blewrite.s bb_speed, ble/commands.s 0xBD); the
// release build answers no 0xBD, and the app then offers neither a speed change nor a firmware install.

import Foundation

public struct ModuleError: LocalizedError, Equatable {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

public enum Module {
    public static let followCode: UInt8 = 0xBD          // does this meter follow the module's settings and write its firmware
    public static let dumpCode: UInt8 = 0xB3            // the module's flash to 0:BLE112.BIN (the backup)
    public static let writeCode: UInt8 = 0xBC           // pages 0..62 of the module from 0:BLEF.BIN
    public static let followMin = Version(1, 5, 1)      // the first meter firmware that knows 0xBD (older ones take it as a remote key)
    public static let backupName = "BLE112.BIN"
    public static let imageName = "BLEF.BIN"
    public static let statusDump = 120                  // low byte the read-out result, high byte the run counter (bd_runs)
    public static let statusWrite = 125                 // low byte the write result, high byte the pages (bw_page)
    public static let dumpDone = 1
    public static let writeDone: Set<Int> = [32, 34]    // written and read back equal; already equal
    public static let flashSize = 0x20000
    public static let page62 = 0x1F000, page63 = 0x1F800
    public static let recordSize = 36, slots = 56
    public static let mark: [UInt8] = [0x5A, 0xA5, 0xC3, 0x3C]
    public static let nameMax = 18
    public static let powerAuto: UInt8 = 0xFF
    public static let speeds = [19_200, 115_200]        // the settings byte is the index
    public static let attErrors: [Int: String] = [0x0D: "the settings have a wrong length", 0x80: "a value is out of its range"]

    public static let errorNames = [
        "waits that ran out", "radio program restarts", "radio task errors", "radio errors", "impossible frames",
        "wrong control frames", "wrong L2CAP frames", "framing errors from the meter", "bytes lost: buffer full",
        "bytes from the meter with no phone", "bytes for the meter dropped after 5 s", "failed settings writes",
    ]
    /// Bluetooth Core error codes (Vol 1 Part F) as the module reports the end of the last link (ble-module src/link.c).
    public static let endReasons: [Int: String] = [
        0: "none yet", 0x08: "connection timeout", 0x13: "ended by the phone or computer", 0x16: "ended by the module",
        0x1F: "radio fault", 0x28: "instant passed", 0x3E: "never connected",
    ]
    public static let dumpText: [Int: String] = [
        0: "never run", 1: "backup written", 2: "not a CC2540", 3: "debug locked", 4: "card error",
        5: "no answer from the module (are its debug wires fitted?)", 6: "refused (Bluetooth off or page Ld shown)",
        7: "unknown flash size", 8: "refused: a write marker (BLEF.RUN or BLEW.RUN) is on the card",
    ]
    public static let writeText: [Int: String] = [
        1: "done", 2: "not a CC2540", 3: "debug locked", 4: "card error", 5: "no answer", 6: "refused",
        14: "battery too low", 19: "erase failed", 20: "erase stopped", 21: "write failed", 22: "write stopped",
        24: "read back differs", 25: "not read back", 26: "flash busy", 27: "BLE112.BIN missing or wrong on the card",
        29: "page 63 of the file is not that of this module", 30: "a page read back differs",
        31: "BLEF.BIN missing or not 131072 bytes", 32: "written and read back equal", 34: "already equal",
        35: "the module is locked", 36: "page 63 refused", 37: "both write markers on the card", 38: "address check",
    ]
    public static let stoppedAfterErase = Set(19..<26).union([30])
    public static let recovery = "The write stopped after the module was erased, so its Bluetooth stays off.  The meter "
        + "repeats the write only when it starts from a reset: take the batteries out and put them back.  BLEF.BIN, "
        + "BLEF.RUN and BLE112.BIN must stay on the card (no BLEW.RUN).  If the module does not come back with the "
        + "written image, copy your backup onto the card with a card reader as BLEF.BIN, keep BLE112.BIN and BLEF.RUN there, and take the "
        + "batteries out and in again."
    public static let speedLost = "switch Bluetooth off and on at the meter (long PEAK twice): the meter then reads "
        + "the module's speed again"
    /// A refused settings write: what failed, and the module's two ATT error codes (ble-module src/att.c).
    public static func settingsRefused(_ why: String) -> String {
        "the module refused the settings (\(why)); its codes: "
            + attErrors.sorted { $0.key < $1.key }.map { String(format: "0x%02X ", $0.key) + $0.value }
            .joined(separator: ", ")
    }
    public static let notRun = "the meter did not run the step, or it restarted in between; read the module page again"

    public static func dumpResult(_ value: Int) -> String { dumpText[value & 0xFF] ?? "code \(value & 0xFF)" }
    public static func writeResult(_ value: Int) -> String { writeText[value & 0xFF] ?? "code \(value & 0xFF)" }

    // MARK: state and settings

    public struct Counter: Equatable, Sendable {
        public var name: String
        public var count: Int
        public init(name: String, count: Int) { self.name = name; self.count = count }
    }

    public struct State: Equatable, Sendable {
        public var reset: Int, end: Int
        public var endText: String
        public var power: Int
        public var rssi: Int?
        public var uartFault: Int
        public var speed: Int?
        public var counters: [Counter]
        public var version: String
    }

    /// The state characteristic (ble-module src/att.c load_state, format 2); ModuleError when it is not that.
    public static func parseState(_ b: [UInt8]) throws -> State {
        guard b.count >= 8, b[0] == 2, b.count >= 8 + 2 * Int(b[7]) + 6 else {
            throw ModuleError("the module state is not format 2 (\(b.count) bytes)")
        }
        let n = Int(b[7])
        let counters = (0..<n).map { i in
            Counter(name: i < errorNames.count ? errorNames[i] : "counter \(i)",
                    count: Int(b[8 + 2 * i]) | Int(b[9 + 2 * i]) << 8)
        }
        let end = Int(b[2])
        return State(reset: Int(b[1]), end: end, endText: endReasons[end] ?? String(format: "code 0x%02X", end),
                     power: Int(b[3]), rssi: b[4] == 0x80 ? nil : Int(b[4]) - 103, uartFault: Int(b[5]),
                     speed: Int(b[6]) < speeds.count ? speeds[Int(b[6])] : nil, counters: counters,
                     version: ascii(b[(8 + 2 * n)..<(8 + 2 * n + 6)]))
    }

    static func ascii<C: Collection>(_ b: C) -> String where C.Element == UInt8 {
        String(b.map { $0 < 0x80 ? Character(Unicode.Scalar($0)) : "\u{FFFD}" })
    }

    public struct Settings: Equatable, Sendable {
        public var power: Int?                          // 0..15, nil: auto
        public var speed: Int
        public var name: String
        public init(power: Int?, speed: Int, name: String) { self.power = power; self.speed = speed; self.name = name }
    }

    /// The name as bytes: 1 to nameMax printable ASCII characters; ModuleError otherwise.
    public static func checkName(_ name: String) throws -> [UInt8] {
        let b = Array(name.utf8)
        guard b.count >= 1, b.count <= nameMax, b.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else {
            throw ModuleError("the name must be 1 to \(nameMax) printable ASCII characters")
        }
        return b
    }

    /// The bytes written to the settings characteristic: power (0..15, nil: auto), speed index, name.
    public static func encodeSettings(power: Int?, speed: Int, name: String) throws -> [UInt8] {
        var p = powerAuto
        if let power {
            guard (0...15).contains(power) else { throw ModuleError("the transmit power must be 0 to 15 or auto") }
            p = UInt8(power)
        }
        guard let index = speeds.firstIndex(of: speed) else { throw ModuleError("the speed must be 19200 or 115200") }
        return [p, UInt8(index)] + (try checkName(name))
    }

    public static func decodeSettings(_ b: [UInt8]) throws -> Settings {
        guard b.count >= 3, b.count - 2 <= nameMax, Int(b[1]) < speeds.count, b[0] <= 15 || b[0] == powerAuto else {
            throw ModuleError("the module settings are not readable (\(b.count) bytes)")
        }
        return Settings(power: b[0] == powerAuto ? nil : Int(b[0]), speed: speeds[Int(b[1])], name: ascii(b[2...]))
    }

    // MARK: module firmware files

    /// 1 + speed index of a good settings record (ble-module src/flash.c record_good), 0 when it is not good.
    public static func recordGood(_ rec: [UInt8]) -> Int {
        guard rec.count == recordSize, rec[0] == 24, rec[1] == 1, Array(rec[32..<36]) == mark else { return 0 }
        guard Frames.crc16(rec[0..<28]) == UInt16(rec[28]) | UInt16(rec[29]) << 8 else { return 0 }
        guard rec[4] <= 15 || rec[4] == powerAuto, rec[5] <= 1, rec[6] >= 1, Int(rec[6]) <= nameMax else { return 0 }
        return Int(rec[5]) + 1
    }

    /// An image of our module firmware: the mark of the first record and a good settings record in page 62.
    public static func isOurImage(_ data: [UInt8]) -> Bool {
        guard data.count == flashSize, Array(data[(page62 + 32)..<(page62 + 36)]) == mark else { return false }
        return (0..<slots).contains { k in
            recordGood(Array(data[(page62 + k * recordSize)..<(page62 + (k + 1) * recordSize)])) != 0
        }
    }

    public enum InstallKind: Equatable, Sendable {
        case image                                       // our firmware
        case restore                                     // a backup of this module
    }

    /// The kind and the bytes to send when the meter is to write `data` over the module whose fresh read-out is
    /// `backup`; ModuleError with the reason otherwise.  The meter writes pages 0..62 only and refuses a file whose
    /// page 63 is not the module's (blewrite.s bwf_core, result 29).  Page 63 holds the module's own address and lock
    /// bits: an image of ours made by tools/mkimage.py leaves it 0xFF, so the backup's page 63 is put into the bytes
    /// sent; any other file must hold this module's page 63 already (a backup of its original or of an earlier
    /// firmware).
    public static func installCheck(_ data: [UInt8], backup: [UInt8]) throws -> (kind: InstallKind, send: [UInt8]) {
        guard data.count == flashSize else {
            throw ModuleError("the file has \(data.count) bytes; a module firmware file has \(flashSize)")
        }
        guard backup.count == flashSize else {
            throw ModuleError("the backup of this module has \(backup.count) bytes, not \(flashSize)")
        }
        let ours = isOurImage(data)
        if ours && data[page63...].allSatisfy({ $0 == 0xFF }) {
            return (.image, Array(data[..<page63]) + Array(backup[page63...]))
        }
        guard data[page63...] == backup[page63...] else {
            throw ModuleError("page 63 of the file is not that of this module (its address and lock bits): the meter "
                              + "would refuse it")
        }
        return (ours ? .image : .restore, data)
    }

    // MARK: run counter

    /// (run counter, result) of a STATUS 120 / 125 value.
    public static func statusParts(_ value: Int) -> (run: Int, result: Int) { ((value >> 8) & 0xFF, value & 0xFF) }

    /// True when the run counter of STATUS 120 moved on by exactly one.
    public static func ran(before: Int, after: Int) -> Bool {
        statusParts(after).run == (statusParts(before).run + 1) & 0xFF
    }
}
