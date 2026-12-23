// Update mode with our module firmware (2026-12-23): Transfer.bootAheadPackets DATA packets on the way, all sent with the
// unconfirmed write; without it two, each sent with the confirmed one.  Ported to the companion's tests/test_transfer.py
// BootAhead.
import XCTest
@testable import Meter121Kit

private final class WindowMeter: @unchecked Sendable {
    private(set) var sender: Sender!
    private(set) var most = 0, ahead = 0, plain = 0
    private(set) var data: [UInt8] = []
    private var held: [Transfer.Answer] = []
    private var expected = 0
    private let limit: Int, last: Int
    private let q = DispatchQueue(label: "window")

    init(ahead useAhead: Bool, packets: Int) {
        limit = useAhead ? Transfer.bootAheadPackets : 2
        last = packets - 1
        let plainSend: Sender.Send = { [unowned self] p in self.q.sync { self.take(p, viaAhead: false) } }
        let aheadSend: Sender.Send = { [unowned self] p in self.q.sync { self.take(p, viaAhead: true) } }
        sender = Sender(send: plainSend, sendAhead: useAhead ? aheadSend : nil)
        sender.timeoutData = 0.5; sender.timeoutEnd = 0.5; sender.timeoutStart = 0.5
    }

    /// Answers to DATA are held until `limit` are waiting (or the last packet came): the sender must have that many on
    /// the way, or it waits in vain and the test fails on time-outs.
    private func take(_ p: [UInt8], viaAhead: Bool) {
        let type = p[2], seq = Int(p[3]) | Int(p[4]) << 8, n = Int(p[5])
        guard type == Transfer.tData else {
            sender.answers.put(Transfer.Answer(seq: seq, status: 0, next: expected))
            return
        }
        if viaAhead { ahead += 1 } else { plain += 1 }
        if seq == expected { data += p[6..<(6 + n)]; expected += 1 }
        held.append(Transfer.Answer(seq: seq, status: 0, next: expected))
        most = max(most, held.count)
        if held.count >= limit || seq >= last {
            for a in held { sender.answers.put(a) }
            held.removeAll()
        }
    }
}

final class BootAheadTests: XCTestCase {
    let image: [UInt8] = Array([[UInt8]](repeating: Array(0...255), count: 10).joined())
    var n: Int { (image.count + Transfer.maxPayload - 1) / Transfer.maxPayload }

    func testOwnModuleFourOnTheWayUnconfirmed() async throws {
        let m = WindowMeter(ahead: true, packets: n)
        try await m.sender.runBoot(image)
        XCTAssertEqual(m.data, image)
        XCTAssertEqual(m.most, Transfer.bootAheadPackets)
        XCTAssertEqual(m.ahead, n)
        XCTAssertEqual(m.plain, 0)
        XCTAssertEqual(m.sender.stats.timeouts, 0)
    }

    func testOtherModulesTwoConfirmed() async throws {
        let m = WindowMeter(ahead: false, packets: n)
        try await m.sender.runBoot(image)
        XCTAssertEqual(m.data, image)
        XCTAssertEqual(m.most, 2)
        XCTAssertEqual(m.ahead, 0)
        XCTAssertEqual(m.plain, n)
        XCTAssertEqual(m.sender.stats.timeouts, 0)
    }
}
