import SwiftUI
import WavestationKit

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 320)
        } detail: {
            VStack(spacing: 0) {
                if let list = model.selection {
                    BankListView(list: list)
                } else {
                    Text("Select a bank in the sidebar.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Divider()
                StatusBar()
            }
        }
        .toolbar {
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
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List(selection: $model.selection) {
            ForEach(model.banks) { bank in
                Section(bank.writable ? bank.name : "\(bank.name) (read-only)") {
                    ForEach(WSKind.allCases) { kind in
                        let loaded = model.library.has(kind, bank: bank.wire)
                        HStack {
                            Label(kind.title, systemImage: icon(kind))
                            Spacer()
                            Text(loaded ? "\(kind.slotsPerBank)" : "—")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(SlotList(bank: bank.wire, kind: kind))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { MIDISettingsView() }
    }

    private func icon(_ kind: WSKind) -> String {
        switch kind {
        case .performance: return "pianokeys"
        case .patch: return "waveform"
        case .waveSequence: return "square.stack.3d.forward.dottedline"
        }
    }
}

struct MIDISettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 5) {
                Text("MIDI").font(.caption).foregroundStyle(.secondary)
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
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .background(.bar)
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

// MARK: - Bank list

struct BankListView: View {
    @EnvironmentObject private var model: AppModel
    let list: SlotList

    var body: some View {
        if let names = model.names(list) {
            HSplitView {
                if list.kind == .patch {
                    // Patches get the full editor; the list stays narrow beside it.
                    slotList(names)
                        .frame(minWidth: 230, idealWidth: 260, maxWidth: 360)
                    Group {
                        if model.selectedSlots.count == 1, let slot = model.selectedSlots.first {
                            PatchEditorView(bank: list.bank, slot: slot)
                                .id("\(list.bank)-\(slot)")
                        } else {
                            Text(model.selectedSlots.isEmpty ? "Select a patch to edit it." : "\(model.selectedSlots.count) patches selected")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
                } else {
                    slotList(names)
                        .frame(minWidth: 320)
                    InspectorView(list: list)
                        .frame(minWidth: 280, idealWidth: 320, maxWidth: 420)
                }
            }
            .navigationTitle("\(WSBanks.name(wire: list.bank)) \(list.kind.title)")
        } else {
            VStack(spacing: 12) {
                Text("\(WSBanks.name(wire: list.bank)) \(list.kind.title.lowercased()) have not been loaded yet.")
                    .font(.title3)
                Text("Read them from the synth over MIDI, or import a SysEx file that contains this bank.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Receive from Wavestation") { model.receiveSelection() }
                        .disabled(model.busy)
                    Button("Receive Entire Bank") { model.receiveBank() }
                        .disabled(model.busy)
                    Button("Import SysEx File…") { model.importSyx() }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("\(WSBanks.name(wire: list.bank)) \(list.kind.title)")
        }
    }

    private func slotList(_ names: [String]) -> some View {
        List(selection: $model.selectedSlots) {
            ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                HStack(spacing: 10) {
                    Text(String(format: "%02d", index))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(name.isEmpty ? "(unnamed)" : name)
                        .foregroundStyle(name.isEmpty ? .secondary : .primary)
                    Spacer()
                    Text(summary(index))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .tag(index)
            }
            .onMove(perform: list.kind == .performance
                ? { model.movePerformances(bank: list.bank, from: $0, to: $1) }
                : nil)
        }
        .contextMenu(forSelectionType: Int.self) { _ in
            if list.kind != .waveSequence {
                Button("Copy Slots") { model.copySlots() }.disabled(!model.canCopy)
                Button("Paste Slots") { model.pasteSlots() }.disabled(!model.canPaste)
            }
        }
    }

    private func summary(_ index: Int) -> String {
        guard let data = model.library.banks[list.bank] else { return "" }
        switch list.kind {
        case .performance:
            guard let parts = data.performances?[index].usedParts else { return "" }
            return parts.isEmpty ? "no parts" : "\(parts.count) part\(parts.count == 1 ? "" : "s")"
        case .patch:
            guard let patch = data.patches?[index] else { return "" }
            let sequences = patch.waves.filter(\.isWaveSequence).count
            let structure = ["1": "single", "2": "double", "4": "quad"]["\(patch.oscillatorCount)"] ?? ""
            return sequences == 0 ? structure : "\(structure) · \(sequences) wave seq"
        case .waveSequence:
            return ""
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
                SlotInspector(list: list, slot: slot)
                    .id("\(list.bank)-\(list.kind.rawValue)-\(slot)")
            } else {
                Text(model.selectedSlots.isEmpty ? "Select a slot to see its details." : "\(model.selectedSlots.count) slots selected")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct SlotInspector: View {
    @EnvironmentObject private var model: AppModel
    let list: SlotList
    let slot: Int
    /// The patch editor has its own name field above this view.
    var showsName = true
    @State private var draftName = ""
    @State private var showBytes = false

    private var data: WSBankData? { model.library.banks[list.bank] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if showsName {
                    Text("\(WSBanks.name(wire: list.bank)) \(list.kind.singular) \(String(format: "%02d", slot))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                        LiveToggle()
                            .help("Select on the Wavestation whichever performance you click here.")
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
        // With Live on, the synth switches to the performance that is clicked.
        .task(id: "\(list.bank)-\(list.kind.rawValue)-\(slot)-\(model.liveEdit)") {
            if model.liveEdit, list.kind == .performance, showsName {
                model.selectPerformance(bank: list.bank, slot: slot)
            }
        }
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
                HStack {
                    Text("\(part.index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 16, alignment: .trailing)
                    Text("\(WSBanks.name(interior: part.interiorBank)) patch \(String(format: "%02d", part.patch))")
                    Spacer()
                    Text(patchName(part) ?? "").foregroundStyle(.secondary).lineLimit(1)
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
            let header = sequences.header(slot)
            Text("Starts at step \(header.startStep) of the bank's shared pool; loop \(header.loopStart)–\(header.loopEnd).")
                .foregroundStyle(.secondary)
            Text("Wave sequences travel as a whole bank. Editing individual steps is not implemented yet.")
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
