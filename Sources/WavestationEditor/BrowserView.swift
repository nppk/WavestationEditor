import SwiftUI
import WavestationKit

/// The browser: bank buttons, a grid with every slot of the chosen bank in
/// view at once, and the selected slot's details beside it.
struct BrowserView: View {
    @EnvironmentObject private var model: AppModel
    @State private var drag: SlotDragState?
    @State private var frames = BrowserFrames()

    static let space = "browser"

    private var list: SlotList {
        model.selection ?? SlotList(bank: model.banks[0].wire, kind: .performance)
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            HStack(spacing: 0) {
                slots
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                InspectorView(list: list)
                    .frame(width: 320)
            }
        }
        .coordinateSpace(name: Self.space)
        .softKeys(softKeys)
        .simultaneousGesture(dragGesture)
        .overlay(alignment: .topLeading) { ghost }
    }

    // MARK: Soft keys

    /// The six keys under the display: the three kinds of slot, the bank
    /// before and after this one, and into the editor.
    private var softKeys: [SoftKey] {
        func kind(_ label: String, _ kind: WSKind) -> SoftKey {
            SoftKey(label: label, lit: list.kind == kind) { model.show(SlotList(bank: list.bank, kind: kind)) }
        }
        func bank(_ offset: Int) {
            let banks = model.banks.map(\.wire)
            let at = banks.firstIndex(of: list.bank) ?? 0
            model.search = ""
            model.show(SlotList(bank: banks[(at + offset + banks.count) % banks.count], kind: list.kind))
        }
        return [
            kind("PERFORM", .performance),
            kind("PATCH", .patch),
            kind("WAVE SEQ", .waveSequence),
            SoftKey(label: "BANK -") { bank(-1) },
            SoftKey(label: "BANK +", detail: WSBanks.name(wire: list.bank)) { bank(1) },
            SoftKey(label: "EDIT", enabled: model.selectedSlot != nil) { model.page = .edit },
        ]
    }

    // MARK: Dragging a slot

    /// A slot is picked up in the grid and dropped on another slot. Holding it
    /// over a bank button for a moment switches to that bank, so it can be
    /// carried across.
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if drag == nil {
                    guard model.search.isEmpty, model.canDrag(list),
                          let slot = frames.slots.first(where: { $0.value.contains(value.startLocation) })?.key,
                          let name = model.names(list).flatMap({ $0.indices.contains(slot) ? $0[slot] : nil })
                    else { return }
                    drag = SlotDragState(source: SlotRef(list: list, slot: slot), name: name, location: value.location)
                }
                guard var state = drag else { return }
                state.location = value.location
                state.target = nil
                if let slot = frames.slots.first(where: { $0.value.contains(value.location) })?.key {
                    let ref = SlotRef(list: list, slot: slot)
                    if model.canDrop(state.source, on: ref) { state.target = ref }
                }
                let bank = frames.banks.first { $0.value.contains(value.location) }?.key
                if bank != state.overBank {
                    state.overBank = bank
                    if let bank, bank != list.bank, model.library.has(list.kind, bank: bank) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            if drag?.overBank == bank { model.show(SlotList(bank: bank, kind: state.source.list.kind)) }
                        }
                    }
                }
                drag = state
            }
            .onEnded { _ in
                if let state = drag, let target = state.target {
                    model.drop(state.source, on: target, copy: NSEvent.modifierFlags.contains(.option))
                }
                drag = nil
            }
    }

    @ViewBuilder private var ghost: some View {
        if let drag {
            HStack(spacing: 6) {
                BankTag(wire: drag.source.list.bank)
                Text(String(format: "%02d", drag.source.slot)).monospacedDigit().foregroundStyle(.secondary)
                Text(drag.name.isEmpty ? "(unnamed)" : drag.name)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.accent, lineWidth: 1.5))
            .shadow(radius: 6, y: 2)
            .fixedSize()
            .position(x: drag.location.x + 14, y: drag.location.y - 18)
            .allowsHitTesting(false)
        }
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 14) {
            Picker("Kind", selection: Binding(
                get: { list.kind },
                set: { model.show(SlotList(bank: list.bank, kind: $0)) })) {
                ForEach(WSKind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            HStack(spacing: 6) {
                ForEach(model.banks) { bank in
                    BankButton(bank: bank, kind: list.kind, selected: bank.wire == list.bank && model.search.isEmpty,
                               targeted: drag?.overBank == bank.wire && bank.wire != list.bank, frames: frames)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search all banks", text: $model.search)
                    .textFieldStyle(.plain)
                if !model.search.isEmpty {
                    Button { model.search = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.screen))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.line, lineWidth: 1))
            .frame(width: 230)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: Slots

    @ViewBuilder private var slots: some View {
        if !model.search.trimmingCharacters(in: .whitespaces).isEmpty {
            SearchResults(kind: list.kind)
        } else if let names = model.names(list) {
            SlotGrid(list: list, names: names, drag: drag, frames: frames)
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
        }
    }
}

// MARK: - Bank buttons

/// One bank. Filled when it is the bank on show, outlined otherwise, faded
/// while the bank has nothing loaded for this kind. Holding a dragged slot
/// over a bank for a moment switches to it, so a slot can be carried across.
struct BankButton: View {
    @EnvironmentObject private var model: AppModel
    let bank: WSBank
    let kind: WSKind
    let selected: Bool
    let targeted: Bool
    let frames: BrowserFrames

    var body: some View {
        let color = Theme.color(wire: bank.wire)
        let loaded = model.library.has(kind, bank: bank.wire)
        Button {
            model.search = ""
            model.show(SlotList(bank: bank.wire, kind: kind))
        } label: {
            HStack(spacing: 4) {
                Text(bank.name).font(Theme.silkscreen(13)).tracking(1.6)
                if !bank.writable {
                    Image(systemName: "lock.fill").font(.caption2)
                }
            }
            .foregroundStyle(selected ? Color(hex: 0x16120F) : color)
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .frame(minWidth: 62)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? color : color.opacity(targeted ? 0.25 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(color, lineWidth: 1.2))
            .opacity(loaded || selected ? 1 : 0.45)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help(loaded: loaded))
        .background(GeometryReader { proxy in
            let frame = proxy.frame(in: .named(BrowserView.space))
            Color.clear
                .onAppear { frames.banks[bank.wire] = frame }
                .onChange(of: frame) { frames.banks[bank.wire] = $0 }
        })
    }

    private func help(loaded: Bool) -> String {
        if !loaded { return "\(bank.name): nothing loaded yet" }
        return bank.writable ? bank.name : "\(bank.name) (read-only on the synth)"
    }
}

// MARK: - Grid

/// Every slot of a bank, read down the columns like the list on the synth.
struct SlotGrid: View {
    @EnvironmentObject private var model: AppModel
    let list: SlotList
    let names: [String]
    let drag: SlotDragState?
    let frames: BrowserFrames

    var body: some View {
        GeometryReader { proxy in
            let columns = max(2, min(5, Int((proxy.size.width - 16) / 195)))
            let rows = max(1, Int((Double(names.count) / Double(columns)).rounded(.up)))
            let rowHeight = max(26, min(40, (proxy.size.height - 22) / CGFloat(rows)))
            ScrollView {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(0 ..< columns, id: \.self) { column in
                        VStack(spacing: 2) {
                            ForEach(Array(stride(from: column * rows, to: min(names.count, (column + 1) * rows), by: 1)), id: \.self) { slot in
                                cell(slot).frame(height: rowHeight - 2)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .onAppear { model.gridRows = rows }
            .onChange(of: rows) { model.gridRows = $0 }
        }
        .background(Theme.chassis)
    }

    private func cell(_ slot: Int) -> some View {
        let ref = SlotRef(list: list, slot: slot)
        return SlotCell(ref: ref, name: names[slot], selected: model.selectedSlots.contains(slot), targeted: drag?.target == ref)
            .opacity(drag?.source == ref ? 0.4 : 1)
            .background(GeometryReader { proxy in
                let frame = proxy.frame(in: .named(BrowserView.space))
                Color.clear
                    .onAppear { frames.slots[slot] = frame }
                    .onChange(of: frame) { frames.slots[slot] = $0 }
                    .onDisappear { frames.slots[slot] = nil }
            })
            .onTapGesture {
                // Arrow keys belong to the grid again after a click on it.
                NSApp.keyWindow?.makeFirstResponder(nil)
                model.click(slot, modifiers: NSEvent.modifierFlags)
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                model.show(list, slot: slot, page: .edit)
            })
            .contextMenu {
                Button("Edit") { model.show(list, slot: slot, page: .edit) }
                Divider()
                Button(model.selectedSlots.contains(slot) && model.selectedSlots.count > 1
                    ? "Copy \(model.selectedSlots.count) Slots" : "Copy") {
                    if !model.selectedSlots.contains(slot) { model.show(list, slot: slot) }
                    model.copySlots()
                }
                Button("Paste Here") {
                    model.show(list, slot: slot)
                    model.pasteSlots()
                }
                .disabled(!model.hasClipboard(for: list.kind))
            }
    }
}

/// A slot on its way to another place in the grid.
struct SlotDragState: Equatable {
    let source: SlotRef
    let name: String
    var location: CGPoint
    var target: SlotRef?
    var overBank: UInt8?
}

/// Where the slots and bank buttons are on screen, for finding what a drag
/// is over. Kept outside view state so that scrolling does not redraw anything.
final class BrowserFrames {
    var slots: [Int: CGRect] = [:]
    var banks: [UInt8: CGRect] = [:]
}

struct SlotCell: View {
    @EnvironmentObject private var model: AppModel
    let ref: SlotRef
    let name: String
    let selected: Bool
    let targeted: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text(String(format: "%02d", ref.slot))
                .font(Theme.number(11.5))
                .foregroundStyle(selected ? Self.onAccent.opacity(0.7) : Theme.silkDim)
                .frame(width: 22, alignment: .trailing)
            Text(name.isEmpty ? "(unnamed)" : name)
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? Self.onAccent : (name.isEmpty ? Theme.silkDim : Theme.silk))
                .lineLimit(1)
            Spacer(minLength: 4)
            if onSynth {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.caption)
                    .foregroundStyle(selected ? Self.onAccent : Theme.ledGreen)
                    .help("The Wavestation is on this performance")
            }
            hint
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 6).fill(fill))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(targeted ? Theme.accent : (selected ? Color.clear : Theme.line),
                                                          lineWidth: targeted ? 2 : 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    /// Text on the accent colour is dark, as the accent is a bright one.
    private static let onAccent = Color(hex: 0x16120F)

    private var fill: Color {
        if selected { return Theme.accent }
        if targeted { return Theme.accent.opacity(0.18) }
        return hovering ? Theme.lineBright.opacity(0.6) : Theme.card
    }

    private var onSynth: Bool {
        ref.list.kind == .performance
            && model.synthPerformance == AppModel.PatchSlot(bank: ref.list.bank, slot: ref.slot)
    }

    /// A glance at what the slot holds: one dot per part of a performance in
    /// the colour of the bank its patch comes from, or one per oscillator.
    @ViewBuilder private var hint: some View {
        let data = model.library.banks[ref.list.bank]
        switch ref.list.kind {
        case .performance:
            if let parts = data?.performances?[ref.slot].usedParts {
                HStack(spacing: 2.5) {
                    ForEach(parts, id: \.index) { part in
                        Circle()
                            .fill(selected ? Self.onAccent.opacity(0.85) : Theme.color(interior: part.interiorBank))
                            .frame(width: 5, height: 5)
                    }
                }
                .help(parts.isEmpty ? "No parts in use" : "\(parts.count) part\(parts.count == 1 ? "" : "s")")
            }
        case .patch:
            if let patch = data?.patches?[ref.slot] {
                let sequences = patch.waves.filter(\.isWaveSequence).count
                HStack(spacing: 2.5) {
                    if sequences > 0 {
                        Image(systemName: "waveform.path")
                            .font(.caption2)
                            .foregroundStyle(selected ? Self.onAccent.opacity(0.85) : Theme.silkDim)
                    }
                    ForEach(0 ..< patch.oscillatorCount, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(selected ? Self.onAccent.opacity(0.85) : Theme.silkDim.opacity(0.8))
                            .frame(width: 5, height: 5)
                    }
                }
                .help("\(patch.oscillatorCount) oscillator\(patch.oscillatorCount == 1 ? "" : "s")"
                    + (sequences > 0 ? ", \(sequences) playing a wave sequence" : ""))
            }
        case .waveSequence:
            EmptyView()
        }
    }
}

// MARK: - Search

/// Slots of one kind from every loaded bank whose name matches the search.
struct SearchResults: View {
    @EnvironmentObject private var model: AppModel
    let kind: WSKind

    private var matches: [(ref: SlotRef, name: String)] {
        let query = model.search.trimmingCharacters(in: .whitespaces)
        var found = [(SlotRef, String)]()
        for bank in model.banks {
            let list = SlotList(bank: bank.wire, kind: kind)
            for (slot, name) in (model.names(list) ?? []).enumerated() where name.localizedCaseInsensitiveContains(query) {
                found.append((SlotRef(list: list, slot: slot), name))
            }
        }
        return found
    }

    var body: some View {
        let matches = matches
        if matches.isEmpty {
            Text("No \(kind.title.lowercased()) with “\(model.search)” in the name.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 8)], spacing: 2) {
                    ForEach(matches, id: \.ref) { match in
                        let selected = model.selection == match.ref.list && model.selectedSlots == [match.ref.slot]
                        HStack(spacing: 6) {
                            BankTag(wire: match.ref.list.bank)
                            SlotCell(ref: match.ref, name: match.name, selected: selected, targeted: false)
                        }
                        .frame(height: 30)
                        .onTapGesture {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            model.show(match.ref.list, slot: match.ref.slot)
                        }
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            model.show(match.ref.list, slot: match.ref.slot, page: .edit)
                        })
                    }
                }
                .padding(12)
            }
            .background(Theme.chassis)
        }
    }
}
