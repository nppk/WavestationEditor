import SwiftUI
import WavestationKit

/// The patch editor: every parameter of one patch on a few tabs.
struct PatchEditorView: View {
    @EnvironmentObject private var model: AppModel
    let bank: UInt8
    let slot: Int

    enum Tab: Hashable {
        case wave(Int), mix, info
    }

    @State private var tab = Tab.wave(0)
    @State private var draftName = ""
    /// The patch as it was when the editor opened on this slot, for Revert.
    @State private var original: WSPatch?

    private var patch: WSPatch? { model.patch(bank: bank, slot: slot) }
    private var editable: Bool { model.banks.first { $0.wire == bank }?.writable ?? false }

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
            HStack(spacing: 14) {
                ParamControl(param: WSPatchParams.named("structure"), wave: 0, bank: bank, slot: slot)
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 330)
                ParamControl(param: WSPatchParams.named("hardSync"), wave: 0, bank: bank, slot: slot)
                    .fixedSize()
                Spacer()
            }
            if !editable {
                Text("This is a ROM patch. You can edit and audition it here, but the synth cannot store it in this bank: copy it to a RAM bank to keep the changes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Picker("Section", selection: $tab) {
                ForEach(patch.activeWaves, id: \.self) { wave in
                    Text("Wave \(WSPatchParams.waveLetters[wave])").tag(Tab.wave(wave))
                }
                Text("Mix").tag(Tab.mix)
                Text("Info").tag(Tab.info)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .padding(12)
    }

    // MARK: Tabs

    @ViewBuilder private func content(_ patch: WSPatch) -> some View {
        switch tab {
        case .wave(let wave):
            GeometryReader { proxy in
                ScrollView {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(Array(columns(for: proxy.size.width).enumerated()), id: \.offset) { _, groups in
                            VStack(spacing: 12) {
                                ForEach(groups) { group in
                                    ParamGroupBox(group: group, wave: wave, bank: bank, slot: slot)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .top)
                        }
                    }
                    .padding(12)
                    // Very wide windows would stretch the sliders out of proportion.
                    .frame(maxWidth: 1500, alignment: .leading)
                }
            }
            .id(wave)
        case .mix:
            ScrollView {
                HStack(alignment: .top, spacing: 12) {
                    GroupBox("Mix Envelope Path") {
                        MixPathView(bank: bank, slot: slot)
                            .frame(width: 300, height: 300)
                            .padding(6)
                        Text("Drag a point to move it. X blends waves A and C, Y blends B and D.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 300, alignment: .leading)
                    }
                    VStack(spacing: 12) {
                        ParamGroupBox(group: .mix, wave: 0, bank: bank, slot: slot)
                        ParamGroupBox(group: .mixMod, wave: 0, bank: bank, slot: slot)
                    }
                    .frame(maxWidth: 460)
                    Spacer(minLength: 0)
                }
                .padding(12)
            }
        case .info:
            SlotInspector(list: SlotList(bank: bank, kind: .patch), slot: slot, showsName: false)
        }
    }

    private func columns(for width: CGFloat) -> [[WSParamGroup]] {
        if width >= 1020 {
            return [[.wave, .pitch, .pan], [.filter, .ampEnvelope, .amp], [.envelope1, .lfo1, .lfo2]]
        }
        if width >= 660 {
            return [[.wave, .pitch, .filter, .amp, .pan], [.ampEnvelope, .envelope1, .lfo1, .lfo2]]
        }
        return [[.wave, .pitch, .filter, .ampEnvelope, .amp, .envelope1, .lfo1, .lfo2, .pan]]
    }
}

// MARK: - A group of parameters

struct ParamGroupBox: View {
    @EnvironmentObject private var model: AppModel
    let group: WSParamGroup
    let wave: Int
    let bank: UInt8
    let slot: Int

    var body: some View {
        GroupBox(group.title) {
            VStack(alignment: .leading, spacing: 5) {
                if group == .ampEnvelope || group == .envelope1, let patch = model.patch(bank: bank, slot: slot) {
                    EnvelopeGraph(points: envelope(patch))
                        .frame(height: 64)
                        .padding(.bottom, 2)
                }
                ForEach(rows) { param in
                    ParamRow(param: param, wave: wave, bank: bank, slot: slot)
                }
                if group == .wave { busRow }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 2)
        }
    }

    private var rows: [WSPatchParam] {
        WSPatchParams.inGroup(group).filter { !$0.id.hasPrefix("bus") }
    }

    private var busRow: some View {
        HStack(spacing: 6) {
            Text("Output buses").frame(width: ParamRow.labelWidth, alignment: .leading)
            ForEach(WSPatchParams.waveLetters, id: \.self) { letter in
                let param = WSPatchParams.named("bus\(letter)")
                Toggle(letter, isOn: Binding(
                    get: { model.patch(bank: bank, slot: slot)?.value(param, wave: wave) == 1 },
                    set: { model.setPatchParam(param, wave: wave, to: $0 ? 1 : 0, bank: bank, slot: slot) }))
                    .toggleStyle(.button)
            }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
    }

    /// (time, level) pairs: the start level, then one per segment.
    private func envelope(_ patch: WSPatch) -> [(time: Int, level: Int)] {
        func value(_ id: String) -> Int { patch.value(WSPatchParams.named(id), wave: wave) }
        if group == .ampEnvelope {
            return [(0, value("ampLevel0"))] + (1 ... 3).map { (value("ampRate\($0)"), value("ampLevel\($0)")) }
                + [(value("ampRate4"), 0)]
        }
        return [(0, value("envLevel0"))] + (1 ... 4).map { (value("envRate\($0)"), value("envLevel\($0)")) }
    }
}

// MARK: - One parameter

struct ParamRow: View {
    static let labelWidth: CGFloat = 122
    let param: WSPatchParam
    let wave: Int
    let bank: UInt8
    let slot: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(param.label)
                .frame(width: Self.labelWidth, alignment: .leading)
                .lineLimit(1)
            ParamControl(param: param, wave: wave, bank: bank, slot: slot)
        }
        .controlSize(.small)
    }
}

/// The control for a parameter, without its label.
struct ParamControl: View {
    @EnvironmentObject private var model: AppModel
    let param: WSPatchParam
    let wave: Int
    let bank: UInt8
    let slot: Int

    private var patch: WSPatch? { model.patch(bank: bank, slot: slot) }

    private var value: Binding<Int> {
        Binding(
            get: { patch?.value(param, wave: wave) ?? param.range.lowerBound },
            set: { model.setPatchParam(param, wave: wave, to: $0, bank: bank, slot: slot) })
    }

    var body: some View {
        if param.id.hasSuffix("Macro") {
            HStack {
                Text(param.display(value.wrappedValue)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .help("Macros are presets picked on the synth. Changing any setting in this group turns its macro into User.")
        } else if param.id == "waveNumber" {
            WaveChooser(value: value, bank: bank, slot: slot, wave: wave)
        } else if param.id == "waveBank" {
            // The bank only matters while the oscillator plays a wave sequence.
            let known = WSPatchParams.waveBankNames.count - 1
            Picker(param.label, selection: value) {
                ForEach(0 ..< (value.wrappedValue >= known ? known + 1 : known), id: \.self) {
                    Text(WSPatchParams.waveBankNames[$0]).tag($0)
                }
            }
            .labelsHidden()
            .disabled((patch?.value(WSPatchParams.named("waveNumber"), wave: wave) ?? 0) >= WSWaveNames.firstWaveNumber)
        } else if let options = param.options {
            Picker(param.label, selection: value) {
                ForEach(Array(options.enumerated()), id: \.offset) { index, name in
                    Text(name).tag(param.range.lowerBound + index)
                }
            }
            .labelsHidden()
        } else if param.isToggle {
            Toggle(param.perWave ? "" : param.label, isOn: Binding(get: { value.wrappedValue == 1 }, set: { value.wrappedValue = $0 ? 1 : 0 }))
                .toggleStyle(.checkbox)
            if param.perWave { Spacer(minLength: 0) }
        } else {
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                   in: Double(param.range.lowerBound) ... Double(param.range.upperBound))
            Text(param.display(value.wrappedValue))
                .monospacedDigit()
                .frame(width: 52, alignment: .trailing)
            Stepper(param.label, value: value, in: param.range)
                .labelsHidden()
        }
    }
}

/// Picks what an oscillator plays: one of the bank's 32 wave sequences or a ROM wave.
struct WaveChooser: View {
    @EnvironmentObject private var model: AppModel
    @Binding var value: Int
    let bank: UInt8
    let slot: Int
    let wave: Int
    @State private var showList = false
    @State private var search = ""

    private var param: WSPatchParam { WSPatchParams.named("waveNumber") }

    /// Names of the wave sequences in the bank this oscillator points at, if loaded.
    private var sequenceNames: [String]? {
        guard let patch = model.patch(bank: bank, slot: slot),
              let ref = patch.waves.first(where: { $0.oscillator == wave }),
              let wire = WSBanks.wire(forInterior: ref.interiorBank) else { return nil }
        return model.library.banks[wire]?.waveSequences?.names
    }

    private func name(_ number: Int) -> String {
        if number < WSWaveNames.firstWaveNumber {
            let name = sequenceNames.flatMap { $0.indices.contains(number) ? $0[number] : nil }
            return "Wave Seq \(String(format: "%02d", number))" + (name.map { "  \($0)" } ?? "")
        }
        return "\(number)  \(WSWaveNames.name(number) ?? "Wave")"
    }

    var body: some View {
        Button { showList = true } label: {
            HStack {
                Text(name(value)).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
        }
        .popover(isPresented: $showList, arrowEdge: .trailing) {
            VStack(spacing: 0) {
                TextField("Search waves", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .padding(8)
                ScrollViewReader { proxy in
                    List(matches, id: \.self) { number in
                        Button { value = number; showList = false } label: {
                            HStack {
                                Text(name(number))
                                Spacer()
                                if number == value { Image(systemName: "checkmark") }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(number)
                    }
                    .onAppear { proxy.scrollTo(value, anchor: .center) }
                }
            }
            .frame(width: 300, height: 380)
        }
        Stepper("Wave", value: $value, in: param.range)
            .labelsHidden()
    }

    private var matches: [Int] {
        let all = Array(param.range)
        let query = search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? all : all.filter { name($0).localizedCaseInsensitiveContains(query) }
    }
}

// MARK: - Graphs

/// A sketch of an envelope. Segment widths follow the time settings, so it shows
/// the shape rather than real durations.
struct EnvelopeGraph: View {
    let points: [(time: Int, level: Int)]

    var body: some View {
        Canvas { context, size in
            let widths = points.dropFirst().map { CGFloat($0.time) + 12 }
            let total = max(1, widths.reduce(0, +))
            var x: CGFloat = 0
            var path = Path()
            var dots = [CGPoint]()
            for (index, point) in points.enumerated() {
                if index > 0 { x += widths[index - 1] / total * (size.width - 8) }
                let spot = CGPoint(x: 4 + x, y: 4 + (1 - CGFloat(point.level) / 99) * (size.height - 8))
                if index == 0 { path.move(to: spot) } else { path.addLine(to: spot) }
                dots.append(spot)
            }
            var fill = path
            fill.addLine(to: CGPoint(x: dots.last?.x ?? 0, y: size.height))
            fill.addLine(to: CGPoint(x: dots.first?.x ?? 0, y: size.height))
            fill.closeSubpath()
            context.fill(fill, with: .color(.accentColor.opacity(0.12)))
            context.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
            for dot in dots {
                context.fill(Path(ellipseIn: CGRect(x: dot.x - 2.5, y: dot.y - 2.5, width: 5, height: 5)), with: .color(.accentColor))
            }
        }
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.08)))
    }
}

/// The five points of the mix envelope on the vector plane. Points can be dragged.
struct MixPathView: View {
    @EnvironmentObject private var model: AppModel
    let bank: UInt8
    let slot: Int
    @State private var dragging: Int?

    private func point(_ index: Int) -> (x: Int, y: Int) {
        guard let patch = model.patch(bank: bank, slot: slot) else { return (0, 0) }
        return (patch.value(WSPatchParams.named("mixX\(index)")), patch.value(WSPatchParams.named("mixY\(index)")))
    }

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let inset: CGFloat = 14
            let scale = (side - inset * 2) / 254
            // Positive Y is drawn upwards.
            let place: (Int, Int) -> CGPoint = { x, y in
                CGPoint(x: inset + CGFloat(x + 127) * scale, y: inset + CGFloat(127 - y) * scale)
            }
            ZStack {
                Canvas { context, _ in
                    let frame = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
                    context.stroke(Path(frame), with: .color(.secondary.opacity(0.5)), lineWidth: 1)
                    var cross = Path()
                    cross.move(to: CGPoint(x: frame.midX, y: frame.minY)); cross.addLine(to: CGPoint(x: frame.midX, y: frame.maxY))
                    cross.move(to: CGPoint(x: frame.minX, y: frame.midY)); cross.addLine(to: CGPoint(x: frame.maxX, y: frame.midY))
                    context.stroke(cross, with: .color(.secondary.opacity(0.25)), lineWidth: 1)
                    // The synth keeps the mix point inside this diamond.
                    var diamond = Path()
                    diamond.move(to: CGPoint(x: frame.midX, y: frame.minY))
                    diamond.addLine(to: CGPoint(x: frame.maxX, y: frame.midY))
                    diamond.addLine(to: CGPoint(x: frame.midX, y: frame.maxY))
                    diamond.addLine(to: CGPoint(x: frame.minX, y: frame.midY))
                    diamond.closeSubpath()
                    context.stroke(diamond, with: .color(.secondary.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    var path = Path()
                    for index in 0 ... 4 {
                        let spot = place(point(index).x, point(index).y)
                        if index == 0 { path.move(to: spot) } else { path.addLine(to: spot) }
                    }
                    context.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
                }
                ForEach(0 ... 4, id: \.self) { index in
                    Text("\(index)")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.accentColor))
                        .position(place(point(index).x, point(index).y))
                }
            }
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
                    model.setPatchParam(WSPatchParams.named("mixX\(index)"), wave: 0, to: max(-127, min(127, x)), bank: bank, slot: slot)
                    model.setPatchParam(WSPatchParams.named("mixY\(index)"), wave: 0, to: max(-127, min(127, y)), bank: bank, slot: slot)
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
