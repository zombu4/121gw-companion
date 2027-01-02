// MODULE: the BLE112 module with our module firmware: its state, its settings, the backup of its firmware and the
// install or restore through the meter (companion MODULE page).  Shown only for that module.

import Meter121Kit
import SwiftUI
import UniformTypeIdentifiers

struct ModuleView: View {
    @EnvironmentObject var meter: MeterController
    @EnvironmentObject var link: MeterLink
    @Environment(\.colorScheme) private var scheme
    @State private var name = ""
    @State private var power = -1                // -1: auto
    @State private var speed = 0                 // 0: not read yet
    @State private var importing = false
    @State private var confirming = false
    @State private var word = ""
    @State private var fileError: String?

    var page: ModulePageState { meter.modpage }
    var off: Bool { page.busy || !meter.connected }

    var body: some View {
        BenchPage(title: "Module", wideWidth: 900) {
            status
            info
            Hairline()
            settingsPart
            Hairline()
            firmwarePart
        }
        .navigationTitle("Module")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { fill(page.settings) }
        .onChange(of: page.settings) { _, s in fill(s) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            fileError = nil
            guard case let .success(url) = result else { return }
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            guard let d = try? Data(contentsOf: url, options: .mappedIfSafe), d.count <= Module.flashSize else {
                fileError = "the file could not be read or is larger than \(Module.flashSize) bytes"
                return
            }
            meter.moduleStage(name: url.lastPathComponent, data: [UInt8](d))
        }
        .sheet(isPresented: $confirming, onDismiss: { word = "" }) { confirmSheet }
    }

    // MARK: pieces

    @ViewBuilder var status: some View {
        if page.busy {
            VStack(alignment: .leading, spacing: 4) {
                Caption(page.op + "…")
                Text(page.message).font(.footnote)
                if page.total > 0 {
                    ProgressView(value: Double(page.done), total: Double(page.total)).tint(Bench.accent(scheme))
                } else {
                    ProgressView().tint(Bench.accent(scheme))
                }
                Text("Keep the phone near the meter and this app open until the step is done.")
                    .font(.caption).foregroundStyle(Bench.dim(scheme))
            }
        } else if let e = page.error {
            Text("Failed: " + e).font(.footnote).foregroundStyle(Bench.bad).textSelection(.enabled)
        } else if !page.message.isEmpty {
            Text(page.message).font(.footnote).foregroundStyle(Bench.dim(scheme))
        }
    }

    @ViewBuilder var info: some View {
        HStack {
            Caption("Module")
            Spacer()
            Button("Read") {
                fill(page.settings)
                meter.moduleRead()
            }
            .benchButton(accent: true)
            .disabled(off)
        }
        Text("Our firmware of the meter's BLE112 module: its state, its settings, and whether this meter follows its speed and writes its firmware.")
            .font(.caption).foregroundStyle(Bench.dim(scheme))
        VStack(spacing: 0) {
            ValueRow(label: "Firmware", value: link.stats.moduleVersion.map { $0.isEmpty ? "before M-1.00" : $0 } ?? "—")
            if let s = page.state {
                ValueRow(label: "Speed", value: s.speed.map(String.init) ?? "—")
                ValueRow(label: "Signal", value: s.rssi.map { "\($0) dBm" } ?? "none")
                ValueRow(label: "Last link end", value: s.endText)
                ForEach(Array(s.counters.enumerated()), id: \.offset) { _, c in
                    if c.count != 0 { ValueRow(label: c.name, value: "\(c.count)") }
                }
            }
            ValueRow(label: "Meter follows", value: page.follow.map {
                $0 ? "yes: speed changes and firmware installs" : "no (firmware F-1.51 built with BLE_BAUD_PROBE = 1 needed)"
            } ?? "—")
            if let d = page.dump {
                ValueRow(label: "Last read-out", value: "\(Module.dumpResult(d)) (run \(Module.statusParts(d).run))")
            }
            if let w = page.write { ValueRow(label: "Last write", value: Module.writeResult(w)) }
        }
    }

    @ViewBuilder var settingsPart: some View {
        Caption("Settings")
        HStack {
            Text("Name").foregroundStyle(Bench.dim(scheme))
            TextField("1 to \(Module.nameMax) characters", text: $name)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
        }
        HStack {
            Text("Transmit power").foregroundStyle(Bench.dim(scheme))
            Spacer()
            Picker("Transmit power", selection: $power) {
                Text("auto").tag(-1)
                ForEach(0..<16, id: \.self) { Text("\($0)").tag($0) }
            }
            .labelsHidden()
        }
        Picker("Speed", selection: $speed) {
            ForEach(Module.speeds, id: \.self) { Text(String($0)).tag($0) }
        }
        .pickerStyle(.segmented)
        Text("A new speed: the app leaves the meter for 25 s while the meter switches the module off and on, then connects again and checks it. The meter must follow the module's speed (see Module).")
            .font(.caption).foregroundStyle(Bench.dim(scheme))
        HStack {
            Button("Apply") { meter.moduleSettings(power: power < 0 ? nil : power, speed: speed, name: name) }
                .benchButton(accent: true)
                .disabled(off || page.settings == nil)
            Spacer()
        }
    }

    @ViewBuilder var firmwarePart: some View {
        Caption("Firmware")
        Text("Needs the meter's debug wires to the module. A backup reads the whole module to the card (BLE112.BIN) and copies it here; an install makes a fresh backup first. Press Read first: both need a meter that follows.")
            .font(.caption).foregroundStyle(Bench.dim(scheme))
        HStack {
            Button("Backup") { meter.moduleBackup() }.benchButton().disabled(off || page.follow != true)
            Spacer()
        }
        Text(page.backup.map { "backup: " + $0.url.lastPathComponent } ?? "no backup of this module yet")
            .font(.caption).foregroundStyle(Bench.dim(scheme))
        HStack {
            Button("Choose file…") { importing = true }.benchButton().disabled(page.busy)
            Spacer()
        }
        if let f = page.staged {
            Text(f.name + (f.ours ? " (our module firmware)" : " (a backup)")).font(.caption).foregroundStyle(Bench.dim(scheme))
        }
        if let fileError { Text(fileError).font(.footnote).foregroundStyle(Bench.bad) }
        HStack {
            Button("Install") { confirming = true }
                .benchButton(accent: true)
                .disabled(off || page.staged == nil || page.follow != true)
            Spacer()
        }
        Text("If a write stops after the module was erased, its Bluetooth stays off: take the meter's batteries out and in again, with BLEF.BIN, BLEF.RUN and BLE112.BIN still on the card; the meter repeats the write.")
            .font(.caption).foregroundStyle(Bench.dim(scheme))
    }

    var confirmSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Write \(page.staged?.name ?? "") to the Bluetooth module").font(.headline)
                    Text("First a fresh backup of the module is made. Then the meter writes the module through its debug wires; the module's Bluetooth is off meanwhile and the app connects again afterwards.")
                        .font(.callout)
                    Text("If the write stops after the module was erased: take the meter's batteries out and in again, with BLEF.BIN, BLEF.RUN and BLE112.BIN still on the card.")
                        .font(.callout)
                    TextField("Type MODULE to go on", text: $word)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    Button("Install") {
                        meter.moduleInstall(confirm: word)
                        confirming = false
                    }
                    .benchButton(accent: true)
                    .disabled(word != "MODULE" || off)
                }
                .padding(16)
            }
            .navigationTitle("Check first")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { confirming = false } } }
        }
    }

    func fill(_ s: Module.Settings?) {
        guard let s else { return }
        name = s.name
        power = s.power ?? -1
        speed = s.speed
    }
}
