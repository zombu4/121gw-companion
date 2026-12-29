// METER: what runs on the meter (firmware, bootloader), the link, the clock, page Ld and the event log
// (companion METER page).

import Meter121Kit
import SwiftUI

struct MeterInfoView: View {
    @EnvironmentObject var meter: MeterController
    @EnvironmentObject var link: MeterLink
    @Environment(\.colorScheme) private var scheme
    @State private var clockBusy = false
    @State private var clockError: String?
    @State private var leaveError: String?
    @State private var reportURL: URL?
    @State private var reporting = false
    @State private var clockNotice = false

    var firmwareText: String {
        switch meter.fwKind {
        case .fast: meter.version ?? "?"
        case .other: "not the fast build (no version answer)"
        case .unknown: meter.mode == .bootloader ? "— (update mode)" : (meter.connected ? "asking…" : "—")
        }
    }

    var bootloaderText: String {
        guard let b = meter.bootloader else { return meter.connected ? "not reported" : "—" }
        return b == "EEV" ? "EEVblog original" : b
    }

    var body: some View {
        BenchPage(title: "Meter", wideWidth: 900) {
            Caption("Meter")
            VStack(spacing: 0) {
                ValueRow(label: "Firmware", value: firmwareText)
                ValueRow(label: "Bootloader", value: bootloaderText)
                ValueRow(label: "State", value: meter.mode == .bootloader ? "update mode" : meter.desk ? "page Ld (Ld-bt)" :
                    meter.connected ? (meter.stale ? "no readings" : "readings") : "not connected")
                ValueRow(label: "This app", value: AppInfo.version)
            }
            if meter.desk {
                HStack {
                    Text("Page Ld is shown: the meter sends no readings.").font(.footnote).foregroundStyle(Bench.dim(scheme))
                    Spacer()
                    Button("Leave page Ld") {
                        Task {
                            do { try await meter.leaveLd() } catch { leaveError = error.localizedDescription }
                        }
                    }
                    .benchButton()
                    .disabled(!meter.has(.leaveLd))
                }
                if let leaveError { Text(leaveError).font(.footnote).foregroundStyle(Bench.bad) }
            }
            Hairline()
            FirmwareSection()
            Hairline()
            if link.module == .own {
                NavigationLink { ModuleView().toolbar(.visible, for: .navigationBar) } label: {
                    LinkRow(title: "Module", detail: "our module firmware: state, settings, backup, install")
                }
            }
            NavigationLink { MeterSettingsView().toolbar(.visible, for: .navigationBar) } label: {
                LinkRow(title: "Meter settings", detail: "the meter's SETUP settings (page Ld)")
            }
            NavigationLink { SettingsView() } label: {
                LinkRow(title: "App settings", detail: "recordings, colours, time server, diagnosis")
            }
            Hairline()
            Caption("Clock")
            VStack(spacing: 0) {
                ValueRow(label: "Time server", value: meter.prefs.ntpServer)
                ValueRow(label: "Last set to", value: meter.clock.last ?? "—")
                if let o = meter.clock.offset { ValueRow(label: "Phone clock offset", value: String(format: "%+.3f s", o)) }
                if !meter.clock.auto.isEmpty { ValueRow(label: "On connect", value: meter.clock.auto) }
            }
            HStack {
                Button(clockBusy ? "Setting…" : "Sync time") {
                    clockBusy = true
                    clockError = nil
                    Task {
                        do { try await meter.syncTime() } catch { clockError = error.localizedDescription }
                        clockBusy = false
                    }
                }
                .benchButton(accent: true)
                .disabled(!meter.connected || clockBusy || meter.desk)
                Spacer()
            }
            if let clockError { Text(clockError).font(.footnote).foregroundStyle(Bench.bad) }
            Hairline()
            Caption("Link")
            VStack(spacing: 0) {
                ValueRow(label: "Meter", value: link.deviceName ?? "—")
                ValueRow(label: "MTU", value: link.mtu.map(String.init) ?? "—")
                ValueRow(label: "Bluetooth module", value: link.module?.text(version: link.stats.moduleVersion) ?? "—")
                ValueRow(label: "Readings", value: meter.framesPerSecond.map { String(format: "%.1f / s", $0) } ?? "—")
                ValueRow(label: "Link 2", value: meter.l2c.on ? String(format: "on, %.1f blocks / s", MeterController.blocksPerSecond(meter.l2c.pace)) :
                    meter.link2Supported ? "asked for" : "not used")
                if meter.l2c.on {
                    let s = link.link2.stats
                    ValueRow(label: "Link 2 blocks", value: "\(s.blocks), \(s.corrected) repaired, \(s.lost) lost, \(s.partial) partial")
                }
                ValueRow(label: "Notifications", value: "\(link.stats.notifications)")
                ValueRow(label: "Damaged bytes", value: "\(link.reassembler.dropped)")
                ValueRow(label: "Heartbeat", value: "\(meter.hb.sent) sent, \(meter.hb.probes) checks, \(meter.hb.dead) dead links")
                ValueRow(label: "Disconnects", value: "\(link.stats.disconnectCount)")
            }
            Hairline()
            Caption("Transfer diagnosis (page Ld)")
            HStack {
                Button("Read diagnosis") { Task { await meter.diagRead() } }
                    .benchButton()
                    .disabled(meter.lockReason != nil)
                Spacer()
            }
            if !meter.diag.text.isEmpty {
                Text(meter.diag.text).font(.system(size: 12)).textSelection(.enabled)
                if !meter.diag.values.isEmpty {
                    Text("STATUS 0..\(meter.diag.values.count - 1): " + meter.diag.values.map(String.init).joined(separator: " "))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Bench.dim(scheme)).textSelection(.enabled)
                }
            }
            Hairline()
            Caption("Diagnosis report")
            HStack {
                Button(reporting ? "Collecting…" : "Make report") {
                    reporting = true
                    Task {
                        reportURL = await meter.saveReport()
                        reporting = false
                    }
                }
                .benchButton()
                .disabled(reporting)
                if let u = reportURL {
                    ShareLink(item: u) { Label("Share", systemImage: "square.and.arrow.up") }.benchButton(accent: true)
                }
                Spacer()
            }
            Text("One anonymised text file (versions, link details, last transfer, diagnosis, settings, events) to attach to a GitHub issue.")
                .font(.caption).foregroundStyle(Bench.dim(scheme))
            Hairline()
            Caption("Clock test")
            HStack {
                Button(meter.clockTest.running ? "Running…" : "Clock test") {
                    clockNotice = true
                    Task { await meter.clockTestRun() }
                }
                .benchButton()
                .disabled(meter.clockTest.running || meter.lockReason != nil)
                if let u = meter.clockTest.file, !meter.clockTest.running {
                    ShareLink(item: u) { Label("Share", systemImage: "square.and.arrow.up") }.benchButton(accent: true)
                }
                Spacer()
            }
            Text("The meter times its clock chip for 60 seconds (firmware F-1.55 or newer). The result is one anonymised text file to attach to a GitHub issue.")
                .font(.caption).foregroundStyle(Bench.dim(scheme))
            Hairline()
            Caption("Events")
            VStack(alignment: .leading, spacing: 3) {
                ForEach(meter.events.suffix(60).reversed()) { e in
                    HStack(alignment: .top, spacing: 8) {
                        Text(e.t.formatted(date: .omitted, time: .standard)).monospacedDigit().foregroundStyle(Bench.dim(scheme))
                        Text(e.text)
                    }
                    .font(.system(size: 12))
                }
            }
        }
        .sheet(isPresented: $clockNotice) { ClockTestNotice(open: $clockNotice).environmentObject(meter) }
    }
}

/// The clock test's notices: "leave it alone" while it runs, then the verdict and the log to share.
struct ClockTestNotice: View {
    @EnvironmentObject var meter: MeterController
    @Binding var open: Bool

    var body: some View {
        let t = meter.clockTest
        VStack(alignment: .leading, spacing: 14) {
            Text(t.running ? "Clock test running" : "Clock test done").font(.headline)
            if t.running {
                Text("Leave the meter on and connected, and do not touch the meter or this app until it is done (up to 3 minutes).")
                Text("\(t.steps) of 60 seconds timed, \(Int(t.elapsed)) s gone.").monospacedDigit()
                ProgressView(value: Double(min(t.steps, ClockTest.steps)), total: Double(ClockTest.steps))
            } else {
                if let e = t.error { Text("The test did not finish: " + e) }
                if !t.verdict.isEmpty { Text(t.verdict) }
                ForEach(t.findings, id: \.self) { Text($0) }
                if let u = t.file {
                    Text("Share the log file and attach it to the GitHub issue.")
                    ShareLink(item: u) { Label("Share log", systemImage: "square.and.arrow.up") }
                }
            }
            HStack {
                Spacer()
                Button("OK") { open = false }.disabled(t.running)
            }
        }
        .padding(24)
        .interactiveDismissDisabled(t.running)
        .presentationDetents([.medium, .large])
    }
}

struct LinkRow: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let detail: String
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Bench.ink(scheme))
                Text(detail).font(.caption).foregroundStyle(Bench.dim(scheme))
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(Bench.dim(scheme))
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}
