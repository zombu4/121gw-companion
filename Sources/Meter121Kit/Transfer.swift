// Transfers to the meter (companion transfer.py): the file transfer of the firmware's page Ld (FEATURES.md 2.10,
// ble/bft.s) and the update protocol of the two-part bootloader (bootloader/DESIGN.md 6.3, bl_ble.s).
//
// Packet to the meter: B5 5B type seq(2) len(1) payload crc16(2), little-endian, CRC-16/CCITT-FALSE over type..payload.
// Answer: B5 5B 81 seq(2) 03 status next(2) crc16(2).  Stop and wait on page Ld, except with our own Bluetooth module
// firmware (Sender.runAhead); two packets in flight in the bootloader.  Packed (IMP-63, F-1.32 / B-1.15): START kind | 0x80 and the DATA bytes are the packed stream.

import Foundation

public enum Transfer {
    public static let tStart: UInt8 = 1, tData: UInt8 = 2, tEnd: UInt8 = 3, tStatus: UInt8 = 5
    public static let tLeave: UInt8 = 0x19                // leave page Ld as a SETUP press does (F-1.17)
    public static let maxPayload = 232
    public static let packedFlag: UInt8 = 0x80
    public static let piece = 2048
    public static let rawPiece = 0x8000
    public static let finalDynamic: UInt8 = 5             // BFINAL 1, BTYPE 2
    public static let timeoutData = 5.0
    public static let timeoutEnd = 120.0
    public static let timeoutStart = 6.0                  // the bootloader erases before it answers START
    /// With our module firmware: packets on the way at a time.  The meter handles one, two more (480 bytes) fit its ring
    /// (bft.s BFT_RING_LEN 512).
    public static let aheadPackets = 3
    /// Update mode with our module firmware: packets on the way.  The bootloader handles one, three more (720 bytes) fit
    /// its ring (bl_ble.s RING_LEN 1024).
    public static let bootAheadPackets = 4
    public static let aheadLosses = 5                     // breaks in one transfer until the rest goes one at a time
    public static let aheadWait = 1.0                     // s without an answer
    public static let aheadSettle = 0.3                   // s for packets on the way to be answered or dropped
    /// Bytes the meter collects before a card write (bft.s BFT_STAGE_LEN, _ZBUF_OFF).
    static let stage = 8192, stagePacked = 6144
    public static let rtoMin = 1.0
    public static let retries = 8
    public static let kindFirmware: UInt8 = 0, kindInstall: UInt8 = 1, kindBootloader: UInt8 = 2
    /// Page Ld START kind for a module firmware file (0:BLEF.BIN; BLE_BAUD_PROBE = 1 only).  Not the update mode's
    /// kindBootloader, which has the same number on another link state.
    public static let kindModule: UInt8 = 2
    public static let bootVersionIndex: UInt8 = 0x80

    public static let statusText: [Int: String] = [
        0: "accepted", 1: "CRC wrong", 2: "not the expected packet", 3: "not allowed now", 4: "size refused",
        5: "beyond the announced size", 0x11: "the card could not be written", 0x12: "length or CRC-32 wrong",
        0x13: "not an application image", 0x14: "the copy to EEVBlog.bin failed",
        0x15: "EEVBlog.bin read back differs", 0x16: "the received file could not be read back",
        0x17: "the meter does not have one of EEVblog's bootloaders (already replaced?)",
        0x18: "battery too low for the bootloader install: put in fresh batteries",
        0x19: "the bootloader install failed (the file or a flash step)",
        0x1A: "the packed data was damaged (nothing was kept; send the file again)",
    ]
    public static let bootStatusText: [Int: String] = [
        0: "accepted", 1: "CRC wrong", 2: "not the expected packet", 3: "not allowed now", 4: "refused",
        5: "beyond the announced size", 0x12: "length or CRC-32 of the written image wrong",
        0x13: "not a firmware image", 0x16: "flash write or check failed",
        0x17: "the packed data was damaged (the meter stays in update mode; send it again)",
    ]

    static func text(_ table: [Int: String], _ s: Int) -> String { table[s] ?? String(s) }

    public static func packet(_ type: UInt8, _ seq: Int, _ payload: [UInt8] = []) -> [UInt8] {
        let body: [UInt8] = [type, UInt8(seq & 0xFF), UInt8((seq >> 8) & 0xFF), UInt8(payload.count)] + payload
        let crc = Frames.crc16(body)
        return [0xB5, 0x5B] + body + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    public struct Answer: Equatable, Sendable {
        public var seq: Int, status: Int, next: Int
    }

    /// (seq, status, next) of a checked answer frame of type 0x81.
    public static func answer(_ f: [UInt8]) -> Answer? {
        guard f.count >= 11, f[2] == 0x81, f[5] == 3 else { return nil }
        return Answer(seq: Int(f[3]) | Int(f[4]) << 8, status: Int(f[6]), next: Int(f[7]) | Int(f[8]) << 8)
    }

    /// A raw-deflate compressor of one piece (nil: cannot); the app passes the Compression framework's.
    public typealias Deflate = ([UInt8]) -> [UInt8]?

    /// True when the block is what the meter's inflater takes (firmware sys/zinf.s): one final block with the dynamic
    /// code, HLIT at most 286 and HDIST at most 30.
    public static func meterTakes(_ blk: [UInt8]) -> Bool {
        guard blk.count >= 3, blk[0] & 7 == finalDynamic else { return false }
        let hlit = Int((blk[0] >> 3) & 31) + 257
        let hdist = Int(blk[1] & 31) + 1
        return hlit <= 286 && hdist <= 30
    }

    /// One final deflate block with the dynamic code for `piece` bytes 0xFF (companion transfer.py _blank_block): packers
    /// write such a piece with the fixed code, which the meter does not unpack, so empty areas would go out raw.
    static let blankBlock: [UInt8] = [0xED, 0xC1, 0x81, 0x00, 0x00, 0x00, 0x00, 0x80, 0x20, 0x7F, 0xEA, 0x07, 0xF9, 0x62, 0xDB,
                                      0xB6, 0xE5, 0x08]

    /// The numbers of the DATA packets that make the meter write to the card before it answers (bft.s .Lpk_data,
    /// bft_zdata): it hears nothing meanwhile, so no packet may follow them before their answer.
    static func cardWrites(_ stream: [UInt8], size: Int, packed: Bool) -> Set<Int> {
        var out: Set<Int> = [], staged = 0, received = 0, at = 0
        if !packed {
            for (n, at) in stride(from: 0, to: stream.count, by: maxPayload).enumerated() {
                staged += min(maxPayload, stream.count - at)
                if staged > stage - maxPayload || at + maxPayload >= size {
                    out.insert(n)
                    staged = 0
                }
            }
            return out
        }
        while at + 4 <= stream.count {
            let raw = Int(stream[at]) | Int(stream[at + 1]) << 8
            at += 4 + ((Int(stream[at + 2]) | Int(stream[at + 3]) << 8) & ~rawPiece)
            received += raw
            if staged + raw > stagePacked || received == size {
                out.insert((at - 1) / maxPayload)          // the packet with the last byte of the piece
                staged = 0
            }
            staged += raw
        }
        return out
    }

    /// The packed stream: per piece raw length u16, packed length u16 (0x8000 | raw length: the raw bytes follow).
    /// `blank`: pieces of 0xFF packed too (only with our module firmware).
    public static func packStream(_ data: [UInt8], deflate: Deflate?, piece: Int = piece, blank: Bool = false) -> [UInt8] {
        var out: [UInt8] = []
        var p = 0
        while p < data.count {
            let raw = Array(data[p..<min(p + piece, data.count)])
            func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
            if blank && raw.count == Transfer.piece && raw.allSatisfy({ $0 == 0xFF }) {
                out += u16(raw.count) + u16(blankBlock.count) + blankBlock
            } else if let blk = deflate?(raw), meterTakes(blk), blk.count < raw.count {
                out += u16(raw.count) + u16(blk.count) + blk
            } else {
                out += u16(raw.count) + u16(rawPiece | raw.count) + raw
            }
            p += piece
        }
        return out
    }

    static func dataPackets(_ stream: [UInt8]) -> [[UInt8]] {
        stride(from: 0, to: stream.count, by: maxPayload).enumerated().map { n, i in
            packet(tData, n, Array(stream[i..<min(i + maxPayload, stream.count)]))
        }
    }
}

public struct TransferError: LocalizedError, Equatable {
    public let message: String
    /// END went out but no answer came back: its retries were used up, or the link failed while it was sent again (the
    /// meter restarts half a second after it answers END, and the restart drops the link).  Whether END was accepted is
    /// then decided by what the meter reports after its restart.
    public let noEndAnswer: Bool
    public init(_ m: String, noEndAnswer: Bool = false) { message = m; self.noEndAnswer = noEndAnswer }
    public var errorDescription: String? { message }
}

/// Answers of one kind, pushed by the controller as frames arrive, taken by a running operation (thread-safe: an
/// operation's async code may run off the main thread).
public final class AnswerQueue<T>: @unchecked Sendable {
    private var items: [T] = []
    private let lock = NSLock()
    public init() {}
    public func put(_ x: T) {
        lock.lock(); defer { lock.unlock() }
        items.append(x)
        if items.count > 64 { items.removeFirst() }
    }
    public func clear() {
        lock.lock(); defer { lock.unlock() }
        items.removeAll()
    }
    public var isEmpty: Bool {
        lock.lock(); defer { lock.unlock() }
        return items.isEmpty
    }
    func take() -> T? {
        lock.lock(); defer { lock.unlock() }
        return items.isEmpty ? nil : items.removeFirst()
    }

    /// The next item, waiting up to `timeout` seconds (nil after that, or when `cancelled` says so); `look`: seconds
    /// between two looks.
    public func get(timeout: Double, look: Double = 0.01, cancelled: () -> Bool = { false }) async -> T? {
        let end = Date().addingTimeInterval(timeout)
        while true {
            if let x = take() { return x }
            if Date() >= end || cancelled() || Task.isCancelled { return nil }
            try? await Task.sleep(nanoseconds: UInt64(look * 1_000_000_000))
        }
    }
}

public struct TransferStats: Equatable, Sendable {
    public var packets = 0, sends = 0, timeouts = 0, crcWrong = 0, resync = 0, stray = 0
    public var waited = 0.0, slowest = 0.0, seconds = 0.0
    public var startAnswered: Double?
    public var file = 0, sent = 0

    public func text(dropped: Int = 0) -> String {
        var parts = [String(format: "%d packets in %.0f s", packets, seconds)]
        if sent != 0 && file != 0 && sent != file {
            parts.append(String(format: "packed: %d bytes sent for %d (%.0f %%)", sent, file, 100.0 * Double(sent) / Double(file)))
        }
        let repeats = sends - packets
        parts.append(repeats > 0 ? "\(repeats) sent again" : "none sent again")
        if timeouts > 0 { parts.append(String(format: "%d answers missing (%.0f s waited for them)", timeouts, waited)) }
        if crcWrong > 0 { parts.append("\(crcWrong) packets arrived damaged") }
        if resync > 0 { parts.append("\(resync) resynchronisations") }
        if stray > 0 { parts.append("\(stray) late answers") }
        if let s = startAnswered { parts.append(String(format: "START answered after %.1f s", s)) }
        parts.append(String(format: "slowest answer %.1f s", slowest))
        if dropped > 0 { parts.append("\(dropped) received bytes damaged") }
        return parts.joined(separator: ", ")
    }
}

/// Seconds of a monotonic clock (system uptime): for intervals that a change of the wall clock must not stretch
/// (E1h: the card client's quiet test and the link's last notification time).
public func monoNow() -> Double { ProcessInfo.processInfo.systemUptime }

/// A value behind a lock: written by a transfer running off the main thread, read by the page.
public final class Locked<T>: @unchecked Sendable {
    private var v: T
    private let lock = NSLock()
    public init(_ v: T) { self.v = v }
    public var value: T {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); defer { lock.unlock() }; v = newValue }
    }
    public func update(_ f: (inout T) -> Void) { lock.lock(); defer { lock.unlock() }; f(&v) }
}

/// Runs page Ld requests and transfers over `send`, with the 0x81 answers put into `answers`.  Progress,
/// statistics and the cancel flag are behind locks: the page reads them while the transfer runs.
public final class Sender: @unchecked Sendable {
    public typealias Send = ([UInt8]) async throws -> Void
    let send: Send
    let sendAhead: Send?                      // sends without waiting for a confirmation: runAhead
    public let answers = AnswerQueue<Transfer.Answer>()
    private let _done = Locked(0), _total = Locked(0), _cancelled = Locked(false), _stats = Locked(TransferStats())
    public private(set) var done: Int { get { _done.value } set { _done.value = newValue } }
    public private(set) var total: Int { get { _total.value } set { _total.value = newValue } }
    public var cancelled: Bool { get { _cancelled.value } set { _cancelled.value = newValue } }
    public private(set) var stats: TransferStats { get { _stats.value } set { _stats.value = newValue } }
    public var timeoutData = Transfer.timeoutData
    public var timeoutEnd = Transfer.timeoutEnd
    public var timeoutStart = Transfer.timeoutStart
    var aheadWait = Transfer.aheadWait, aheadSettle = Transfer.aheadSettle

    /// Added to "no answer": the page Ld must stay shown.  runBoot clears it (the bootloader shows -IAP-).
    private let _hint = Locked(" (is \"Ld-bt\" still shown on the meter?)")

    /// `sendAhead` only with our own Bluetooth module firmware (BluetoothModule.own): several packets on the way at a time.
    public init(send: @escaping Send, sendAhead: Send? = nil) {
        self.send = send
        self.sendAhead = sendAhead
    }

    /// Send `pkt` until the answer with `seq` comes, `Transfer.retries` times at most.  `isEnd`: the packet is END, whose
    /// missing answer throws a TransferError with noEndAnswer; a send that fails after END went out once is the meter's
    /// restart (the link drops with it) and throws that at once.  Every other missing answer throws a plain TransferError.
    func ask(_ pkt: [UInt8], _ seq: Int, timeout: Double, isEnd: Bool = false) async throws -> (Int, Int) {
        var sentOnce = false
        for _ in 0..<Transfer.retries {
            answers.clear()
            do {
                try await send(pkt)
            } catch {
                if isEnd && sentOnce {
                    throw TransferError("no answer to packet \(seq), then the link failed (\(error.localizedDescription))",
                                        noEndAnswer: true)
                }
                throw error
            }
            sentOnce = true
            stats.sends += 1
            let sent = Date()
            let end = sent.addingTimeInterval(timeout)
            var answered = false
            while Date() < end {
                if cancelled { throw TransferError("cancelled") }
                guard let a = await answers.get(timeout: min(0.5, max(0.01, end.timeIntervalSinceNow)), cancelled: { self.cancelled })
                else { continue }
                if a.status == 1 {
                    stats.crcWrong += 1
                    answered = true
                    break
                }
                if a.seq != seq {
                    stats.stray += 1
                    continue
                }
                stats.slowest = max(stats.slowest, Date().timeIntervalSince(sent))
                return (a.status, a.next)
            }
            if cancelled { throw TransferError("cancelled") }
            if !answered {
                stats.timeouts += 1
                stats.waited += timeout
            }
        }
        throw TransferError("no answer to packet \(seq)\(_hint.value)", noEndAnswer: isEnd)
    }

    /// True when the meter answers a status request, i.e. it shows the page Ld.
    public func probe(timeout: Double = 1.5) async throws -> Bool {
        answers.clear()
        try await send(Transfer.packet(Transfer.tStatus, 0, [0]))
        return await answers.get(timeout: timeout) != nil
    }

    /// Diagnosis value `index` (STATUS request): the "next" field of the answer.
    public func statusValue(_ index: Int, timeout: Double = 2.0) async throws -> Int {
        let (status, next) = try await ask(Transfer.packet(Transfer.tStatus, index, [UInt8(index)]), index, timeout: timeout)
        if status != 0 { throw TransferError("STATUS \(index): \(Transfer.text(Transfer.statusText, status))") }
        return next
    }

    /// Leave page Ld (LEAVE, F-1.17 on): the meter goes to the next SETUP page and the readings come back.
    public func leave(timeout: Double = 2.0) async throws {
        let (status, _) = try await ask(Transfer.packet(Transfer.tLeave, 0), 0, timeout: timeout)
        if status != 0 { throw TransferError("leave page Ld: \(Transfer.text(Transfer.statusText, status))") }
    }

    /// The DATA packets from `first` on with up to Transfer.aheadPackets on the way (our module firmware: it loses nothing
    /// and confirms no single write); `slow`: Transfer.cardWrites.  Returns the number of the first packet the meter has
    /// not confirmed: all of them, or at the first missing, damaged or refused one.
    private func runAhead(_ pkts: [[UInt8]], _ first: Int, _ slow: Set<Int>, _ go: Send) async throws -> Int {
        answers.clear()
        var acked = first, sent = first
        while acked < pkts.count {
            while sent < pkts.count && sent - acked < Transfer.aheadPackets && !(acked..<sent).contains(where: slow.contains) {
                try await go(pkts[sent])
                stats.sends += 1
                sent += 1
            }
            let wait = (acked..<sent).contains(where: slow.contains) ? timeoutData : aheadWait
            let t = monoNow()
            let got = await answers.get(timeout: wait, look: 0.002, cancelled: { self.cancelled })
            if cancelled { throw TransferError("cancelled") }
            guard let a = got else {
                stats.timeouts += 1
                stats.waited += wait
                break
            }
            stats.slowest = max(stats.slowest, monoNow() - t)
            if a.status == 1 || a.status == 2 {
                if a.status == 1 { stats.crcWrong += 1 } else { stats.resync += 1 }
                break
            }
            if a.status != 0 { throw TransferError("packet \(a.seq): \(Transfer.text(Transfer.statusText, a.status))") }
            if a.seq >= acked && a.seq < sent {            // the meter takes them in order only: an answer confirms the
                acked = a.seq + 1                          // ones before it too
                done = min(total, acked * Transfer.maxPayload)
            } else {
                stats.stray += 1
            }
        }
        if acked < pkts.count { try await Task.sleep(nanoseconds: UInt64(aheadSettle * 1_000_000_000)) }
        return acked
    }

    /// Send `data` as EEVBlog.bin, or with kind 1 as the first-install file of the two-part bootloader; `deflate`
    /// given (F-1.32 on): as the packed stream.  Returns the card sessions the meter had to repeat.
    public func run(_ data: [UInt8], kind: UInt8? = nil, deflate: Transfer.Deflate? = nil) async throws -> Int {
        let packed = deflate != nil
        let stream = packed ? Transfer.packStream(data, deflate: deflate, blank: sendAhead != nil) : data
        let pkts = Transfer.dataPackets(stream)
        total = stream.count
        done = 0
        stats = TransferStats()
        stats.packets = pkts.count + 2
        stats.file = data.count
        stats.sent = stream.count
        let t0 = Date()
        defer { stats.seconds = Date().timeIntervalSince(t0) }
        var start = le32(data.count) + le32(Int(CRC32.checksum(data)))
        if packed { start.append((kind ?? 0) | Transfer.packedFlag) } else if let kind { start.append(kind) }
        let t = Date()
        var (status, _) = try await ask(Transfer.packet(Transfer.tStart, 0, start), 0, timeout: timeoutData)
        stats.startAnswered = Date().timeIntervalSince(t)
        if status != 0 { throw TransferError("START: \(Transfer.text(Transfer.statusText, status))") }
        var n = 0, losses = 0
        let slow = sendAhead == nil ? [] : Transfer.cardWrites(stream, size: data.count, packed: packed)
        while n < pkts.count {
            if let go = sendAhead, losses < Transfer.aheadLosses {
                n = try await runAhead(pkts, n, slow, go)
                if n == pkts.count { break }
                losses += 1                                // the packet it stopped at, by itself, then ahead again
            }
            let (s, next) = try await ask(pkts[n], n, timeout: timeoutData)
            if s == 2 {
                stats.resync += 1
                n = next
                continue
            }
            if s != 0 { throw TransferError("packet \(n): \(Transfer.text(Transfer.statusText, s))") }
            n += 1
            done = min(total, n * Transfer.maxPayload)
        }
        let info: Int
        (status, info) = try await ask(Transfer.packet(Transfer.tEnd, pkts.count), pkts.count, timeout: timeoutEnd, isEnd: true)
        if status == 0x14 || status == 0x15 {
            throw TransferError("\(Transfer.statusText[status]!): the card holds the old EEVBlog.bin untouched or none at all; "
                                + "do not use the update keys, send the file again")
        }
        if status != 0 { throw TransferError("END: \(Transfer.text(Transfer.statusText, status))") }
        return info
    }

    /// The version of the bootloader when the meter is in its update mode, else nil.
    public func bootVersion(timeout: Double = 1.5) async throws -> Version? {
        answers.clear()
        try await send(Transfer.packet(Transfer.tStatus, 0, [Transfer.bootVersionIndex]))
        guard let a = await answers.get(timeout: timeout), a.status == 0 else { return nil }
        return Version(a.next >> 8, (a.next >> 4) & 0xF, a.next & 0xF)
    }

    /// The bootloader's update protocol: START (erase, then answer), DATA with two packets in flight (with our module
    /// firmware, `sendAhead` given: Transfer.bootAheadPackets, sent without confirmation), END (the meter
    /// checks the flash and restarts half a second after its answer).  The DATA wait follows the measured answer
    /// times as TCP's does (RFC 6298), Karn's rule for packets sent again.
    public func runBoot(_ data: [UInt8], kind: UInt8 = Transfer.kindFirmware, version: Int? = nil,
                        deflate: Transfer.Deflate? = nil) async throws {
        _hint.value = ""                          // the bootloader shows -IAP-: there is no page to keep shown
        let packed = deflate != nil
        let stream = packed ? Transfer.packStream(data, deflate: deflate) : data
        let pkts = Transfer.dataPackets(stream)
        total = stream.count
        done = 0
        stats = TransferStats()
        stats.packets = pkts.count + 2
        stats.file = data.count
        stats.sent = stream.count
        let t0 = Date()
        defer { stats.seconds = Date().timeIntervalSince(t0) }
        var start = le32(data.count) + le32(Int(CRC32.checksum(data))) + [kind | (packed ? Transfer.packedFlag : 0)]
        if let version { start += le32(version) }
        let t = Date()
        let (status, _) = try await ask(Transfer.packet(Transfer.tStart, 0, start), 0, timeout: timeoutStart)
        stats.startAnswered = Date().timeIntervalSince(t)
        if status != 0 { throw TransferError("START: \(Transfer.text(Transfer.bootStatusText, status))") }
        var acked = 0
        var srtt: Double?, rttvar = 0.0
        var rto = timeoutData
        var resent = 0
        let window = sendAhead != nil ? Transfer.bootAheadPackets : 2
        let put = sendAhead ?? send
        while acked < pkts.count {
            answers.clear()
            var nextSend = acked, inflight = 0, stalled = false
            while acked < pkts.count && !stalled {
                while inflight < window && nextSend < pkts.count {
                    try await put(pkts[nextSend])
                    stats.sends += 1
                    nextSend += 1
                    inflight += 1
                }
                let waiting = Date()
                guard let got = await answers.get(timeout: rto, cancelled: { self.cancelled }) else {
                    if cancelled { throw TransferError("cancelled") }
                    stats.timeouts += 1
                    stats.waited += rto
                    rto = min(timeoutData, 2 * rto)
                    resent = nextSend
                    stalled = true
                    break
                }
                let took = Date().timeIntervalSince(waiting)
                stats.slowest = max(stats.slowest, took)
                if got.seq >= resent {
                    if let s = srtt {
                        rttvar = 0.75 * rttvar + 0.25 * abs(s - took)
                        srtt = 0.875 * s + 0.125 * took
                    } else {
                        srtt = took
                        rttvar = took / 2
                    }
                    rto = min(timeoutData, max(min(Transfer.rtoMin, timeoutData), srtt! + 4 * rttvar))
                }
                if got.status == 0 && got.seq >= acked {
                    let new = max(acked + 1, min(got.next, nextSend))
                    inflight = max(0, inflight - (new - acked))
                    acked = new
                    done = min(total, acked * Transfer.maxPayload)
                } else if got.status == 0 {
                    stats.stray += 1
                    inflight = max(0, inflight - 1)
                } else if got.status == 1 || got.status == 2 {
                    if got.status == 1 { stats.crcWrong += 1 } else { stats.resync += 1 }
                    stalled = true
                    if got.status == 2 { acked = got.next }
                } else {
                    throw TransferError("packet \(got.seq): \(Transfer.text(Transfer.bootStatusText, got.status))")
                }
            }
            if stalled { try? await Task.sleep(nanoseconds: 300_000_000) }
        }
        let (endStatus, _) = try await ask(Transfer.packet(Transfer.tEnd, pkts.count), pkts.count, timeout: timeoutStart, isEnd: true)
        if endStatus != 0 { throw TransferError("END: \(Transfer.text(Transfer.bootStatusText, endStatus))") }
    }
}

func le32(_ v: Int) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) } }

/// CRC-32 (IEEE 802.3, as zlib.crc32).
public enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum<C: Collection>(_ data: C, start: UInt32 = 0) -> UInt32 where C.Element == UInt8 {
        var c = ~start
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return ~c
    }
}
