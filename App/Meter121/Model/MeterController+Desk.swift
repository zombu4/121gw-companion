// Page Ld operations of the controller (companion app.py: card_*, settings_*, diag_read): the SD card, the meter's
// SETUP settings and the transfer diagnosis.  Each runs with the link to itself (ops) and needs the page Ld.

import Foundation
import Meter121Kit

struct CardState {
    var files: [CardFile] = []
    var listed = false
    var free: Int?
    var total: Int?
    var op = ""                       // "list", "info", "download", "delete", "sync", "format" while busy
    var progress = 0.0
    var error: String?
    var result = ""
    var lastSync: Date?
    var busy: Bool { !op.isEmpty }
}

struct SettingsState {
    var items: [SettingItem] = []
    var error: String?
}

struct DiagState {
    var values: [Int] = []
    var text = ""
}

extension MeterController {

    static var cardFolder: URL { Recorder.folder.appendingPathComponent("card", isDirectory: true) }

    /// Seconds of one link-2 block at the current pace, 0 without link 2 (CardClient.l2Wait sizes each wait from it).
    var l2BlockTime: Double {
        guard l2c.on else { return 0 }
        return Double(Self.paceTicks[l2c.pace]) * Link2Block.tick
    }

    /// Card answers in small, adaptive pieces on every old BLE112 link, link 2 on or off: link 2 repairs damaged bytes
    /// inside a block, but a block the phone's Bluetooth loses takes the whole answer with it (GitHub issue 49).
    var smallPieces: Bool { carefulWanted }

    /// READZ for card reads: true from F-1.32; nil while the version is not known (asked once); false otherwise.
    var packedCard: Bool? {
        if has(.packed) { return true }
        if version == nil && fwKind != .other { return nil }
        return false
    }

    func cardClient() -> CardClient {
        let c = CardClient(send: { [link] in try await link.send($0) }, answers: extAnswers)
        c.blockTime = l2BlockTime
        c.received = { [link] in link.received.value }
        return c
    }

    private func newCard(_ c: CardClient) -> Card {
        Card(client: c, careful: smallPieces, packed: packedCard, ahead: link.module == .own,
             aheadBytes: BluetoothModule.aheadBytes(mtu: link.mtu), inflate: Zip.inflate)
    }

    /// Run a card operation in the background of the page: one at a time, its progress and result in `card`.
    func cardRun(_ op: String, _ job: @escaping @MainActor (Card, CardClient) async throws -> Void) {
        guard !card.busy else { return }
        card.op = op
        card.progress = 0
        card.error = nil
        card.result = ""
        Task {
            do {
                try await ops(op) { _ in
                    let c = self.cardClient()
                    let link = self.link
                    c.damage = { link.l2Damage() }          // E1h: careful pieces sent again early; pagers keep nil
                    self.cardCancel = { c.cancelled = true }
                    try await job(self.newCard(c), c)
                }
            } catch {
                card.error = error.localizedDescription
                event("card \(op): \(error.localizedDescription)")
            }
            cardCancel = nil
            card.op = ""
        }
    }

    func cardList() {
        cardRun("list") { card, _ in
            let files = try await card.list()
            let info = try await card.info()
            self.card.files = files
            self.card.listed = true
            self.card.free = info.free
            self.card.total = info.total
            self.card.result = "\(files.count) files"
        }
    }

    func cardDownload(_ f: CardFile) {
        cardRun("download") { card, _ in
            let u = try await card.download(f.name, to: Self.cardFolder, size: f.size) { @Sendable done, total in
                Task { @MainActor in self.card.progress = total > 0 ? Double(done) / Double(total) : 1 }
            }
            self.card.result = "saved \(u.lastPathComponent) (Files: 121GW › card)"
            self.event("card download: \(f.name), \(f.size) bytes")
        }
    }

    func cardDelete(_ f: CardFile) {
        cardRun("delete") { card, _ in
            try await card.delete(f.name)
            self.card.files = try await card.list()
            self.card.result = "deleted \(f.name)"
        }
    }

    func cardSync() {
        cardRun("sync") { card, _ in
            let r = try await card.sync(to: Self.cardFolder) { @Sendable done, total in
                Task { @MainActor in self.card.progress = total > 0 ? Double(done) / Double(total) : 1 }
            }
            self.card.lastSync = Date()
            self.card.result = "\(r.copied) copied, \(r.unchanged) unchanged" + (r.skipped.isEmpty ? "" : ", \(r.skipped.count) skipped")
            self.event("card sync: \(self.card.result)")
        }
    }

    /// Format the card as exFAT (F-1.09 on with the two-part bootloader), after the user typed FORMAT.
    func cardFormat(confirm: String) {
        guard confirm == "FORMAT" else {
            card.error = "type FORMAT to format the card"
            return
        }
        cardRun("format") { card, _ in
            try await card.format()
            self.card.files = []
            self.card.result = "the card was formatted"
            self.event("card formatted")
        }
    }

    func cardStop() { cardCancel?() }

    // MARK: settings

    func settingsClient(_ c: CardClient) -> SettingsClient {
        SettingsClient(client: c, hunt: has(.hunt), quiet: has(.quiet), paged: carefulWanted && has(.linkAdapt),
                       userCont: has(.userContinuity), clamp: has(.clamp))
    }

    func settingsGet() async {
        settings.error = nil
        do {
            let (items, interval) = try await ops("settings", needDesk: !has(.meterAPI)) { _ in try await self.settingsClient(self.cardClient()).read() }
            settings.items = items
            rememberLogging(items, interval: interval)
        } catch {
            settings.error = error.localizedDescription
        }
    }

    /// The meter's logging interval In and change threshold Ch, kept as the starting values of the Log page's trigger.
    private func rememberLogging(_ items: [SettingItem], interval: Int?) {
        if let ch = items.first(where: { $0.id == MeterSettings.changeID }) { prefs.meterLogChange = ch.value }
        if let interval { prefs.meterLogInterval = interval }
    }

    func settingsPut(_ id: Int, _ value: Int) async {
        settings.error = nil
        do {
            settings.items = try await ops("settings", needDesk: !has(.meterAPI)) { _ in try await self.settingsClient(self.cardClient()).put(id, value) }
            rememberLogging(settings.items, interval: nil)
            if let i = settings.items.first(where: { $0.id == id }) { event("setting \(i.code) set to \(i.text)") }
        } catch {
            settings.error = error.localizedDescription
        }
    }

    // MARK: diagnosis

    func diagRead() async {
        let n = (versionNumber.map { $0 >= Version(1, 1, 1) } ?? false) ? TransferDiagnosis.count : TransferDiagnosis.baseCount
        do {
            let stallsWanted = has(.readStall)
            let (v, stalls) = try await ops("diagnosis") { s -> ([Int], Int?) in
                var out: [Int] = []
                for i in 0..<n { out.append(try await s.statusValue(i)) }
                return (out, stallsWanted ? try await s.statusValue(TransferDiagnosis.stallIndex) : nil)
            }
            diag = DiagState(values: v, text: TransferDiagnosis.explain(v, stalls: stalls))
        } catch {
            diag = DiagState(values: [], text: error.localizedDescription)
        }
    }
}
