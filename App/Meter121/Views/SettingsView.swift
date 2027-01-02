// SETTINGS: this app's own settings (the meter's SETUP settings are on the meter): CSV format, colours, the style of
// the reading and its colour, time server and clock on connect, extended diagnosis, the offline window, reset.

import Meter121Kit
import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject var meter: MeterController
    @Environment(\.colorScheme) private var scheme
    @State private var server = ""
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section("Recordings") {
                Picker("CSV format", selection: $meter.prefs.csvFormat) {
                    Text(", and decimal point").tag("comma")
                    Text("; and decimal comma").tag("semicolon")
                }
                Text("Recordings are kept in the Files app under On My iPhone › 121GW.").font(.footnote).foregroundStyle(.secondary)
            }
            Section("Colours") {
                Picker("Colours", selection: $meter.prefs.theme) {
                    Text("System").tag(Theme.system)
                    Text("Dark").tag(Theme.dark)
                    Text("Light").tag(Theme.light)
                }
                .pickerStyle(.segmented)
                Picker("Reading", selection: $meter.prefs.digits) {
                    ForEach(DigitStyle.allCases) { Text($0.label).tag($0) }
                }
            }
            readingColorSection
            Section("Meter clock") {
                TextField("Time server", text: $server)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .onSubmit { save() }
                Toggle("Set the clock after every connection", isOn: $meter.prefs.clockOnConnect)
            }
            Section("Firmware updates") {
                Picker("Check for updates", selection: $meter.prefs.updateCheck) {
                    ForEach(UpdateCheck.allCases) { Text($0.label).tag($0) }
                }
            }
            Section("Diagnosis") {
                Toggle("Extended diagnosis", isOn: $meter.prefs.extendedDiagnosis)
                Text("With firmware F-1.15 or newer the meter counts its link errors; the diagnosis report shows them. Applies from the next connection.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("Show \"meter offline\" after a minute", isOn: $meter.prefs.offlineWindow)
            }
            Section {
                Button("Reset all settings", role: .destructive) { confirmReset = true }
            }
        }
        .navigationTitle("App settings")
        .onAppear { server = meter.prefs.ntpServer }
        .onDisappear { save() }
        .confirmationDialog("Reset all settings of this app?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) {
                meter.prefs = Preferences()
                server = meter.prefs.ntpServer
            }
        }
    }

    /// The stored reading colour of the theme shown now.
    private var storedColor: String {
        scheme == .dark ? meter.prefs.readingColorDark : meter.prefs.readingColorLight
    }

    // the free picker sets the colour of the theme shown now only
    private var customColor: Binding<Color> {
        Binding(get: {
            Color(ReadingColor.resolve(storedColor, dark: scheme == .dark))
        }, set: { color in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let c = UIColor(color).cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components,
                  c.count >= 3 else { return }
            let hex = RGB(Double(c[0]), Double(c[1]), Double(c[2])).hex        // clamps to 0...1
            // the colour already shown handed back: "auto" stays "auto"
            if hex == ReadingColor.resolve(storedColor, dark: scheme == .dark).hex { return }
            if scheme == .dark { meter.prefs.readingColorDark = hex } else { meter.prefs.readingColorLight = hex }
        })
    }

    private var readingColorSection: some View {
        let shown = ReadingColor.resolve(storedColor, dark: scheme == .dark)
        // the marks follow the theme shown now (the desktop's drawReadingColor); a tap sets both themes
        let automatic = storedColor == ReadingColor.auto
        return Section("Reading colour") {
            Button {
                setColors(ReadingColor.auto, ReadingColor.auto)
            } label: {
                HStack {
                    Text("Auto").foregroundStyle(Bench.ink(scheme))
                    Spacer()
                    if automatic { Image(systemName: "checkmark").foregroundStyle(Bench.accent(scheme)) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(automatic ? .isSelected : [])
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))], spacing: 8) {
                ForEach(ReadingColor.presets) { p in
                    let selected = storedColor == (scheme == .dark ? p.dark : p.light)
                    Button {
                        setColors(p.dark, p.light)
                    } label: {
                        Circle()
                            .fill(Color(ReadingColor.resolve(scheme == .dark ? p.dark : p.light, dark: scheme == .dark)))
                            .overlay(Circle().stroke(Bench.hairline(scheme), lineWidth: 1))
                            .frame(width: 30, height: 30)
                            .padding(4)
                            .overlay(Circle().stroke(selected ? Bench.ink(scheme) : Color.clear, lineWidth: 2))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)         // each swatch its own tap target inside the form's row
                    .accessibilityLabel(p.name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            ColorPicker("Custom", selection: customColor, supportsOpacity: false)
            VStack(alignment: .leading, spacing: 6) {
                SevenSegmentText(text: "8.8", cells: 2, lit: Color(shown), height: 56, style: meter.prefs.digits)
                    .frame(maxWidth: .infinity)
                    .padding(12)
                    .background(Bench.panel(scheme))
                    .overlay(Rectangle().stroke(Bench.hairline(scheme), lineWidth: 0.5))
                if ReadingColor.contrast(shown, ReadingColor.panel(dark: scheme == .dark)) < 3 {
                    Text("low contrast").font(.footnote).foregroundStyle(warningColor)
                }
            }
            Text("Auto and the swatches set the dark and the light theme; Custom sets the theme shown now.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // Warning text: Bench.bad is only about 3.2:1 on the light form's white, so light mode takes the dark red #b0201a,
    // 6.8:1 on #ffffff (WCAG contrast formula).
    private var warningColor: Color {
        scheme == .dark ? Bench.bad : Color(red: 176.0 / 255, green: 32.0 / 255, blue: 26.0 / 255)
    }

    // both themes in one assignment: the observer of prefs saves the complete pair once
    private func setColors(_ dark: String, _ light: String) {
        var p = meter.prefs
        p.readingColorDark = dark
        p.readingColorLight = light
        meter.prefs = p
    }

    func save() {
        let s = server.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty { meter.prefs.ntpServer = s } else { server = meter.prefs.ntpServer }
    }
}
