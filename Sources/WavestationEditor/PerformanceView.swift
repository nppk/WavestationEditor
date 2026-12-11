import SwiftUI
import WavestationKit

/// One performance: its eight parts, where each sits on the keyboard, a mute
/// for each part and a way into the patch each part plays. The screen is laid
/// out as cards, like the patch editor: the parts, the selected part, and the
/// key and velocity zones. Every part has its own colour, used in its row, on
/// its card and for its bars in the zone pictures. Part settings are shown,
/// not edited.
struct PerformanceView: View {
    @EnvironmentObject private var model: AppModel
    let bank: UInt8
    let slot: Int
    @State private var draftName = ""
    @State private var selectedPart = 0
    /// When an M button was last clicked: two quick clicks on it are two
    /// mutes, not a double-click on the part.
    @State private var lastMuteClick = Date.distantPast

    private static let partsColor = WSParamGroup.pitch.color
    private static let keysColor = WSParamGroup.wave.color
    private static let velocityColor = WSParamGroup.ampEnvelope.color
    private static let sideWidth: CGFloat = 370

    private var list: SlotList { SlotList(bank: bank, kind: .performance) }
    private var performance: WSPerformance? {
        guard let all = model.library.banks[bank]?.performances, all.indices.contains(slot) else { return nil }
        return all[slot]
    }

    var body: some View {
        if let performance {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header(performance)
                    HStack(alignment: .top, spacing: 12) {
                        partsCard(performance)
                        partCard(performance)
                            .frame(width: Self.sideWidth)
                    }
                    HStack(alignment: .top, spacing: 12) {
                        Card(color: Self.keysColor, title: "Key Zones",
                             hint: "Where each part sits on the keyboard. Click a bar to pick its part.") {
                            IconBadge(systemName: "pianokeys", color: Self.keysColor)
                        } content: {
                            KeyZonesView(performance: performance, selectedPart: selectedPart, muted: muted,
                                         names: performance.parts.map { patchName($0) }) { selectedPart = $0 }
                                .frame(height: 216)
                        }
                        Card(color: Self.velocityColor, title: "Velocity Zones",
                             hint: "How hard a key must be played for each part to sound") {
                            IconBadge(systemName: "speedometer", color: Self.velocityColor)
                        } content: {
                            VelocityZonesView(performance: performance, selectedPart: selectedPart, muted: muted) { selectedPart = $0 }
                                .frame(height: 216)
                        }
                        .frame(width: Self.sideWidth)
                    }
                }
                .padding(14)
                .frame(maxWidth: 1500, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .softKeys(softKeys(performance))
            .onAppear {
                draftName = performance.name
                selectedPart = model.takePartCameBackFrom() ?? performance.usedParts.first?.index ?? 0
            }
            .onChange(of: performance.name) { draftName = $0 }
        }
    }

    // MARK: Soft keys

    /// The six keys under the display: step through the parts in use, mute
    /// or solo the picked one, and open its patch.
    private func softKeys(_ performance: WSPerformance) -> [SoftKey] {
        let used = performance.usedParts.map(\.index)
        let part = performance.parts[selectedPart]
        let isMuted = part.isUsed && muted.contains(selectedPart)
        let name = patchName(part)
        func move(_ offset: Int) {
            let used = self.performance?.usedParts.map(\.index) ?? []
            guard !used.isEmpty else { return }
            guard let at = used.firstIndex(of: selectedPart) else { selectedPart = used[0]; return }
            selectedPart = used[(at + offset + used.count) % used.count]
        }
        return [
            SoftKey(label: "PART -", enabled: used.count > 1) { move(-1) },
            SoftKey(label: "PART +", detail: "Part \(selectedPart + 1)", enabled: used.count > 1) { move(1) },
            SoftKey(label: "MUTE", detail: isMuted ? "muted" : "", lit: isMuted, enabled: part.isUsed) {
                model.toggleMute(part: selectedPart, bank: bank, slot: slot)
            },
            SoftKey(label: "SOLO", enabled: part.isUsed) { model.soloPart(selectedPart, bank: bank, slot: slot) },
            SoftKey(label: "ALL ON", enabled: !muted.isEmpty) { model.unmuteAll(bank: bank, slot: slot) },
            SoftKey(label: "PATCH", detail: name ?? "", enabled: name != nil) {
                if let part = self.performance?.parts[selectedPart] {
                    model.openPatch(of: part, from: SlotRef(list: list, slot: slot))
                }
            },
        ]
    }

    // MARK: Header

    private func header(_ performance: WSPerformance) -> some View {
        HStack(alignment: .center, spacing: 10) {
            BankTag(wire: bank)
            Text("performance \(String(format: "%02d", slot))")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Name", text: $draftName)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .frame(minWidth: 140, maxWidth: 260)
                .onSubmit {
                    model.rename(list, slot: slot, to: draftName)
                    draftName = self.performance?.name ?? draftName
                }
                .help("15 characters at most. Press Return to rename.")
            let count = performance.usedParts.count
            fact(count == 0 ? "no parts in use" : "\(count) part\(count == 1 ? "" : "s") in use", "square.stack.3d.up", Self.partsColor)
            // The parts in use, as dots in their colours.
            HStack(spacing: 4) {
                ForEach(performance.parts, id: \.index) { part in
                    Circle()
                        .fill(part.isUsed ? Theme.partColor(part.index).opacity(muted.contains(part.index) ? 0.3 : 1) : Color.primary.opacity(0.1))
                        .frame(width: 9, height: 9)
                }
            }
            .accessibilityHidden(true)
            Spacer()
        }
    }

    private func fact(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.15)))
            .fixedSize()
    }

    // MARK: Parts

    private var muted: Set<Int> {
        model.mutedParts[AppModel.PatchSlot(bank: bank, slot: slot)] ?? []
    }

    /// What the mutes do at the moment, at the top right of the parts card.
    @ViewBuilder private func muteSummary(_ performance: WSPerformance) -> some View {
        let count = muted.filter { performance.parts[$0].isUsed }.count
        if count > 0 {
            let heard = model.mutesHeard(bank: bank, slot: slot)
            HStack(spacing: 8) {
                Label(heard ? "\(count) part\(count == 1 ? "" : "s") muted on the synth"
                    : "\(count) muted — heard on the synth once Live is on",
                    systemImage: "speaker.slash.fill")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill((heard ? Color.orange : Color.secondary).opacity(0.18)))
                    .foregroundStyle(heard ? Color.orange : Color.secondary)
                Button("Unmute All") { model.unmuteAll(bank: bank, slot: slot) }
                    .controlSize(.small)
            }
        }
    }

    private enum Column {
        static let part: CGFloat = 24
        static let mute: CGFloat = 24
        static let bank: CGFloat = 54
        static let number: CGFloat = 22
        static let waves: CGFloat = 66
        static let level: CGFloat = 104
        static let transpose: CGFloat = 54
        static let keys: CGFloat = 150
        static let button: CGFloat = 82
    }

    private func partsCard(_ performance: WSPerformance) -> some View {
        Card(color: Self.partsColor, title: "Parts",
             hint: "M mutes a part, Option-click M to hear it alone. Double-click a part to open its patch.") {
            IconBadge(systemName: "square.stack.3d.up.fill", color: Self.partsColor)
        } accessory: {
            muteSummary(performance)
        } content: {
            VStack(spacing: 3) {
                HStack(spacing: 8) {
                    Text("Part").frame(width: Column.part + 8 + Column.mute, alignment: .leading)
                    Text("Patch").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Waves").frame(width: Column.waves, alignment: .leading)
                    Text("Level").frame(width: Column.level, alignment: .leading)
                    Text("Transpose").frame(width: Column.transpose, alignment: .leading)
                    Text("Keys").frame(width: Column.keys, alignment: .leading)
                    Spacer().frame(width: Column.button)
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                ForEach(performance.parts, id: \.index) { part in
                    partRow(part, performance)
                }
            }
        }
    }

    private func partRow(_ part: WSPart, _ performance: WSPerformance) -> some View {
        let chosen = part.index == selectedPart
        let isMuted = part.isUsed && muted.contains(part.index)
        let color = Theme.partColor(part.index)
        let name = patchName(part)
        return HStack(spacing: 8) {
            Text("\(part.index + 1)")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(part.isUsed ? Color.white : Color.secondary)
                .frame(width: Column.part, height: 22)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(part.isUsed ? color.opacity(isMuted ? 0.35 : 1) : Color.primary.opacity(0.07)))
            if part.isUsed {
                MuteButton(muted: isMuted) { solo in
                    lastMuteClick = Date()
                    selectedPart = part.index
                    if solo {
                        model.soloPart(part.index, bank: bank, slot: slot)
                    } else {
                        model.toggleMute(part: part.index, bank: bank, slot: slot)
                    }
                }
                .frame(width: Column.mute, alignment: .leading)
                Group {
                    HStack(spacing: 6) {
                        BankTag(interior: part.interiorBank).frame(width: Column.bank, alignment: .leading)
                        Text(String(format: "%02d", part.patch))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: Column.number, alignment: .trailing)
                        Text(name ?? "not loaded")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(name == nil ? Color.secondary : Color.primary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    waveDots(part).frame(width: Column.waves, alignment: .leading)
                    MeterBar(value: performance.partLevel(part.index), range: 0 ... 99, color: color,
                             text: "\(performance.partLevel(part.index))")
                        .frame(width: Column.level)
                    Text(transposeText(performance.partTranspose(part.index)))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(performance.partTranspose(part.index) == 0 ? Color.secondary : Color.primary)
                        .frame(width: Column.transpose, alignment: .leading)
                    RangeBar(low: performance.partKeyZone(part.index).low, high: performance.partKeyZone(part.index).high,
                             range: 0 ... 127, color: color, text: keys(performance.partKeyZone(part.index)))
                        .frame(width: Column.keys)
                }
                .opacity(isMuted ? 0.4 : 1)
                Button("Edit Patch") { model.openPatch(of: part, from: SlotRef(list: list, slot: slot)) }
                    .controlSize(.small)
                    .disabled(name == nil)
                    .frame(width: Column.button, alignment: .trailing)
            } else {
                Text("not in use")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 7)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 7).fill(chosen ? color.opacity(0.2) : Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(chosen ? color.opacity(0.8) : Color.clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { selectedPart = part.index }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            guard part.isUsed, Date().timeIntervalSince(lastMuteClick) > 0.6 else { return }
            model.openPatch(of: part, from: SlotRef(list: list, slot: slot))
        })
        .help(part.isUsed ? "Double-click to edit this part's patch" : "")
    }

    /// The waves a part's patch uses, as dots with their letters.
    @ViewBuilder private func waveDots(_ part: WSPart) -> some View {
        if let patch = patch(part) {
            HStack(spacing: 3) {
                ForEach(patch.activeWaves, id: \.self) { wave in
                    Text(WSPatchParams.waveLetters[wave])
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: 14, height: 14)
                        .background(Circle().fill(Theme.waveColor(wave)))
                }
            }
            .help("This patch plays \(patch.activeWaves.count) wave\(patch.activeWaves.count == 1 ? "" : "s")")
        }
    }

    // MARK: The selected part

    private func partCard(_ performance: WSPerformance) -> some View {
        let part = performance.parts[selectedPart]
        let color = part.isUsed ? Theme.partColor(selectedPart) : Color.secondary
        return Card(color: color, title: "Part \(selectedPart + 1)",
                    hint: part.isUsed ? "Shown as stored. Changing part settings here is not available yet." : "This part is not in use.") {
            IconBadge(text: "\(selectedPart + 1)", color: color)
        } content: {
            if part.isUsed {
                partSettings(part, performance, color)
            } else {
                Text("Pick a part that is in use to see its patch and settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder private func partSettings(_ part: WSPart, _ performance: WSPerformance, _ color: Color) -> some View {
        let index = part.index
        let isMuted = muted.contains(index)
        let keyZone = performance.partKeyZone(index)
        let velocity = performance.partVelocityZone(index)
        let transpose = performance.partTranspose(index)
        let detune = performance.partDetune(index)
        let delay = performance.partDelay(index)
        PartPatchDisplay(part: part, color: color)
        VStack(alignment: .leading, spacing: 5) {
            row("Level") {
                MeterBar(value: performance.partLevel(index), range: 0 ... 99, color: color,
                         text: "\(performance.partLevel(index))" + (isMuted ? "  muted" : ""))
            }
            row("Transpose") {
                MeterBar(value: transpose, range: -max(24, abs(transpose)) ... max(24, abs(transpose)), color: color,
                         text: transposeText(transpose) + (abs(transpose) == 1 ? " semitone" : " semitones"))
            }
            row("Detune") {
                MeterBar(value: detune, range: -max(50, abs(detune)) ... max(50, abs(detune)), color: color,
                         text: signed(detune) + (abs(detune) == 1 ? " cent" : " cents"))
            }
            row("Keys") {
                RangeBar(low: keyZone.low, high: keyZone.high, range: 0 ... 127, color: color, text: keys(keyZone))
            }
            row("Velocity") {
                RangeBar(low: velocity.low, high: velocity.high, range: 1 ... 127, color: color,
                         text: "\(velocity.low) – \(velocity.high)")
            }
            row("Delay") { chip(delay == 0 ? "none" : "\(delay) ms", lit: delay != 0, color) }
            row("Voices") { chip(voices(performance.partKeyAssign(index)), lit: performance.partKeyAssign(index) != .polyphonic, color) }
        }
        HStack(spacing: 8) {
            Button {
                model.openPatch(of: part, from: SlotRef(list: list, slot: slot))
            } label: {
                Label("Edit Patch", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(.borderedProminent)
            .tint(color)
            .disabled(patchName(part) == nil)
            Button(isMuted ? "Unmute" : "Mute") { model.toggleMute(part: index, bank: bank, slot: slot) }
            Button("Solo") { model.soloPart(index, bank: bank, slot: slot) }
                .help("Mutes every other part")
            Spacer(minLength: 0)
        }
        .controlSize(.small)
        .padding(.top, 2)
    }

    private func row(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    private func chip(_ text: String, lit: Bool, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background(RoundedRectangle(cornerRadius: 5).fill(lit ? color.opacity(0.3) : Color.primary.opacity(0.08)))
    }

    private func voices(_ mode: WSPerformance.KeyAssign) -> String {
        switch mode {
        case .polyphonic: return "Polyphonic"
        case .unisonRetrigger: return "Unison, re-trigger"
        case .unisonLegato: return "Unison, legato"
        case .unknown: return "—"
        }
    }

    private func signed(_ value: Int) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }

    private func transposeText(_ value: Int) -> String {
        value == 0 ? "0" : signed(value)
    }

    private func keys(_ zone: (low: Int, high: Int)) -> String {
        "\(Theme.noteName(zone.low)) – \(Theme.noteName(zone.high))"
    }

    private func patch(_ part: WSPart) -> WSPatch? {
        guard part.isUsed, let wire = WSBanks.wire(forInterior: part.interiorBank) else { return nil }
        return model.patch(bank: wire, slot: part.patch)
    }

    private func patchName(_ part: WSPart) -> String? {
        patch(part)?.name
    }
}

// MARK: - The patch a part plays

/// The patch of a part on a dark panel: its name and what each of its waves
/// plays, with a picture of the wave or the steps of the wave sequence.
private struct PartPatchDisplay: View {
    @EnvironmentObject private var model: AppModel
    let part: WSPart
    let color: Color

    var body: some View {
        let wire = WSBanks.wire(forInterior: part.interiorBank)
        let patch = wire.flatMap { model.patch(bank: $0, slot: part.patch) }
        let waves = patch?.activeWaves ?? []
        GraphPanel(color: color, height: 58 + CGFloat(max(1, waves.count)) * 20) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("PATCH \(String(format: "%02d", part.patch))")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.5))
                    Text(WSBanks.name(interior: part.interiorBank))
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.color(interior: part.interiorBank))
                    Spacer(minLength: 0)
                }
                Text(patch?.name ?? "not loaded")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(patch == nil ? Color.white.opacity(0.5) : color)
                    .lineLimit(1)
                if let wire, patch != nil {
                    ForEach(waves, id: \.self) { wave in
                        waveLine(PatchTarget(bank: wire, slot: part.patch, wave: wave))
                    }
                } else {
                    Text("This bank's patches are not in the library yet.")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                }
                Spacer(minLength: 0)
            }
            .padding(8)
        }
    }

    private func waveLine(_ target: PatchTarget) -> some View {
        let number = model.value("waveNumber", target)
        let isSequence = number < WSWaveNames.firstWaveNumber
        let waveColor = Theme.waveColor(target.wave)
        return HStack(spacing: 6) {
            Text(WSPatchParams.waveLetters[target.wave])
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: 14, height: 14)
                .background(Circle().fill(waveColor))
            Text(model.waveTitle(target))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .frame(width: 104, alignment: .leading)
            if isSequence {
                if let bank = model.waveSequenceBank(target), let sequence = model.waveSequence(bank: bank, slot: number) {
                    SequenceStrip(sequence: sequence)
                        .frame(height: 13)
                        .help("A wave sequence: wider steps are longer, taller ones louder")
                } else {
                    Text("wave sequence").font(.system(size: 9)).foregroundStyle(.white.opacity(0.4))
                    Spacer(minLength: 0)
                }
            } else {
                WaveSignature(number: number, level: 99, color: waveColor, cycles: 4, plain: true)
                    .frame(height: 13)
            }
        }
        .frame(height: 17)
    }
}

// MARK: - Mute

/// The M button of a part. A click mutes or unmutes it; an Option-click
/// leaves it playing alone.
struct MuteButton: View {
    let muted: Bool
    /// Called with true for an Option-click.
    let action: (_ solo: Bool) -> Void

    var body: some View {
        Button {
            action(NSEvent.modifierFlags.contains(.option))
        } label: {
            Text("M")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(muted ? Color.black : Color.secondary)
                .frame(width: 22, height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(muted ? Color.orange : Color.primary.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(muted ? 0 : 0.18), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(muted ? "Unmute part" : "Mute part")
        .help(muted
            ? "Unmute this part. Option-click to hear it alone."
            : "Mute this part. Option-click to hear it alone.")
    }
}

// MARK: - Bars that only show

/// A value shown as a filled bar with its number on it, in the look of the
/// bars of the patch editor. It is not for dragging.
struct MeterBar: View {
    let value: Int
    let range: ClosedRange<Int>
    let color: Color
    let text: String

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let span = CGFloat(max(1, range.upperBound - range.lowerBound))
            let clamped = max(range.lowerBound, min(range.upperBound, value))
            let at = CGFloat(clamped - range.lowerBound) / span * width
            let zero = range.lowerBound < 0 ? CGFloat(0 - range.lowerBound) / span * width : 0
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.primary.opacity(0.08))
                Rectangle()
                    .fill(color.opacity(0.55))
                    .frame(width: max(0, abs(at - zero)))
                    .offset(x: min(at, zero))
                if range.lowerBound < 0 {
                    Rectangle().fill(Color.primary.opacity(0.3)).frame(width: 1).offset(x: zero)
                }
                Text(text)
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .frame(height: 18)
        .frame(minWidth: 44)
        .accessibilityElement()
        .accessibilityLabel(text)
    }
}

/// A span from a low to a high value shown as a filled stretch of a bar, with
/// the span written on it.
struct RangeBar: View {
    let low: Int
    let high: Int
    let range: ClosedRange<Int>
    let color: Color
    let text: String

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let count = CGFloat(max(1, range.upperBound - range.lowerBound + 1))
            let from = CGFloat(max(range.lowerBound, min(range.upperBound, low)) - range.lowerBound) / count * width
            let to = CGFloat(max(range.lowerBound, min(range.upperBound, high)) - range.lowerBound + 1) / count * width
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.primary.opacity(0.08))
                if high >= low {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(color.opacity(0.55))
                        .frame(width: max(3, to - from))
                        .offset(x: from)
                }
                Text(text)
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .frame(height: 18)
        .frame(minWidth: 44)
        .accessibilityElement()
        .accessibilityLabel(text)
    }
}

// MARK: - Zones

/// Where each part sits on the keyboard: one bar per part over 128 keys, on a
/// dark panel with a keyboard along the bottom. The selected part glows and
/// its keys are tinted on the keyboard. A click on a row picks its part.
struct KeyZonesView: View {
    let performance: WSPerformance
    let selectedPart: Int
    var muted: Set<Int> = []
    /// The name of each part's patch, written on its bar where it fits.
    var names: [String?] = []
    var select: (Int) -> Void = { _ in }

    private static let left: CGFloat = 26
    private static let right: CGFloat = 10
    private static let top: CGFloat = 8
    private static let keyboardHeight: CGFloat = 24
    private static let labelHeight: CGFloat = 16

    private static func rowHeight(_ size: CGSize) -> CGFloat {
        (size.height - top - keyboardHeight - labelHeight - 8) / 8
    }

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                draw(&context, size)
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                let row = Int((tap.location.y - Self.top) / max(1, Self.rowHeight(proxy.size)))
                if (0 ..< 8).contains(row), tap.location.y >= Self.top { select(row) }
            })
        }
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(WSParamGroup.wave.color.opacity(0.4), lineWidth: 1))
        .accessibilityLabel("Key zones")
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        let left = Self.left
        let width: CGFloat = size.width - left - Self.right
        let rowHeight: CGFloat = Self.rowHeight(size)
        let keyWidth: CGFloat = width / 128

        // Faint lines at every C.
        var octaves = Path()
        for note in stride(from: 0, to: 128, by: 12) {
            let x = left + CGFloat(note) * keyWidth
            octaves.move(to: CGPoint(x: x, y: Self.top))
            octaves.addLine(to: CGPoint(x: x, y: Self.top + rowHeight * 8))
        }
        context.stroke(octaves, with: .color(.white.opacity(0.07)), lineWidth: 1)

        for part in performance.parts {
            let y: CGFloat = Self.top + CGFloat(part.index) * rowHeight
            let chosen = part.index == selectedPart
            let isMuted = muted.contains(part.index)
            let color: Color = Theme.partColor(part.index)
            if chosen {
                context.fill(Path(roundedRect: CGRect(x: 3, y: y, width: size.width - 6, height: rowHeight), cornerRadius: 4),
                             with: .color(.white.opacity(0.07)))
            }
            context.draw(
                Text("\(part.index + 1)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundColor(part.isUsed ? color.opacity(isMuted ? 0.45 : 1) : .white.opacity(0.25)),
                at: CGPoint(x: 13, y: y + rowHeight / 2))
            let track = CGRect(x: left, y: y + rowHeight / 2 - 0.5, width: width, height: 1)
            context.fill(Path(track), with: .color(.white.opacity(0.08)))
            guard part.isUsed else { continue }
            let zone = performance.partKeyZone(part.index)
            guard zone.high >= zone.low else { continue }
            let bar = CGRect(
                x: left + CGFloat(zone.low) * keyWidth, y: y + 3,
                width: max(3, CGFloat(zone.high - zone.low + 1) * keyWidth), height: max(3, rowHeight - 6))
            let shape = Path(roundedRect: bar, cornerRadius: 4)
            let strength: Double = isMuted ? 0.25 : (chosen ? 1 : 0.8)
            if chosen, !isMuted {
                var halo = context
                halo.addFilter(.shadow(color: color, radius: 6))
                halo.fill(shape, with: .color(color))
            }
            context.fill(shape, with: .linearGradient(
                Gradient(colors: [color.opacity(strength), color.opacity(strength * 0.6)]),
                startPoint: CGPoint(x: bar.minX, y: bar.minY), endPoint: CGPoint(x: bar.minX, y: bar.maxY)))
            if chosen {
                context.stroke(shape, with: .color(.white.opacity(0.9)), lineWidth: 1.2)
            }
            let name: String = (names.indices.contains(part.index) ? names[part.index] : nil) ?? ""
            let label: String = isMuted ? "muted" : name
            if bar.width > 72, rowHeight >= 15, !label.isEmpty {
                context.draw(
                    Text(label)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.white.opacity(isMuted ? 0.6 : 0.95)),
                    at: CGPoint(x: bar.minX + 6, y: bar.midY), anchor: .leading)
            }
        }

        drawKeyboard(&context, size, left: left, keyWidth: keyWidth, top: Self.top + rowHeight * 8 + 8)
    }

    /// A strip of keys with the Cs named; the selected part's keys are tinted.
    private func drawKeyboard(_ context: inout GraphicsContext, _ size: CGSize, left: CGFloat, keyWidth: CGFloat, top: CGFloat) {
        let height = Self.keyboardHeight
        let board = CGRect(x: left, y: top, width: keyWidth * 128, height: height)
        context.fill(Path(roundedRect: board, cornerRadius: 3), with: .color(.white.opacity(0.92)))
        if performance.parts.indices.contains(selectedPart), performance.parts[selectedPart].isUsed {
            let zone = performance.partKeyZone(selectedPart)
            if zone.high >= zone.low {
                let tint = CGRect(x: left + CGFloat(zone.low) * keyWidth, y: top,
                                  width: CGFloat(zone.high - zone.low + 1) * keyWidth, height: height)
                context.fill(Path(roundedRect: tint, cornerRadius: 3), with: .color(Theme.partColor(selectedPart).opacity(0.55)))
            }
        }
        for note in 0 ..< 128 {
            let x = left + CGFloat(note) * keyWidth
            if [1, 3, 6, 8, 10].contains(note % 12) {
                context.fill(Path(CGRect(x: x, y: top, width: keyWidth, height: height * 0.6)), with: .color(.black.opacity(0.85)))
            } else if [0, 5].contains(note % 12), note > 0 {
                // The line between B and C, and between E and F.
                context.fill(Path(CGRect(x: x, y: top, width: 0.5, height: height)), with: .color(.black.opacity(0.35)))
            }
            if note % 12 == 0 {
                context.caption(Theme.noteName(note), at: CGPoint(x: x + 1, y: top + height + Self.labelHeight / 2), anchor: .leading, opacity: 0.6)
            }
        }
    }
}

/// The velocity range each part answers to: one column per part, 1 to 127,
/// on a dark panel. A click on a column picks its part.
struct VelocityZonesView: View {
    let performance: WSPerformance
    let selectedPart: Int
    var muted: Set<Int> = []
    var select: (Int) -> Void = { _ in }

    private static let left: CGFloat = 8
    private static let right: CGFloat = 30
    private static let top: CGFloat = 8
    private static let labelHeight: CGFloat = 20

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                draw(&context, size)
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                let columnWidth = (proxy.size.width - Self.left - Self.right) / 8
                let column = Int((tap.location.x - Self.left) / max(1, columnWidth))
                if (0 ..< 8).contains(column), tap.location.x >= Self.left { select(column) }
            })
        }
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(WSParamGroup.ampEnvelope.color.opacity(0.4), lineWidth: 1))
        .accessibilityLabel("Velocity zones")
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        let height: CGFloat = size.height - Self.top - Self.labelHeight
        let columnWidth: CGFloat = (size.width - Self.left - Self.right) / 8
        let bottom: CGFloat = Self.top + height

        // Soft, medium and hard, as lines across.
        for (value, name) in [(127, "127"), (64, "64"), (1, "1")] {
            let y: CGFloat = Self.top + height * (1 - CGFloat(value) / 127)
            context.fill(Path(CGRect(x: Self.left, y: min(bottom - 1, y), width: columnWidth * 8, height: 1)), with: .color(.white.opacity(0.08)))
            context.caption(name, at: CGPoint(x: size.width - Self.right + 6, y: max(Self.top + 5, min(bottom - 5, y))), anchor: .leading, opacity: 0.6)
        }

        for part in performance.parts {
            let x: CGFloat = Self.left + CGFloat(part.index) * columnWidth
            let chosen = part.index == selectedPart
            let isMuted = muted.contains(part.index)
            let color: Color = Theme.partColor(part.index)
            if chosen {
                context.fill(Path(roundedRect: CGRect(x: x + 1, y: 3, width: columnWidth - 2, height: size.height - 6), cornerRadius: 4),
                             with: .color(.white.opacity(0.07)))
            }
            context.draw(
                Text("\(part.index + 1)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundColor(part.isUsed ? color.opacity(isMuted ? 0.45 : 1) : .white.opacity(0.25)),
                at: CGPoint(x: x + columnWidth / 2, y: bottom + Self.labelHeight / 2))
            let track = CGRect(x: x + columnWidth / 2 - 0.5, y: Self.top, width: 1, height: height)
            context.fill(Path(track), with: .color(.white.opacity(0.08)))
            guard part.isUsed else { continue }
            let zone = performance.partVelocityZone(part.index)
            guard zone.high >= zone.low else { continue }
            let high: CGFloat = Self.top + height * (1 - CGFloat(zone.high) / 127)
            let low: CGFloat = Self.top + height * (1 - CGFloat(max(0, zone.low - 1)) / 127)
            let bar = CGRect(x: x + 5, y: high, width: max(3, columnWidth - 10), height: max(3, low - high))
            let shape = Path(roundedRect: bar, cornerRadius: 4)
            let strength: Double = isMuted ? 0.25 : (chosen ? 1 : 0.8)
            if chosen, !isMuted {
                var halo = context
                halo.addFilter(.shadow(color: color, radius: 6))
                halo.fill(shape, with: .color(color))
            }
            context.fill(shape, with: .linearGradient(
                Gradient(colors: [color.opacity(strength), color.opacity(strength * 0.6)]),
                startPoint: CGPoint(x: bar.minX, y: bar.minY), endPoint: CGPoint(x: bar.minX, y: bar.maxY)))
            if chosen {
                context.stroke(shape, with: .color(.white.opacity(0.9)), lineWidth: 1.2)
            }
        }
    }
}
