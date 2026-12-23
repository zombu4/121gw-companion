// Our own firmware of the old Bluetooth module (companion tests/test_ahead.py, test_careful.py): which module it is, several
// packets on the way at a time, card pieces asked for early.  The fake meter behaves as the firmware's page Ld does
// (firmware/src/ble/bft.s): it handles one packet at a time, up to 511 more bytes wait in its ring, and it hears nothing
// while it writes to the card.
import Compression
import XCTest
@testable import Meter121Kit

private func deflate(_ raw: [UInt8]) -> [UInt8]? {
    var dst = [UInt8](repeating: 0, count: raw.count + 64)
    let n = compression_encode_buffer(&dst, dst.count, raw, raw.count, nil, COMPRESSION_ZLIB)
    return n == 0 ? nil : Array(dst[0..<n])
}

private func inflate(_ z: [UInt8], _ n: Int) -> [UInt8] {
    var dst = [UInt8](repeating: 0, count: n + 1)
    return Array(dst[0..<compression_decode_buffer(&dst, dst.count, z, z.count, nil, COMPRESSION_ZLIB)])
}

private final class RingMeter: @unchecked Sendable {
    static let ring = 511, stage = 8192, packedStage = 6144
    private(set) var sender: Sender!
    var losePackets: [Int], loseAnswers: [Int], damage: [Int]
    var cancelAt: Int?
    private(set) var inbox: [[UInt8]] = []
    private(set) var most = 0, mostLate = 0, deaf = 0, overrun = 0, writes = 0
    private(set) var file: [UInt8] = []
    private var stream: [UInt8] = []
    private var expected = 0, staged = 0, size = 0, packed = false, crc = 0, busy = false
    private let q = DispatchQueue(label: "meter")

    init(ahead: Bool = true, losePackets: [Int] = [], loseAnswers: [Int] = [], damage: [Int] = []) {
        self.losePackets = losePackets; self.loseAnswers = loseAnswers; self.damage = damage
        let take: Sender.Send = { [unowned self] p in self.q.sync { self.take(p) } }
        sender = Sender(send: take, sendAhead: ahead ? take : nil)
        sender.timeoutData = 0.08; sender.aheadWait = 0.08; sender.aheadSettle = 0.02
    }

    private func take(_ p: [UInt8]) {
        let seq = Int(p[3]) | Int(p[4]) << 8
        if p[2] == Transfer.tData, let i = losePackets.firstIndex(of: seq) { losePackets.remove(at: i); return }
        inbox.append(p)
        most = max(most, inbox.count)
        if expected > 40 { mostLate = max(mostLate, inbox.count) }
        if inbox.dropFirst().reduce(0, { $0 + $1.count }) > Self.ring { overrun += 1 }
        next()
    }

    /// One packet takes the meter 3 ms; those that came meanwhile wait.
    private func next() {
        guard !busy, !inbox.isEmpty else { return }
        busy = true
        q.asyncAfter(deadline: .now() + 0.003) { [weak self] in
            guard let self, !self.inbox.isEmpty else { return }
            self.work(self.inbox.removeFirst())
            self.busy = false
            self.next()
        }
    }

    private func answer(_ seq: Int, _ status: Int) {
        sender.answers.put(Transfer.Answer(seq: seq, status: status, next: expected))
    }

    private func work(_ p: [UInt8]) {
        let seq = Int(p[3]) | Int(p[4]) << 8, data = Array(p[6..<(6 + Int(p[5]))])
        switch p[2] {
        case Transfer.tStart:
            size = CardProtocol.le(data, 0, 4)
            crc = CardProtocol.le(data, 4, 4)
            packed = data.count > 8 && data[8] & Transfer.packedFlag != 0
        case Transfer.tData:
            if seq == cancelAt { sender.cancelled = true }
            if let i = damage.firstIndex(of: seq) { damage.remove(at: i); return answer(seq, 1) }
            if seq == expected {
                expected += 1
                if packed { unpack(data) } else { plain(data) }
            } else if seq != expected - 1 { return answer(seq, 2) }
            if let i = loseAnswers.firstIndex(of: seq) { loseAnswers.remove(at: i); return }
        case Transfer.tEnd:
            return answer(seq, file.count == size && Int(CRC32.checksum(file)) == crc ? 0 : 0x12)
        default: break
        }
        answer(seq, 0)
    }

    private func card() {
        staged = 0
        writes += 1
        deaf += inbox.count
        inbox.removeAll()
    }

    private func plain(_ data: [UInt8]) {
        file += data
        staged += data.count
        if staged > Self.stage - Transfer.maxPayload || file.count == size { card() }
    }

    private func unpack(_ data: [UInt8]) {
        stream += data
        while stream.count >= 4 {
            let raw = Int(stream[0]) | Int(stream[1]) << 8, field = Int(stream[2]) | Int(stream[3]) << 8, n = field & 0x7FFF
            if stream.count < 4 + n { break }
            if staged + raw > Self.packedStage { card() }
            let piece = Array(stream[4..<(4 + n)])
            file += field & 0x8000 != 0 ? piece : inflate(piece, raw)
            staged += raw
            stream.removeFirst(4 + n)
        }
        if file.count == size { card() }
    }
}

final class AheadTests: XCTestCase {
    static let data: [UInt8] = {
        var g = UInt32(4), out: [UInt8] = []
        func random() -> UInt32 { g = g &* 1_664_525 &+ 1_013_904_223; return g >> 16 }
        var i = 0
        while out.count < 30000 { out += Array("\(i);\(random() % 5000)\n".utf8); i += 1 }
        out += (0..<9000).map { _ in UInt8(random() & 0xFF) }
        return out + [UInt8](repeating: 0xFF, count: 20000)
    }()

    @discardableResult
    private func check(_ m: RingMeter, packed: Bool = true) async throws -> RingMeter {
        _ = try await m.sender.run(Self.data, deflate: packed ? deflate : nil)
        XCTAssertEqual(m.file, Self.data)
        XCTAssertGreaterThan(m.writes, 5)
        XCTAssertEqual(m.sender.done, m.sender.total)
        return m
    }

    func testNothingIsLostWhileTheCardIsWritten() async throws {
        for packed in [true, false] {
            let m = try await check(RingMeter(), packed: packed)
            XCTAssertGreaterThan(m.most, 1)
            XCTAssertEqual([m.deaf, m.overrun], [0, 0])
            XCTAssertEqual(m.sender.stats.sends, m.sender.stats.packets)
        }
    }

    func testOneAtATimeForTheOtherModules() async throws {
        let m = try await check(RingMeter(ahead: false))
        XCTAssertEqual(m.most, 1)
    }

    func testLossesAndDamage() async throws {
        try await check(RingMeter(losePackets: [7]))
        try await check(RingMeter(loseAnswers: [7]))
        let m = try await check(RingMeter(damage: [7]))
        XCTAssertEqual(m.sender.stats.crcWrong, 1)
        try await check(RingMeter(losePackets: [3, 4, 20, 41], loseAnswers: [9, 30], damage: [12, 33]))
    }

    func testFastAgainAfterALossButNotWhenItKeepsLosing() async throws {
        let once = try await check(RingMeter(losePackets: [7]))
        XCTAssertGreaterThan(once.mostLate, 1)
        let often = try await check(RingMeter(losePackets: Array(stride(from: 3, to: 40, by: 3))))
        XCTAssertEqual(often.mostLate, 1)
    }

    func testCancel() async {
        let m = RingMeter()
        m.cancelAt = 10
        do {
            _ = try await m.sender.run(Self.data, deflate: deflate)
            XCTFail("not cancelled")
        } catch let e as TransferError { XCTAssertEqual(e.message, "cancelled") } catch { XCTFail("\(error)") }
    }

    func testAnEmptyAreaIsPacked() {
        let stream = Transfer.packStream([UInt8](repeating: 0xFF, count: 4096) + Array("end".utf8), deflate: deflate, blank: true)
        XCTAssertLessThan(stream.count, 200)
        let n = Int(stream[2]) | Int(stream[3]) << 8
        XCTAssertEqual(n & Transfer.rawPiece, 0)
        let block = Array(stream[4..<(4 + n)])
        XCTAssertTrue(Transfer.meterTakes(block))
        XCTAssertEqual(inflate(block, 2048), [UInt8](repeating: 0xFF, count: 2048))
    }

    func testEmptyAreasGoAsBeforeToTheOtherModules() async throws {
        let data = [UInt8](repeating: 0xFF, count: 4096) + Array("end".utf8)
        let own = RingMeter(), other = RingMeter(ahead: false)
        _ = try await own.sender.run(data, deflate: deflate)
        _ = try await other.sender.run(data, deflate: deflate)
        XCTAssertEqual(own.file, data)
        XCTAssertEqual(other.file, data)
        XCTAssertLessThan(own.sender.stats.sent, 200)
        XCTAssertEqual(other.sender.stats.sent, Transfer.packStream(data, deflate: deflate).count)
        XCTAssertGreaterThan(other.sender.stats.sent, 4096)
    }

    func testWhichModule() {
        XCTAssertEqual(BluetoothModule(mtu: 247, own: false), .new)
        XCTAssertEqual(BluetoothModule(mtu: 23, own: false), .old)
        XCTAssertEqual(BluetoothModule(mtu: 23, own: true), .own)
        XCTAssertEqual(BluetoothModule(mtu: 185, own: true), .own)
        XCTAssertEqual(BluetoothModule(mtu: nil, own: true), .own)
        XCTAssertNil(BluetoothModule(mtu: nil, own: false))
    }

    func testPiecesOfAWrite() {
        let data = Array(UInt8(0)..<50)
        XCTAssertEqual(BluetoothModule.pieces(data, of: 20).map(\.count), [20, 20, 10])
        XCTAssertEqual(BluetoothModule.pieces(data, of: 20).flatMap { $0 }, data)
        XCTAssertEqual(BluetoothModule.pieces(Array(data[..<20]), of: 20).count, 1)
    }

    /// A meter that answers a piece in 243 bytes: 12 ms after the request the first 180 of them are there, 5 ms later all.
    private final class SlowChunks: @unchecked Sendable {
        let staged = (0..<8000).map { UInt8(truncatingIfNeeded: $0 * 7) }
        let answers = AnswerQueue<[UInt8]>()
        let received = Locked(0)
        let q = DispatchQueue(label: "chunks")
        var waiting = 0, most = 0, requests: [Int] = [], early = 0, sending = false
        var lose: [Int] = []
        var holds = false                            // our module offering an MTU over 23: a request waits for the answer's end
        var held: [[UInt8]] = [], earlySent = 0

        func client() -> CardClient {
            let c = CardClient(send: { [unowned self] p in self.q.sync { self.take(p) } }, answers: answers)
            c.received = { [received] in received.value }
            return c
        }

        func take(_ p: [UInt8]) {
            let seq = Int(p[3]) | Int(p[4]) << 8, idx = Int(p[6]) | Int(p[7]) << 8
            XCTAssertEqual(p[5], 2)                      // never the short pieces of careful mode
            if sending && holds { held.append(p); earlySent += 1; return }   // the module keeps it until the meter is quiet
            if sending { early += 1; return }            // the meter takes no request while it sends
            requests.append(idx)
            waiting += 1
            most = max(most, waiting)
            if let i = lose.firstIndex(of: idx) { lose.remove(at: i); waiting -= 1; return }
            let part = Array(staged[(idx * CardProtocol.chunk)..<min(staged.count, (idx + 1) * CardProtocol.chunk)])
            sending = true
            let first = holds ? 1 : 0                    // with the hold: the first byte at 6 ms, while the meter sends
            if holds { q.asyncAfter(deadline: .now() + 0.006) { [received] in received.update { $0 += 1 } } }
            q.asyncAfter(deadline: .now() + 0.012) { [self] in
                sending = false
                received.update { $0 += min(180, part.count) - first }
                if !held.isEmpty { take(held.removeFirst()) }
                q.asyncAfter(deadline: .now() + 0.005) { [self] in
                    received.update { $0 += CardProtocol.answerHead + part.count - min(180, part.count) }
                    waiting -= 1
                    answers.put(CardProtocol.answerPacket(seq, 0, idx, part))
                }
            }
        }
    }

    func testTheNextPieceIsAskedForEarly() async throws {
        let m = SlowChunks()
        let got = try await Card(client: m.client(), ahead: true).chunks(8000)
        XCTAssertEqual(got, m.staged)
        XCTAssertEqual(m.most, 2)
        XCTAssertEqual(m.early, 0)
        XCTAssertEqual(m.requests, Array(0..<((8000 + CardProtocol.chunk - 1) / CardProtocol.chunk)))
    }

    func testTheNextPieceAtTheFirstBytesWhenTheModuleHoldsIt() async throws {
        let m = SlowChunks()
        m.holds = true
        let got = try await Card(client: m.client(), ahead: true, aheadBytes: Card.aheadHeld).chunks(8000)
        XCTAssertEqual(got, m.staged)
        XCTAssertEqual(m.early, 0)
        XCTAssertGreaterThan(m.earlySent, 0)             // asked for while the meter still sent
        XCTAssertEqual(m.requests, Array(0..<((8000 + CardProtocol.chunk - 1) / CardProtocol.chunk)))
    }

    func testAheadBytesFromTheMtu() {
        XCTAssertEqual(BluetoothModule.aheadBytes(mtu: 104), Card.aheadHeld)
        XCTAssertEqual(BluetoothModule.aheadBytes(mtu: 23), Card.aheadBytes)
        XCTAssertEqual(BluetoothModule.aheadBytes(mtu: nil), Card.aheadBytes)
    }

    func testOnePieceAtATimeForTheOtherModules() async throws {
        let m = SlowChunks()
        let got = try await Card(client: m.client()).chunks(8000)
        XCTAssertEqual(got, m.staged)
        XCTAssertEqual(m.most, 1)
    }

    func testALostPieceIsAskedForAgain() async throws {
        let m = SlowChunks()
        m.lose = [5]
        let card = Card(client: m.client(), ahead: true)
        card.aheadWait = 0.1
        let got = try await card.chunks(8000)
        XCTAssertEqual(got, m.staged)
        XCTAssertEqual(m.requests.filter { $0 == 5 }.count, 2)
    }
}
