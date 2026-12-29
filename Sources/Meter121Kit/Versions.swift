// Versions of the meter's firmware and bootloader, and which features each brings (companion app.py *_MIN_VERSION,
// releases.py).  The meter shows its firmware as F-A.BC (release tag vA.B.C) and the two-part bootloader as B-A.BC
// (tag bl-vA.B.C); "EEV" is EEVblog's original bootloader.

import Foundation

public struct Version: Comparable, Hashable, Sendable, CustomStringConvertible {
    public var a: Int, b: Int, c: Int
    public init(_ a: Int, _ b: Int, _ c: Int) { self.a = a; self.b = b; self.c = c }

    public static func < (l: Version, r: Version) -> Bool { (l.a, l.b, l.c) < (r.a, r.b, r.c) }
    public var description: String { "\(a).\(b).\(c)" }

    /// (A, B, C) from "F-A.BC" (firmware) or "B-A.BC" (bootloader).
    public init?(meterText text: String?, prefix: Character = "F") {
        guard let t = text, t.count == 6 else { return nil }
        let ch = Array(t)
        guard ch[0] == prefix, ch[1] == "-", ch[3] == ".",
              let a = ch[2].wholeNumberValue, let b = ch[4].wholeNumberValue, let c = ch[5].wholeNumberValue
        else { return nil }
        self.init(a, b, c)
    }

    /// From a release tag "vA.B.C" / "bl-vA.B.C" / "companion-vA.B.C".
    public init?(tag: String, prefix: String) {
        guard tag.hasPrefix(prefix) else { return nil }
        let parts = tag.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]) else { return nil }
        if prefix != "companion-v" && (a > 9 || b > 9 || c > 9 || parts.contains { $0.count != 1 }) { return nil }
        self.init(a, b, c)
    }

    public var firmwareText: String { "F-\(a).\(b)\(c)" }
    public var bootloaderText: String { "B-\(a).\(b)\(c)" }

    /// The version word of an update START: it becomes the bootloader mark the firmware reports (B-A.BC).
    public var markWord: Int { a << 16 | b << 8 | c }

    /// The version for the bootloader mark from "B-A.BC" (ASCII digits only); nil for anything else and for B-0.00,
    /// which as a mark makes the meter report B-0.00 (2026-12-13).
    public static func bootloaderMark(_ text: String?) -> Version? {
        guard let t = text, t.unicodeScalars.allSatisfy({ $0.isASCII }),
              let v = Version(meterText: t, prefix: "B"), v != Version(0, 0, 0) else { return nil }
        return v
    }
}

/// What the connected firmware can do, by the first version that brought it.
public enum Feature: CaseIterable, Sendable {
    case bootloaderVersion   // F-1.03: key code 0x92, answer F7
    case extendedDiagnosis   // F-1.15: key codes 0x93..0x95, STATUS 40..48
    case hunt                // F-1.16: setting 0x020 bit 4 (HUnt)
    case clockMeasurement    // F-1.17: key code 0x96, frame FA, STATUS 49..55
    case leaveLd             // F-1.17: page Ld request LEAVE
    case careful             // F-1.19: key codes 0x97 / 0x98, LIST max, CHUNK len
    case quiet               // F-1.24: buzzer value qUiEt
    case linkAdapt           // F-1.25: reading rate, settings in pages
    case heartbeat           // F-1.26: 0xFE / 0xFD watch
    case link2               // F-1.31: link 2 blocks (key codes 0xA8, 0xAA..0xB2)
    case packed              // F-1.32: READZ and packed page Ld transfers
    case userContinuity      // F-1.33: continuity codes 16 / 17, settings 0x02D and 0x02F
    case meterAPI            // F-1.33: WHERE 0x1B, SHOW 0x1C, settings GET / PUT on every screen (ble/bfapi.s)
    case readStall           // F-1.39: STATUS 56, card read stalls ended with CMD12 (sd/diskio.s)
    case clamp               // F-1.35: setting 0x020 bits 7..5 (CLP), clamp code in status byte 13 (issue 39)
    case clockTest           // F-1.55: the clock test 0x1D / 0x1E (rtc/clktest.s, IMP-77, issue 52)

    public var since: Version {
        switch self {
        case .bootloaderVersion: Version(1, 0, 3)
        case .extendedDiagnosis: Version(1, 1, 5)
        case .hunt: Version(1, 1, 6)
        case .clockMeasurement, .leaveLd: Version(1, 1, 7)
        case .careful: Version(1, 1, 9)
        case .quiet: Version(1, 2, 4)
        case .linkAdapt: Version(1, 2, 5)
        case .heartbeat: Version(1, 2, 6)
        case .link2: Version(1, 3, 1)
        case .packed: Version(1, 3, 2)
        case .userContinuity, .meterAPI: Version(1, 3, 3)
        case .clamp: Version(1, 3, 5)
        case .readStall: Version(1, 3, 9)
        case .clockTest: Version(1, 5, 5)
        }
    }
}

public extension Version {
    func has(_ f: Feature) -> Bool { self >= f.since }
    /// B-1.15: packed transfers in the two-part bootloader's update mode.
    static let packedBootloader = Version(1, 1, 5)
}

/// The old Bluegiga BLE112 module negotiates only the minimum ATT MTU (the BGM220S: 247).
public let carefulMTU = 23

/// The Bluetooth module of a connection.
public enum BluetoothModule: Equatable, Sendable {
    case new                 // BGM220S of the new meter revision
    case old                 // BLE112 of the old revision with its original firmware: careful mode, link 2
    case own                 // BLE112 of the old revision with our own firmware: fast, never careful mode or link 2

    /// Only our own firmware of the BLE112 has this service.
    public static let ownService = "a1210001-5f2e-4b0a-9d61-7c3a86e2f410"
    /// Its state: format, causes, counters, from format 2 the version (ble-module src/att.c load_state).
    public static let ownState = "a1210002-5f2e-4b0a-9d61-7c3a86e2f410"
    /// Its settings: transmit power, speed, name (ble-module src/att.c H_SETTINGS).
    public static let ownSettings = "a1210003-5f2e-4b0a-9d61-7c3a86e2f410"

    /// The version "M-x.yz" at the end of our module's state (format 2), "" for a module firmware from before the
    /// version numbers (format 1), nil when the state cannot be read (as the companion's link.module_version).
    public static func moduleVersion(_ state: [UInt8]) -> String? {
        guard let format = state.first else { return nil }
        if format == 1 { return "" }
        guard format == 2, state.count >= 8 else { return nil }
        let at = 8 + 2 * Int(state[7])
        guard state.count >= at + 6 else { return nil }
        let text = String(decoding: state[at..<at + 6], as: UTF8.self)
        return text.hasPrefix("M-") ? text : nil
    }

    /// The module with our firmware's version, as shown: "…, M-1.00"; "…, before M-1.00" for format 1.
    public func text(version: String?) -> String {
        guard self == .own, let version else { return text }
        return text + (version.isEmpty ? ", before M-1.00" : ", " + version)
    }

    public var text: String {
        switch self {
        case .new: "BGM220S (new revision)"
        case .old: "BLE112 (old revision)"
        case .own: "BLE112 (old revision) with our module firmware"
        }
    }

    /// nil: the Bluetooth stack gave no MTU.
    public init?(mtu: Int?, own: Bool) {
        if own { self = .own; return }
        guard let mtu else { return nil }
        self = mtu == carefulMTU ? .old : .new
    }

    /// Bytes of an answer that are here when the next card piece is asked for with our module (Card.chunksAhead): an MTU
    /// over 23 is offered by our module only at 115200 and only with the hold of a request until the meter is quiet
    /// (ble-module src/att.c, src/uart.c), so the next piece goes at the first bytes; else at Card.aheadBytes.
    public static func aheadBytes(mtu: Int?) -> Int {
        (mtu ?? 0) > carefulMTU ? Card.aheadHeld : Card.aheadBytes
    }

    /// The bytes of a packet for writes of at most `size` bytes each.
    public static func pieces(_ data: [UInt8], of size: Int) -> [[UInt8]] {
        stride(from: 0, to: data.count, by: size).map { Array(data[$0..<min($0 + size, data.count)]) }
    }
}
