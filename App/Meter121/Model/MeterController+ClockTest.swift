// The clock test of the controller (firmware F-1.55 on, Meter121Kit ClockTest.swift; companion app.py
// clock_test_start): runs the meter's clock chip test, counts its seconds against the phone's clock, writes the log
// file for the share sheet.

import Foundation
import Meter121Kit
import UIKit

struct ClockTestState {
    var running = false
    var steps = 0
    var elapsed = 0.0
    var verdict = ""
    var findings: [String] = []
    var error: String?
    var file: URL?
    var done = false                  // a test has ended since the app started (the done notice is shown)
}

extension MeterController {
    /// Why the clock test cannot run now, nil when it can.
    var clockTestRefusal: String? {
        if !connected { return "not connected to a meter" }
        if !has(.clockTest) { return "the clock test needs firmware F-1.55 or newer (this meter: \(version ?? "unknown")); update the firmware first" }
        if clockTest.running { return "the clock test is already running" }
        return nil
    }

    func clockTestRun() async {
        if let r = clockTestRefusal {
            clockTest = ClockTestState(error: r, done: true)
            return
        }
        clockTest = ClockTestState(running: true)
        var samples: [(Double, Int)] = []
        var result: ClockTestResult?
        var failure: String?
        let t0 = Date()
        do {
            result = try await ops("clock test", needDesk: false, wait: 2.5) { _ -> ClockTestResult in
                let c = self.cardClient()
                let (st, _, _) = try await c.request(ClockTest.start, [0], timeout: 2, retries: 2, answer: CardProtocol.answerHead)
                if st == ClockTest.stNotNow { throw OpsError.refused("the meter cannot run the clock test now: stop logging first (or leave calibration mode, or wait for its restart)") }
                if st != 0 { throw OpsError.refused("the meter refused the clock test (status \(st))") }
                self.event("clock test started")
                while true {
                    let e = Date().timeIntervalSince(t0)
                    self.clockTest.elapsed = e
                    if e > ClockTest.appLimit {
                        throw OpsError.refused("the meter did not finish the clock test within \(Int(ClockTest.appLimit)) s")
                    }
                    let (s, field, data) = try await c.request(ClockTest.result, timeout: 2, retries: 2,
                                                               answer: CardProtocol.answerHead + ClockTest.resultMax)
                    if s == ClockTest.stBusy {
                        samples.append((Date().timeIntervalSince(t0), field))
                        self.clockTest.steps = field
                    } else if s == ClockTest.stDone {
                        guard let r = ClockTestResult(data) else { throw OpsError.refused("the clock test result was too short (\(data.count) bytes)") }
                        return r
                    } else {
                        throw OpsError.refused("the meter answered the clock test result with status \(s)")
                    }
                    await self.sleep(ClockTest.poll)
                }
            }
        } catch {
            failure = error.localizedDescription
        }
        var st = ClockTestState(done: true)
        st.steps = clockTest.steps
        st.elapsed = clockTest.elapsed
        if let r = result { (st.verdict, st.findings) = r.verdict }
        st.error = failure
        st.file = clockTestSave(result, samples, failure)
        clockTest = st
        event("clock test: " + (failure.map { "failed: " + $0 } ?? st.verdict))
    }

    /// The log written to a temporary file for the share sheet.
    private func clockTestSave(_ result: ClockTestResult?, _ samples: [(Double, Int)], _ error: String?) -> URL? {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var out = ["121GW iPhone app clock test",
                   "written      \(df.string(from: Date()))",
                   "app          \(AppInfo.version)",
                   "system       \(UIDevice.current.systemName) \(UIDevice.current.systemVersion), \(UIDevice.current.model)",
                   "firmware     \(version ?? fwKind.rawValue)",
                   ""]
        if let error { out.append("error        \(error)") }
        if let r = result {
            out += r.logLines(samples: samples)
        } else if let last = samples.last {
            out.append("app          \(last.1) steps counted by the meter before the end")
        }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("121GW-clocktest-\(f.string(from: Date())).txt")
        do {
            try Data(Self.anonymise(out.joined(separator: "\n") + "\n").utf8).write(to: u, options: .atomic)
            return u
        } catch {
            event("clock test log: \(error.localizedDescription)")
            return nil
        }
    }
}
