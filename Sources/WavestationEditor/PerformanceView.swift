import SwiftUI
import WavestationKit

/// One performance: its eight parts, where each sits on the keyboard, a mute
/// for each part and a way into the patch each part plays. Part settings are
/// shown, not edited.
struct PerformanceView: View {
    @EnvironmentObject private var model: AppModel
    let bank: UInt8
    let slot: Int
    @State private var draftName = ""
    @State private var selectedPart = 0
    /// When an M button was last clicked: two quick clicks on it are two
    /// mutes, not a double-click on the part.
    @State private var lastMuteClick = Date.distantPast

    private var list: SlotList { SlotList(bank: bank, kind: .performance) }
    private var performance: WSPerformance? {
        guard let all = model.library.banks[bank]?.performances, all.indices.contains(slot) else { return nil }
        return all[slot]
    }

    var body: some View {
        if let performance {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header(performance)
                    HStack(alignment: .top, spacing: 14) {
                        GroupBox {
                            partsTable(performance)
                        } label: {
                            HStack(spacing: 10) {
                                Text("Parts")
                                Spacer()
                                muteSummary(performance)
                            }
                            .frame(height: 20)
                        }
                        GroupBox("Part \(selectedPart + 1)") { partDetails(performance) }
                            .frame(width: 280)
                    }
                    HStack(alignment: .top, spacing: 14) {
                        GroupBox("Key Zones") {
                            KeyZonesView(performance: performance, selectedPart: selectedPart, muted: muted)
                                .frame(height: 150)
                                .padding(4)
                        }
                        GroupBox("Velocity Zones") {
                            VelocityZonesView(performance: performance, selectedPart: selectedPart, muted: muted)
                                .frame(height: 150)
                                .padding(4)
                        }
                        .frame(width: 280)
                    }
                    Text("M mutes a part; Option-click M to hear a part alone. Double-click a part to edit its patch. Part settings are shown as stored; changing them here is not available yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: 1300, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                draftName = performance.name
                selectedPart = model.takePartCameBackFrom() ?? performance.usedParts.first?.index ?? 0
            }
            .onChange(of: performance.name) { draftName = $0 }
        }
    }

    private func header(_ performance: WSPerformance) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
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
            Spacer()
            let count = performance.usedParts.count
            Text(count == 0 ? "no parts in use" : "\(count) part\(count == 1 ? "" : "s") in use")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Parts

    private var muted: Set<Int> {
        model.mutedParts[AppModel.PatchSlot(bank: bank, slot: slot)] ?? []
    }

    /// What the mutes do at the moment, next to the title of the parts list.
    @ViewBuilder private func muteSummary(_ performance: WSPerformance) -> some View {
        let count = muted.filter { performance.parts[$0].isUsed }.count
        if count > 0 {
            Text(model.mutesHeard(bank: bank, slot: slot)
                ? "\(count) part\(count == 1 ? "" : "s") muted on the synth"
                : "\(count) muted — heard on the synth once Live is on")
                .font(.caption)
                .foregroundStyle(model.mutesHeard(bank: bank, slot: slot) ? Color.orange : Color.secondary)
            Button("Unmute All") { model.unmuteAll(bank: bank, slot: slot) }
                .controlSize(.small)
        }
    }

    private enum Column {
        static let part: CGFloat = 22
        static let mute: CGFloat = 26
        static let bank: CGFloat = 62
        static let number: CGFloat = 30
        static let level: CGFloat = 50
        static let transpose: CGFloat = 76
        static let keys: CGFloat = 96
        static let button: CGFloat = 88
    }

    private func partsTable(_ performance: WSPerformance) -> some View {
        VStack(spacing: 1) {
            HStack(spacing: 8) {
                Text("Part").frame(width: Column.part + 8 + Column.mute, alignment: .leading)
                Text("Bank").frame(width: Column.bank, alignment: .leading)
                Text("No").frame(width: Column.number, alignment: .trailing)
                Text("Patch").frame(maxWidth: .infinity, alignment: .leading)
                Text("Level").frame(width: Column.level, alignment: .trailing)
                Text("Transpose").frame(width: Column.transpose, alignment: .trailing)
                Text("Keys").frame(width: Column.keys, alignment: .trailing)
                Spacer().frame(width: Column.button)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.bottom, 3)
            ForEach(performance.parts, id: \.index) { part in
                partRow(part, performance)
            }
        }
        .padding(.vertical, 4)
    }

    private func partRow(_ part: WSPart, _ performance: WSPerformance) -> some View {
        let chosen = part.index == selectedPart
        let isMuted = part.isUsed && muted.contains(part.index)
        return HStack(spacing: 8) {
            Text("\(part.index + 1)")
                .monospacedDigit()
                .frame(width: Column.part, alignment: .leading)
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
                    BankTag(interior: part.interiorBank).frame(width: Column.bank, alignment: .leading)
                    Text(String(format: "%02d", part.patch))
                        .monospacedDigit()
                        .frame(width: Column.number, alignment: .trailing)
                    Text(patchName(part) ?? "not loaded")
                        .foregroundStyle(patchName(part) == nil ? Color.secondary : Color.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(performance.partLevel(part.index))")
                        .monospacedDigit()
                        .frame(width: Column.level, alignment: .trailing)
                    Text(signed(performance.partTranspose(part.index)))
                        .monospacedDigit()
                        .frame(width: Column.transpose, alignment: .trailing)
                    Text(keys(performance.partKeyZone(part.index)))
                        .monospacedDigit()
                        .frame(width: Column.keys, alignment: .trailing)
                }
                .opacity(isMuted ? 0.4 : 1)
                Button("Edit Patch") { model.openPatch(of: part, from: SlotRef(list: list, slot: slot)) }
                    .controlSize(.small)
                    .disabled(patchName(part) == nil)
                    .frame(width: Column.button, alignment: .trailing)
            } else {
                Text("not in use")
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 5).fill(chosen ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.03)))
        .contentShape(Rectangle())
        .onTapGesture { selectedPart = part.index }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            guard part.isUsed, Date().timeIntervalSince(lastMuteClick) > 0.6 else { return }
            model.openPatch(of: part, from: SlotRef(list: list, slot: slot))
        })
        .help(part.isUsed ? "Double-click to edit this part's patch" : "")
    }

    @ViewBuilder private func partDetails(_ performance: WSPerformance) -> some View {
        let part = performance.parts[selectedPart]
        VStack(alignment: .leading, spacing: 6) {
            if part.isUsed {
                let keyZone = performance.partKeyZone(selectedPart)
                let velocity = performance.partVelocityZone(selectedPart)
                detail("Patch", patchName(part) ?? "not loaded")
                detail("From", "\(WSBanks.name(interior: part.interiorBank)) \(String(format: "%02d", part.patch))")
                detail("Level", "\(performance.partLevel(selectedPart))" + (muted.contains(selectedPart) ? " (muted)" : ""))
                detail("Transpose", signed(performance.partTranspose(selectedPart)))
                detail("Key low", Theme.noteName(keyZone.low))
                detail("Key high", Theme.noteName(keyZone.high))
                detail("Velocity low", "\(velocity.low)")
                detail("Velocity high", "\(velocity.high)")
            } else {
                Text("This part is not in use.").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().lineLimit(1)
        }
    }

    private func signed(_ value: Int) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }

    private func keys(_ zone: (low: Int, high: Int)) -> String {
        "\(Theme.noteName(zone.low)) – \(Theme.noteName(zone.high))"
    }

    private func patchName(_ part: WSPart) -> String? {
        guard let wire = WSBanks.wire(forInterior: part.interiorBank) else { return nil }
        return model.patch(bank: wire, slot: part.patch)?.name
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
                .frame(width: 22, height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(muted ? Color.orange : Color.primary.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(muted ? 0 : 0.18), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(muted ? "Unmute part" : "Mute part")
        .help(muted
            ? "Unmute this part. Option-click to hear it alone."
            : "Mute this part. Option-click to hear it alone.")
    }
}

// MARK: - Zones

/// Where each part sits on the keyboard: one bar per part over 128 keys.
struct KeyZonesView: View {
    let performance: WSPerformance
    let selectedPart: Int
    var muted: Set<Int> = []

    var body: some View {
        Canvas { context, size in
            let labelHeight: CGFloat = 14
            let keyboardHeight: CGFloat = 16
            let left: CGFloat = 16
            let width = size.width - left
            let barsHeight = size.height - labelHeight - keyboardHeight - 4
            let rowHeight = barsHeight / 8
            let keyWidth = width / 128

            for part in performance.parts {
                let y = CGFloat(part.index) * rowHeight
                context.draw(
                    Text("\(part.index + 1)").font(.system(size: 9)).foregroundColor(.secondary),
                    at: CGPoint(x: 5, y: y + rowHeight / 2))
                let track = CGRect(x: left, y: y + rowHeight / 2 - 0.5, width: width, height: 1)
                context.fill(Path(track), with: .color(.secondary.opacity(0.15)))
                guard part.isUsed else { continue }
                let zone = performance.partKeyZone(part.index)
                guard zone.high >= zone.low else { continue }
                let bar = CGRect(
                    x: left + CGFloat(zone.low) * keyWidth, y: y + 2,
                    width: CGFloat(zone.high - zone.low + 1) * keyWidth, height: max(2, rowHeight - 4))
                let color = muted.contains(part.index) ? Color.gray : Theme.color(interior: part.interiorBank)
                context.fill(Path(roundedRect: bar, cornerRadius: 2),
                             with: .color(color.opacity(muted.contains(part.index) ? 0.3 : part.index == selectedPart ? 1 : 0.5)))
            }

            // A strip of keys with the Cs labelled.
            let top = barsHeight + 4
            context.fill(Path(CGRect(x: left, y: top, width: width, height: keyboardHeight)), with: .color(.white.opacity(0.9)))
            for note in 0 ..< 128 {
                let x = left + CGFloat(note) * keyWidth
                if [1, 3, 6, 8, 10].contains(note % 12) {
                    context.fill(Path(CGRect(x: x, y: top, width: keyWidth, height: keyboardHeight * 0.6)), with: .color(.black.opacity(0.85)))
                }
                if note % 12 == 0 {
                    context.fill(Path(CGRect(x: x, y: top, width: 0.5, height: keyboardHeight)), with: .color(.black.opacity(0.5)))
                    context.draw(
                        Text(Theme.noteName(note)).font(.system(size: 9)).foregroundColor(.secondary),
                        at: CGPoint(x: x + 1, y: top + keyboardHeight + labelHeight / 2), anchor: .leading)
                }
            }
        }
    }
}

/// The velocity range each part answers to: one column per part, 1 to 127.
struct VelocityZonesView: View {
    let performance: WSPerformance
    let selectedPart: Int
    var muted: Set<Int> = []

    var body: some View {
        Canvas { context, size in
            let labelHeight: CGFloat = 14
            let right: CGFloat = 24
            let height = size.height - labelHeight
            let columnWidth = (size.width - right) / 8

            for part in performance.parts {
                let x = CGFloat(part.index) * columnWidth
                context.draw(
                    Text("\(part.index + 1)").font(.system(size: 9)).foregroundColor(.secondary),
                    at: CGPoint(x: x + columnWidth / 2, y: height + labelHeight / 2))
                let track = CGRect(x: x + columnWidth / 2 - 0.5, y: 0, width: 1, height: height)
                context.fill(Path(track), with: .color(.secondary.opacity(0.15)))
                guard part.isUsed else { continue }
                let zone = performance.partVelocityZone(part.index)
                guard zone.high >= zone.low else { continue }
                let top = height * (1 - CGFloat(zone.high) / 127)
                let bottom = height * (1 - CGFloat(max(0, zone.low - 1)) / 127)
                let bar = CGRect(x: x + 4, y: top, width: max(2, columnWidth - 8), height: max(2, bottom - top))
                let color = muted.contains(part.index) ? Color.gray : Theme.color(interior: part.interiorBank)
                context.fill(Path(roundedRect: bar, cornerRadius: 2),
                             with: .color(color.opacity(muted.contains(part.index) ? 0.3 : part.index == selectedPart ? 1 : 0.5)))
            }
            for (value, y) in [(127, CGFloat(5)), (64, height / 2), (1, height - 5)] {
                context.draw(
                    Text("\(value)").font(.system(size: 9)).foregroundColor(.secondary),
                    at: CGPoint(x: size.width - right + 4, y: y), anchor: .leading)
            }
        }
    }
}
