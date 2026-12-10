import SwiftUI
import WavestationKit

/// The patch editor: one page per oscillator, a page for the mix between them
/// and a page of facts. Every section has its own colour, picture and card.
struct PatchEditorView: View {
    @EnvironmentObject private var model: AppModel
    let bank: UInt8
    let slot: Int

    enum Tab: Hashable {
        case wave(Int), mix, info
    }

    @State private var tab: Tab
    @State private var draftName = ""
    /// The patch as it was when the editor opened on this slot, for Revert.
    @State private var original: WSPatch?

    init(bank: UInt8, slot: Int, tab: Tab = .wave(0)) {
        self.bank = bank
        self.slot = slot
        _tab = State(initialValue: tab)
    }

    private var patch: WSPatch? { model.patch(bank: bank, slot: slot) }
    private var editable: Bool { model.banks.first { $0.wire == bank }?.writable ?? false }
    private var common: PatchTarget { PatchTarget(bank: bank, slot: slot) }

    var body: some View {
        if let patch {
            VStack(spacing: 0) {
                header(patch)
                Divider()
                content(patch)
            }
            .onAppear {
                draftName = patch.name
                original = patch
            }
            .onChange(of: patch.name) { draftName = $0 }
            // With Live on, the synth is pointed at whichever patch is open.
            .task(id: "\(bank)-\(slot)-\(model.liveEdit)") {
                if model.liveEdit { model.auditionPatch(AppModel.PatchSlot(bank: bank, slot: slot)) }
            }
            .onChange(of: patch.oscillatorCount) { _ in
                if case .wave(let wave) = tab, !(self.patch?.activeWaves.contains(wave) ?? false) { tab = .wave(0) }
            }
        }
    }

    // MARK: Header

    private func header(_ patch: WSPatch) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let origin = model.returnTo, let name = model.names(origin.list).flatMap({ $0.indices.contains(origin.slot) ? $0[origin.slot] : nil }) {
                    Button { model.goBack() } label: {
                        Label(name.isEmpty ? "Back" : name, systemImage: "chevron.left")
                    }
                    .fixedSize()
                    .help("Back to the performance this patch was opened from")
                }
                BankTag(wire: bank)
                Text("patch \(String(format: "%02d", slot))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Name", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
                    .frame(minWidth: 140, maxWidth: 260)
                    .onSubmit {
                        model.rename(SlotList(bank: bank, kind: .patch), slot: slot, to: draftName)
                        draftName = self.patch?.name ?? draftName
                    }
                    .help("16 characters at most. Press Return to rename.")
                Spacer()
                Button("Send Patch…") { model.pendingPatchSend = AppModel.PatchSlot(bank: bank, slot: slot) }
                    .fixedSize()
                    .disabled(model.busy)
                    .help("Send this whole patch to the Wavestation's edit buffer")
                Button("Revert") {
                    if let original { model.replacePatch(bank: bank, slot: slot, with: original) }
                }
                .fixedSize()
                .disabled(original == nil || original == patch)
                .help("Undo every change made since this patch was opened")
            }
            HStack(spacing: 10) {
                SectionBadge(group: .structure, size: 22)
                ParamControl(param: WSPatchParams.named("structure"), target: common)
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 330)
                Toggle("Hard sync", isOn: Binding(
                    get: { model.value("hardSync", common) == 1 },
                    set: { model.set("hardSync", common, to: $0 ? 1 : 0) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(WSParamGroup.structure.color)
                    .fixedSize()
                Spacer()
            }
            if !editable {
                Text("This is a ROM patch. You can edit and audition it here, but the synth cannot store it in this bank: copy it to a RAM bank to keep the changes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                ForEach(patch.activeWaves, id: \.self) { wave in
                    WaveTab(target: PatchTarget(bank: bank, slot: slot, wave: wave), selected: tab == .wave(wave)) {
                        tab = .wave(wave)
                    }
                }
                PageTab(title: "Mix", hint: "Blend the waves", selected: tab == .mix, color: WSParamGroup.mix.color) {
                    SectionGlyph(group: .mix).frame(width: 14, height: 14)
                } action: { tab = .mix }
                PageTab(title: "Info", hint: "Facts and bytes", selected: tab == .info, color: .gray) {
                    Image(systemName: "info").font(.system(size: 12, weight: .bold))
                } action: { tab = .info }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
    }

    // MARK: Pages

    @ViewBuilder private func content(_ patch: WSPatch) -> some View {
        switch tab {
        case .wave(let wave):
            WavePage(target: PatchTarget(bank: bank, slot: slot, wave: wave))
                .id(wave)
        case .mix:
            ScrollView {
                HStack(alignment: .top, spacing: 12) {
                    SectionCard(group: .mix, title: "Mix Path", hint: "Drag a point. Left and right blend A with C, up and down blend B with D.") {
                        MixPathView(target: common, active: patch.activeWaves)
                            .frame(width: 380, height: 380)
                    }
                    .frame(width: 400)
                    VStack(spacing: 12) {
                        PatchSection(group: .mix, target: common)
                        PatchSection(group: .mixMod, target: common)
                    }
                    .frame(maxWidth: 480)
                    Spacer(minLength: 0)
                }
                .padding(12)
            }
        case .info:
            SlotInspector(list: SlotList(bank: bank, kind: .patch), slot: slot, showsName: false)
        }
    }
}

// MARK: - Tabs

/// A tab for one oscillator: its letter in its colour, what it plays and how loud.
private struct WaveTab: View {
    @EnvironmentObject private var model: AppModel
    let target: PatchTarget
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let color = Theme.waveColor(target.wave)
        let letter = WSPatchParams.waveLetters[target.wave]
        Button(action: action) {
            HStack(spacing: 8) {
                Text(letter)
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(color))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wave \(letter)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(model.waveTitle(target))
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.1))
                            Capsule().fill(color).frame(width: proxy.size.width * CGFloat(model.value("level", target)) / 99)
                        }
                    }
                    .frame(height: 3)
                }
                .frame(width: 104, alignment: .leading)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? color.opacity(0.2) : Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? color : Color.clear, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help("Everything about oscillator \(letter). The bar is its level.")
        .accessibilityLabel("Wave \(letter), \(model.waveTitle(target))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PageTab<Icon: View>: View {
    let title: String
    let hint: String
    let selected: Bool
    let color: Color
    @ViewBuilder let icon: Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(color))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Text(hint).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(minHeight: 47)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? color.opacity(0.2) : Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? color : Color.clear, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - One oscillator

/// Every section of one oscillator, in the order the sound passes through
/// them, with a strip of shortcuts on top.
private struct WavePage: View {
    let target: PatchTarget
    @State private var flashed: WSParamGroup?

    private static let order: [WSParamGroup] = [.wave, .pitch, .filter, .ampEnvelope, .amp, .envelope1, .lfo1, .lfo2, .pan]

    var body: some View {
        GeometryReader { proxy in
            ScrollViewReader { reader in
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        ForEach(Self.order) { group in
                            Button { jump(to: group, reader) } label: {
                                HStack(spacing: 5) {
                                    SectionBadge(group: group, size: 18)
                                    Text(group.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                                }
                                .padding(.leading, 3)
                                .padding(.trailing, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(group.color.opacity(flashed == group ? 0.35 : 0.13)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("Show \(group.title): \(group.hint.lowercased())")
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    Divider()
                    ScrollView {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(Array(columns(for: proxy.size.width).enumerated()), id: \.offset) { _, groups in
                                VStack(spacing: 12) {
                                    ForEach(groups) { group in
                                        PatchSection(group: group, target: target, flashed: flashed == group)
                                            .id(group)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .top)
                            }
                        }
                        .padding(12)
                        // Very wide windows would stretch the bars out of proportion.
                        .frame(maxWidth: 2080, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func jump(to group: WSParamGroup, _ reader: ScrollViewProxy) {
        withAnimation(.easeInOut(duration: 0.25)) {
            reader.scrollTo(group, anchor: .top)
            flashed = group
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            if flashed == group { withAnimation { flashed = nil } }
        }
    }

    private func columns(for width: CGFloat) -> [[WSParamGroup]] {
        if width >= 1560 {
            return [[.wave, .pitch, .pan], [.filter, .ampEnvelope, .amp], [.envelope1], [.lfo1, .lfo2]]
        }
        if width >= 1020 {
            return [[.wave, .pitch, .pan], [.filter, .ampEnvelope, .amp], [.envelope1, .lfo1, .lfo2]]
        }
        if width >= 660 {
            return [[.wave, .pitch, .filter, .amp, .pan], [.ampEnvelope, .envelope1, .lfo1, .lfo2]]
        }
        return [Self.order]
    }
}

// MARK: - Section cards

/// The card every section sits on: a badge and title in the section's colour.
struct SectionCard<Accessory: View, Content: View>: View {
    let group: WSParamGroup
    var title: String?
    var hint: String?
    var flashed = false
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionBadge(group: group)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title ?? group.title).font(.system(size: 13, weight: .bold))
                    Text(hint ?? group.hint).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 4)
                accessory
            }
            content
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 12).fill(group.color.opacity(flashed ? 0.16 : 0.05)))
                .shadow(color: .black.opacity(0.1), radius: 2.5, y: 1)
        )
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(group.color.opacity(flashed ? 1 : 0.35), lineWidth: flashed ? 2 : 1))
    }
}

extension SectionCard where Accessory == EmptyView {
    init(group: WSParamGroup, title: String? = nil, hint: String? = nil, flashed: Bool = false, @ViewBuilder content: () -> Content) {
        self.init(group: group, title: title, hint: hint, flashed: flashed, accessory: { EmptyView() }, content: content)
    }
}

/// One section of a patch: its picture, then its settings.
struct PatchSection: View {
    @EnvironmentObject private var model: AppModel
    let group: WSParamGroup
    let target: PatchTarget
    var flashed = false

    private enum Item: Identifiable {
        case single(WSPatchParam)
        case mod(String, WSPatchParam, WSPatchParam)

        var id: String {
            switch self {
            case .single(let param): return param.id
            case .mod(_, let source, _): return source.id
            }
        }
    }

    var body: some View {
        SectionCard(group: group, flashed: flashed) {
            macroChip
        } content: {
            picture
            VStack(alignment: .leading, spacing: 5) {
                ForEach(items) { item in
                    switch item {
                    case .single(let param):
                        if param.id.hasSuffix("Shape") {
                            LFOShapeRow(param: param, target: target)
                        } else {
                            ParamRow(param: param, target: target, label: param.id == "waveBank" ? "Sequence bank" : nil)
                        }
                    case .mod(let title, let source, let amount):
                        ModSlotRow(title: title, source: source, amount: amount, target: target)
                    }
                }
                if group == .wave { BusRow(target: target) }
            }
        }
    }

    /// The settings shown as plain rows: everything the picture and the header
    /// do not already cover, with each source paired with its amount.
    private var items: [Item] {
        let params = WSPatchParams.inGroup(group)
        var items = [Item]()
        for param in params {
            let id = param.id
            if id.hasSuffix("Macro") || id.hasPrefix("bus") { continue }
            if group == .mix, id.hasPrefix("mixX") || id.hasPrefix("mixY") { continue }
            if group == .ampEnvelope || group == .envelope1, id.last?.isNumber == true { continue }
            if id.contains("Source"), let amount = params.first(where: { $0.id == id.replacingOccurrences(of: "Source", with: "Amount") }) {
                let title = param.label
                    .replacingOccurrences(of: " mod source", with: " mod")
                    .replacingOccurrences(of: "Source", with: "Mod")
                    .replacingOccurrences(of: "source", with: "mod")
                items.append(.mod(title, param, amount))
                continue
            }
            if id.contains("Amount"), params.contains(where: { $0.id == id.replacingOccurrences(of: "Amount", with: "Source") }) { continue }
            items.append(.single(param))
        }
        return items
    }

    @ViewBuilder private var macroChip: some View {
        if let macro = WSPatchParams.inGroup(group).first(where: { $0.id.hasSuffix("Macro") }) {
            let value = model.value(macro, target)
            Text(macro.display(value))
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(group.color.opacity(value < 0 ? 0.12 : 0.28)))
                .help("The macro this section was set up from. Macros are presets picked on the synth; changing any setting here turns it into User.")
                .accessibilityLabel("Macro: \(macro.display(value))")
        }
    }

    private func value(_ id: String) -> Int { model.value(id, target) }
    private func set(_ id: String) -> (Int) -> Void { { model.set(id, target, to: $0) } }

    @ViewBuilder private var picture: some View {
        let color = group.color
        switch group {
        case .wave:
            WaveDisplay(target: target)
        case .pitch:
            GraphPanel(color: color, height: 70) {
                PitchRampGraph(amount: value("rampAmount"), time: value("rampRate"), color: color,
                               setAmount: set("rampAmount"), setTime: set("rampRate"))
            }
        case .filter:
            GraphPanel(color: color, height: 100) {
                FilterGraph(cutoff: value("cutoff"), exciter: value("exciter"), color: color, setCutoff: set("cutoff"))
            }
        case .ampEnvelope:
            GraphPanel(color: color, height: 112) {
                EnvelopeEditor(levels: (0 ... 3).map { value("ampLevel\($0)") }, times: (1 ... 4).map { value("ampRate\($0)") },
                               endsAtZero: true, color: color,
                               setLevel: { model.set("ampLevel\($0)", target, to: $1) },
                               setTime: { model.set("ampRate\($0 + 1)", target, to: $1) })
            }
            EnvelopeGrid(prefix: "amp", levels: 4, target: target)
        case .envelope1:
            GraphPanel(color: color, height: 112) {
                EnvelopeEditor(levels: (0 ... 4).map { value("envLevel\($0)") }, times: (1 ... 4).map { value("envRate\($0)") },
                               endsAtZero: false, color: color,
                               setLevel: { model.set("envLevel\($0)", target, to: $1) },
                               setTime: { model.set("envRate\($0 + 1)", target, to: $1) })
            }
            EnvelopeGrid(prefix: "env", levels: 5, target: target)
        case .lfo1, .lfo2:
            let n = group == .lfo1 ? 1 : 2
            GraphPanel(color: color, height: 70) {
                LFOGraph(shape: value("lfo\(n)Shape"), rate: value("lfo\(n)Rate"), amount: value("lfo\(n)Amount"),
                         delay: value("lfo\(n)Delay"), fade: value("lfo\(n)Fade"), color: color,
                         setRate: set("lfo\(n)Rate"), setAmount: set("lfo\(n)Amount"))
            }
        case .pan:
            GraphPanel(color: color, height: 76) {
                PanGraph(key: value("panKey"), velocity: value("panVelocity"), color: color)
            }
        case .mix:
            MixPointGrid(target: target)
        case .amp, .mixMod, .structure:
            EmptyView()
        }
    }
}

// MARK: - Pieces of sections

/// What the oscillator plays, on a display: its name, and either the steps of
/// its wave sequence or a picture of its wave.
private struct WaveDisplay: View {
    @EnvironmentObject private var model: AppModel
    let target: PatchTarget

    var body: some View {
        let number = model.value("waveNumber", target)
        let isSequence = number < WSWaveNames.firstWaveNumber
        let color = WSParamGroup.wave.color
        let sequenceBank = model.waveSequenceBank(target)
        GraphPanel(color: color, height: 92) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(isSequence ? "WAVE SEQUENCE \(String(format: "%02d", number))" : "WAVE \(number)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.5))
                    if isSequence, let sequenceBank {
                        Text(WSBanks.name(wire: sequenceBank))
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.color(wire: sequenceBank))
                    }
                    Spacer(minLength: 0)
                    Text("\(WSPatchParams.waveLetters[target.wave])")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: 15, height: 15)
                        .background(Circle().fill(Theme.waveColor(target.wave)))
                }
                Text(model.waveTitle(target))
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(color)
                    .lineLimit(1)
                if isSequence {
                    if let sequenceBank, let sequence = model.waveSequence(bank: sequenceBank, slot: number) {
                        SequenceStrip(sequence: sequence)
                            .help("The steps of this wave sequence: wider is longer, taller is louder")
                    } else {
                        Text("This bank's wave sequences are not in the library yet.")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(maxHeight: .infinity)
                    }
                } else {
                    WaveSignature(number: number, level: model.value("level", target), color: color)
                }
            }
            .padding(8)
        }
    }
}

/// The four output buses an oscillator can feed, as lit buttons.
private struct BusRow: View {
    @EnvironmentObject private var model: AppModel
    let target: PatchTarget

    var body: some View {
        HStack(spacing: 6) {
            Text("Output buses")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: ParamRow.labelWidth, alignment: .leading)
            ForEach(WSPatchParams.waveLetters, id: \.self) { letter in
                let on = model.value("bus\(letter)", target) == 1
                Button { model.set("bus\(letter)", target, to: on ? 0 : 1) } label: {
                    Text(letter)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(on ? Color.white : Color.secondary)
                        .frame(width: 26, height: 18)
                        .background(RoundedRectangle(cornerRadius: 5).fill(on ? WSParamGroup.wave.color : Color.primary.opacity(0.08)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Send this oscillator to output bus \(letter)")
                .accessibilityLabel("Bus \(letter)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
    }
}

/// The LFO shapes as five small drawings to pick from.
private struct LFOShapeRow: View {
    @EnvironmentObject private var model: AppModel
    let param: WSPatchParam
    let target: PatchTarget

    private struct Outline: Shape {
        let shape: Int

        func path(in rect: CGRect) -> Path {
            let marks: [(CGFloat, CGFloat)]
            switch shape {
            case 1: marks = [(0, 0.1), (0.5, 0.1), (0.5, 0.9), (1, 0.9)]
            case 2: marks = [(0, 0.1), (0.5, 0.9), (0.5, 0.1), (1, 0.9)]
            case 3: marks = [(0, 0.9), (0.5, 0.1), (0.5, 0.9), (1, 0.1)]
            case 4: marks = [(0, 0.6), (0.25, 0.6), (0.25, 0.15), (0.5, 0.15), (0.5, 0.85), (0.75, 0.85), (0.75, 0.4), (1, 0.4)]
            default: marks = [(0, 0.5), (0.25, 0.1), (0.75, 0.9), (1, 0.5)]
            }
            var path = Path()
            for (index, mark) in marks.enumerated() {
                let point = CGPoint(x: rect.minX + mark.0 * rect.width, y: rect.minY + mark.1 * rect.height)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            return path
        }
    }

    var body: some View {
        let chosen = model.value(param, target)
        let color = param.group.color
        HStack(spacing: 6) {
            Text(param.label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: ParamRow.labelWidth, alignment: .leading)
            ForEach(Array(WSPatchParams.lfoShapes.enumerated()), id: \.offset) { index, name in
                Button { model.setPatchParam(param, wave: target.wave, to: index, bank: target.bank, slot: target.slot) } label: {
                    Outline(shape: index)
                        .stroke(index == chosen ? Color.white : Color.secondary,
                                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 18, height: 10)
                        .frame(width: 30, height: 18)
                        .background(RoundedRectangle(cornerRadius: 5).fill(index == chosen ? color : Color.primary.opacity(0.08)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(name)
                .accessibilityLabel(name)
                .accessibilityAddTraits(index == chosen ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
    }
}

/// The levels and times of an envelope side by side: each time sits next to
/// the level it leads to.
private struct EnvelopeGrid: View {
    /// "amp" or "env".
    let prefix: String
    /// How many levels can be set; the amp envelope's last one is always 0.
    let levels: Int
    let target: PatchTarget

    var body: some View {
        Grid(horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow {
                caption("Level")
                caption("Time to reach it")
            }
            ForEach(0 ..< 5, id: \.self) { row in
                GridRow {
                    if row < levels {
                        cell("L\(row)", "\(prefix)Level\(row)")
                    } else {
                        caption("L\(row)   always 0")
                    }
                    if row > 0 {
                        cell("T\(row)", "\(prefix)Rate\(row)")
                    } else {
                        caption("where a note starts")
                    }
                }
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, minHeight: 14, alignment: .leading)
    }

    private func cell(_ label: String, _ id: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 17, alignment: .leading)
            ParamControl(param: WSPatchParams.named(id), target: target, stepper: false)
        }
    }
}

/// The five points of the mix path as numbers: X and Y for each.
private struct MixPointGrid: View {
    let target: PatchTarget

    var body: some View {
        Grid(horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow {
                Text("")
                caption("X: from A (−) to C (+)")
                caption("Y: from D (−) to B (+)")
            }
            ForEach(0 ... 4, id: \.self) { point in
                GridRow {
                    Text("\(point)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 17, height: 17)
                        .background(Circle().fill(WSParamGroup.mix.color))
                    ParamControl(param: WSPatchParams.named("mixX\(point)"), target: target, stepper: false)
                    ParamControl(param: WSPatchParams.named("mixY\(point)"), target: target, stepper: false)
                }
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Mix path

/// The five points of the mix envelope on the vector plane, with the four
/// waves at its corners. Points can be dragged.
struct MixPathView: View {
    @EnvironmentObject private var model: AppModel
    let target: PatchTarget
    /// The oscillators in use; the other corners are dimmed.
    let active: [Int]
    @State private var dragging: Int?

    private func point(_ index: Int) -> (x: Int, y: Int) {
        (model.value("mixX\(index)", target), model.value("mixY\(index)", target))
    }

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let inset: CGFloat = 30
            let scale = (side - inset * 2) / 254
            // Positive Y is drawn upwards.
            let place: (Int, Int) -> CGPoint = { x, y in
                CGPoint(x: inset + CGFloat(x + 127) * scale, y: inset + CGFloat(127 - y) * scale)
            }
            let color = WSParamGroup.mix.color
            ZStack {
                Canvas { context, size in
                    context.grid(size, columns: 8, rows: 8)
                    let frame = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
                    var cross = Path()
                    cross.move(to: CGPoint(x: frame.midX, y: frame.minY)); cross.addLine(to: CGPoint(x: frame.midX, y: frame.maxY))
                    cross.move(to: CGPoint(x: frame.minX, y: frame.midY)); cross.addLine(to: CGPoint(x: frame.maxX, y: frame.midY))
                    context.stroke(cross, with: .color(.white.opacity(0.15)), lineWidth: 1)
                    // The synth keeps the mix point inside this diamond.
                    var diamond = Path()
                    diamond.move(to: CGPoint(x: frame.midX, y: frame.minY))
                    diamond.addLine(to: CGPoint(x: frame.maxX, y: frame.midY))
                    diamond.addLine(to: CGPoint(x: frame.midX, y: frame.maxY))
                    diamond.addLine(to: CGPoint(x: frame.minX, y: frame.midY))
                    diamond.closeSubpath()
                    context.fill(diamond, with: .color(.white.opacity(0.04)))
                    context.stroke(diamond, with: .color(.white.opacity(0.35)), lineWidth: 1)
                    var path = Path()
                    for index in 0 ... 4 {
                        let spot = place(point(index).x, point(index).y)
                        if index == 0 { path.move(to: spot) } else { path.addLine(to: spot) }
                    }
                    context.glow(path, color)
                }
                // A on the left, B on top, C on the right, D at the bottom, as around the synth's joystick.
                ForEach(0 ..< 4, id: \.self) { wave in
                    let spot = [CGPoint(x: 14, y: side / 2), CGPoint(x: side / 2, y: 14),
                                CGPoint(x: side - 14, y: side / 2), CGPoint(x: side / 2, y: side - 14)][wave]
                    Text(WSPatchParams.waveLetters[wave])
                        .font(.system(size: 12, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Theme.waveColor(wave)))
                        .opacity(active.contains(wave) ? 1 : 0.25)
                        .position(spot)
                }
                ForEach(0 ... 4, id: \.self) { index in
                    Text("\(index)")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(color))
                        .overlay(Circle().stroke(Color.white.opacity(dragging == index ? 1 : 0.6), lineWidth: dragging == index ? 2 : 1))
                        .position(place(point(index).x, point(index).y))
                }
            }
            .frame(width: side, height: side)
            .background(Theme.panel)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(0.4), lineWidth: 1))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if dragging == nil {
                        // Grab the nearest point; later points win ties so stacked points can be separated.
                        dragging = (0 ... 4).min { a, b in
                            let da = distance(place(point(a).x, point(a).y), drag.startLocation)
                            let db = distance(place(point(b).x, point(b).y), drag.startLocation)
                            return da < db || (da == db && a > b)
                        }
                    }
                    guard let index = dragging else { return }
                    let x = Int(((drag.location.x - inset) / scale).rounded()) - 127
                    let y = 127 - Int(((drag.location.y - inset) / scale).rounded())
                    model.set("mixX\(index)", target, to: max(-127, min(127, x)))
                    model.set("mixY\(index)", target, to: max(-127, min(127, y)))
                }
                .onEnded { _ in dragging = nil })
        }
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}

/// The Live switch, shown wherever the synth can follow the editor. Tinted
/// while on so it is obvious that the app is talking to the synth.
struct LiveToggle: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Toggle(isOn: $model.liveEdit) {
            Text(model.liveEdit ? "Live: synth follows" : "Live on synth")
                .fontWeight(.medium)
        }
        .toggleStyle(.switch)
        .tint(.green)
        .fixedSize()
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            Capsule().fill(model.liveEdit ? Color.green.opacity(0.18) : Color.secondary.opacity(0.12))
        )
    }
}
