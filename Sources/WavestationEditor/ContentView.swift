import SwiftUI
import WavestationKit

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        VStack(spacing: 0) {
            DisplayHeader()
            Divider()
            Group {
                switch model.page {
                case .browser: BrowserView()
                case .edit: EditPage()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            StatusBar()
        }
        .navigationTitle("Wavestation Editor")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Page", selection: $model.page) {
                    Text("Browser").tag(AppModel.Page.browser)
                    Text("Edit").tag(AppModel.Page.edit)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Browser shows a whole bank. Edit opens the selected slot.")
            }
            ToolbarItemGroup {
                Button { model.receiveSelection() } label: {
                    Label("Receive", systemImage: "arrow.down.circle")
                }
                .help("Read this list from the Wavestation")
                .disabled(model.selection == nil || model.busy)

                Button { model.pendingSend = model.selection } label: {
                    Label("Send", systemImage: "arrow.up.circle")
                }
                .help("Overwrite this list in the Wavestation")
                .disabled(!model.canSend)

                Button { model.importSyx() } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .help("Import a SysEx file")

                Button { model.exportSyx(wholeLibrary: false) } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help("Export this bank as a SysEx file")
                .disabled(!model.canExportBank)
            }
        }
        .onAppear { model.undoManager = undoManager }
        .onChange(of: undoManager) { model.undoManager = $0 }
        // With Live on, the synth follows the selected slot on either page.
        .task(id: followKey) { model.followSelection() }
        .alert(item: $model.alert) { message in
            Alert(title: Text(message.title), message: Text(message.text), dismissButton: .default(Text("OK")))
        }
        .confirmationDialog(
            "Overwrite the Wavestation's memory?",
            isPresented: Binding(get: { model.pendingSend != nil }, set: { if !$0 { model.pendingSend = nil } }),
            presenting: model.pendingSend
        ) { list in
            Button("Overwrite \(WSBanks.name(wire: list.bank)) \(list.kind.title)", role: .destructive) {
                model.send(list)
            }
            Button("Cancel", role: .cancel) {}
        } message: { list in
            Text("All \(list.kind.slotsPerBank) \(list.kind.title.lowercased()) in \(WSBanks.name(wire: list.bank)) on the synth will be replaced by the ones shown here. This cannot be undone from the app. Memory protect must be off on the unit.")
        }
        .confirmationDialog(
            "Write wave sequence edits to the Wavestation?",
            // Going away without an answer is not a "no"; deferred so that a
            // button's own answer is taken first.
            isPresented: Binding(get: { model.waveWriteConsent == .asking },
                                 set: { if !$0 { DispatchQueue.main.async { model.waveWriteQuestionDismissed() } } })
        ) {
            Button("Write Edits to the Synth") { model.answerWaveWrite(true) }
            Button("Keep Edits in the Library", role: .cancel) { model.answerWaveWrite(false) }
        } message: {
            Text(model.waveWriteQuestion)
        }
        .confirmationDialog(
            "Send this patch to the Wavestation?",
            isPresented: Binding(get: { model.pendingPatchSend != nil }, set: { if !$0 { model.pendingPatchSend = nil } }),
            presenting: model.pendingPatchSend
        ) { target in
            Button("Send Patch") { model.sendPatch(target) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The patch goes to the synth's edit buffer and replaces whatever is being edited there. Stored patches stay as they are until you write the patch on the unit.")
        }
    }

    private var followKey: String {
        guard let list = model.selection, let slot = model.selectedSlot else { return "none-\(model.liveEdit)" }
        return "\(list.bank)-\(list.kind.rawValue)-\(slot)-\(model.liveEdit)"
    }
}

// MARK: - Display

/// The strip at the top of the window: what is selected, the MIDI connection
/// and the Live switch, always in the same place on every page.
struct DisplayHeader: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var windowScheme
    @State private var showMIDI = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            HStack(spacing: 2) {
                stepButton("chevron.left", -1).help("Previous slot")
                stepButton("chevron.right", 1).help("Next slot")
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    if let list = model.selection {
                        BankTag(wire: list.bank)
                        Text(caption(list))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if onSynth {
                        Label("on the synth", systemImage: "dot.radiowaves.left.and.right")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
                Text(title)
                    .font(.system(size: 25, weight: .semibold, design: .rounded))
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 7) {
                midiButton
                LiveToggle()
                    .help("While on, the Wavestation follows the editor: clicking a performance selects it on the synth, and an open patch is put on part 1 and follows every edit. Only the synth's edit buffer changes.")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.display))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.10), lineWidth: 1))
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func stepButton(_ symbol: String, _ offset: Int) -> some View {
        Button { model.step(offset) } label: {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .frame(width: 26, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .disabled(model.selection.flatMap { model.names($0) } == nil)
    }

    private var onSynth: Bool {
        guard let list = model.selection, list.kind == .performance, let slot = model.selectedSlot else { return false }
        return model.synthPerformance == AppModel.PatchSlot(bank: list.bank, slot: slot)
    }

    private func caption(_ list: SlotList) -> String {
        if let slot = model.selectedSlot {
            return "\(list.kind.singular.uppercased()) \(String(format: "%02d", slot))"
        }
        return list.kind.title.uppercased()
    }

    private var title: String {
        guard let list = model.selection else { return "Wavestation" }
        guard let names = model.names(list) else { return "Not loaded yet" }
        if let slot = model.selectedSlot, names.indices.contains(slot) {
            return names[slot].isEmpty ? "(unnamed)" : names[slot]
        }
        if model.selectedSlots.isEmpty { return "\(WSBanks.name(wire: list.bank)) \(list.kind.title)" }
        return "\(model.selectedSlots.count) \(list.kind.title.lowercased()) selected"
    }

    private var midiButton: some View {
        Button { showMIDI = true } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(model.midiActive ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 7, height: 7)
                Text(portName)
                Text("ch \(model.channel)").foregroundStyle(.secondary)
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .font(.callout)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("MIDI ports and channel. The dot is green while MIDI is arriving from the synth.")
        .popover(isPresented: $showMIDI, arrowEdge: .bottom) {
            MIDISettingsView()
                .frame(width: 290)
                .padding(14)
                .environment(\.colorScheme, windowScheme)
        }
    }

    private var portName: String {
        model.destinations.first { $0.id == model.destinationID }?.name ?? "No MIDI output"
    }
}

struct MIDISettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Text("MIDI").font(.headline)
                Spacer()
                Circle()
                    .fill(model.midiActive ? Color.green : Color.secondary.opacity(0.3))
                    .frame(width: 7, height: 7)
                Text(model.midiActive ? "receiving" : "no input")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .help("Green while any MIDI is arriving from the selected input, including the synth's idle heartbeat")
            Picker("In", selection: $model.sourceID) {
                Text("None").tag(Int32(0))
                ForEach(model.sources) { Text($0.name).tag($0.id) }
            }
            Picker("Out", selection: $model.destinationID) {
                Text("None").tag(Int32(0))
                ForEach(model.destinations) { Text($0.name).tag($0.id) }
            }
            HStack {
                Picker("Channel", selection: $model.channel) {
                    ForEach(1 ... 16, id: \.self) { Text("\($0)").tag($0) }
                }
                Button("Find") { model.detect() }
                    .help("Ask the Wavestation for its global channel")
                    .disabled(model.busy)
            }
        }
    }
}

struct StatusBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            if model.busy { ProgressView().controlSize(.small) }
            Text(model.status).lineLimit(1).truncationMode(.tail)
            if model.busy, model.receivedBytes > 0 {
                Text("\(model.receivedBytes) bytes").monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

// MARK: - Edit page

/// The editor for whichever single slot is selected.
struct EditPage: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let list = model.selection, let slot = model.selectedSlot, model.names(list) != nil {
            Group {
                switch list.kind {
                case .performance:
                    PerformanceView(bank: list.bank, slot: slot)
                case .patch:
                    PatchEditorView(bank: list.bank, slot: slot)
                case .waveSequence:
                    WaveSequenceView(bank: list.bank, slot: slot)
                }
            }
            .id("\(list.bank)-\(list.kind.rawValue)-\(slot)")
        } else {
            VStack(spacing: 10) {
                Text(model.selectedSlots.count > 1 ? "Several slots are selected." : "Nothing is selected.")
                    .font(.title3)
                Text("Pick one slot in the Browser to edit it.")
                    .foregroundStyle(.secondary)
                Button("Back to Browser") { model.page = .browser }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Inspector

struct InspectorView: View {
    @EnvironmentObject private var model: AppModel
    let list: SlotList

    var body: some View {
        Group {
            if model.selectedSlots.count == 1, let slot = model.selectedSlots.first {
                SlotInspector(list: list, slot: slot, showsEditButton: true)
                    .id("\(list.bank)-\(list.kind.rawValue)-\(slot)")
            } else {
                Text(model.selectedSlots.isEmpty ? "Select a slot to see its details." : "\(model.selectedSlots.count) slots selected")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct SlotInspector: View {
    @EnvironmentObject private var model: AppModel
    let list: SlotList
    let slot: Int
    /// The patch editor has its own name field above this view.
    var showsName = true
    /// The browser's side panel offers a way into the editor.
    var showsEditButton = false
    @State private var draftName = ""
    @State private var showBytes = false

    private var data: WSBankData? { model.library.banks[list.bank] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if showsName {
                    HStack(spacing: 8) {
                        BankTag(wire: list.bank)
                        Text("\(list.kind.singular) \(String(format: "%02d", slot))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if showsEditButton {
                            Button("Edit") { model.page = .edit }
                                .help("Open this \(list.kind.singular) in the editor. Double-clicking the slot or pressing Return does the same.")
                        }
                    }
                }

                if !showsName {
                    patchDetails
                } else if list.kind == .waveSequence {
                    Text(currentName.isEmpty ? "(unnamed)" : currentName).font(.title3)
                    waveSequenceDetails
                } else {
                    TextField("Name", text: $draftName)
                        .textFieldStyle(.roundedBorder)
                        .font(.title3)
                        .onSubmit(commitName)
                    HStack {
                        Text("\(list.kind == .performance ? 15 : 16) characters at most. Press Return to rename.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    if list.kind == .performance {
                        performanceDetails
                    } else {
                        patchDetails
                    }
                }

                if let raw {
                    DisclosureGroup("Raw data (\(raw.count) bytes)", isExpanded: $showBytes) {
                        Text(hexDump(raw))
                            .font(.system(size: 10.5, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { draftName = currentName }
        .onChange(of: currentName) { draftName = $0 }
    }

    private var currentName: String {
        model.names(list).flatMap { $0.indices.contains(slot) ? $0[slot] : nil } ?? ""
    }

    private func commitName() {
        model.rename(list, slot: slot, to: draftName)
        draftName = currentName
    }

    private var raw: [UInt8]? {
        switch list.kind {
        case .performance: return data?.performances?[slot].raw
        case .patch: return data?.patches?[slot].raw
        case .waveSequence: return nil
        }
    }

    @ViewBuilder private var performanceDetails: some View {
        if let performance = data?.performances?[slot] {
            let parts = performance.usedParts
            Text("Parts").font(.headline)
            if parts.isEmpty {
                Text("No parts in use.").foregroundStyle(.secondary)
            }
            ForEach(parts, id: \.index) { part in
                HStack(spacing: 6) {
                    Text("\(part.index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 14, alignment: .trailing)
                    BankTag(interior: part.interiorBank)
                    Text(String(format: "%02d", part.patch)).monospacedDigit().foregroundStyle(.secondary)
                    Text(patchName(part) ?? "").lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func patchName(_ part: WSPart) -> String? {
        guard let wire = WSBanks.wire(forInterior: part.interiorBank),
              let patches = model.library.banks[wire]?.patches, patches.indices.contains(part.patch)
        else { return nil }
        return patches[part.patch].name
    }

    @ViewBuilder private var patchDetails: some View {
        if let patch = data?.patches?[slot] {
            Text("Oscillators").font(.headline)
            ForEach(patch.waves, id: \.oscillator) { wave in
                HStack {
                    Text(["A", "B", "C", "D"][wave.oscillator]).foregroundStyle(.secondary).frame(width: 16, alignment: .trailing)
                    if wave.isWaveSequence {
                        Text("\(WSBanks.name(interior: wave.interiorBank)) wave sequence \(String(format: "%02d", wave.number))")
                        Spacer()
                        Text(sequenceName(wave) ?? "").foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        Text("\(WSBanks.name(interior: wave.interiorBank)) wave \(wave.number)")
                        Spacer()
                    }
                }
            }
            let users = performancesUsing(patch: slot)
            Text("Used by").font(.headline)
            if users.isEmpty {
                Text("No loaded performance uses this patch.").foregroundStyle(.secondary)
            }
            ForEach(users, id: \.self) { Text($0) }
        }
    }

    private func sequenceName(_ wave: WSWaveRef) -> String? {
        guard let wire = WSBanks.wire(forInterior: wave.interiorBank),
              let names = model.library.banks[wire]?.waveSequences?.names, names.indices.contains(wave.number)
        else { return nil }
        return names[wave.number]
    }

    /// Every loaded performance, in any bank, with a part pointing at this patch.
    private func performancesUsing(patch: Int) -> [String] {
        var users = [String]()
        for bank in model.library.banks.keys.sorted() {
            for (index, performance) in (model.library.banks[bank]?.performances ?? []).enumerated() {
                let uses = performance.usedParts.contains {
                    $0.patch == patch && WSBanks.wire(forInterior: $0.interiorBank) == list.bank
                }
                if uses { users.append("\(WSBanks.name(wire: bank)) \(String(format: "%02d", index))  \(performance.name)") }
            }
        }
        return users
    }

    @ViewBuilder private var waveSequenceDetails: some View {
        if let sequences = data?.waveSequences {
            let sequence = sequences.sequence(slot)
            let loop = sequence.loopRepeats == 0 ? "no loop"
                : "loops steps \(sequence.loopStart + 1)–\(sequence.loopEnd + 1)"
                    + (sequence.loopRepeats == WSWaveSequence.infiniteRepeats ? " forever" : " \(sequence.loopRepeats)×")
            Text("\(sequence.steps.count) step\(sequence.steps.count == 1 ? "" : "s"), \(loop).")
                .foregroundStyle(.secondary)
            SequenceStrip(sequence: sequence)
                .frame(height: 44)
            Text("\(sequences.freeStepCount) of the bank's \(WSWaveSequenceBank.usableSteps) shared steps are free.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

func hexDump(_ bytes: [UInt8]) -> String {
    stride(from: 0, to: bytes.count, by: 16).map { offset in
        let row = bytes[offset ..< min(offset + 16, bytes.count)]
        let hex = row.map { String(format: "%02X", $0) }.joined(separator: " ")
        let text = String(row.map { (32 ... 126).contains($0) ? Character(UnicodeScalar($0)) : "." })
        return String(format: "%03X  ", offset) + hex.padding(toLength: 47, withPad: " ", startingAt: 0) + "  " + text
    }.joined(separator: "\n")
}
