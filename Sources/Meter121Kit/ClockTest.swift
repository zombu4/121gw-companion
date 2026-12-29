// The clock test (firmware F-1.55 on, IMP-77, firmware rtc/clktest.s; companion meter121/clocktest.py): the meter times
// its clock chip (NJU6350) against its crystal-trimmed run clock and checks the chip's registers; the app counts the
// chip's seconds against the phone's clock at the same time.  Protocol, decoding, verdict and log lines.
//
// Meter API (CardClient.request):
//   0x1D CLKTEST, payload 1 byte: 0 start (a start while one runs starts it again), 1 stop.  Status 0 started, 3 not
//        now (logging), 0x22 a wrong payload.
//   0x1E CLKRESULT: status 0x20 no test since power-on; 0x26 running, field = steps counted so far; 0 ended, field = the
//        test's version, data = the result (ClockTestResult).

import Foundation

public enum ClockTest {
    public static let start: UInt8 = 0x1D
    public static let result: UInt8 = 0x1E
    public static let stDone = 0, stNotNow = 3, stArg = 0x22, stNone = 0x20, stBusy = 0x26
    public static let head = 30                     // result bytes before the intervals
    public static let steps = 60                    // seconds the meter times (CT_STEPS)
    public static let resultMax = head + 2 * steps  // 150 bytes
    public static let timPsc1 = 261.0               // MSI cycles per TIM2 count (sys/main.s TIM2 PSC 260)
    public static let normalPct = 3.0               // "normal" within 3 %: the trimmed MSI's drift over temperature
    public static let busyTicks = 50                // a main loop gap above 0.5 s: run the test again
    public static let appLimit = 200.0              // the meter ends after 150 s at most; the app waits this long
    public static let poll = 1.0                    // the app asks for the result once a second

    public static let reasons: [Int: String] = [
        0: "completed (60 seconds timed)",
        1: "no new second for 5 s: the clock chip stopped or runs more than 5 times slow",
        2: "time limit of 150 s reached",
        3: "stopped by the app",
        4: "interrupted: the meter switched its run clock (card access or logging)",
        5: "interrupted: the clock was set during the test",
        6: "interrupted: the meter went to sleep",
    ]
    static let regNames = ["year", "month", "date", "day of week", "hour", "minute", "second"]

    /// Chip seconds per phone second from the app's own samples (phone time, steps counted), nil without two changes.
    public static func appRate(_ samples: [(Double, Int)]) -> Double? {
        // the count is 0 until the meter's second edge, so the first sample is not a change
        guard var last = samples.first?.1 else { return nil }
        var ch: [(Double, Int)] = []
        for s in samples.dropFirst() where s.1 != last {
            ch.append(s)
            last = s.1
        }
        guard ch.count >= 2, let a = ch.first, let b = ch.last, b.0 > a.0 else { return nil }
        return Double(b.1 - a.1) / (b.0 - a.0)
    }
}

public struct ClockTestResult: Equatable, Sendable {
    public let version, reason, n, wrong, long, mismatch, invalid, dc, ckStatus: Int
    public let regs: [Int]
    public let hz, total: Int
    public let maxMs, minMs, maxGap: Int
    public let intervals: [Int]

    /// nil when the bytes are too few for the steps they name.
    public init?(_ d: [UInt8]) {
        guard d.count >= ClockTest.head else { return nil }
        let n = Int(d[2])
        guard d.count >= ClockTest.head + 2 * n else { return nil }
        func u16(_ i: Int) -> Int { Int(d[i]) | Int(d[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        version = Int(d[0]); reason = Int(d[1]); self.n = n; wrong = Int(d[3]); long = Int(d[4])
        mismatch = Int(d[5]); invalid = Int(d[6]); dc = Int(d[7]); regs = d[8..<15].map(Int.init); ckStatus = Int(d[15])
        hz = u32(16); total = u32(20); maxMs = u16(24); minMs = u16(26); maxGap = u16(28)
        intervals = (0..<n).map { u16(ClockTest.head + 2 * $0) }
    }

    /// Run-clock seconds per chip second (1.0 = right), nil without a timed step.
    public var secondsPerStep: Double? {
        guard n > 0, hz > 0 else { return nil }
        return Double(total) * ClockTest.timPsc1 / Double(hz) / Double(n)
    }

    /// "4.0 times slow", "3.5 % fast" and the like for k run-clock seconds per chip second.
    static func howFar(_ k: Double) -> String {
        if k >= 1.5 { return String(format: "%.1f times slow", k) }
        if k <= 1 / 1.5 { return String(format: "%.1f times fast", 1 / k) }
        return String(format: "%.1f %% ", abs(k - 1.0) * 100.0) + (k > 1 ? "slow" : "fast")
    }

    /// (short verdict, findings).
    public var verdict: (String, [String]) {
        var found: [String] = []
        let busy = maxGap > ClockTest.busyTicks
        if [3, 4, 5, 6].contains(reason) {
            return ("not finished: " + (ClockTest.reasons[reason] ?? "") + " - run the test again", found)
        }
        if busy {
            found.append(String(format: "the meter was busy for %.1f s during the test, so seconds can have passed " +
                                "unseen: run the test again with the meter left alone", Double(maxGap) * 0.01002))
        }
        var head: String
        if busy && !(reason == 1 && n == 0) {
            head = "no verdict: the meter was busy during the test - run the test again"
        } else if reason == 1 && n == 0 {
            head = "FAULT: the clock chip did not count (stopped, or more than 5 times slow)"
        } else if let k = secondsPerStep {
            let pct = (k - 1.0) * 100.0
            if abs(pct) <= ClockTest.normalPct {
                head = String(format: "normal: %.4f s per chip second (%+.2f %%, within the %.0f %% the meter can tell)",
                              k, pct, ClockTest.normalPct)
            } else {
                head = "FAULT: the clock chip runs " + Self.howFar(k) + String(format: " (%.3f s per chip second)", k)
            }
            if reason == 1 { head += "; then it stopped counting" }
        } else {
            head = "no second was timed"
        }
        if wrong > 0 && !busy { found.append("the clock chip skipped or repeated a second \(wrong) time(s)") }
        if mismatch > 0 { found.append("\(mismatch) register(s) read differently twice in a row (faulty readings)") }
        if invalid > 0 { found.append("\(invalid) register(s) held a value outside its range (faulty readings)") }
        if dc > 0 {
            found.append("the clock chip has flagged a low supply since its last power-up or clock setting (its " +
                         "backup cell CR1220 or the supply was low)")
        }
        return (head, found)
    }

    /// The clock test's part of the log file.
    public func logLines(samples: [(Double, Int)]) -> [String] {
        var out: [String] = []
        let (head, found) = verdict
        out.append("verdict      \(head)")
        for f in found { out.append("             \(f)") }
        out.append("end          \(ClockTest.reasons[reason] ?? "reason \(reason)")")
        out.append("steps        \(n) timed, \(wrong) not the next second, \(long) longer than 1.5 s")
        out.append("meter        " + (secondsPerStep.map { String(format: "%.5f run-clock seconds per chip second", $0) } ?? "-"))
        out.append("app          " + (ClockTest.appRate(samples).map {
            String(format: "%.3f chip seconds per phone second (counted by the app, about 1 s of uncertainty over the run)", $0)
        } ?? "-"))
        out.append("run clock    \(hz) Hz used (\(Frames.mclockStatus[ckStatus] ?? "status \(ckStatus)"))")
        out.append("intervals    shortest \(minMs) ms, longest \(maxMs) ms; largest meter busy gap " +
                   "\(Int((Double(maxGap) * 10.02).rounded())) ms")
        let regText = zip(ClockTest.regNames, regs).map { $0.0 + " " + String(format: "%02X", $0.1) }.joined(separator: ", ")
        out.append("registers    \(regText) (BCD as read at the start); \(mismatch) read twice differently, " +
                   "\(invalid) out of range; low-supply flag \(dc)")
        var i = 0
        while i < intervals.count {
            let part = intervals[i..<min(i + 10, intervals.count)].map { String(format: "%5d", $0) }.joined(separator: " ")
            out.append(String(format: "ms %2d..%2d    ", i + 1, min(i + 10, intervals.count)) + part)
            i += 10
        }
        return out
    }
}
