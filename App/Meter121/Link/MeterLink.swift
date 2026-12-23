// Bluetooth LE link to a 121GW: scan, connect, receive frames, send bytes, reconnect (companion link.py).
//
// The meter's Bluetooth module carries the USART2 byte stream on one characteristic: notifications bring the meter's
// bytes, writes (with response) deliver bytes to it.  Everything here runs on the main queue (the data rate is at most
// a few thousand bytes a second), so the controller reads and calls it without locks.
//
// Our own firmware of the old module (BluetoothModule.own, known by a service only it has) loses no write, so packets go
// to it in writes without response; only the last piece is confirmed, and none with confirm: false.  Its own service's
// state and settings are read and written (with response) one request at a time: readOwn, writeOwn.
//
// States: idle, scanning, connecting, connected, lost (the meter went away, e.g. auto power-off; the link searches again
// by itself while `want` is set).  The meter accepts one connection at a time: no other Bluetooth app may hold it.

import Combine
import CoreBluetooth
import Foundation
import Meter121Kit

enum LinkState: String {
    case idle, scanning, connecting, connected, lost
}

struct FoundMeter: Identifiable, Equatable {
    let id: UUID
    let name: String
    var rssi: Int
}

struct LinkStatistics {
    var notifications = 0
    var sizes = [0, 0, 0, 0]                   // 1..20, 21..64, 65..244, larger
    var gaps: [Double] = []                    // seconds between notifications of one connection (last 4000)
    var writes = 0
    var writeErrors = 0
    var lastWriteError: (Date, String)?
    var writeTimes: [Double] = []
    var rssi: [(Int, Int?)] = []               // (connection number, dBm) at discovery
    var connections = 0
    var mtu: Int?
    var ownModule = false                      // the last connection's module has BluetoothModule.ownService
    var moduleVersion: String?                 // our module's version (BluetoothModule.moduleVersion), nil: not read
    var disconnects: [(Date, Bool, String)] = []
    var disconnectCount = 0

    static let keep = 4000

    static func percentile(_ v: [Double], _ q: Double) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        return s[min(s.count - 1, max(0, Int((q * Double(s.count)).rounded(.up)) - 1))]
    }
}

enum LinkError: LocalizedError {
    case notConnected, writeFailed(String), timeout, cancelled, own(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: "not connected to a meter"
        case let .writeFailed(why): "write failed: \(why)"
        case .timeout: "the write was not confirmed in time"
        case .cancelled: "the write was cancelled (the connection went away)"
        case let .own(why): why
        }
    }
}

@MainActor
final class MeterLink: NSObject, ObservableObject {
    static let service = CBUUID(string: "0bd51666-e7cb-469b-8e4d-2742f1ba77cc")
    static let characteristic = CBUUID(string: "e7add780-b042-4876-aae1-112855353cc1")
    static let ownService = CBUUID(string: BluetoothModule.ownService)
    static let ownState = CBUUID(string: BluetoothModule.ownState)
    static let ownSettings = CBUUID(string: BluetoothModule.ownSettings)
    static let scanSeconds = 6.0
    static let writeWait = 5.0
    static let retrySeconds = 3.0
    static let quickRetry = 0.5
    static let l2IdleFlush = 0.5
    static let notFound = "no 121GW found: meter on, Bluetooth on (long PEAK), other Bluetooth apps closed?"

    @Published private(set) var state: LinkState = .idle
    @Published private(set) var detail = ""
    @Published private(set) var found: [FoundMeter] = []
    @Published private(set) var deviceName: String?
    @Published private(set) var bluetoothState: CBManagerState = .unknown

    /// Every checked frame, with the time it was received (link 2 readings: the time the meter took them).
    var onFrame: ((Frame, Date) -> Void)?
    var onState: ((LinkState, String) -> Void)?

    private(set) var want = false
    var address: UUID?                                    // the meter chosen; nil = the first one heard
    var quickRetryWanted = false                          // while waiting for the bootloader's update mode
    private(set) var deviceID: UUID?
    private(set) var lastWrite = Date.distantPast
    private(set) var rxBytes = 0
    /// Status frames of this connection that came plain (not in link 2 blocks): the meter's link 2 is off while they
    /// come (MeterController.link2Request, P7).
    private(set) var plainStatus = 0
    var stats = LinkStatistics()

    private(set) var reassembler = Reassembler()
    private(set) var link2 = Link2Decoder()
    /// True while the bytes pass the decoder: at every connection (the meter keeps link 2 over a Bluetooth disconnect,
    /// firmware IMP-62) until the controller sees a plain answer to the version question, and again once it switches
    /// link 2 on.
    var link2Expected = false {
        didSet {
            l2Snapshot.update { $0.expected = link2Expected }
            if link2Expected != oldValue {                  // E1h: a switch ends a partial-block watch
                l2Part?.cancel()
                l2Part = nil
                link2.clearPartStale()
            }
        }
    }
    private var l2Idle: Task<Void, Never>?
    private var l2Part: Task<Void, Never>?                  // E1h: marks a partial block stale after Link2Block.quiet
    private var lastNotification: Date?
    /// E1h: what the card client (off the main actor) reads: decoder in, damaged blocks (lost + partial), last
    /// notification on monoNow().
    nonisolated let l2Snapshot = Locked((expected: false, damaged: 0, lastRx: 0.0))

    /// E1h: (damaged link 2 blocks so far, last notification time) for CardClient.damage; 0 damaged while the decoder
    /// is out (the bytes come plain, nothing is counted).
    nonisolated func l2Damage() -> (Int, Double) {
        let s = l2Snapshot.value
        return (s.expected ? s.damaged : 0, s.lastRx)
    }

    private func l2SnapshotCount() {
        let st = link2.stats
        l2Snapshot.update { $0.damaged = st.lost + st.partial }
    }

    /// rxBytes for Card.chunksAhead, which runs off the main actor.
    nonisolated let received = Locked(0)

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var dataChar: CBCharacteristic?
    private var ownChars: [CBUUID: CBCharacteristic] = [:]     // state and settings of our module's own service
    private struct OwnRequest {
        let uuid: CBUUID
        let write: Bool
        let done: CheckedContinuation<[UInt8], Error>
    }
    private var ownRequest: OwnRequest?
    private var ownTimer: Task<Void, Never>?
    private var scanTimer: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var lostOnce = false
    private var misses = 0

    // one packet at a time, bounded by writeWait: `fast` pieces without response, then `last` with response
    private struct PendingWrite {
        var fast: [Data]
        let last: Data?
        let started: Date
        let done: CheckedContinuation<Void, Error>
    }
    private var writeQueue: [([UInt8], Bool, CheckedContinuation<Void, Error>)] = []
    private var inFlight: PendingWrite?
    private var writeTimer: Task<Void, Never>?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: true])
    }

    var mtu: Int? { stats.mtu }
    /// The Bluetooth module of this connection; nil when the phone gave no MTU.
    var module: BluetoothModule? { BluetoothModule(mtu: stats.mtu, own: stats.ownModule) }
    /// Our own module firmware, whose data characteristic takes writes without response.
    var fastWrite: Bool { stats.ownModule && dataChar?.properties.contains(.writeWithoutResponse) == true }

    // MARK: interface

    func connect(_ id: UUID? = nil) {
        address = id
        want = true
        endConnection()
        start()
    }

    func disconnect() {
        let was = state
        want = false
        endConnection()
        if was == .connected { recordDisconnect("disconnected by the user", user: true) }
        set(.idle)
    }

    /// Write bytes to the meter; throws when not connected, when the write fails or is not confirmed.  confirm: false
    /// (only with fastWrite, else as true): returns when the phone has taken the bytes.
    func send(_ bytes: [UInt8], confirm: Bool = true) async throws {
        guard state == .connected, peripheral != nil, dataChar != nil else { throw LinkError.notConnected }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            writeQueue.append((bytes, confirm, c))
            pumpWrites()
        }
    }

    func damaged() -> [(Int, [UInt8])] { reassembler.damaged() }

    /// Read a characteristic of our module firmware's own service (ownState, ownSettings).
    func readOwn(_ uuid: CBUUID) async throws -> [UInt8] { try await ownCall(uuid, nil) }

    /// Write a characteristic of our module's own service with response; the module answers an ATT error for a value
    /// it refuses, which is thrown with its code.
    func writeOwn(_ uuid: CBUUID, _ bytes: [UInt8]) async throws { _ = try await ownCall(uuid, bytes) }

    private func ownCall(_ uuid: CBUUID, _ bytes: [UInt8]?) async throws -> [UInt8] {
        guard state == .connected else { throw LinkError.notConnected }
        guard stats.ownModule else { throw LinkError.own("the module has no service of our module firmware") }
        let end = Date().addingTimeInterval(Self.writeWait)
        while (ownChars[uuid] == nil || ownRequest != nil) && state == .connected && Date() < end {
            try? await Task.sleep(nanoseconds: 50_000_000)    // discovered shortly after the connection
        }
        guard state == .connected, let p = peripheral else { throw LinkError.notConnected }
        guard let c = ownChars[uuid] else { throw LinkError.own("the module's characteristic was not found") }
        guard ownRequest == nil else { throw LinkError.own("another request to the module is still running") }
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<[UInt8], Error>) in
            ownRequest = OwnRequest(uuid: uuid, write: bytes != nil, done: done)
            ownTimer = after(Self.writeWait) { [weak self] in
                guard let self else { return }
                self.finishOwn(.failure(LinkError.timeout))
                // a late answer would complete the next request, so the connection is ended
                if let p = self.peripheral { self.central.cancelPeripheralConnection(p) }
            }
            if let bytes { p.writeValue(Data(bytes), for: c, type: .withResponse) } else { p.readValue(for: c) }
        }
    }

    private func finishOwn(_ result: Result<[UInt8], Error>) {
        ownTimer?.cancel()
        ownTimer = nil
        guard let r = ownRequest else { return }
        ownRequest = nil
        r.done.resume(with: result)
    }

    private static func ownFailure(_ what: String, _ e: Error) -> LinkError {
        let n = e as NSError
        guard n.domain == CBATTErrorDomain else { return .own("\(what) failed: \(e.localizedDescription)") }
        let why = Module.attErrors[n.code] ?? e.localizedDescription
        return .own("\(what) failed: \(why) (ATT error \(String(format: "0x%02X", n.code)))")
    }

    /// Search without connecting (the meter chooser): fills `found` for scanSeconds; started when Bluetooth is on.
    @Published private(set) var browsing = false
    private var browseWanted = false

    func browse() {
        guard state == .idle else { return }
        found = []
        browsing = true
        guard central.state == .poweredOn else {
            browseWanted = true                            // centralManagerDidUpdateState starts it
            return
        }
        browseWanted = false
        central.scanForPeripherals(withServices: [Self.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scanTimer?.cancel()
        scanTimer = after(Self.scanSeconds) { [weak self] in
            guard let self else { return }
            self.browsing = false
            guard self.state == .idle, self.central.isScanning else { return }
            self.central.stopScan()
        }
    }

    // MARK: connection

    private func set(_ s: LinkState, _ d: String = "") {
        state = s
        detail = d
        onState?(s, d)
    }

    private func start() {
        guard want else { return }
        guard central.state == .poweredOn else {
            set(lostOnce ? .lost : .scanning, bluetoothText(central.state))
            return                                         // centralManagerDidUpdateState starts again
        }
        set(.scanning, "looking for the meter" + (lostOnce ? " again" : ""))
        found = []
        central.scanForPeripherals(withServices: [Self.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scanTimer = after(Self.scanSeconds) { [weak self] in self?.scanTimedOut() }
    }

    private func scanTimedOut() {
        guard want, state == .scanning || state == .lost, peripheral == nil else { return }
        central.stopScan()
        misses += 1
        let text = quickRetryWanted ? "the meter is restarting into its update mode; looking for it" : Self.notFound
        set(lostOnce ? .lost : .scanning, text)
        schedule { [weak self] in self?.start() }
    }

    private func schedule(_ f: @escaping @MainActor @Sendable () -> Void) {
        retry?.cancel()
        retry = after(quickRetryWanted ? Self.quickRetry : Self.retrySeconds, f)
    }

    /// Run `f` on the main actor after `seconds`, unless the returned task is cancelled first.
    private func after(_ seconds: Double, _ f: @escaping @MainActor @Sendable () -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { f() }
        }
    }

    /// Unsubscribe, then cancel the connection, so no half-open connection keeps the meter from advertising.
    private func endConnection() {
        scanTimer?.cancel()
        retry?.cancel()
        if central.isScanning { central.stopScan() }
        if let p = peripheral {
            if let c = dataChar, p.state == .connected { p.setNotifyValue(false, for: c) }
            central.cancelPeripheralConnection(p)
        }
        peripheral = nil
        dataChar = nil
        ownChars = [:]
        failWrites(LinkError.cancelled)
    }

    private func recordDisconnect(_ why: String, user: Bool) {
        stats.disconnectCount += 1
        stats.disconnects.append((Date(), user, why))
        if stats.disconnects.count > 50 { stats.disconnects.removeFirst() }
        lastNotification = nil
    }

    private func bluetoothText(_ s: CBManagerState) -> String {
        switch s {
        case .poweredOff: "Bluetooth of the phone is off (searching again when it is on)"
        case .unauthorized: "this app may not use Bluetooth: allow it in Settings > Privacy > Bluetooth"
        case .unsupported: "this device has no Bluetooth LE"
        default: "waiting for Bluetooth"
        }
    }

    // MARK: receive

    private func received(_ chunk: [UInt8], at t: Date) {
        stats.notifications += 1
        let n = chunk.count
        l2Snapshot.update { $0.lastRx = monoNow() }        // first (E1h): before the decoder can count a loss
        l2Part?.cancel()
        l2Part = nil
        stats.sizes[n <= 20 ? 0 : n <= 64 ? 1 : n <= 244 ? 2 : 3] += 1
        if let last = lastNotification {
            stats.gaps.append(t.timeIntervalSince(last))
            if stats.gaps.count > LinkStatistics.keep { stats.gaps.removeFirst(stats.gaps.count - LinkStatistics.keep) }
        }
        lastNotification = t
        rxBytes += n
        received.value = rxBytes
        l2Idle?.cancel()
        l2Idle = nil
        guard link2Expected else {
            deliver(chunk, t)
            return
        }
        let (plain, readings) = link2.feed(chunk)
        l2SnapshotCount()
        for (frame, age) in readings { onFrame?(Frame(.status, frame), t.addingTimeInterval(-age)) }
        deliver(plain, t)
        if !link2.locked && !link2.buffer.isEmpty {
            let id = ObjectIdentifier(link2)
            l2Idle = after(Self.l2IdleFlush) { [weak self] in
                guard let self, ObjectIdentifier(self.link2) == id else { return }
                self.deliver(self.link2.flush(), Date())
            }
        } else if link2.locked && !link2.buffer.isEmpty && !link2.partStale {
            let watched = link2                             // E1h: compared by identity, not by address
            l2Part = after(Link2Block.quiet) { [weak self] in
                guard let self, self.link2 === watched, self.link2Expected else { return }
                self.l2Part = nil
                watched.markPartial()
                self.l2SnapshotCount()
            }
        }
    }

    private func deliver(_ plain: [UInt8], _ t: Date) {
        guard !plain.isEmpty else { return }
        for f in reassembler.feed(plain) {
            if f.kind == .status { plainStatus += 1 }
            onFrame?(f, t)
        }
    }

    // MARK: writes

    private func pumpWrites() {
        guard inFlight == nil, !writeQueue.isEmpty else { return }
        guard let p = peripheral, let c = dataChar, state == .connected else {
            failWrites(LinkError.notConnected)
            return
        }
        let (bytes, confirm, cont) = writeQueue.removeFirst()
        var fast: [Data] = [], last: Data? = Data(bytes)
        if fastWrite {
            fast = BluetoothModule.pieces(bytes, of: max(20, p.maximumWriteValueLength(for: .withoutResponse))).map { Data($0) }
            last = confirm ? fast.popLast() : nil
        }
        inFlight = PendingWrite(fast: fast, last: last, started: Date(), done: cont)
        lastWrite = Date()
        writeTimer = after(Self.writeWait) { [weak self] in self?.finishWrite(LinkError.timeout) }
        writePieces(p, c)
    }

    /// The pieces the phone takes now; it says when it takes more (peripheralIsReady).
    private func writePieces(_ p: CBPeripheral, _ c: CBCharacteristic) {
        while let piece = inFlight?.fast.first {
            guard p.canSendWriteWithoutResponse else { return }
            inFlight?.fast.removeFirst()
            p.writeValue(piece, for: c, type: .withoutResponse)
        }
        guard let w = inFlight else { return }
        if let last = w.last { p.writeValue(last, for: c, type: .withResponse) } else { finishWrite(nil) }
    }

    private func finishWrite(_ error: Error?) {
        writeTimer?.cancel()
        writeTimer = nil
        guard let w = inFlight else { return }
        inFlight = nil
        if let error {
            stats.writeErrors += 1
            stats.lastWriteError = (Date(), error.localizedDescription)
            w.done.resume(throwing: error)
            if let e = error as? LinkError, case .timeout = e, let p = peripheral {
                // a write not confirmed in time: a late confirmation would complete the next write, so the
                // connection is ended (didDisconnect searches the meter again while it is wanted)
                failWrites(LinkError.cancelled)
                central.cancelPeripheralConnection(p)
                return
            }
        } else {
            stats.writes += 1
            stats.writeTimes.append(Date().timeIntervalSince(w.started))
            if stats.writeTimes.count > LinkStatistics.keep { stats.writeTimes.removeFirst() }
            w.done.resume()
        }
        pumpWrites()
    }

    private func failWrites(_ e: Error) {
        finishOwn(.failure(e))
        writeTimer?.cancel()
        writeTimer = nil
        if let w = inFlight {
            inFlight = nil
            w.done.resume(throwing: e)
        }
        let q = writeQueue
        writeQueue = []
        for (_, _, c) in q { c.resume(throwing: e) }
    }
}

extension MeterLink: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            bluetoothState = central.state
            if central.state == .poweredOn {
                if want && peripheral == nil { start() }
                if browseWanted && !want { browse() }
            } else if want {
                peripheral = nil
                dataChar = nil
                ownChars = [:]
                failWrites(LinkError.notConnected)
                set(lostOnce ? .lost : .scanning, bluetoothText(central.state))
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            let name = p.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "121GW"
            if let i = found.firstIndex(where: { $0.id == p.identifier }) {
                found[i].rssi = RSSI.intValue
            } else {
                found.append(FoundMeter(id: p.identifier, name: name, rssi: RSSI.intValue))
            }
            guard want, peripheral == nil, address == nil || address == p.identifier else { return }
            scanTimer?.cancel()
            central.stopScan()
            misses = 0
            stats.rssi.append((stats.connections + 1, RSSI.intValue))
            peripheral = p
            p.delegate = self
            deviceName = name
            set(.connecting, name)
            central.connect(p, options: nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        MainActor.assumeIsolated {
            guard p == peripheral else { return }
            p.discoverServices([Self.service, Self.ownService])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard p == peripheral else { return }
            peripheral = nil
            set(lostOnce ? .lost : .scanning, "connecting failed: \(error?.localizedDescription ?? "no reason given")")
            schedule { [weak self] in self?.start() }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard p == peripheral else { return }
            let wasConnected = state == .connected
            peripheral = nil
            dataChar = nil
            ownChars = [:]
            failWrites(LinkError.cancelled)
            if wasConnected {
                var why = "the Bluetooth stack reported the connection as gone"
                if let e = error { why += " (\(e.localizedDescription))" }
                if let w = stats.lastWriteError, Date().timeIntervalSince(w.0) <= 5 { why += "; last write error: \(w.1)" }
                recordDisconnect(why, user: false)
                lostOnce = true
            }
            if want {
                set(.lost, "the meter went away (auto power-off or out of range); looking for it again")
                schedule { [weak self] in self?.start() }
            }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard p == peripheral, let s = p.services?.first(where: { $0.uuid == Self.service }) else {
                if p == peripheral { central.cancelPeripheralConnection(p) }
                return
            }
            stats.moduleVersion = nil                   // a version never spans two connections
            p.discoverCharacteristics([Self.characteristic], for: s)
            if let own = p.services?.first(where: { $0.uuid == Self.ownService }) {
                p.discoverCharacteristics([Self.ownState, Self.ownSettings], for: own)   // never needed to connect
            }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        MainActor.assumeIsolated {
            if s.uuid == Self.ownService {
                if p == peripheral {
                    for c in s.characteristics ?? [] { ownChars[c.uuid] = c }
                    if let c = ownChars[Self.ownState] { p.readValue(for: c) }
                }
                return
            }
            guard p == peripheral, let c = s.characteristics?.first(where: { $0.uuid == Self.characteristic }) else {
                if p == peripheral { central.cancelPeripheralConnection(p) }
                return
            }
            dataChar = c
            p.setNotifyValue(true, for: c)
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard p == peripheral, c.uuid == Self.characteristic, state == .connecting else { return }
            if let error {
                set(.scanning, "subscribing failed: \(error.localizedDescription)")
                central.cancelPeripheralConnection(p)
                return
            }
            reassembler = Reassembler()
            l2Part?.cancel()
            l2Part = nil
            link2 = Link2Decoder()
            l2Snapshot.value = (expected: link2Expected, damaged: 0, lastRx: 0.0)   // E1h: a new decoder counts from 0
            link2Expected = true
            rxBytes = 0
            received.value = 0
            plainStatus = 0
            lastNotification = nil
            deviceID = p.identifier
            // ATT MTU = the largest write without response + 3 (the old BLE112 gives 23, the BGM220S 247)
            stats.mtu = p.maximumWriteValueLength(for: .withoutResponse) + 3
            stats.ownModule = p.services?.contains(where: { $0.uuid == Self.ownService }) == true
            stats.connections += 1
            set(.connected, deviceName ?? "121GW")
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        let bytes = c.value.map { [UInt8]($0) } ?? []
        let t = Date()
        MainActor.assumeIsolated {
            guard p == peripheral else { return }
            if c.uuid == Self.ownState || c.uuid == Self.ownSettings {
                if c.uuid == Self.ownState && error == nil && !bytes.isEmpty {
                    stats.moduleVersion = BluetoothModule.moduleVersion(bytes)
                }
                if let r = ownRequest, !r.write, r.uuid == c.uuid {
                    if let error { finishOwn(.failure(Self.ownFailure("read", error))) } else { finishOwn(.success(bytes)) }
                }
                return
            }
            guard error == nil, !bytes.isEmpty else { return }
            received(bytes, at: t)
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        MainActor.assumeIsolated {
            guard p == peripheral, let c = dataChar, inFlight?.fast.isEmpty == false else { return }
            writePieces(p, c)
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard p == peripheral else { return }
            if c.uuid == Self.ownSettings {
                if let r = ownRequest, r.write, r.uuid == c.uuid {
                    if let error { finishOwn(.failure(Self.ownFailure("write", error))) } else { finishOwn(.success([])) }
                }
                return
            }
            finishWrite(error.map { LinkError.writeFailed($0.localizedDescription) })
        }
    }
}
