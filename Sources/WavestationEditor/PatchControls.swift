import SwiftUI
import WavestationKit

// The controls of the patch editor: a bar that is dragged to set a number, the
// rows built from it, and the chooser for an oscillator's wave.

/// Which patch, and which of its oscillators, a control edits.
struct PatchTarget: Hashable {
    let bank: UInt8
    let slot: Int
    var wave = 0
}

extension AppModel {
    func value(_ id: String, _ target: PatchTarget) -> Int {
        value(WSPatchParams.named(id), target)
    }

    func value(_ param: WSPatchParam, _ target: PatchTarget) -> Int {
        patch(bank: target.bank, slot: target.slot)?.value(param, wave: target.wave) ?? param.range.lowerBound
    }

    func set(_ id: String, _ target: PatchTarget, to value: Int) {
        setPatchParam(WSPatchParams.named(id), wave: target.wave, to: value, bank: target.bank, slot: target.slot)
    }

    func binding(_ param: WSPatchParam, _ target: PatchTarget) -> Binding<Int> {
        Binding(
            get: { self.value(param, target) },
            set: { self.setPatchParam(param, wave: target.wave, to: $0, bank: target.bank, slot: target.slot) })
    }
}

// MARK: - Bar slider

/// A number set on a thin track with a round cap, its value written beside
/// it. Click or drag to set it; hold Option while dragging for fine steps.
/// Settings that go both ways fill from the middle.
struct BarSlider: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let color: Color
    let text: String
    var label = ""
    /// Called when a click or drag on the bar is over.
    var onEnded: (() -> Void)?

    @State private var fineFrom: Int?

    private var bipolar: Bool { range.lowerBound < 0 }
    private static let cap: CGFloat = 12

    var body: some View {
        HStack(spacing: 8) {
            GeometryReader { proxy in
                let travel = max(1, proxy.size.width - Self.cap)
                let span = CGFloat(max(1, range.upperBound - range.lowerBound))
                let at = Self.cap / 2 + CGFloat(value - range.lowerBound) / span * travel
                let zero = bipolar ? Self.cap / 2 + CGFloat(0 - range.lowerBound) / span * travel : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line).frame(height: 4)
                    Capsule()
                        .fill(color)
                        .frame(width: max(0, abs(at - zero)), height: 4)
                        .offset(x: min(at, zero))
                        .shadow(color: color.opacity(0.55), radius: 3)
                    if bipolar {
                        Rectangle().fill(Theme.silkDim).frame(width: 1, height: 10).offset(x: zero)
                    }
                    Circle()
                        .fill(Color(hex: 0xF2F3F5))
                        .frame(width: Self.cap, height: Self.cap)
                        .shadow(color: .black.opacity(0.7), radius: 1.5, y: 1)
                        .offset(x: at - Self.cap / 2)
                }
                .frame(height: proxy.size.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if NSEvent.modifierFlags.contains(.option) {
                            // Fine: four points of travel per step, from where the cap was.
                            if fineFrom == nil { fineFrom = value }
                            set((fineFrom ?? value) + Int((drag.translation.width / 4).rounded()))
                        } else {
                            fineFrom = nil
                            set(range.lowerBound + Int(((drag.location.x - Self.cap / 2) / travel * span).rounded()))
                        }
                    }
                    .onEnded { _ in
                        fineFrom = nil
                        onEnded?()
                    })
            }
            .frame(height: 18)
            .frame(minWidth: 40)
            // A row that shows its number in a field of its own passes no text.
            if !text.isEmpty {
                Text(text)
                    .font(Theme.number(11.5))
                    .foregroundStyle(Theme.silk)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 36, alignment: .trailing)
            }
        }
        .help("Drag to change. Hold Option for fine steps.")
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(text)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(value + 1)
            case .decrement: set(value - 1)
            @unknown default: break
            }
        }
    }

    private func set(_ new: Int) {
        let clamped = max(range.lowerBound, min(range.upperBound, new))
        if clamped != value { value = clamped }
    }
}

// MARK: - Rows

/// One parameter with its name in front.
struct ParamRow: View {
    static let labelWidth: CGFloat = 104
    let param: WSPatchParam
    let target: PatchTarget
    var label: String?
    var labelWidth = ParamRow.labelWidth

    var body: some View {
        HStack(spacing: 6) {
            Text(label ?? param.label)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.silkDim)
                .frame(width: labelWidth, alignment: .leading)
                .lineLimit(1)
            ParamControl(param: param, target: target)
        }
        .controlSize(.small)
    }
}

/// The control for a parameter, without its name.
struct ParamControl: View {
    @EnvironmentObject private var model: AppModel
    let param: WSPatchParam
    let target: PatchTarget
    /// Bars take their section's colour unless told otherwise.
    var color: Color?
    var stepper = true

    private var value: Binding<Int> { model.binding(param, target) }

    var body: some View {
        if param.id == "waveNumber" {
            WaveChooser(value: value, target: target)
        } else if param.id == "waveBank" {
            // The bank only matters while the oscillator plays a wave sequence.
            let known = WSPatchParams.waveBankNames.count - 1
            Picker(param.label, selection: value) {
                ForEach(0 ..< (value.wrappedValue >= known ? known + 1 : known), id: \.self) {
                    Text(WSPatchParams.waveBankNames[$0]).tag($0)
                }
            }
            .labelsHidden()
            .disabled(model.value("waveNumber", target) >= WSWaveNames.firstWaveNumber)
        } else if let options = param.options {
            Picker(param.label, selection: value) {
                ForEach(Array(options.enumerated()), id: \.offset) { index, name in
                    Text(name).tag(param.range.lowerBound + index)
                }
            }
            .labelsHidden()
        } else if param.isToggle {
            Toggle(param.label, isOn: Binding(get: { value.wrappedValue == 1 }, set: { value.wrappedValue = $0 ? 1 : 0 }))
                .toggleStyle(.switch)
                .tint(color ?? param.group.color)
                .labelsHidden()
            Spacer(minLength: 0)
        } else {
            BarSlider(value: value, range: param.range, color: color ?? param.group.color,
                      text: param.display(value.wrappedValue), label: param.label)
            if stepper {
                Stepper(param.label, value: value, in: param.range)
                    .labelsHidden()
            }
        }
    }
}

/// A modulation slot: what moves the setting, and by how much either way.
struct ModSlotRow: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    let source: WSPatchParam
    let amount: WSPatchParam
    let target: PatchTarget

    /// Short names for the chip; the menu lists the full ones.
    static let short = ["Lin Keyboard", "Ctr Keyboard", "Lin Velocity", "Exp Velocity", "LFO 1", "LFO 2", "Envelope 1",
                        "Aftertouch", "AT + Wheel", "Mod Wheel", "MIDI 1", "MIDI 2", "Mod Pedal"]
    static let icons = ["pianokeys", "pianokeys", "hand.tap", "hand.tap", "waveform.path", "waveform.path",
                        "point.topleft.down.curvedto.point.bottomright.up", "hand.point.down", "hand.point.down",
                        "dial.low", "cable.connector", "cable.connector", "shoe"]

    var body: some View {
        let chosen = model.value(source, target)
        let active = model.value(amount, target) != 0
        let color = source.group.color
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .leading)
                .lineLimit(1)
            Menu {
                ForEach(Array(WSPatchParams.sources.enumerated()), id: \.offset) { index, name in
                    Button {
                        model.setPatchParam(source, wave: target.wave, to: index, bank: target.bank, slot: target.slot)
                    } label: {
                        if index == chosen { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            } label: {
                Label(Self.short.indices.contains(chosen) ? Self.short[chosen] : "Source \(chosen)",
                      systemImage: Self.icons.indices.contains(chosen) ? Self.icons[chosen] : "questionmark")
                    .font(.system(size: 11, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(width: 112, alignment: .leading)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5).fill((active ? color : Color.secondary).opacity(0.16)))
            .help("\(source.label): \(source.display(chosen)). It does nothing while the amount is 0.")
            .accessibilityLabel(source.label)
            ParamControl(param: amount, target: target)
        }
        .controlSize(.small)
    }
}

// MARK: - Wave chooser

/// Picks what an oscillator plays: one of the bank's 32 wave sequences or a ROM wave.
struct WaveChooser: View {
    @EnvironmentObject private var model: AppModel
    @Binding var value: Int
    let target: PatchTarget
    @State private var showList = false
    @State private var search = ""

    private var param: WSPatchParam { WSPatchParams.named("waveNumber") }

    var body: some View {
        Button { showList = true } label: {
            HStack {
                Text(model.waveName(value, target)).lineLimit(1)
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
                                Text(model.waveName(number, target))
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
        return query.isEmpty ? all : all.filter { model.waveName($0, target).localizedCaseInsensitiveContains(query) }
    }
}

extension AppModel {
    /// The wire bank an oscillator takes its wave sequences from.
    func waveSequenceBank(_ target: PatchTarget) -> UInt8? {
        guard let patch = patch(bank: target.bank, slot: target.slot),
              let ref = patch.waves.first(where: { $0.oscillator == target.wave }) else { return nil }
        return WSBanks.wire(forInterior: ref.interiorBank)
    }

    /// A wave number as the chooser lists it: "Wave Seq 03  Name" or "57  Soft EP".
    func waveName(_ number: Int, _ target: PatchTarget) -> String {
        if number < WSWaveNames.firstWaveNumber {
            let names = waveSequenceBank(target).flatMap { library.banks[$0]?.waveSequences?.names }
            let name = names.flatMap { $0.indices.contains(number) ? $0[number] : nil }
            return "Wave Seq \(String(format: "%02d", number))" + (name.map { "  \($0)" } ?? "")
        }
        return "\(number)  \(WSWaveNames.name(number) ?? "Wave")"
    }

    /// Just the name of what an oscillator plays, for tabs and displays.
    func waveTitle(_ target: PatchTarget) -> String {
        let number = value("waveNumber", target)
        if number < WSWaveNames.firstWaveNumber {
            let names = waveSequenceBank(target).flatMap { library.banks[$0]?.waveSequences?.names }
            let name = names.flatMap { $0.indices.contains(number) ? $0[number] : nil } ?? ""
            return name.trimmingCharacters(in: .whitespaces).isEmpty ? "Wave Seq \(String(format: "%02d", number))" : name
        }
        return WSWaveNames.name(number) ?? "Wave \(number)"
    }
}
