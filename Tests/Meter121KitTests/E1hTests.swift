// E1h (design.md E1h-apps, companion tests/test_e1h.py): a damaged careful card answer is asked for again once the
// meter has been quiet Link2Block.quiet, not at the timeout; the link 2 decoder's partial-block keep-or-drop rule.
import XCTest
@testable import Meter121Kit

/// The (damaged, lastRx) a test drives, as the app's MeterLink.l2Damage gives it; read inside request while a
/// delayed task writes it, so it lives behind a lock.
final class E1hDamage: @unchecked Sendable {
    let s = Locked((lost: 0, lastRx: 0.0))
    func read() -> (Int, Double) { let v = s.value; return (v.lost, v.lastRx) }
    func notify(_ loss: Int = 0) { s.update { $0.lost += loss; $0.lastRx = monoNow() } }
    func loss() { s.update { $0.lost += 1 } }
    var lastRx: Double { s.value.lastRx }
}

private func later(_ seconds: Double, _ f: @escaping @Sendable () -> Void) {
    Task.detached {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        f()
    }
}

private let quiet = Link2Block.quiet
private let slack = 0.3                           // allowed lateness of the early send (0.05 s slices, scheduling)

final class E1hClientTests: XCTestCase {
    /// A client whose sends are recorded; `onSend[n]` runs inside send number n + 1.
    final class Rig: @unchecked Sendable {
        let answers = AnswerQueue<[UInt8]>()
        let dmg = E1hDamage()
        let sends = Locked([Double]())
        var onSend: [(([UInt8]) -> Void)?] = []
        lazy var client: CardClient = {
            let c = CardClient(send: { [unowned self] p in
                self.sends.update { $0.append(monoNow()) }
                let n = self.sends.value.count
                if n <= self.onSend.count, let f = self.onSend[n - 1] { f(p) }
            }, answers: answers)
            let d = dmg
            c.damage = { d.read() }
            return c
        }()
        func answerTo(_ p: [UInt8]) {
            answers.put(CardProtocol.answerPacket(Int(p[3]) | Int(p[4]) << 8, 0, 0, Array("ok".utf8)))
        }
        var times: [Double] { sends.value }
    }

    func assertEarly(_ r: Rig, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.times.count, 2, file: file, line: line)
        guard r.times.count == 2 else { return }
        let gap = r.times[1] - r.dmg.lastRx
        XCTAssertGreaterThanOrEqual(gap, quiet, file: file, line: line)
        XCTAssertLessThanOrEqual(gap, quiet + slack, file: file, line: line)
    }

    func testE1h1LossThenQuietSendsAgainAfterQuiet() async throws {
        let r = Rig()
        let d = r.dmg
        r.onSend = [{ _ in later(0.1) { d.notify(1) } }, { p in r.answerTo(p) }]
        let a = try await r.client.request(CardProtocol.tChunk, [0, 0], timeout: 3, retries: 2, early: true)
        XCTAssertEqual(a.0, 0)
        assertEarly(r)
    }

    func testE1h2NoSecondSendWhileNotificationsGoOn() async throws {
        let r = Rig()
        let d = r.dmg
        r.onSend = [{ _ in
            later(0.05) { d.notify(1) }
            for i in 1...7 { later(0.05 + 0.2 * Double(i)) { d.notify() } }
        }, { p in r.answerTo(p) }]
        _ = try await r.client.request(CardProtocol.tChunk, [0, 0], timeout: 3, retries: 2, early: true)
        assertEarly(r)
        XCTAssertGreaterThanOrEqual(r.times[1] - r.times[0], 1.4 + quiet)
    }

    func testE1h3NoLossWaitsTheTimeout() async throws {
        let r = Rig()
        let d = r.dmg
        r.onSend = [{ _ in later(0.1) { d.notify() } }, { p in r.answerTo(p) }]
        _ = try await r.client.request(CardProtocol.tChunk, [0, 0], timeout: 1.5, retries: 2, early: true)
        XCTAssertGreaterThanOrEqual(r.times[1] - r.times[0], 1.5)
    }

    func testE1h4WholeAnswerTakenEvenWithALossAfterIt() async throws {
        let r = Rig()
        let d = r.dmg
        r.onSend = [{ p in r.answerTo(p); d.notify(1) }]
        let a = try await r.client.request(CardProtocol.tChunk, [0, 0], timeout: 3, retries: 2, early: true)
        XCTAssertEqual(a.2, Array("ok".utf8))
        XCTAssertEqual(r.times.count, 1)
    }

    func testE1h5WithoutDamageWaitsTheTimeout() async throws {
        let r = Rig()
        r.client.damage = nil
        let d = r.dmg
        r.onSend = [{ _ in later(0.1) { d.notify(1) } }, { p in r.answerTo(p) }]
        _ = try await r.client.request(CardProtocol.tChunk, [0, 0], timeout: 1.5, retries: 2, early: true)
        XCTAssertGreaterThanOrEqual(r.times[1] - r.times[0], 1.5)
    }

    func testE1h6LossWithoutNotificationAfterTheSendWaitsTheTimeout() async throws {
        let r = Rig()
        r.dmg.notify()                                   // the last notification before the send
        let d = r.dmg
        r.onSend = [{ _ in d.loss() }, { p in r.answerTo(p) }]
        _ = try await r.client.request(CardProtocol.tChunk, [0, 0], timeout: 1.5, retries: 2, early: true)
        XCTAssertGreaterThanOrEqual(r.times[1] - r.times[0], 1.5)
    }

    func testE1h9LossCountedDuringTheSendCounts() async throws {
        let r = Rig()
        let d = r.dmg
        r.onSend = [{ _ in d.loss(); later(0.1) { d.notify() } }, { p in r.answerTo(p) }]
        _ = try await r.client.request(CardProtocol.tChunk, [0, 0], timeout: 3, retries: 2, early: true)
        assertEarly(r)
    }

    func testE1h13FormatKeepsItsFullWait() async throws {
        let r = Rig()
        let d = r.dmg
        r.onSend = [{ _ in later(0.1) { d.notify(1) } }]
        let t0 = monoNow()
        do {
            _ = try await r.client.request(0x15, [], timeout: 1.5, retries: 1)
            XCTFail("FORMAT without an answer must fail")
        } catch {}
        XCTAssertGreaterThanOrEqual(monoNow() - t0, 1.5)
    }
}

final class E1hCarefulTests: XCTestCase {
    /// A fresh Card whose first request of `type` is swallowed (its answer damaged on the way): a loss and one
    /// notification 0.1 s after the send, then quiet.  The waits are the real ones: 2.0 s for the first careful piece,
    /// 15 s for the first LIST page, so a missing early: true fails the bounds.
    func run(_ type: UInt8, _ op: (Card) async throws -> Void) async throws -> (times: [Double], lastRx: Double) {
        let m = FakeMeter()
        m.files = ["LOG0001.CSV": Array("time,value\n1,2\n".utf8)]
        let dmg = E1hDamage()
        let times = Locked([Double]())
        let swallowed = Locked(false)
        let c = CardClient(send: { p in
            if p[2] == type {
                times.update { $0.append(monoNow()) }
                if !swallowed.value {
                    swallowed.value = true
                    later(0.1) { dmg.notify(1) }
                    return
                }
            }
            m.receive(p)
        }, answers: m.answers)
        c.damage = { dmg.read() }
        try await op(Card(client: c, careful: true))
        return (times.value, dmg.lastRx)
    }

    func check(_ r: (times: [Double], lastRx: Double), file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(r.times.count, 2, file: file, line: line)
        guard r.times.count >= 2 else { return }
        let gap = r.times[1] - r.lastRx
        XCTAssertGreaterThanOrEqual(gap, quiet, file: file, line: line)
        XCTAssertLessThanOrEqual(gap, quiet + slack, file: file, line: line)
    }

    func testE1h14CarefulChunk() async throws {
        let data = Array("time,value\n1,2\n".utf8)
        var got: [UInt8] = []
        let r = try await run(CardProtocol.tChunk) { card in
            _ = try await card.readFile("LOG0001.CSV", size: data.count, write: { got += $0 })
        }
        XCTAssertEqual(got, data)
        check(r)
    }

    func testE1h15CarefulList() async throws {
        var names: [String] = []
        let r = try await run(CardProtocol.tList) { card in names = try await card.list().map(\.name) }
        XCTAssertTrue(names.contains("LOG0001.CSV"))
        check(r)
    }
}

final class E1hDecoderTests: XCTestCase {
    func textBlocks(_ data: [UInt8], _ seq0: Int) -> ([UInt8], Int) {
        var out: [UInt8] = [], seq = seq0
        var i = 0
        while i < data.count {
            let part = Array(data[i..<min(data.count, i + Link2Block.textMax)])
            out += L2Fixture.block(Link2Block.text, seq & 0x3F, [part.count] + part.map { Int($0) })
            seq += 1
            i += Link2Block.textMax
        }
        return (out, seq & 0x3F)
    }

    func locked(_ seq0: Int = 0) -> (Link2Decoder, Int) {
        let d = Link2Decoder()
        let (first, nxt) = textBlocks(Array(0..<30), seq0)
        let (plain, _) = d.feed(first)
        XCTAssertTrue(d.locked)
        XCTAssertEqual(plain, Array(0..<30))
        return (d, nxt)
    }

    func testE1h11SplitBlockKeptWhenExactAndInSequence() {
        let (d, nxt) = locked()
        let (blk, _) = textBlocks(Array("kept".utf8), nxt)
        _ = d.feed(blk[0..<9])
        d.markPartial()
        let (plain, _) = d.feed(blk[9...])
        XCTAssertEqual(plain, Array("kept".utf8))
        XCTAssertEqual(d.stats.partial, 1)
        XCTAssertEqual(d.stats.lost, 0)
    }

    func testE1h12LastByteShortIsDropped() {
        let (d, nxt) = locked()
        let (short, _) = textBlocks(Array("0123456789".utf8), nxt)
        _ = d.feed(short.dropLast())
        d.markPartial()
        let (one, _) = textBlocks(Array("next".utf8), nxt + 1)
        let (plain, _) = d.feed(one)
        XCTAssertEqual(plain, Array("next".utf8))
        XCTAssertTrue(d.locked)
    }

    func testE1h12bExactWindowWithWrongSequenceIsDropped() {
        let (d, nxt) = locked()
        let (blk, _) = textBlocks(Array("ABCDEFGHIJ".utf8), nxt + 1)
        _ = d.feed(blk[0..<12])
        d.markPartial()
        let (plain, _) = d.feed(Array(blk[12...]) + textBlocks(Array("xyz".utf8), nxt + 2).0)
        XCTAssertEqual(d.stats.partial, 1)
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("ABCDEFGHIJ"))
    }

    func testE1h12cSequenceWrapsFrom63To0() {
        let (d, nxt) = locked(62)
        XCTAssertEqual(nxt, 0)
        let (blk, _) = textBlocks(Array("wrapped".utf8), 0)
        _ = d.feed(blk[0..<9])
        d.markPartial()
        let (plain, _) = d.feed(blk[9...])
        XCTAssertEqual(plain, Array("wrapped".utf8))
    }

    func testE1h12dOneBlockAnswerAfterADropDecodesAtOnce() {
        let (d, nxt) = locked()
        let (short, _) = textBlocks(Array("0123456789ABCDE".utf8), nxt)
        _ = d.feed(short[0..<14])
        d.markPartial()
        let (one, _) = textBlocks(Array("one".utf8), nxt + 1)
        let (plain, _) = d.feed(one)
        XCTAssertEqual(plain, Array("one".utf8))
        XCTAssertTrue(d.locked)
    }

    func testE1hMarkPartialCountsOncePerEpisode() {
        let (d, nxt) = locked()
        let (blk, _) = textBlocks(Array("x".utf8), nxt)
        _ = d.feed(blk[0..<5])
        d.markPartial()
        d.markPartial()
        XCTAssertEqual(d.stats.partial, 1)
        d.clearPartStale()
        XCTAssertFalse(d.partStale)
    }
}
