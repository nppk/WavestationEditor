import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WavestationKit

/// One list in the sidebar: a kind of data in a bank.
struct SlotList: Hashable {
    let bank: UInt8
    let kind: WSKind
}

struct AlertMessage: Identifiable {
    let id = UUID()
    let title: String
    let text: String
}

@MainActor
final class AppModel: ObservableObject {
    let banks = WSBanks.ad

    @Published var library = WSLibrary() {
        didSet { if library != oldValue { scheduleSave() } }
    }

    @Published var selection: SlotList? {
        didSet { if selection != oldValue { selectedSlots = [] } }
    }

    @Published var selectedSlots: Set<Int> = []

    @Published var status = "Ready"
    @Published var busy = false
    @Published var receivedBytes = 0
    @Published var alert: AlertMessage?
    @Published var pendingSend: SlotList?

    // MIDI settings
    @Published var sources: [MIDIEndpointInfo] = []
    @Published var destinations: [MIDIEndpointInfo] = []
    @Published var sourceID: Int32 = 0 {
        didSet {
            midi.selectSource(sourceID == 0 ? nil : sourceID)
            UserDefaults.standard.set(Int(sourceID), forKey: "midiSource")
        }
    }

    @Published var destinationID: Int32 = 0 {
        didSet {
            midi.selectDestination(destinationID == 0 ? nil : destinationID)
            UserDefaults.standard.set(Int(destinationID), forKey: "midiDestination")
        }
    }

    /// Global MIDI channel as shown on the synth, 1–16.
    @Published var channel = 1 {
        didSet {
            device.channel = UInt8(max(1, min(16, channel)) - 1)
            UserDefaults.standard.set(channel, forKey: "midiChannel")
        }
    }

    private let midi = MIDIManager()
    private let device: WSDevice
    private var clipboard: (kind: WSKind, records: [[UInt8]])?
    private var saveWork: DispatchWorkItem?
    private let libraryURL: URL

    init() {
        device = WSDevice(midi: midi)

        // WS_LIBRARY points the app at a different working file, for trying things
        // out without touching the real library.
        if let override = ProcessInfo.processInfo.environment["WS_LIBRARY"] {
            libraryURL = URL(fileURLWithPath: override)
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Wavestation Editor", isDirectory: true)
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            libraryURL = support.appendingPathComponent("Library.syx")
        }
        if let data = try? Data(contentsOf: libraryURL) {
            var loaded = WSLibrary()
            _ = loaded.importSyx(data)
            library = loaded
        }

        midi.onSetupChanged = { [weak self] in
            MainActor.assumeIsolated { self?.refreshPorts() }
        }
        midi.onProgress = { [weak self] count in
            MainActor.assumeIsolated { self?.receivedBytes = count }
        }
        midi.onActivity = { [weak self] _ in
            MainActor.assumeIsolated { self?.noteActivity() }
        }
        device.onUnsolicited = { [weak self] message in
            MainActor.assumeIsolated { self?.receivedFromFrontPanel(message) }
        }

        // Property observers do not run during init, so the saved settings are
        // applied to the MIDI layer explicitly.
        let defaults = UserDefaults.standard
        let savedChannel = defaults.integer(forKey: "midiChannel")
        channel = (1 ... 16).contains(savedChannel) ? savedChannel : 1
        device.channel = UInt8(channel - 1)
        sourceID = Int32(truncatingIfNeeded: defaults.integer(forKey: "midiSource"))
        destinationID = Int32(truncatingIfNeeded: defaults.integer(forKey: "midiDestination"))
        refreshPorts()

        selection = SlotList(bank: banks[0].wire, kind: .performance)
    }

    // MARK: MIDI

    /// True while any MIDI (including the synth's active-sensing heartbeat) has
    /// arrived within the last second.
    @Published var midiActive = false
    private var activityTimeout: DispatchWorkItem?

    private func noteActivity() {
        if !midiActive { midiActive = true }
        activityTimeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.midiActive = false }
        }
        activityTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// A dump the user started on the synth itself (MIDI → SYSEX → EXECUTE). This
    /// works with a single cable from the Wavestation's MIDI OUT.
    private func receivedFromFrontPanel(_ message: WSMessage) {
        var report = WSLibrary.ImportReport()
        var updated = library
        updated.ingest(message, into: &report)
        receivedBytes = 0
        guard !report.applied.isEmpty else {
            // The global blocks that accompany a full dump are expected and not
            // interpreted yet; only a dump that failed to decode is worth a message.
            if let note = report.skipped.first, !note.hasSuffix("(not supported yet)") {
                status = "Ignored data from the Wavestation — \(note)"
            }
            return
        }
        library = updated
        status = "Received from the Wavestation: \(report.applied.joined(separator: ", "))."
            + (report.checksumFailures > 0 ? " Checksum did not match — the data may be corrupt." : "")
    }

    func refreshPorts() {
        sources = midi.sources()
        destinations = midi.destinations()
        // Reconnect after the interface was unplugged and plugged back in.
        midi.selectSource(sourceID == 0 ? nil : sourceID)
        midi.selectDestination(destinationID == 0 ? nil : destinationID)
    }

    private func run(_ label: String, _ operation: @escaping () async throws -> String) {
        guard !busy else { return }
        busy = true
        receivedBytes = 0
        status = label
        Task {
            do {
                status = try await operation()
            } catch {
                status = "\(label) failed"
                alert = AlertMessage(title: "\(label) failed", text: error.localizedDescription)
            }
            busy = false
            receivedBytes = 0
        }
    }

    private func describe(_ list: SlotList) -> String {
        "\(WSBanks.name(wire: list.bank)) \(list.kind.title.lowercased())"
    }

    func receiveSelection() {
        guard let list = selection else { return }
        receive([list])
    }

    func receiveBank() {
        guard let bank = selection?.bank else { return }
        receive(WSKind.allCases.map { SlotList(bank: bank, kind: $0) })
    }

    private func receive(_ lists: [SlotList]) {
        let label = lists.count == 1 ? "Receiving \(describe(lists[0]))" : "Receiving \(WSBanks.name(wire: lists[0].bank))"
        run(label) { [self] in
            var badChecksums = 0
            for list in lists {
                status = "Receiving \(describe(list))…"
                receivedBytes = 0
                let decoded = try await device.fetch(list.kind, bank: list.bank)
                if !decoded.checksumValid { badChecksums += 1 }
                library.apply(decoded.dump)
            }
            let what = lists.count == 1 ? describe(lists[0]) : "all of \(WSBanks.name(wire: lists[0].bank))"
            return badChecksums == 0
                ? "Received \(what)."
                : "Received \(what), but \(badChecksums) checksum(s) did not match — the data may be corrupt."
        }
    }

    var canSend: Bool {
        guard let list = selection, !busy else { return false }
        return library.has(list.kind, bank: list.bank) && (banks.first { $0.wire == list.bank }?.writable ?? false)
    }

    func send(_ list: SlotList) {
        guard let dump = library.dump(list.kind, bank: list.bank) else { return }
        run("Sending \(describe(list))") { [self] in
            switch try await device.send(dump) {
            case .acknowledged:
                return "Sent \(describe(list)); the Wavestation confirmed it."
            case .noReply:
                return "Sent \(describe(list)). The Wavestation did not confirm — check on the unit that it arrived."
            }
        }
    }

    func detect() {
        run("Looking for the Wavestation") { [self] in
            let heardSomething = midiActive
            guard let found = try await device.findChannel() else {
                throw WSError.midi(heardSomething
                    ? "MIDI is arriving at the Mac, but no Wavestation answered on any of the 16 channels. The Mac's requests are probably not reaching the synth: check that the interface's MIDI OUT goes to the Wavestation's MIDI IN (not THRU)."
                    : "Nothing answered, and no MIDI is arriving at the Mac at all. Check both cables: interface MIDI OUT to Wavestation MIDI IN, and Wavestation MIDI OUT to interface MIDI IN.")
            }
            channel = Int(found) + 1
            return "Found the Wavestation on global channel \(channel)."
        }
    }

    // MARK: Files

    private var syxType: UTType { UTType(filenameExtension: "syx") ?? .data }

    func importSyx() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [syxType, .data]
        panel.allowsMultipleSelection = true
        panel.message = "Choose Wavestation SysEx files. Bank dumps replace the same bank in the library."
        guard panel.runModal() == .OK else { return }

        var report = WSLibrary.ImportReport()
        var updated = library
        for url in panel.urls {
            guard let data = try? Data(contentsOf: url) else {
                report.skipped.append("\(url.lastPathComponent): could not be read")
                continue
            }
            let one = updated.importSyx(data)
            if one.isEmpty { report.skipped.append("\(url.lastPathComponent): no SysEx messages found") }
            report.applied += one.applied
            report.skipped += one.skipped
            report.checksumFailures += one.checksumFailures
        }
        library = updated

        status = report.applied.isEmpty ? "Nothing imported." : "Imported \(report.applied.joined(separator: ", "))."
        if !report.skipped.isEmpty || report.checksumFailures > 0 {
            var lines = [String]()
            if !report.applied.isEmpty { lines.append("Imported: " + report.applied.joined(separator: ", ") + ".") }
            if !report.skipped.isEmpty { lines.append("Skipped: " + report.skipped.joined(separator: "; ") + ".") }
            if report.checksumFailures > 0 {
                lines.append("\(report.checksumFailures) dump(s) had a checksum that did not match; the data may be corrupt.")
            }
            alert = AlertMessage(title: "Import finished with notes", text: lines.joined(separator: "\n\n"))
        }
    }

    var canExportBank: Bool {
        guard let bank = selection?.bank else { return false }
        return !(library.banks[bank]?.isEmpty ?? true)
    }

    func exportSyx(wholeLibrary: Bool) {
        let bank = wholeLibrary ? nil : selection?.bank
        let data = library.syx(bank: bank, channel: UInt8(channel - 1))
        guard !data.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [syxType]
        panel.nameFieldStringValue = (bank.map { "Wavestation \(WSBanks.name(wire: $0))" } ?? "Wavestation Library") + ".syx"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            status = "Exported \(url.lastPathComponent)."
        } catch {
            alert = AlertMessage(title: "Export failed", text: error.localizedDescription)
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let snapshot = library
        let url = libraryURL
        let work = DispatchWorkItem {
            try? snapshot.syx().write(to: url, options: .atomic)
        }
        saveWork = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    // MARK: Editing

    func names(_ list: SlotList) -> [String]? {
        guard let data = library.banks[list.bank] else { return nil }
        switch list.kind {
        case .performance: return data.performances?.map(\.name)
        case .patch: return data.patches?.map(\.name)
        case .waveSequence: return data.waveSequences?.names
        }
    }

    func rename(_ list: SlotList, slot: Int, to name: String) {
        switch list.kind {
        case .performance: library.banks[list.bank]?.performances?[slot].name = name
        case .patch: library.banks[list.bank]?.patches?[slot].name = name
        case .waveSequence: break
        }
    }

    /// Only performances can be reordered: nothing in a bank points at them, while
    /// moving a patch would silently change every performance that uses it.
    func movePerformances(bank: UInt8, from offsets: IndexSet, to destination: Int) {
        library.banks[bank]?.performances?.move(fromOffsets: offsets, toOffset: destination)
        selectedSlots = []
    }

    var canCopy: Bool {
        guard let list = selection, list.kind != .waveSequence else { return false }
        return !selectedSlots.isEmpty && library.has(list.kind, bank: list.bank)
    }

    var canPaste: Bool {
        guard let list = selection, let clipboard, clipboard.kind == list.kind else { return false }
        return selectedSlots.count == 1 && library.has(list.kind, bank: list.bank)
    }

    func copySlots() {
        guard canCopy, let list = selection, let data = library.banks[list.bank] else { return }
        let slots = selectedSlots.sorted()
        switch list.kind {
        case .performance: clipboard = (.performance, slots.compactMap { data.performances?[$0].raw })
        case .patch: clipboard = (.patch, slots.compactMap { data.patches?[$0].raw })
        case .waveSequence: return
        }
        status = "Copied \(slots.count) \(list.kind.singular)\(slots.count == 1 ? "" : "s")."
    }

    /// Overwrites slots starting at the selected one. Anything that would run past
    /// the end of the bank is dropped.
    func pasteSlots() {
        guard canPaste, let list = selection, let clipboard, let first = selectedSlots.first else { return }
        var pasted = 0
        for (offset, raw) in clipboard.records.enumerated() {
            let slot = first + offset
            guard slot < list.kind.slotsPerBank else { break }
            switch list.kind {
            case .performance:
                if let record = try? WSPerformance(raw: raw) { library.banks[list.bank]?.performances?[slot] = record }
            case .patch:
                if let record = try? WSPatch(raw: raw) { library.banks[list.bank]?.patches?[slot] = record }
            case .waveSequence:
                break
            }
            pasted += 1
        }
        selectedSlots = Set(first ..< first + pasted)
        status = "Pasted \(pasted) of \(clipboard.records.count) into \(describe(list))."
    }

    // MARK: Patch editor

    /// When on, every edit in the patch editor is also sent to the synth as a
    /// parameter change, so the patch the synth is editing follows along.
    /// Off at launch: nothing is sent unless the user asks for it.
    @Published var liveEdit = false {
        didSet {
            if !liveEdit { livePending.removeAll(); liveOrder.removeAll(); liveTarget = nil }
        }
    }

    /// The patch the synth's part 1 currently points at for live editing.
    private var liveTarget: PatchSlot?

    /// Makes the synth play the patch being edited, so live edits are heard:
    /// part 1 of the selected performance is pointed at the patch's slot and
    /// the library's version of the patch is sent to the edit buffer. Nothing
    /// stored on the synth changes. Checked on an A/D (OS 1.25) for RAM1.
    func auditionPatch(_ target: PatchSlot) {
        guard liveEdit, liveTarget != target, let patch = patch(bank: target.bank, slot: target.slot) else { return }
        guard !busy else { return }
        let channel = UInt8(self.channel - 1)
        let dump = WSDump.singlePatch(bank: target.bank, number: UInt8(target.slot), patch: patch)
        run("Live: setting up “\(patch.name)”") { [self] in
            // The synth ignores parameter changes while "Parameters" on its
            // MIDI page is OFF; reading the setup block changes nothing there.
            if let system = try? await device.fetchSystemSetup(), system.count > 10, system[10] == 0 {
                liveEdit = false
                throw WSError.device("its MIDI parameter setting is OFF. On the synth's MIDI page set “Parameters” to RECOGNIZE, then switch Live on again")
            }
            // CURRENT_PART, PART_PATCH_BANK, PART_PATCH_NUM
            for (number, value) in [(56, 0), (57, Int(target.bank)), (58, target.slot)] {
                try midi.send(WSParameterChange.message(number: number, value: value, channel: channel))
                try await Task.sleep(nanoseconds: 80_000_000)
            }
            try await Task.sleep(nanoseconds: 300_000_000)
            let outcome = try await device.send(dump)
            liveTarget = target
            return outcome == .acknowledged
                ? "Live: part 1 on the Wavestation now plays “\(patch.name)” and follows your edits."
                : "Live: “\(patch.name)” was sent but the Wavestation did not confirm it."
        }
    }

    /// Makes the synth switch to a performance (bank select, program change,
    /// then the current-bank and current-number parameters). Checked by eye on
    /// an A/D for RAM1, RAM2, RAM3 and ROM. Nothing stored changes.
    func selectPerformance(bank: UInt8, slot: Int) {
        guard liveEdit, library.banks[bank]?.performances?.indices.contains(slot) == true else { return }
        // Only the latest click matters when stepping quickly through a list.
        wantedPerformance = PatchSlot(bank: bank, slot: slot)
        guard !selectingPerformance, !busy else { return }
        selectingPerformance = true
        Task { @MainActor in
            defer { selectingPerformance = false }
            while let target = wantedPerformance, liveEdit {
                wantedPerformance = nil
                guard let performance = library.banks[target.bank]?.performances?[target.slot] else { continue }
                let channel = UInt8(self.channel - 1)
                let label = "\(WSBanks.name(wire: target.bank)) \(String(format: "%02d", target.slot)) “\(performance.name)”"
                // A new performance drops the synth's edit buffers, so a patch
                // opened afterwards has to be set up on part 1 again.
                liveTarget = nil
                do {
                    for message in WSPerformanceSelect.channelMessages(bank: target.bank, number: target.slot, channel: channel) {
                        try midi.sendPacket(message)
                        try await Task.sleep(nanoseconds: 30_000_000)
                    }
                    try await Task.sleep(nanoseconds: 300_000_000)
                    for message in WSPerformanceSelect.parameterMessages(bank: target.bank, number: target.slot, channel: channel) {
                        try midi.send(message)
                        try await Task.sleep(nanoseconds: 80_000_000)
                    }
                    status = "Live: the Wavestation is on \(label)."
                } catch {
                    liveEdit = false
                    alert = AlertMessage(title: "Live stopped", text: error.localizedDescription)
                }
            }
        }
    }

    private var wantedPerformance: PatchSlot?
    private var selectingPerformance = false

    @Published var pendingPatchSend: PatchSlot?

    struct PatchSlot: Identifiable, Hashable {
        let bank: UInt8
        let slot: Int
        var id: String { "\(bank)-\(slot)" }
    }

    private var livePending: [String: [[UInt8]]] = [:]
    private var liveOrder: [String] = []
    private var liveRunning = false

    func patch(bank: UInt8, slot: Int) -> WSPatch? {
        guard let patches = library.banks[bank]?.patches, patches.indices.contains(slot) else { return nil }
        return patches[slot]
    }

    func setPatchParam(_ param: WSPatchParam, wave: Int, to value: Int, bank: UInt8, slot: Int) {
        guard var patch = patch(bank: bank, slot: slot), patch.value(param, wave: wave) != value else { return }
        let stored = patch.set(param, wave: wave, to: value)
        library.banks[bank]?.patches?[slot] = patch
        // Only while the synth has been pointed at this very patch.
        if liveEdit, liveTarget == PatchSlot(bank: bank, slot: slot) {
            queueLive("\(param.id).\(wave)", param.liveMessages(value: stored, wave: wave, channel: UInt8(channel - 1)))
        }
    }

    func replacePatch(bank: UInt8, slot: Int, with patch: WSPatch) {
        guard self.patch(bank: bank, slot: slot) != nil else { return }
        library.banks[bank]?.patches?[slot] = patch
        // A wholesale change (Revert) is resent in full when the synth is following along.
        let target = PatchSlot(bank: bank, slot: slot)
        if liveEdit, liveTarget == target {
            liveTarget = nil
            auditionPatch(target)
        }
    }

    /// Parameter changes go out one at a time with a pause between them; the
    /// synth drops messages that arrive faster. While a control is dragged only
    /// its latest value is kept.
    private func queueLive(_ key: String, _ messages: [[UInt8]]) {
        guard !messages.isEmpty, !busy else { return }
        if livePending[key] == nil { liveOrder.append(key) }
        livePending[key] = messages
        guard !liveRunning else { return }
        liveRunning = true
        Task { @MainActor in
            while let key = liveOrder.first {
                liveOrder.removeFirst()
                do {
                    for message in livePending.removeValue(forKey: key) ?? [] { try midi.send(message) }
                } catch {
                    liveEdit = false
                    alert = AlertMessage(title: "Live editing stopped", text: error.localizedDescription)
                    break
                }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            liveRunning = false
        }
    }

    /// Sends one patch as a single-patch dump. The synth places it in its edit
    /// buffer and leaves the stored patch alone (checked on an A/D, OS 1.25).
    func sendPatch(_ target: PatchSlot) {
        guard let patch = patch(bank: target.bank, slot: target.slot) else { return }
        let dump = WSDump.singlePatch(bank: target.bank, number: UInt8(target.slot), patch: patch)
        run("Sending patch “\(patch.name)”") { [self] in
            switch try await device.send(dump) {
            case .acknowledged:
                return "Sent “\(patch.name)” to the Wavestation; it confirmed the data."
            case .noReply:
                return "Sent “\(patch.name)”. The Wavestation did not confirm — check on the unit that it arrived."
            }
        }
    }
}
