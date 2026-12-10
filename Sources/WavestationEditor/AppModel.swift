import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WavestationKit

/// One list in the sidebar: a kind of data in a bank.
struct SlotList: Hashable {
    let bank: UInt8
    let kind: WSKind
}

/// One slot of one list.
struct SlotRef: Hashable {
    let list: SlotList
    let slot: Int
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
        didSet {
            guard library != oldValue else { return }
            scheduleSave()
            waveSequencesChanged(from: oldValue)
        }
    }

    @Published var selection: SlotList? {
        didSet { if selection != oldValue { selectedSlots = [] } }
    }

    @Published var selectedSlots: Set<Int> = []

    enum Page: Hashable { case browser, edit }

    /// The browser shows a whole bank; the editor shows the one selected slot.
    @Published var page = Page.browser {
        didSet { if page == .browser { returnTo = nil; returnPart = nil } }
    }

    /// Text typed in the browser's search field; searches every loaded bank.
    @Published var search = ""

    /// The performance the synth was last switched to while Live is on.
    @Published var synthPerformance: PatchSlot?

    /// Where Back in the patch editor returns to after opening a part's patch.
    @Published var returnTo: SlotRef?

    /// The part that patch was opened from.
    private var returnPart: Int?

    /// The part to show selected when Back returns to the performance.
    private var cameBackFromPart: Int?

    /// Hands out that part once.
    func takePartCameBackFrom() -> Int? {
        defer { cameBackFromPart = nil }
        return cameBackFromPart
    }

    /// The window's undo manager, handed over by the view.
    var undoManager: UndoManager?

    /// Rows per column in the slot grid, kept by the grid for the arrow keys.
    var gridRows = 13

    var selectedSlot: Int? { selectedSlots.count == 1 ? selectedSlots.first : nil }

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
        midi.onKeyMessage = { [weak self] status, data1, data2, time in
            MainActor.assumeIsolated { self?.keyMessage(status, data1, data2, time) }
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
        // Listening for played keys is on, for every input, until it is changed.
        keyInput = Int32(truncatingIfNeeded: defaults.integer(forKey: "keyInput"))
        refreshPorts()

        selection = SlotList(bank: banks[0].wire, kind: .performance)

        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handleKey(event) ?? false }
            return handled ? nil : event
        }
    }

    // MARK: Navigation

    /// Shows a list, optionally with one slot selected and on a given page.
    func show(_ list: SlotList, slot: Int? = nil, page: Page? = nil) {
        selection = list
        selectedSlots = slot.map { [$0] } ?? []
        anchorSlot = slot
        if let page { self.page = page }
    }

    private var anchorSlot: Int?

    /// A click on a slot: plain selects it, Command toggles it, Shift extends
    /// the selection from the slot clicked before.
    func click(_ slot: Int, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            selectedSlots.formSymmetricDifference([slot])
            anchorSlot = slot
        } else if modifiers.contains(.shift), let anchor = anchorSlot {
            selectedSlots = Set(min(anchor, slot) ... max(anchor, slot))
        } else {
            selectedSlots = [slot]
            anchorSlot = slot
        }
    }

    /// Moves the selection by a number of slots, staying inside the bank.
    func step(_ offset: Int) {
        guard let list = selection, let count = names(list)?.count, count > 0 else { return }
        guard let current = selectedSlot else {
            selectedSlots = [0]
            anchorSlot = 0
            return
        }
        let next = current + offset
        guard (0 ..< count).contains(next) else { return }
        selectedSlots = [next]
        anchorSlot = next
    }

    /// Arrow keys walk the slot grid and Return opens the editor, unless a text
    /// field is being typed in.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard alert == nil, pendingSend == nil, pendingPatchSend == nil else { return false }
        if NSApp.keyWindow?.firstResponder is NSText { return false }
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        if page == .edit {
            // In the wave sequence editor the keys act on its steps.
            guard selection?.kind == .waveSequence, selectedSlot != nil else { return false }
            switch event.keyCode {
            case 51, 117: deleteSelectedSteps()
            case 123: stepSelection(-1)
            case 124: stepSelection(1)
            default: return false
            }
            return true
        }
        guard search.isEmpty else { return false }
        switch event.keyCode {
        case 125: step(1)
        case 126: step(-1)
        case 123: step(-gridRows)
        case 124: step(gridRows)
        case 36, 76:
            guard selectedSlot != nil else { return false }
            page = .edit
        default: return false
        }
        return true
    }

    /// Opens the patch a performance's part plays, remembering the way back.
    func openPatch(of part: WSPart, from performance: SlotRef) {
        guard let wire = WSBanks.wire(forInterior: part.interiorBank),
              patch(bank: wire, slot: part.patch) != nil else { return }
        // Set before the selection moves, so that Live sees where the patch
        // was opened from.
        returnTo = performance
        returnPart = part.index
        show(SlotList(bank: wire, kind: .patch), slot: part.patch, page: .edit)
    }

    func goBack() {
        guard let target = returnTo else { return }
        cameBackFromPart = returnPart
        returnTo = nil
        returnPart = nil
        show(target.list, slot: target.slot, page: .edit)
    }

    /// With Live on, the synth follows whatever single slot is selected: a
    /// performance is selected on the synth, a patch is put on part 1.
    func followSelection() {
        guard liveEdit, let list = selection, let slot = selectedSlot else { return }
        switch list.kind {
        case .performance: selectPerformance(bank: list.bank, slot: slot)
        case .patch: auditionPatch(PatchSlot(bank: list.bank, slot: slot))
        case .waveSequence: auditionWaveSequence(bank: list.bank, slot: slot)
        }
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
        listenForKeys()
    }

    // MARK: Played keys

    /// Where played notes are listened for, so the wave sequence editor can
    /// run its playhead with them: -1 is off, 0 every input, anything else
    /// one input's unique ID. Listening sends nothing.
    @Published var keyInput: Int32 = 0 {
        didSet {
            guard keyInput != oldValue else { return }
            UserDefaults.standard.set(Int(keyInput), forKey: "keyInput")
            clearKeys()
            listenForKeys()
        }
    }

    /// When the last key went down; changes with every key press.
    @Published private(set) var lastKeyDown: Date?
    /// Whether a played note is sounding: a key is down, or the sustain pedal holds one.
    @Published private(set) var keysSounding = false

    private var keysDown = Set<UInt16>()
    private var keysSustained = Set<UInt16>()
    private var pedalsDown = Set<UInt8>()

    var keyInputName: String {
        switch keyInput {
        case -1: return "Off"
        case 0: return "Any input"
        default: return sources.first { $0.id == keyInput }?.name ?? "Missing input"
        }
    }

    private func listenForKeys() {
        midi.listenForKeys(keyInput < 0 ? .off : (keyInput == 0 ? .all : .one(keyInput)))
    }

    private func clearKeys() {
        keysDown = []
        keysSustained = []
        pedalsDown = []
        if keysSounding { keysSounding = false }
    }

    /// Keeps track of which played notes sound. A key that comes up while the
    /// sustain pedal is down goes on sounding until the pedal comes up.
    private func keyMessage(_ status: UInt8, _ data1: UInt8, _ data2: UInt8, _ time: Date) {
        let channel = status & 0x0F
        let key = UInt16(channel) << 8 | UInt16(data1)
        switch status & 0xF0 {
        case 0x90 where data2 > 0:
            keysDown.insert(key)
            keysSustained.remove(key)
            lastKeyDown = time
        case 0x80, 0x90:
            guard keysDown.remove(key) != nil else { break }
            if pedalsDown.contains(channel) { keysSustained.insert(key) }
        case 0xB0 where data1 == 64:
            if data2 >= 64 {
                pedalsDown.insert(channel)
            } else {
                pedalsDown.remove(channel)
                keysSustained = keysSustained.filter { UInt8($0 >> 8) != channel }
            }
        case 0xB0 where data1 == 120 || data1 == 123:
            // All sound off, all notes off.
            keysDown = keysDown.filter { UInt8($0 >> 8) != channel }
            keysSustained = keysSustained.filter { UInt8($0 >> 8) != channel }
        default:
            break
        }
        let sounding = !keysDown.isEmpty || !keysSustained.isEmpty
        if sounding != keysSounding { keysSounding = sounding }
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
            // A wave sequence selected while this ran is set up now.
            if wantedWaveAudition != nil, !waveSyncRunning { startWaveAudition() }
            syncMutes()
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
        if list.kind == .waveSequence, !busy {
            // The synth gets the bank as the library has it; what Live knew
            // about the bank (spare steps, unsent changes) no longer holds.
            waveBanksInStep.remove(list.bank)
            waveSpares = waveSpares.filter { $0.key.bank != list.bank }
            if waveLive?.bank == list.bank { waveLive = nil }
        }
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
        // Drawing pictures of the editor (WS_SNAPSHOT) leaves the library file alone.
        guard ProcessInfo.processInfo.environment["WS_SNAPSHOT"] == nil else { return }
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
        let ref = SlotRef(list: list, slot: slot)
        switch list.kind {
        case .performance:
            guard var record = library.banks[list.bank]?.performances?[slot] else { return }
            record.name = name
            write([RecordWrite(ref: ref, raw: record.raw)], actionName: "Rename")
        case .patch:
            guard var record = library.banks[list.bank]?.patches?[slot] else { return }
            record.name = name
            write([RecordWrite(ref: ref, raw: record.raw)], actionName: "Rename")
        case .waveSequence:
            guard var sequences = library.banks[list.bank]?.waveSequences else { return }
            sequences.setName(slot, name)
            setWaveSequences(sequences, bank: list.bank, actionName: "Rename")
        }
    }

    // MARK: Wave sequences

    /// Steps selected in the wave sequence editor, counted from 0.
    @Published var selectedSteps: Set<Int> = []

    func waveSequence(bank: UInt8, slot: Int) -> WSWaveSequence? {
        guard let sequences = library.banks[bank]?.waveSequences,
              (0 ..< WSWaveSequenceBank.sequenceCount).contains(slot) else { return nil }
        return sequences.sequence(slot)
    }

    /// The bank as it was when a drag or slider movement began, so that the
    /// whole movement undoes in one go.
    private var waveSequenceUndoBase: (bank: UInt8, data: WSWaveSequenceBank)?

    /// Changes one wave sequence. `continuous` marks one of many small changes
    /// during a drag; `finishWaveSequenceEdit` then closes the movement.
    func editWaveSequence(bank: UInt8, slot: Int, _ actionName: String, continuous: Bool = false,
                          _ change: (inout WSWaveSequence) -> Void) {
        guard let old = library.banks[bank]?.waveSequences else { return }
        var sequence = old.sequence(slot)
        let before = sequence
        change(&sequence)
        sequence.clampMarkers()
        // The synth cuts crossfades that do not fit their steps; so does the editor.
        sequence.fitCrossfades(editedFrom: before)
        var updated = old
        do {
            try updated.setSequence(slot, sequence)
        } catch {
            alert = AlertMessage(title: "\(actionName) is not possible", text: error.localizedDescription)
            return
        }
        guard updated != old else { return }
        if continuous {
            if waveSequenceUndoBase == nil { waveSequenceUndoBase = (bank, old) }
            library.banks[bank]?.waveSequences = updated
        } else {
            setWaveSequences(updated, bank: bank, actionName: actionName)
        }
    }

    func finishWaveSequenceEdit(_ actionName: String) {
        guard let base = waveSequenceUndoBase else { return }
        waveSequenceUndoBase = nil
        requestWaveSync()
        guard let current = library.banks[base.bank]?.waveSequences, current != base.data else { return }
        registerWaveSequenceUndo(bank: base.bank, restoring: base.data, actionName: actionName)
    }

    private func setWaveSequences(_ new: WSWaveSequenceBank, bank: UInt8, actionName: String) {
        guard let old = library.banks[bank]?.waveSequences, old != new else { return }
        registerWaveSequenceUndo(bank: bank, restoring: old, actionName: actionName)
        library.banks[bank]?.waveSequences = new
    }

    private func registerWaveSequenceUndo(bank: UInt8, restoring old: WSWaveSequenceBank, actionName: String) {
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.setWaveSequences(old, bank: bank, actionName: actionName) }
        }
        undoManager?.setActionName(actionName)
    }

    /// Removes the selected steps of the wave sequence being edited. One step always stays.
    func deleteSelectedSteps() {
        guard let list = selection, list.kind == .waveSequence, let slot = selectedSlot, !selectedSteps.isEmpty,
              isWritable(list.bank) else { return }
        let doomed = selectedSteps
        let first = doomed.min() ?? 0
        editWaveSequence(bank: list.bank, slot: slot, "Delete Step") { sequence in
            var kept = sequence.steps.enumerated().filter { !doomed.contains($0.offset) }.map(\.element)
            if kept.isEmpty, let survivor = sequence.steps.first { kept = [survivor] }
            // The loop keeps its ends on the same steps where they survive.
            let loopStart = sequence.loopStart, loopEnd = sequence.loopEnd, startStep = sequence.startStep
            sequence.loopStart = loopStart - doomed.filter { $0 < loopStart }.count
            sequence.loopEnd = max(sequence.loopStart, loopEnd - doomed.filter { $0 <= loopEnd }.count)
            sequence.startStep = startStep - doomed.filter { $0 < startStep }.count
            sequence.steps = kept
        }
        let count = waveSequence(bank: list.bank, slot: slot)?.steps.count ?? 1
        selectedSteps = [max(0, min(count - 1, first))]
    }

    /// Moves the step selection left or right in the wave sequence editor.
    private func stepSelection(_ offset: Int) {
        guard let list = selection, let slot = selectedSlot,
              let count = waveSequence(bank: list.bank, slot: slot)?.steps.count, count > 0 else { return }
        let current = offset > 0 ? (selectedSteps.max() ?? -1) : (selectedSteps.min() ?? count)
        selectedSteps = [max(0, min(count - 1, current + offset))]
    }

    private var waveSequenceClipboard: [(name: String, sequence: WSWaveSequence)] = []

    // MARK: Undoable record changes

    private struct RecordWrite {
        let ref: SlotRef
        let raw: [UInt8]
    }

    private func raw(_ ref: SlotRef, in library: WSLibrary) -> [UInt8]? {
        guard let data = library.banks[ref.list.bank] else { return nil }
        switch ref.list.kind {
        case .performance:
            return data.performances.flatMap { $0.indices.contains(ref.slot) ? $0[ref.slot].raw : nil }
        case .patch:
            return data.patches.flatMap { $0.indices.contains(ref.slot) ? $0[ref.slot].raw : nil }
        case .waveSequence:
            return nil
        }
    }

    /// Replaces whole records and registers the reverse with the undo manager.
    /// Undo puts back only the records named here, so edits made elsewhere in
    /// the meantime are kept.
    private func write(_ writes: [RecordWrite], actionName: String) {
        var updated = library
        var previous = [RecordWrite]()
        for item in writes {
            guard let old = raw(item.ref, in: updated) else { continue }
            previous.append(RecordWrite(ref: item.ref, raw: old))
            switch item.ref.list.kind {
            case .performance:
                if let record = try? WSPerformance(raw: item.raw) {
                    updated.banks[item.ref.list.bank]?.performances?[item.ref.slot] = record
                }
            case .patch:
                if let record = try? WSPatch(raw: item.raw) {
                    updated.banks[item.ref.list.bank]?.patches?[item.ref.slot] = record
                }
            case .waveSequence:
                break
            }
        }
        guard updated != library else { return }
        let reverse = Array(previous.reversed())
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.write(reverse, actionName: actionName) }
        }
        undoManager?.setActionName(actionName)
        library = updated
    }

    // MARK: Arranging

    func isWritable(_ bank: UInt8) -> Bool {
        banks.first { $0.wire == bank }?.writable ?? false
    }

    /// Only performances are rearranged by dragging: nothing points at a
    /// performance, while performances point at patches by position, so moving
    /// a patch would change every performance that uses it.
    func canDrag(_ list: SlotList) -> Bool {
        list.kind == .performance
    }

    func canDrop(_ source: SlotRef, on target: SlotRef) -> Bool {
        source != target && source.list.kind == .performance && target.list.kind == .performance
            && isWritable(target.list.bank)
            && raw(source, in: library) != nil && raw(target, in: library) != nil
    }

    /// Finishes a drag. The two slots trade places; with Option held, or when
    /// the source is in a read-only bank, the source is copied over the target.
    func drop(_ source: SlotRef, on target: SlotRef, copy: Bool) {
        guard canDrop(source, on: target),
              let moving = raw(source, in: library), let resting = raw(target, in: library) else { return }
        let copying = copy || !isWritable(source.list.bank)
        let from = label(source), to = label(target)
        if copying {
            write([RecordWrite(ref: target, raw: moving)], actionName: "Copy Performance")
            status = "Copied \(from) over \(to). Undo with ⌘Z."
        } else {
            write([RecordWrite(ref: target, raw: moving), RecordWrite(ref: source, raw: resting)], actionName: "Swap Performances")
            status = "Swapped \(from) and \(to). Undo with ⌘Z."
        }
        show(target.list, slot: target.slot)
    }

    private func label(_ ref: SlotRef) -> String {
        let name = names(ref.list).flatMap { $0.indices.contains(ref.slot) ? $0[ref.slot] : nil } ?? ""
        return "\(WSBanks.name(wire: ref.list.bank)) \(String(format: "%02d", ref.slot)) “\(name)”"
    }

    func hasClipboard(for kind: WSKind) -> Bool {
        kind == .waveSequence ? !waveSequenceClipboard.isEmpty : clipboard?.kind == kind
    }

    /// Wave sequences are copied as steps, not bytes: each bank keeps its
    /// sequences in its own pool of steps.
    private func pasteWaveSequences(into list: SlotList, at first: Int) {
        guard var sequences = library.banks[list.bank]?.waveSequences else { return }
        guard isWritable(list.bank) else {
            status = "\(WSBanks.name(wire: list.bank)) cannot be changed. Paste into a RAM bank."
            return
        }
        var pasted = 0
        for (offset, item) in waveSequenceClipboard.enumerated() {
            let slot = first + offset
            guard slot < list.kind.slotsPerBank else { break }
            do {
                try sequences.setSequence(slot, item.sequence)
            } catch {
                alert = AlertMessage(title: "Not everything was pasted", text: error.localizedDescription)
                break
            }
            sequences.setName(slot, item.name)
            pasted += 1
        }
        setWaveSequences(sequences, bank: list.bank, actionName: "Paste Slots")
        if pasted > 0 { selectedSlots = Set(first ..< first + pasted) }
        status = "Pasted \(pasted) of \(waveSequenceClipboard.count) into \(describe(list))."
    }

    var canCopy: Bool {
        guard let list = selection else { return false }
        return !selectedSlots.isEmpty && library.has(list.kind, bank: list.bank)
    }

    var canPaste: Bool {
        guard let list = selection, hasClipboard(for: list.kind) else { return false }
        return selectedSlots.count == 1 && library.has(list.kind, bank: list.bank)
    }

    func copySlots() {
        guard canCopy, let list = selection, let data = library.banks[list.bank] else { return }
        let slots = selectedSlots.sorted()
        switch list.kind {
        case .performance: clipboard = (.performance, slots.compactMap { data.performances?[$0].raw })
        case .patch: clipboard = (.patch, slots.compactMap { data.patches?[$0].raw })
        case .waveSequence:
            guard let sequences = data.waveSequences else { return }
            waveSequenceClipboard = slots.map { (sequences.names[$0], sequences.sequence($0)) }
        }
        status = "Copied \(slots.count) \(list.kind.singular)\(slots.count == 1 ? "" : "s")."
    }

    /// Overwrites slots starting at the selected one. Anything that would run past
    /// the end of the bank is dropped.
    func pasteSlots() {
        guard canPaste, let list = selection, let first = selectedSlots.first else { return }
        if list.kind == .waveSequence {
            pasteWaveSequences(into: list, at: first)
            return
        }
        guard let clipboard else { return }
        var writes = [RecordWrite]()
        for (offset, raw) in clipboard.records.enumerated() {
            let slot = first + offset
            guard slot < list.kind.slotsPerBank else { break }
            writes.append(RecordWrite(ref: SlotRef(list: list, slot: slot), raw: raw))
        }
        let pasted = writes.count
        write(writes, actionName: "Paste Slots")
        selectedSlots = Set(first ..< first + pasted)
        status = "Pasted \(pasted) of \(clipboard.records.count) into \(describe(list))."
    }

    // MARK: Patch editor

    /// When on, every edit in the patch editor is also sent to the synth as a
    /// parameter change, so the patch the synth is editing follows along.
    /// Off at launch: nothing is sent unless the user asks for it.
    @Published var liveEdit = false {
        didSet {
            if !liveEdit {
                restoreMutedParts()
                livePending.removeAll(); liveOrder.removeAll(); liveTarget = nil; synthPerformance = nil
                synthPerformanceIntact = false
                stopAuditionNote()
                if waveWriteConsent != .granted { waveWriteConsent = .notAsked }
                waveAskAfterSetup = false
                wantedWaveAudition = nil
                waveAudition = nil
                // A change that is half sent is finished first, up to what the
                // editor shows at this moment and no further.
                if !busy, !waveSyncRunning { status = "Live is off." }
                if waveSyncRunning, let live = waveLive {
                    waveEndTarget = waveSequence(bank: live.bank, slot: live.slot)
                    waveEndWhenInStep = true
                } else {
                    endWaveLive()
                }
            } else {
                waveEndWhenInStep = false
                waveEndTarget = nil
            }
        }
    }

    /// The patch the synth's edit buffer holds for live editing, and the part
    /// (counted from 0) that plays it.
    private var liveTarget: PatchSlot?
    private var livePart = 0

    /// True while the synth's edit buffer holds `synthPerformance` as it was
    /// selected, apart from parts left out by mutes. Pointing part 1 at
    /// another patch or playing a wave sequence alone ends that.
    private var synthPerformanceIntact = false

    /// The part a patch was opened from, when the synth is on that very
    /// performance and the part still plays that patch.
    private func partInContext(for target: PatchSlot) -> Int? {
        guard let origin = returnTo, let part = returnPart, origin.list.kind == .performance,
              synthPerformanceIntact, synthPerformance == PatchSlot(bank: origin.list.bank, slot: origin.slot),
              let performance = library.banks[origin.list.bank]?.performances?[origin.slot] else { return nil }
        let played = performance.parts[part]
        guard played.isUsed, played.patch == target.slot,
              WSBanks.wire(forInterior: played.interiorBank) == target.bank else { return nil }
        return part
    }

    /// Makes the synth play the patch being edited, so live edits are heard.
    /// The library's version of the patch is sent to the edit buffer.
    ///
    /// A patch opened from a part of the performance the synth is on is heard
    /// in its place: that part becomes the one being edited and the
    /// performance stays as it is, mutes included. Any other patch is put on
    /// part 1 of the selected performance. Nothing stored on the synth
    /// changes. Part 1 was checked on an A/D (OS 1.25) for RAM1.
    func auditionPatch(_ target: PatchSlot) {
        let inContext = partInContext(for: target)
        let part = inContext ?? 0
        guard liveEdit, liveTarget != target || livePart != part,
              let patch = patch(bank: target.bank, slot: target.slot) else { return }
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
            while muteSyncRunning { try await Task.sleep(nanoseconds: 20_000_000) }
            // CURRENT_PART, then for a patch that is not in its place
            // PART_PATCH_BANK and PART_PATCH_NUM.
            var changes = [(56, part)]
            if inContext == nil {
                // Muted parts come back first: part 1 may be one of them.
                if !synthMuted.isEmpty, let on = synthPerformance,
                   let performance = library.banks[on.bank]?.performances?[on.slot] {
                    _ = try await sendToEditBuffer(performance)
                    try await Task.sleep(nanoseconds: 300_000_000)
                }
                changes += [(57, Int(target.bank)), (58, target.slot)]
                synthPerformanceIntact = false
                synthMuted = []
            }
            for (number, value) in changes {
                try midi.send(WSParameterChange.message(number: number, value: value, channel: channel))
                try await Task.sleep(nanoseconds: 80_000_000)
            }
            try await Task.sleep(nanoseconds: 300_000_000)
            let outcome = try await device.send(dump)
            liveTarget = target
            livePart = part
            waveAudition = nil
            return outcome == .acknowledged
                ? "Live: part \(part + 1) on the Wavestation now plays “\(patch.name)” and follows your edits."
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
                // Coming back from a part's patch: the synth is still on this
                // performance, with its mutes and the patch being edited.
                if synthPerformance == target, synthPerformanceIntact { continue }
                let channel = UInt8(self.channel - 1)
                let label = "\(WSBanks.name(wire: target.bank)) \(String(format: "%02d", target.slot)) “\(performance.name)”"
                // A new performance drops the synth's edit buffers, so a patch
                // opened afterwards has to be set up on part 1 again.
                liveTarget = nil
                waveAudition = nil
                synthPerformanceIntact = false
                synthMuted = []
                while muteSyncRunning { try? await Task.sleep(nanoseconds: 20_000_000) }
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
                    synthPerformance = target
                    synthPerformanceIntact = true
                    status = "Live: the Wavestation is on \(label)."
                } catch {
                    liveEdit = false
                    alert = AlertMessage(title: "Live stopped", text: error.localizedDescription)
                }
            }
        }
    }

    private var wantedPerformance: PatchSlot?
    private var selectingPerformance = false {
        didSet { if !selectingPerformance { syncMutes() } }
    }

    // MARK: Part mutes

    /// Parts silenced for listening, per performance. They last until the
    /// app quits: neither the library nor anything stored on the synth changes.
    @Published private(set) var mutedParts: [PatchSlot: Set<Int>] = [:]

    /// The parts of `synthPerformance` that are left out of the synth's edit
    /// buffer because of a mute.
    private var synthMuted: Set<Int> = []
    private var muteSyncRunning = false

    func isMuted(part: Int, bank: UInt8, slot: Int) -> Bool {
        mutedParts[PatchSlot(bank: bank, slot: slot)]?.contains(part) == true
    }

    func toggleMute(part: Int, bank: UInt8, slot: Int) {
        let key = PatchSlot(bank: bank, slot: slot)
        var muted = mutedParts[key] ?? []
        muted.formSymmetricDifference([part])
        mutedParts[key] = muted.isEmpty ? nil : muted
        syncMutes()
    }

    /// Mutes every other part in use, or unmutes everything when this part
    /// already plays alone.
    func soloPart(_ part: Int, bank: UInt8, slot: Int) {
        guard let performance = library.banks[bank]?.performances?[slot] else { return }
        let key = PatchSlot(bank: bank, slot: slot)
        let others = Set(performance.usedParts.map(\.index)).subtracting([part])
        mutedParts[key] = mutedParts[key] == others || others.isEmpty ? nil : others
        syncMutes()
    }

    func unmuteAll(bank: UInt8, slot: Int) {
        mutedParts[PatchSlot(bank: bank, slot: slot)] = nil
        syncMutes()
    }

    /// True when mutes of this performance are heard on the synth right now.
    func mutesHeard(bank: UInt8, slot: Int) -> Bool {
        liveEdit && synthPerformance == PatchSlot(bank: bank, slot: slot)
    }

    /// Makes the synth play the performance with the muted parts left out:
    /// the library's version of the performance goes to the synth's edit
    /// buffer with those parts marked as not in use. Checked on an A/D
    /// (OS 1.25) by measuring its audio output and by ear. Nothing stored on
    /// the synth changes.
    private func syncMutes() {
        guard liveEdit, synthPerformanceIntact, !muteSyncRunning, !selectingPerformance, !busy else { return }
        muteSyncRunning = true
        Task { @MainActor in
            defer { muteSyncRunning = false }
            while liveEdit, synthPerformanceIntact, !selectingPerformance, !busy, let target = synthPerformance,
                  let performance = library.banks[target.bank]?.performances?[target.slot] {
                let wanted = (mutedParts[target] ?? []).filter { performance.parts[$0].isUsed }
                guard wanted != synthMuted else { break }
                let confirmed: Bool
                do {
                    confirmed = try await sendToEditBuffer(performance.silencing(wanted))
                } catch {
                    liveEdit = false
                    alert = AlertMessage(title: "Live stopped", text: error.localizedDescription)
                    break
                }
                // The synth was sent elsewhere meanwhile: it plays that now.
                guard liveEdit, synthPerformance == target, synthPerformanceIntact else { break }
                synthMuted = wanted
                // The performance was loaded afresh, so a patch opened next
                // is set up again.
                liveTarget = nil
                let list = wanted.sorted().map { String($0 + 1) }.joined(separator: ", ")
                status = (wanted.isEmpty
                    ? "Live: every part of “\(performance.name)” plays on the Wavestation."
                    : "Live: part\(wanted.count == 1 ? "" : "s") \(list) muted on the Wavestation.")
                    + (confirmed ? "" : " The Wavestation did not confirm it.")
            }
        }
    }

    /// Sends a performance to the synth's edit buffer, once more if the synth
    /// does not confirm it. Addressed as in the hardware tests, where it
    /// reached the edit buffer and left the stored performance alone.
    private func sendToEditBuffer(_ performance: WSPerformance) async throws -> Bool {
        let dump = WSDump.singlePerformance(bank: 0, number: 0, performance: performance)
        if try await device.send(dump) == .acknowledged { return true }
        try await Task.sleep(nanoseconds: 300_000_000)
        return try await device.send(dump) == .acknowledged
    }

    /// Gives the synth the whole performance back when Live is switched off,
    /// so it is not left playing with parts missing.
    private func restoreMutedParts() {
        defer { synthMuted = [] }
        guard synthPerformanceIntact, !synthMuted.isEmpty, let target = synthPerformance,
              let performance = library.banks[target.bank]?.performances?[target.slot] else { return }
        Task { @MainActor in
            while muteSyncRunning { try? await Task.sleep(nanoseconds: 20_000_000) }
            _ = try? await sendToEditBuffer(performance)
        }
    }

    // MARK: Live wave sequences

    /// The Wavestation has no edit buffer for wave sequences: a change sent to
    /// it is stored in RAM at once. So the first change of a session is only
    /// sent after the user has agreed to that.
    enum WaveWriteConsent { case notAsked, asking, granted, declined }
    @Published var waveWriteConsent = WaveWriteConsent.notAsked

    /// The wave sequence whose edits are being written to the synth, and what
    /// the synth holds for it.
    private struct WaveLive {
        let bank: UInt8
        let slot: Int
        var mirror: WSWaveSequenceMirror
        /// The synth held a different version of the sequence when it was
        /// opened; writing replaces it, which is asked about first.
        var replacesSynthVersion = false
    }
    private var waveLive: WaveLive? { didSet { waveLiveSlot = waveLive.map { PatchSlot(bank: $0.bank, slot: $0.slot) } } }
    /// Published copy of which sequence that is, for the editor to show.
    @Published private(set) var waveLiveSlot: PatchSlot?
    /// Banks whose wave sequences were compared with the synth and found
    /// equal, and have only changed through the live sequence since.
    private var waveBanksInStep: Set<UInt8> = []
    /// Sequences of those banks that the synth holds with spare steps after
    /// their last step (see `WSWaveSequenceEdit`), other than the live one.
    private var waveSpares: [PatchSlot: WSWaveSequenceMirror] = [:]
    /// The wave sequence the audition patch on the synth plays.
    @Published private(set) var waveAudition: PatchSlot?
    private var wantedWaveAudition: PatchSlot?
    /// The sequence being set up, while the setup runs.
    private var waveSetup: PatchSlot?
    private var waveSyncRunning = false
    private var waveEndWhenInStep = false
    private var waveEndTarget: WSWaveSequence?
    /// The sequence the last group of messages went to, and when.
    private var lastWaveGroup: (slot: PatchSlot, at: Date)?
    /// Set when the user asked for writing to be switched on: the question
    /// is then put as soon as the sequence is set up, not at the first edit.
    private var waveAskAfterSetup = false
    @Published private(set) var auditionNoteOn = false

    private func endWaveLive() {
        // Banks whose sequences still carry spare steps on the synth are
        // sent once more as the library has them.
        var tidy = Set(waveSpares.keys.map(\.bank).filter { waveBanksInStep.contains($0) })
        if let live = waveLive, let shown = waveSequence(bank: live.bank, slot: live.slot),
           WSWaveSequenceEdit.settled(live.mirror, shown), live.mirror.steps.count != shown.steps.count {
            tidy.insert(live.bank)
        }
        waveLive = nil
        waveBanksInStep.removeAll()
        waveSpares.removeAll()
        waveEndWhenInStep = false
        waveEndTarget = nil
        guard waveWriteConsent == .granted, !tidy.isEmpty else { return }
        let dumps = tidy.sorted().compactMap { bank in library.dump(.waveSequence, bank: bank).map { (bank, $0) } }
        run("Live: removing the spare steps on the synth") { [self] in
            for (bank, dump) in dumps {
                status = "Live: removing the spare steps from \(WSBanks.name(wire: bank)) on the synth (about six seconds)…"
                guard try await device.send(dump) == .acknowledged else {
                    throw WSError.device("the Wavestation did not confirm the \(WSBanks.name(wire: bank)) wave sequences. Use Synth ▸ Send This List to send them again")
                }
            }
            return "Live is off. The synth holds the wave sequences as the library has them."
        }
    }

    /// Makes the synth play one wave sequence by itself: a one-part
    /// performance and a plain one-oscillator patch go to its edit buffers.
    /// For a RAM bank the bank is first compared with the synth, so that later
    /// edits can be sent as small changes.
    func auditionWaveSequence(bank: UInt8, slot: Int) {
        guard liveEdit, waveSequence(bank: bank, slot: slot) != nil else { return }
        let target = PatchSlot(bank: bank, slot: slot)
        let following = waveLiveSlot == target || !isWritable(bank) || waveWriteConsent == .declined
        if waveAudition == target, following { return }
        wantedWaveAudition = target
        guard !busy, !waveSyncRunning else { return }
        startWaveAudition()
    }

    /// The patch and performance that make the synth play one wave sequence
    /// by itself. They are built on a patch and a performance from the
    /// library, so that everything they do not set holds valid values.
    private struct WaveAuditionSound {
        let performance: WSPerformance
        let patchBank: UInt8
        let patch: WSPatch
    }

    private func waveAuditionSound(for target: PatchSlot) -> WaveAuditionSound? {
        let patchBank = library.banks.keys.sorted().first { !(library.banks[$0]?.patches ?? []).isEmpty }
        let performanceSlot = synthPerformance.flatMap { library.banks[$0.bank]?.performances?.indices.contains($0.slot) == true ? $0 : nil }
            ?? library.banks.keys.sorted().first { !(library.banks[$0]?.performances ?? []).isEmpty }.map { PatchSlot(bank: $0, slot: 0) }
        guard let patchBank, let template = library.banks[patchBank]?.patches?.first,
              let patch = WSPatch.audition(template: template, sequenceBank: target.bank, sequence: target.slot),
              let performanceSlot, let performance = library.banks[performanceSlot.bank]?.performances?[performanceSlot.slot].audition() else { return nil }
        return WaveAuditionSound(performance: performance, patchBank: patchBank, patch: patch)
    }

    /// Sends the audition to the synth's edit buffers. Returns whether the
    /// synth confirmed both the performance and the patch.
    ///
    /// The one-part performance goes out every time. The synth may have gone
    /// back to a performance of its own since the last audition (a program
    /// change from a keyboard or sequencer, its front panel), and without the
    /// audition performance its other parts would be heard as well.
    private func sendWaveAudition(_ sound: WaveAuditionSound) async throws -> Bool {
        let channel = UInt8(self.channel - 1)
        lastWaveGroup = nil
        // Addressed as on the hardware test, where it reached the edit
        // buffer and left the stored performance alone.
        let performance = WSDump.singlePerformance(bank: 0, number: 0, performance: sound.performance)
        var confirmedPerformance = try await device.send(performance) == .acknowledged
        if !confirmedPerformance {
            try await Task.sleep(nanoseconds: 300_000_000)
            confirmedPerformance = try await device.send(performance) == .acknowledged
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        // CURRENT_PART, PART_PATCH_BANK, PART_PATCH_NUM
        for (number, value) in [(56, 0), (57, Int(sound.patchBank)), (58, 0)] {
            try midi.send(WSParameterChange.message(number: number, value: value, channel: channel))
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let confirmedPatch = try await device.send(.singlePatch(bank: sound.patchBank, number: 0, patch: sound.patch)) == .acknowledged
        return confirmedPerformance && confirmedPatch
    }

    /// Sends the audition for the open wave sequence again, for when the
    /// synth is playing something else.
    func playWaveSequenceAlone(bank: UInt8, slot: Int) {
        guard liveEdit, !busy, !waveSyncRunning else { return }
        waveAudition = nil
        auditionWaveSequence(bank: bank, slot: slot)
    }

    private func startWaveAudition() {
        guard liveEdit, let target = wantedWaveAudition else { return }
        wantedWaveAudition = nil
        let bank = target.bank, slot = target.slot
        guard let snapshot = library.banks[bank]?.waveSequences else { return }
        let name = snapshot.names[slot]
        let bankName = WSBanks.name(wire: bank)

        guard let sound = waveAuditionSound(for: target) else {
            alert = AlertMessage(title: "Live needs a patch and a performance",
                                 text: "To play a wave sequence by itself the editor builds a small patch and performance from ones in the library. Receive a patch bank and a performance bank first.")
            return
        }
        // A sequence left with changes the synth did not get makes its bank
        // differ from the synth again.
        if let live = waveLive, let shown = waveSequence(bank: live.bank, slot: live.slot) {
            let left = PatchSlot(bank: live.bank, slot: live.slot)
            if !WSWaveSequenceEdit.settled(live.mirror, shown) {
                waveBanksInStep.remove(live.bank)
            } else if live.mirror.steps.count != shown.steps.count {
                waveSpares[left] = live.mirror
            } else {
                waveSpares[left] = nil
            }
        }
        let compare = isWritable(bank) && !waveBanksInStep.contains(bank) && waveWriteConsent != .declined
        waveLive = nil
        waveSetup = target

        run("Live: setting up “\(name)”") { [self] in
            defer { waveSetup = nil }
            if let system = try? await device.fetchSystemSetup(), system.count > 10, system[10] == 0 {
                liveEdit = false
                throw WSError.device("its MIDI parameter setting is OFF. On the synth's MIDI page set “Parameters” to RECOGNIZE, then switch Live on again")
            }
            // The sequence is made to play alone first, so that it is heard
            // while the bank is compared.
            synthPerformanceIntact = false
            synthMuted = []
            var confirmedPatch = try await sendWaveAudition(sound)
            guard liveEdit else { return "Live is off." }
            liveTarget = nil
            waveAudition = target
            var differing = [String]()
            // What the synth holds for this sequence, when it was just read.
            var synthVersion: WSWaveSequence?
            if compare {
                waveSpares = waveSpares.filter { $0.key.bank != bank }
                status = "Live: “\(name)” plays alone now. Comparing \(bankName) wave sequences with the synth (about six seconds)…"
                let decoded = try await device.fetch(.waveSequence, bank: bank)
                guard case .waveSequenceBank(_, let onSynth) = decoded.dump, decoded.checksumValid else {
                    throw WSError.device("the wave sequences did not arrive intact")
                }
                // The open sequence may differ: the editor's version can be
                // written over the synth's. The others have to match, since a
                // step added or removed sends the whole bank.
                differing = (0 ..< WSWaveSequenceBank.sequenceCount)
                    .filter { $0 != slot && !WSWaveSequenceEdit.plays(onSynth.sequence($0), as: snapshot.sequence($0)) }
                    .map { "\(String(format: "%02d", $0)) \(snapshot.names[$0])" }
                synthVersion = onSynth.sequence(slot)
                // Edits made while this ran stay unsent only if they touched another sequence.
                let current = library.banks[bank]?.waveSequences
                let others = (0 ..< WSWaveSequenceBank.sequenceCount).filter { $0 != slot && current?.sequence($0) != snapshot.sequence($0) }
                if differing.isEmpty, others.isEmpty { waveBanksInStep.insert(bank) }
                guard liveEdit else { return "Live is off." }
                // Sent once more, in case reading the bank took the synth
                // off its edit buffers.
                confirmedPatch = try await sendWaveAudition(sound)
                guard liveEdit else { return "Live is off." }
            }
            if waveBanksInStep.contains(bank) {
                // The synth holds the sequence as it was when the setup began;
                // anything edited since is sent now.
                let held = synthVersion.map(WSWaveSequenceMirror.init) ?? waveSpares[target] ?? WSWaveSequenceMirror(snapshot.sequence(slot))
                waveSpares[target] = nil
                let replaces = !WSWaveSequenceEdit.plays(held, as: snapshot.sequence(slot))
                waveLive = WaveLive(bank: bank, slot: slot, mirror: held, replacesSynthVersion: replaces)
                if waveAskAfterSetup, waveWriteConsent == .notAsked { waveWriteConsent = .asking }
                requestWaveSync()
            }
            waveAskAfterSetup = false
            if !differing.isEmpty {
                alert = AlertMessage(
                    title: "\(bankName) on the synth differs from the library",
                    text: "The synth plays its own version of “\(name)”, and edits are not sent to it. Other wave sequences that differ on the synth: \(differing.prefix(8).joined(separator: ", "))\(differing.count > 8 ? " and \(differing.count - 8) more" : ""). Use Synth ▸ Send This List to make the synth match the library, or Receive This List to make the library match the synth, then select the wave sequence again.")
                return "Live: the synth plays its own “\(name)”; \(bankName) differs from the library."
            }
            let confirmed = confirmedPatch ? "" : " The Wavestation did not confirm the audition, so it may still play its own performance: press Play Alone Again."
            if !isWritable(bank) { return "Live: play a key to hear “\(name)”. \(bankName) cannot be edited.\(confirmed)" }
            if waveWriteConsent == .declined { return "Live: play a key to hear the synth's “\(name)”. Writing to the synth is off: edits stay in the library.\(confirmed)" }
            if waveLive?.replacesSynthVersion == true { return "Live: the synth holds a different version of “\(name)” and plays that one until the editor's is written to it.\(confirmed)" }
            if waveWriteConsent == .granted { return "Live: play a key to hear “\(name)”. Edits are written to \(bankName) on the synth as you make them.\(confirmed)" }
            return "Live: play a key to hear “\(name)”. The first edit asks whether to write edits to \(bankName) on the synth.\(confirmed)"
        }
    }

    /// Called whenever the library changes: decides whether a change to wave
    /// sequences can be sent to the synth as live edits.
    private func waveSequencesChanged(from old: WSLibrary) {
        guard liveEdit || waveSyncRunning else { return }
        for bank in waveBanksInStep.union(waveLive.map { [$0.bank] } ?? []) {
            guard let before = old.banks[bank]?.waveSequences, let after = library.banks[bank]?.waveSequences else {
                waveBanksInStep.remove(bank)
                if waveLive?.bank == bank { waveLive = nil }
                continue
            }
            guard before != after else { continue }
            let changed = (0 ..< WSWaveSequenceBank.sequenceCount).filter { before.sequence($0) != after.sequence($0) }
            let allowed = waveLive?.bank == bank ? waveLive?.slot : (waveSetup?.bank == bank ? waveSetup?.slot : nil)
            if changed.allSatisfy({ $0 == allowed }) {
                if !changed.isEmpty { requestWaveSync() }
            } else {
                // Another sequence of the bank changed (paste, undo, receive):
                // the bank has to be compared with the synth again.
                waveBanksInStep.remove(bank)
                if waveLive?.bank == bank {
                    waveLive = nil
                    status = "Live: other \(WSBanks.name(wire: bank)) wave sequences changed. Select the wave sequence again to compare the bank with the synth."
                }
            }
        }
    }

    /// Sends what is needed to bring the synth's copy of the live sequence in
    /// line with the library, one small group of messages at a time. Edits
    /// that arrive meanwhile are picked up as it goes.
    private func requestWaveSync() {
        guard waveLive != nil, !waveSyncRunning else { return }
        waveSyncRunning = true
        Task { @MainActor in
            var sent = false
            defer {
                waveSyncRunning = false
                if waveEndWhenInStep { endWaveLive() }
                if wantedWaveAudition != nil, !busy { startWaveAudition() }
            }
            let channel = UInt8(self.channel - 1)
            while let live = waveLive, let target = waveEndTarget ?? waveSequence(bank: live.bank, slot: live.slot) {
                // With spare steps on the synth a step comes or goes by
                // message. Without them, or when the messages would take
                // longer than sending the bank, the bank goes out.
                let wanted = WSWaveSequenceEdit.synthTarget(for: target, mirror: live.mirror)
                let seconds = WSWaveSequenceEdit.messageTime(bank: live.bank, number: live.slot, mirror: live.mirror, target: target)
                let wholeBank = wanted == nil || (seconds ?? 0) > 7
                // The sequence is named again unless this group follows the
                // last one for it at once.
                let naming = lastWaveGroup.map { $0.slot != PatchSlot(bank: live.bank, slot: live.slot) || Date().timeIntervalSince($0.at) > 0.3 } ?? true
                let batch = wholeBank ? nil : wanted.flatMap {
                    WSWaveSequenceEdit.nextBatch(bank: live.bank, number: live.slot, mirror: live.mirror, target: $0, naming: naming)
                }
                guard wholeBank || batch != nil else { break }
                if waveWriteConsent != .granted || live.replacesSynthVersion {
                    // Asked once the mouse is up: a dialog in the middle of a
                    // drag would be dismissed by the drag itself.
                    if waveWriteConsent != .asking, waveWriteConsent != .declined, waveSequenceUndoBase == nil {
                        waveWriteConsent = .asking
                    }
                    return
                }
                if busy {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    continue
                }
                do {
                    if wholeBank {
                        try await sendWaveBankLive(live.bank, slot: live.slot)
                    } else if let batch {
                        for message in batch.messages {
                            try midi.send(message.bytes(channel: channel))
                            try await Task.sleep(nanoseconds: UInt64(message.pause * 1_000_000_000))
                        }
                        if waveLive?.bank == live.bank, waveLive?.slot == live.slot { waveLive?.mirror = batch.result }
                        lastWaveGroup = (PatchSlot(bank: live.bank, slot: live.slot), Date())
                    }
                } catch {
                    waveBanksInStep.remove(live.bank)
                    waveLive = nil
                    alert = AlertMessage(title: "Live wave sequence editing stopped",
                                         text: "\(error.localizedDescription) The synth's copy may be half changed. Use Synth ▸ Send This List to make it match the library.")
                    return
                }
                sent = true
            }
            if sent, let live = waveLive, let name = library.banks[live.bank]?.waveSequences?.names[live.slot] {
                status = "Live: “\(name)” in \(WSBanks.name(wire: live.bank)) on the synth matches the editor."
            }
        }
    }

    /// The A/D cannot add or remove a step by message, so a sequence whose
    /// number of steps changed goes to the synth with its whole bank. The
    /// other sequences of the bank are the same on both sides, so only this
    /// one changes. Where steps after the sequence would never be played it
    /// goes out with spare steps, so that the next steps can be added and
    /// removed by message. The audition is set up again afterwards.
    private func sendWaveBankLive(_ bank: UInt8, slot: Int) async throws {
        guard let snapshot = library.banks[bank]?.waveSequences else { return }
        busy = true
        receivedBytes = 0
        defer { busy = false; receivedBytes = 0 }
        let bankName = WSBanks.name(wire: bank)
        let shown = snapshot.sequence(slot)
        var outgoing = snapshot
        var held = shown
        if WSWaveSequenceEdit.allowsSpareSteps(shown) {
            var spare = min(WSWaveSequenceEdit.spareSteps, snapshot.freeStepCount)
            while spare > 0 {
                let padded = WSWaveSequenceEdit.withSpareSteps(shown, count: spare)
                var attempt = snapshot
                if (try? attempt.setSequence(slot, padded)) != nil {
                    outgoing = attempt
                    held = padded
                    break
                }
                spare -= 1
            }
        }
        let spares = held.steps.count - shown.steps.count
        status = spares > 0
            ? "Live: sending \(bankName) wave sequences with \(spares) spare steps (about six seconds). After this, steps are added and removed at once."
            : "Live: the number of steps changed, sending \(bankName) wave sequences (about six seconds)…"
        let outcome = try await device.send(.waveSequenceBank(bank: bank, sequences: outgoing))
        guard outcome == .acknowledged else {
            throw WSError.device("the Wavestation did not confirm the \(bankName) wave sequences. Check that memory protect is off.")
        }
        lastWaveGroup = nil
        // Every other sequence of the bank went out as the library has it.
        waveSpares = waveSpares.filter { $0.key.bank != bank }
        if waveLive?.bank == bank, waveLive?.slot == slot {
            waveLive?.mirror = WSWaveSequenceMirror(held)
        }
        let target = PatchSlot(bank: bank, slot: slot)
        if liveEdit, waveAudition == target, let sound = waveAuditionSound(for: target) {
            _ = try await sendWaveAudition(sound)
        }
    }

    /// The answer to the question whether wave sequence edits may be written
    /// to the synth's memory.
    func answerWaveWrite(_ allow: Bool) {
        guard waveWriteConsent == .asking else { return }
        if allow {
            waveWriteConsent = .granted
            waveLive?.replacesSynthVersion = false
            if waveLive != nil {
                requestWaveSync()
            } else if let list = selection, list.kind == .waveSequence, let slot = selectedSlot {
                waveAudition = nil
                auditionWaveSequence(bank: list.bank, slot: slot)
            }
        } else {
            waveWriteConsent = .declined
            if let live = waveLive { waveBanksInStep.remove(live.bank) }
            waveLive = nil
            status = "Live plays wave sequences but does not write edits to the synth. “Write Edits to Synth…” above the steps switches it on."
        }
    }

    /// The question went away without an answer (Escape, or the system took
    /// it down). That is not a "no": it is asked again at the next edit.
    func waveWriteQuestionDismissed() {
        guard waveWriteConsent == .asking else { return }
        waveWriteConsent = .notAsked
        status = "Live: edits are not written to the synth until you allow it. The next edit asks again."
    }

    /// The text of the question, which depends on whether the synth holds
    /// another version of the open sequence.
    var waveWriteQuestion: String {
        let general = "The Wavestation has no edit buffer for wave sequences. With Live on, each change you make to the open wave sequence is stored in the synth's RAM bank straight away, replacing what was there. The first step you add or remove sends the bank's wave sequences again (about six seconds); for a sequence that loops forever it goes out with spare steps after its last one, which are never played, so that further steps come and go at once. Switching Live off removes the spare steps again. Undo and Revert in the editor change it back on the synth as well."
        if let live = waveLive, live.replacesSynthVersion, let name = library.banks[live.bank]?.waveSequences?.names[live.slot] {
            return "The synth holds a different version of “\(name)” than the editor. Writing replaces the synth's version with the editor's now. " + general
        }
        return general + " This is asked once per session."
    }

    /// Whether the editor should offer to switch writing on for this sequence.
    func canOfferWaveWriting(bank: UInt8, slot: Int) -> Bool {
        liveEdit && isWritable(bank) && !busy && waveWriteConsent != .asking
            && waveLiveSlot != PatchSlot(bank: bank, slot: slot) && waveSetup == nil
    }

    /// Switches writing on for the sequence: compares its bank with the synth
    /// and then asks.
    func offerWaveWriting(bank: UInt8, slot: Int) {
        guard canOfferWaveWriting(bank: bank, slot: slot) else { return }
        waveWriteConsent = waveWriteConsent == .granted ? .granted : .notAsked
        waveAskAfterSetup = waveWriteConsent == .notAsked
        waveBanksInStep.remove(bank)
        waveAudition = nil
        auditionWaveSequence(bank: bank, slot: slot)
    }

    /// What the editor says about a wave sequence while Live is on.
    func waveLiveNote(bank: UInt8, slot: Int) -> String? {
        guard liveEdit else { return nil }
        let target = PatchSlot(bank: bank, slot: slot)
        let bankName = WSBanks.name(wire: bank)
        if waveSetup == target {
            return waveAudition == target
                ? "Live: the synth plays this wave sequence alone now. Checking \(bankName) against the synth…"
                : "Live: setting the synth up to play this wave sequence alone…"
        }
        if waveLiveSlot == target, waveWriteConsent != .declined {
            if waveLive?.replacesSynthVersion == true {
                return "Live: the synth holds a different version of this wave sequence and plays that one. Nothing is written until you allow it."
            }
            if waveWriteConsent == .granted {
                return "Live: every change is stored in \(bankName) on the synth as you make it. Undo and Revert change it back there too."
            }
            return "Live: the synth plays this wave sequence. Your first change asks whether to write edits to \(bankName) on the synth."
        }
        if waveAudition == target {
            if !isWritable(bank) { return "Live: the synth plays this wave sequence. \(bankName) cannot be changed." }
            return waveWriteConsent == .declined
                ? "Live: the synth plays its own version. Writing to the synth is off, so your edits are NOT heard; they stay in the library."
                : "Live: the synth plays its own version. Edits are not written to it."
        }
        return nil
    }

    /// Holds or releases middle C on the synth, for listening without a keyboard.
    func toggleAuditionNote() {
        if auditionNoteOn { stopAuditionNote() } else {
            guard liveEdit else { return }
            try? midi.sendPacket([0x90 | UInt8(channel - 1), 60, 100])
            auditionNoteOn = true
        }
    }

    func stopAuditionNote() {
        guard auditionNoteOn else { return }
        try? midi.sendPacket([0x80 | UInt8(channel - 1), 60, 0])
        auditionNoteOn = false
    }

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
