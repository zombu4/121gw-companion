// The Module page: the BLE112 module with our firmware (Meter121Kit.Module; companion module_ops.py).  Reads its state
// and settings, changes them (a new speed through the meter's link watch), and backs up, installs and restores its
// firmware through the meter (key codes 0xB3 and 0xBC, the meter's debug wires to the module needed).

import Foundation
import Meter121Kit

struct ModulePageState {
    var op = ""                          // "read", "settings", "backup", "install" while busy
    var message = ""
    var error: String?
    var follow: Bool?                    // the meter answered key code 0xBD
    var state: Module.State?
    var settings: Module.Settings?
    var dump: Int?                       // STATUS 120
    var write: Int?                      // STATUS 125
    var backup: (url: URL, data: [UInt8])?     // the read-out of this meter's module
    var staged: (name: String, data: [UInt8], ours: Bool)?     // the file chosen on the page
    var done = 0, total = 0              // bytes of the running transfer
    var away = false                     // the speed change keeps the app off the meter
    var meter: UUID?                     // the meter all of this belongs to
    var busy: Bool { !op.isEmpty }
}

extension MeterController {
    static let followTries = 2           // key 0xBD sent this often, followWait each, before the meter counts as silent
    static let followWait = 1.5
    static let watchArm = 1.0            // s after 0xFE before the settings write (the meter's watch is on by then)
    static let moduleAway = 25.0         // s without a connection: the meter's watch switches the module off after 15 s
                                         // without a byte and on again 5 s later (ble/heartbeat.s HB_LIMIT, HB_OFF)
    static let backWait = 60.0           // s for the link to come back after moduleAway
    static let runWait = 600.0           // s for a read-out or a whole-image write before the page gives up waiting
    static let versionBackWait = 20.0    // s for the version answer of the new connection

    static var moduleFolder: URL { Recorder.folder.appendingPathComponent("module", isDirectory: true) }

    /// A new connection: to another meter, what was read and the backup belong to the module of the old one.  The same
    /// meter comes back after each read-out, write and speed change: those keep it.
    func moduleConnection(_ id: UUID?) {
        guard id != modpage.meter else { return }
        modpage.meter = id
        modpage.backup = nil
        modpage.follow = nil
        modpage.state = nil
        modpage.settings = nil
        modpage.dump = nil
        modpage.write = nil
        modpage.error = nil
        modpage.message = ""
    }

    // MARK: steps of the page

    func moduleRead() {
        moduleRun("read") {
            self.modpage.state = try Module.parseState(try await self.link.readOwn(MeterLink.ownState))
            self.modpage.settings = try Module.decodeSettings(try await self.link.readOwn(MeterLink.ownSettings))
            let follow = try await self.moduleFollows()
            self.modpage.follow = follow
            guard follow else {                  // STATUS 125 exists only in the build that answers 0xBD
                self.modpage.dump = nil
                self.modpage.write = nil
                return
            }
            let (dump, write) = try await self.moduleStatus()
            self.modpage.dump = dump
            self.modpage.write = write
        }
    }

    func moduleSettings(power: Int?, speed: Int, name: String) {
        let data: [UInt8]
        do {
            data = try Module.encodeSettings(power: power, speed: speed, name: name)
        } catch {
            modpage.error = error.localizedDescription
            return
        }
        moduleRun("settings") {
            let old = try Module.decodeSettings(try await self.link.readOwn(MeterLink.ownSettings))
            if speed == old.speed {
                try await self.moduleWriteSettings(data)     // stored by the module when the link ends
                self.modpage.settings = try Module.decodeSettings(try await self.link.readOwn(MeterLink.ownSettings))
                self.modpage.message = "saved; the module stores it when the connection ends"
                return
            }
            guard try await self.moduleFollows() else {
                throw OpsError.refused("this meter does not follow a new module speed (it needs firmware F-1.51 built "
                                       + "with BLE_BAUD_PROBE = 1); the speed was not changed")
            }
            try await self.moduleLeaveLd()
            self.modpage.message = "changing the speed: the meter switches the module off and on (\(Int(Self.moduleAway)) s)"
            self.hbQuiet = true                      // no heartbeat while away; 0xFE once by hand
            self.modpage.away = true
            defer {
                self.hbQuiet = false
                self.modpage.away = false
            }
            let meter = self.link.deviceID ?? self.link.address
            try await self.ops("module speed", needDesk: false, wait: 2.5) { _ in
                try await self.link.send(Frames.heartbeatOn)
                await self.sleep(Self.watchArm)
                try await self.moduleWriteSettings(data)
                self.link.disconnect()               // no 0xFD: the meter's watch stays on and cycles the module
            }
            await self.sleep(Self.moduleAway)
            self.hbQuiet = false
            self.modpage.away = false
            self.link.connect(meter)
            do {
                // the version answer: the meter's bytes arrive at the new speed
                try await self.moduleWaitBack(goneFirst: false, timeout: Self.backWait)
                let st = try Module.parseState(try await self.link.readOwn(MeterLink.ownState))
                self.modpage.state = st
                guard st.speed == speed else {
                    throw OpsError.refused("the module came back at \(st.speed.map(String.init) ?? "an unknown speed") "
                                           + "instead of \(speed)")
                }
            } catch {
                throw OpsError.refused("\(error.localizedDescription); \(Module.speedLost)")
            }
            self.modpage.settings = try Module.decodeSettings(try await self.link.readOwn(MeterLink.ownSettings))
            self.modpage.message = "the module and the meter run at \(speed)"
        }
    }

    func moduleBackup() {
        moduleRun("backup") {
            try await self.moduleNeedFollow()
            let file = try await self.moduleDoBackup()
            self.modpage.message = "backup saved: \(file.url.lastPathComponent) (Files: 121GW › module)"
        }
    }

    private func moduleNeedFollow() async throws {
        guard try await moduleFollows() else {
            throw OpsError.refused("this meter does not read or write the module (it needs firmware F-1.51 built with "
                                   + "BLE_BAUD_PROBE = 1 and the debug wires to the module)")
        }
    }

    /// 0xB3: the module read out to the card as BLE112.BIN, copied to the phone with the time in its name; the backup
    /// kept for the install check.
    @discardableResult
    private func moduleDoBackup() async throws -> (url: URL, data: [UInt8]) {
        let (dump, _) = try await moduleKeyRun(Module.dumpCode,
                                               "reading the module out to the card as \(Module.backupName)")
        guard dump & 0xFF == Module.dumpDone else {
            throw OpsError.refused("read-out: \(Module.dumpResult(dump))")
        }
        modpage.message = "copying \(Module.backupName) from the card"
        let folder = Self.moduleFolder
        let path = try await ops("module backup", wait: 2.5) { _ in
            try await self.newCard(self.cardClient()).download(Module.backupName, to: folder, size: Module.flashSize) {
                @Sendable done, total in
                Task { @MainActor in
                    self.modpage.done = done
                    self.modpage.total = total
                }
            }
        }
        let data = [UInt8](try Data(contentsOf: path))
        guard data.count == Module.flashSize else {
            throw ModuleError("\(path.lastPathComponent) has \(data.count) bytes, not \(Module.flashSize)")
        }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let stamped = folder.appendingPathComponent("BLE112-\(fmt.string(from: Date())).BIN")
        if FileManager.default.fileExists(atPath: stamped.path) { try FileManager.default.removeItem(at: stamped) }
        try FileManager.default.moveItem(at: path, to: stamped)
        modpage.backup = (stamped, data)
        return (stamped, data)
    }

    /// Keep a module firmware file the user chose; checked against the backup at install.
    func moduleStage(name: String, data: [UInt8]) {
        var kept = String.UnicodeScalarView()
        for u in name.unicodeScalars where u.properties.generalCategory != .control { kept.append(u) }
        let shown = kept.isEmpty ? "file" : String(String(kept).prefix(64))
        guard data.count == Module.flashSize else {
            modpage.error = "\(shown) has \(data.count) bytes; a module firmware file has \(Module.flashSize)"
            return
        }
        modpage.error = nil
        modpage.staged = (shown, data, Module.isOurImage(data))
    }

    /// Write the chosen module firmware file (our image, or a backup of this module) through the meter.
    func moduleInstall(confirm: String) {
        guard confirm == "MODULE" else {
            modpage.error = "type MODULE to confirm"
            return
        }
        moduleRun("install") {
            guard let file = self.modpage.staged else { throw OpsError.refused("choose the module firmware file first") }
            try await self.moduleNeedFollow()
            // a fresh backup first: BLE112.BIN on the card is then this module's read-out, which the meter compares
            // page 63 with (blewrite.s bwf_p63_same), and the phone keeps a copy of what is overwritten
            let backup = try await self.moduleDoBackup()
            self.modpage.done = 0
            self.modpage.total = 0
            let (kind, send) = try Module.installCheck(file.data, backup: backup.data)
            self.modpage.message = "sending \(file.name) to the card as \(Module.imageName)"
            let deflate: Transfer.Deflate? = self.has(.packed) ? Zip.deflate : nil
            try await self.ops("module file", wait: 2.5) { s in
                let progress = Task { @MainActor in
                    while !Task.isCancelled {
                        self.modpage.done = s.done
                        self.modpage.total = s.total
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
                defer { progress.cancel() }
                _ = try await s.run(send, kind: Transfer.kindModule, deflate: deflate)
                self.event("transfer of \(file.name): " + s.stats.text())
            }
            self.modpage.done = 0
            self.modpage.total = 0
            let (_, write) = try await self.moduleKeyRun(Module.writeCode,
                                                         "the meter writes the module (its Bluetooth is off meanwhile)",
                                                         lost: "If the write stopped after the module was erased: " + Module.recovery)
            self.modpage.write = write
            let r = write & 0xFF
            if Module.writeDone.contains(r) {
                self.modpage.message = "\(kind == .image ? "installed" : "restored"): \(Module.writeResult(r))"
                return
            }
            if Module.stoppedAfterErase.contains(r) {
                throw OpsError.refused("\(Module.writeResult(r)).  \(Module.recovery)")
            }
            throw OpsError.refused(Module.writeResult(r))
        }
    }

    // MARK: helpers

    /// One step at a time; its progress and result in `modpage`.
    private func moduleRun(_ op: String, _ job: @escaping @MainActor () async throws -> Void) {
        var reason: String?
        if modpage.busy { reason = "the module page is busy: \(modpage.op)" }
        else if !connected { reason = "not connected to a meter" }
        else if updateActive || update.active { reason = "a firmware or bootloader update is running" }
        else if card.busy { reason = "a card operation is running: \(card.op)" }
        else if mode == .bootloader { reason = "the meter is in its update mode" }
        else if !desk && !has(.meterAPI) { reason = "show the SETUP page Ld on the meter first (Bluetooth on, logging off)" }
        else if link.module != .own { reason = "the module of this meter does not run our module firmware" }
        if let reason {
            modpage.error = reason
            return
        }
        modpage.op = op
        modpage.error = nil
        modpage.message = ""
        modpage.done = 0
        modpage.total = 0
        Task {
            do {
                try await job()
                event("module \(op): done")
            } catch {
                modpage.error = error.localizedDescription
                event("module \(op): failed: \(error.localizedDescription)")
            }
            modpage.done = 0
            modpage.total = 0
            modpage.op = ""
        }
    }

    /// Write the settings characteristic; a refusal names the module's two ATT error codes.
    private func moduleWriteSettings(_ data: [UInt8]) async throws {
        do {
            try await link.writeOwn(MeterLink.ownSettings, data)
        } catch {
            throw OpsError.refused(Module.settingsRefused(error.localizedDescription))
        }
    }

    /// True when the meter answers key code 0xBD with FB 01 FA: it follows the module's settings and writes module
    /// firmware (F-1.51 built with BLE_BAUD_PROBE = 1).  0xBD is sent only to F-1.51 and newer: older firmware takes it
    /// as a remote key.
    private func moduleFollows() async throws -> Bool {
        guard let v = versionNumber, v >= Module.followMin else { return false }
        try await moduleLeaveLd()                  // page Ld takes every byte: no key reaches the meter there
        return try await ops("module 0xBD", needDesk: false, wait: 2.5) { _ -> Bool in
            for _ in 0..<Self.followTries {
                self.followSeen = false
                try await self.link.send(Frames.keyFrame(Module.followCode))
                await self.waitFor(Self.followWait) { self.followSeen }
                if self.followSeen { return true }
            }
            return false
        }
    }

    /// (STATUS 120, STATUS 125) of page Ld (the page is shown for the read and the one before shown again).
    private func moduleStatus() async throws -> (Int, Int) {
        try await ops("module status", wait: 2.5) { s in
            (try await s.statusValue(Module.statusDump), try await s.statusValue(Module.statusWrite))
        }
    }

    private func moduleLeaveLd() async throws {
        guard desk else { return }
        try await leaveLd()
        await waitFor(5.0) { !self.desk }
        if desk { throw OpsError.refused("the meter did not leave page Ld") }
    }

    /// The link drops (the meter powers the module off), then comes back, and the meter answers the version question
    /// of the new connection (linkState forgets the old version and askVersion asks).
    private func moduleWaitBack(goneFirst: Bool, timeout: Double) async throws {
        if goneFirst { await waitFor(15.0) { !self.connected } }
        await waitFor(timeout) { self.connected }
        guard connected else {
            throw OpsError.refused("the meter did not come back on Bluetooth within \(Int(timeout)) s")
        }
        await waitFor(Self.versionBackWait) { self.mode == .firmware && self.version != nil }
        guard mode == .firmware && version != nil else {
            throw OpsError.refused("the module is back, but the meter does not answer over it within "
                                   + "\(Int(Self.versionBackWait)) s")
        }
    }

    /// Send a key code whose step stops the link (0xB3, 0xBC); returns STATUS 120 and 125 read after it, and refuses
    /// (Module.notRun) when the run counter did not move on by one.  `lost` is added to the error when the link does not
    /// come back.
    private func moduleKeyRun(_ code: UInt8, _ what: String, lost: String = "") async throws -> (Int, Int) {
        let (before, _) = try await moduleStatus()
        try await moduleLeaveLd()
        modpage.message = what
        // sent once and no echo awaited: the meter cuts the module's power right after it has sent the echo, so the
        // echo can be lost; a second send could run the step twice.  The run counter tells whether the meter ran it.
        try await ops("module key", needDesk: false, wait: 2.5) { _ in
            // the meter can cut the module before the write is confirmed: a write error is not the end of the step,
            // the reconnect and the run counter below decide
            do { try await self.link.send(Frames.keyFrame(code)) } catch is CancellationError { throw CancellationError() } catch {}
        }
        do {
            try await moduleWaitBack(goneFirst: true, timeout: Self.runWait)
        } catch {
            throw OpsError.refused(error.localizedDescription + (lost.isEmpty ? "" : ".  " + lost))
        }
        let (dump, write) = try await moduleStatus()
        guard Module.ran(before: before, after: dump) else { throw OpsError.refused(Module.notRun) }
        modpage.dump = dump
        return (dump, write)
    }
}
