import XCTest
@testable import Meter121Kit

/// The clock test of firmware F-1.55 (rtc/clktest.s): the result bytes, the verdict and the log lines.
final class ClockTestTests: XCTestCase {
    /// Result bytes as rtc/clktest.s ct_api_result writes them.
    func result(reason: Int = 0, n: Int = 60, ms: Int = 1000, wrong: Int = 0, long: Int = 0, mismatch: Int = 0,
                invalid: Int = 0, dc: Int = 0, hz: Int = 4_194_304, maxGap: Int = 1) -> [UInt8] {
        let total = Int((Double(n * ms) / 1000.0 * Double(hz) / ClockTest.timPsc1).rounded())
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16) }
        var d: [UInt8] = [1, UInt8(reason), UInt8(n), UInt8(wrong), UInt8(long), UInt8(mismatch), UInt8(invalid), UInt8(dc)]
        d += [0x26, 0x12, 0x29, 0x01, 0x10, 0x30, 0x05, 1]
        d += le32(hz) + le32(total) + le16(n > 0 ? ms : 0) + le16(n > 0 ? ms : 0) + le16(maxGap)
        for _ in 0..<n { d += le16(ms) }
        return d
    }

    func testDecode() throws {
        let r = try XCTUnwrap(ClockTestResult(result(wrong: 1, dc: 1)))
        XCTAssertEqual([r.version, r.reason, r.n, r.wrong, r.dc], [1, 0, 60, 1, 1])
        XCTAssertEqual(r.regs, [0x26, 0x12, 0x29, 0x01, 0x10, 0x30, 0x05])
        XCTAssertEqual([r.hz, r.maxMs, r.minMs, r.maxGap], [4_194_304, 1000, 1000, 1])
        XCTAssertEqual(r.intervals.count, 60)
        XCTAssertEqual(result().count, ClockTest.resultMax)
        XCTAssertNil(ClockTestResult(Array(result()[..<29])))
        XCTAssertNil(ClockTestResult(Array(result()[..<100])))
    }

    func testVerdicts() throws {
        XCTAssertTrue(try XCTUnwrap(ClockTestResult(result())).verdict.0.hasPrefix("normal: 1.0000 s per chip second"))
        XCTAssertTrue(try XCTUnwrap(ClockTestResult(result(ms: 1029))).verdict.0.hasPrefix("normal"))
        XCTAssertTrue(try XCTUnwrap(ClockTestResult(result(ms: 1031))).verdict.0.hasPrefix("FAULT: the clock chip runs 3.1 % slow"))
        XCTAssertTrue(try XCTUnwrap(ClockTestResult(result(ms: 960))).verdict.0.hasPrefix("FAULT: the clock chip runs 4.0 % fast"))
        XCTAssertTrue(try XCTUnwrap(ClockTestResult(result(ms: 250))).verdict.0.hasPrefix("FAULT: the clock chip runs 4.0 times fast"))
        let slow = try XCTUnwrap(ClockTestResult(result(reason: 2, n: 37, ms: 4000, long: 37)))
        XCTAssertTrue(slow.verdict.0.contains("FAULT: the clock chip runs 4.0 times slow"))
        XCTAssertTrue(try XCTUnwrap(ClockTestResult(result(reason: 1, n: 0))).verdict.0.contains("did not count"))
        for reason in [3, 4, 5, 6] {
            let v = try XCTUnwrap(ClockTestResult(result(reason: reason, n: 10))).verdict.0
            XCTAssertTrue(v.hasPrefix("not finished: ") && v.contains("run the test again"), v)
        }
    }

    func testFindings() throws {
        let f = try XCTUnwrap(ClockTestResult(result(wrong: 2, mismatch: 1, invalid: 1, dc: 1))).verdict.1.joined(separator: " ")
        for w in ["skipped or repeated a second 2", "read differently twice", "outside its range", "low supply"] {
            XCTAssertTrue(f.contains(w), w)
        }
        let b = try XCTUnwrap(ClockTestResult(result(ms: 1040, wrong: 1, maxGap: 80))).verdict
        XCTAssertEqual(b.0, "no verdict: the meter was busy during the test - run the test again")
        XCTAssertTrue(b.1[0].contains("the meter was busy"))
        XCTAssertFalse(b.1.contains { $0.contains("skipped") })
    }

    func testAppRate() {
        XCTAssertNil(ClockTest.appRate([]))
        XCTAssertNil(ClockTest.appRate([(0, 1), (1, 1)]))
        let s = (0...40).map { (Double($0), $0 / 4) }
        XCTAssertEqual(ClockTest.appRate(s) ?? 0, 0.25, accuracy: 1e-9)
        let z = (0..<7).map { (Double($0), 0) } + (0..<59).map { (7.0 + Double($0), 1 + $0) }   // 0 until the second edge
        XCTAssertEqual(ClockTest.appRate(z) ?? 0, 1.0, accuracy: 1e-9)
    }

    func testLogLines() throws {
        let lines = try XCTUnwrap(ClockTestResult(result())).logLines(samples: [])
        XCTAssertTrue(lines[0].hasPrefix("verdict      normal"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("registers    year 26, month 12") })
        XCTAssertEqual(lines.filter { $0.hasPrefix("ms ") }.count, 6)
    }
}
