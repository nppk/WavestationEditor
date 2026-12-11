import SwiftUI
import WavestationKit

// The pieces borrowed from the front panel: the dot-matrix display with its
// six soft keys, and the black keys with their printed names.

// MARK: - Dot-matrix type

/// The display's own lettering: every character is five dots wide and seven
/// tall, drawn dot by dot like the instrument's LCD.
enum DotFont {
    /// Five columns per character from space to tilde; bit 0 is the top dot.
    private static let columns: [UInt8] = [
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x5F, 0x00, 0x00, 0x00, 0x07, 0x00, 0x07, 0x00, 0x14, 0x7F, 0x14, 0x7F, 0x14,
        0x24, 0x2A, 0x7F, 0x2A, 0x12, 0x23, 0x13, 0x08, 0x64, 0x62, 0x36, 0x49, 0x55, 0x22, 0x50, 0x00, 0x05, 0x03, 0x00, 0x00,
        0x00, 0x1C, 0x22, 0x41, 0x00, 0x00, 0x41, 0x22, 0x1C, 0x00, 0x14, 0x08, 0x3E, 0x08, 0x14, 0x08, 0x08, 0x3E, 0x08, 0x08,
        0x00, 0x50, 0x30, 0x00, 0x00, 0x08, 0x08, 0x08, 0x08, 0x08, 0x00, 0x60, 0x60, 0x00, 0x00, 0x20, 0x10, 0x08, 0x04, 0x02,
        0x3E, 0x51, 0x49, 0x45, 0x3E, 0x00, 0x42, 0x7F, 0x40, 0x00, 0x42, 0x61, 0x51, 0x49, 0x46, 0x21, 0x41, 0x45, 0x4B, 0x31,
        0x18, 0x14, 0x12, 0x7F, 0x10, 0x27, 0x45, 0x45, 0x45, 0x39, 0x3C, 0x4A, 0x49, 0x49, 0x30, 0x01, 0x71, 0x09, 0x05, 0x03,
        0x36, 0x49, 0x49, 0x49, 0x36, 0x06, 0x49, 0x49, 0x29, 0x1E, 0x00, 0x36, 0x36, 0x00, 0x00, 0x00, 0x56, 0x36, 0x00, 0x00,
        0x08, 0x14, 0x22, 0x41, 0x00, 0x14, 0x14, 0x14, 0x14, 0x14, 0x00, 0x41, 0x22, 0x14, 0x08, 0x02, 0x01, 0x51, 0x09, 0x06,
        0x32, 0x49, 0x79, 0x41, 0x3E, 0x7E, 0x11, 0x11, 0x11, 0x7E, 0x7F, 0x49, 0x49, 0x49, 0x36, 0x3E, 0x41, 0x41, 0x41, 0x22,
        0x7F, 0x41, 0x41, 0x22, 0x1C, 0x7F, 0x49, 0x49, 0x49, 0x41, 0x7F, 0x09, 0x09, 0x09, 0x01, 0x3E, 0x41, 0x49, 0x49, 0x7A,
        0x7F, 0x08, 0x08, 0x08, 0x7F, 0x00, 0x41, 0x7F, 0x41, 0x00, 0x20, 0x40, 0x41, 0x3F, 0x01, 0x7F, 0x08, 0x14, 0x22, 0x41,
        0x7F, 0x40, 0x40, 0x40, 0x40, 0x7F, 0x02, 0x0C, 0x02, 0x7F, 0x7F, 0x04, 0x08, 0x10, 0x7F, 0x3E, 0x41, 0x41, 0x41, 0x3E,
        0x7F, 0x09, 0x09, 0x09, 0x06, 0x3E, 0x41, 0x51, 0x21, 0x5E, 0x7F, 0x09, 0x19, 0x29, 0x46, 0x46, 0x49, 0x49, 0x49, 0x31,
        0x01, 0x01, 0x7F, 0x01, 0x01, 0x3F, 0x40, 0x40, 0x40, 0x3F, 0x1F, 0x20, 0x40, 0x20, 0x1F, 0x3F, 0x40, 0x38, 0x40, 0x3F,
        0x63, 0x14, 0x08, 0x14, 0x63, 0x07, 0x08, 0x70, 0x08, 0x07, 0x61, 0x51, 0x49, 0x45, 0x43, 0x00, 0x7F, 0x41, 0x41, 0x00,
        0x02, 0x04, 0x08, 0x10, 0x20, 0x00, 0x41, 0x41, 0x7F, 0x00, 0x04, 0x02, 0x01, 0x02, 0x04, 0x40, 0x40, 0x40, 0x40, 0x40,
        0x00, 0x01, 0x02, 0x04, 0x00, 0x20, 0x54, 0x54, 0x54, 0x78, 0x7F, 0x48, 0x44, 0x44, 0x38, 0x38, 0x44, 0x44, 0x44, 0x20,
        0x38, 0x44, 0x44, 0x48, 0x7F, 0x38, 0x54, 0x54, 0x54, 0x18, 0x08, 0x7E, 0x09, 0x01, 0x02, 0x0C, 0x52, 0x52, 0x52, 0x3E,
        0x7F, 0x08, 0x04, 0x04, 0x78, 0x00, 0x44, 0x7D, 0x40, 0x00, 0x20, 0x40, 0x44, 0x3D, 0x00, 0x7F, 0x10, 0x28, 0x44, 0x00,
        0x00, 0x41, 0x7F, 0x40, 0x00, 0x7C, 0x04, 0x18, 0x04, 0x78, 0x7C, 0x08, 0x04, 0x04, 0x78, 0x38, 0x44, 0x44, 0x44, 0x38,
        0x7C, 0x14, 0x14, 0x14, 0x08, 0x08, 0x14, 0x14, 0x18, 0x7C, 0x7C, 0x08, 0x04, 0x04, 0x08, 0x48, 0x54, 0x54, 0x54, 0x20,
        0x04, 0x3F, 0x44, 0x40, 0x20, 0x3C, 0x40, 0x40, 0x20, 0x7C, 0x1C, 0x20, 0x40, 0x20, 0x1C, 0x3C, 0x40, 0x30, 0x40, 0x3C,
        0x44, 0x28, 0x10, 0x28, 0x44, 0x0C, 0x50, 0x50, 0x50, 0x3C, 0x44, 0x64, 0x54, 0x4C, 0x44, 0x00, 0x08, 0x36, 0x41, 0x00,
        0x00, 0x00, 0x7F, 0x00, 0x00, 0x00, 0x41, 0x36, 0x08, 0x00, 0x10, 0x08, 0x08, 0x10, 0x08,
    ]

    /// The five columns of a character. Marks the display has no shape for
    /// are drawn as the nearest plain one.
    static func glyph(_ character: Character) -> ArraySlice<UInt8> {
        var code = Int(character.asciiValue ?? 0)
        if code == 0 {
            switch character {
            case "·", "•", "…": code = 46
            case "–", "—": code = 45
            case "→": code = 62
            case "←": code = 60
            case "×": code = 120
            case "’", "‘": code = 39
            default: code = 63
            }
        }
        let index = max(0, min(94, code - 32)) * 5
        return columns[index ..< index + 5]
    }

    /// The dots of a text as one path, with its top left dot at `origin`.
    static func path(_ characters: [Character], pitch: CGFloat, origin: CGPoint) -> Path {
        var path = Path()
        // A hair of space between dots, as on the glass, once they are big enough to show it.
        let dot = pitch >= 3 ? pitch * 0.88 : pitch
        for (place, character) in characters.enumerated() {
            for (column, bits) in glyph(character).enumerated() where bits != 0 {
                let x = origin.x + CGFloat(place * 6 + column) * pitch
                for row in 0 ..< 7 where bits & (1 << UInt8(row)) != 0 {
                    path.addRect(CGRect(x: x, y: origin.y + CGFloat(row) * pitch, width: dot, height: dot))
                }
            }
        }
        return path
    }

    static func width(_ count: Int, pitch: CGFloat) -> CGFloat {
        max(0, CGFloat(count * 6 - 1) * pitch)
    }
}

/// A piece of text in the display's lettering, as wide as the text is.
struct DotText: View {
    let text: String
    var pitch: CGFloat = 2
    var color = Theme.lcdInk

    init(_ text: String, pitch: CGFloat = 2, color: Color = Theme.lcdInk) {
        self.text = text
        self.pitch = pitch
        self.color = color
    }

    var body: some View {
        let characters = Array(text)
        Canvas { context, _ in
            context.fill(DotFont.path(characters, pitch: pitch, origin: .zero), with: .color(color))
        }
        .frame(width: DotFont.width(characters.count, pitch: pitch), height: 7 * pitch)
        .accessibilityLabel(text)
    }
}

/// A line of the display that takes the width it is given: the text is cut
/// to what fits and set to the left, the middle or the right.
struct DotLine: View {
    let text: String
    var pitch: CGFloat = 2
    var alignment = HorizontalAlignment.leading
    var color = Theme.lcdInk

    var body: some View {
        Canvas { context, size in
            let fits = max(0, Int((size.width + pitch) / (6 * pitch)))
            let characters = Array(text.prefix(fits))
            let width = DotFont.width(characters.count, pitch: pitch)
            var x: CGFloat = 0
            if alignment == .center { x = ((size.width - width) / 2 / pitch).rounded(.down) * pitch }
            if alignment == .trailing { x = size.width - width }
            context.fill(DotFont.path(characters, pitch: pitch, origin: CGPoint(x: max(0, x), y: 0)), with: .color(color))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 7 * pitch)
        .accessibilityLabel(text)
    }
}

// MARK: - Keys

/// The look of a key on the front panel: a low black bar with a highlight
/// along its top edge, which sinks a little while it is held.
struct HardwareKeyStyle: ButtonStyle {
    var width: CGFloat? = 56
    var height: CGFloat = 18

    func makeBody(configuration: Configuration) -> some View {
        KeyBar(pressed: configuration.isPressed)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .contentShape(Rectangle())
    }

    private struct KeyBar: View {
        @Environment(\.isEnabled) private var enabled
        let pressed: Bool

        var body: some View {
            RoundedRectangle(cornerRadius: 2.5)
                .fill(LinearGradient(
                    stops: [.init(color: Color(hex: pressed ? 0x24262B : 0x3F424A), location: 0),
                            .init(color: Color(hex: 0x191A1E), location: 0.45),
                            .init(color: Color(hex: 0x0E0F11), location: 1)],
                    startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.white.opacity(pressed ? 0.05 : 0.2)).frame(height: 1).padding(.horizontal, 2)
                }
                .overlay(RoundedRectangle(cornerRadius: 2.5).stroke(Color.black, lineWidth: 1))
                .shadow(color: .black.opacity(0.7), radius: pressed ? 0.5 : 2, y: pressed ? 0 : 2)
                .offset(y: pressed ? 1 : 0)
                .opacity(enabled ? 1 : 0.45)
        }
    }
}

/// A key with its name printed above it, and a small light beside the name
/// for keys that stay on.
struct KeyCap: View {
    let label: String
    /// The colour of the key's light; nil for a key without one.
    var led: Color?
    var lit = false
    var width: CGFloat = 56
    let action: () -> Void

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                SilkLabel(label, size: 10.5)
                if let led {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(lit ? led : led.opacity(0.2))
                        .frame(width: 8, height: 4)
                        .shadow(color: lit ? led : .clear, radius: 4)
                }
            }
            Button(action: action) { EmptyView() }
                .buttonStyle(HardwareKeyStyle(width: width))
                .accessibilityLabel(label)
        }
    }
}

// MARK: - Soft keys

/// One of the six keys under the display. What it does is written on the
/// glass above it, and changes with the page on show.
struct SoftKey: Equatable {
    var label: String
    /// A smaller line above the label: what the key's page holds.
    var detail = ""
    /// Drawn inverted: the page on show, or a switch that is on.
    var lit = false
    var enabled = true
    /// What the key does, shown when the pointer rests on it.
    var help = ""
    var action: () -> Void = {}

    /// Nothing on the glass and nothing under the key.
    static let blank = SoftKey(label: "", enabled: false)

    static func == (a: SoftKey, b: SoftKey) -> Bool {
        a.label == b.label && a.detail == b.detail && a.lit == b.lit && a.enabled == b.enabled
    }
}

private struct SoftKeysKey: PreferenceKey {
    static var defaultValue: [SoftKey] = []

    static func reduce(value: inout [SoftKey], nextValue: () -> [SoftKey]) {
        let next = nextValue()
        if !next.isEmpty { value = next }
    }
}

extension View {
    /// Says what the six keys under the display do while this view is on show.
    func softKeys(_ keys: [SoftKey]) -> some View {
        preference(key: SoftKeysKey.self, value: keys)
    }

    /// Hears what the page on show wants the six keys to do.
    func onSoftKeysChange(_ action: @escaping ([SoftKey]) -> Void) -> some View {
        onPreferenceChange(SoftKeysKey.self, perform: action)
    }
}

// MARK: - Display

/// The top of the window, laid out like the front of the unit: the name of
/// the editor and the MIDI light, the display with its six soft keys, and the
/// keys that are always there.
struct DisplayHeader: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var windowScheme
    let softKeys: [SoftKey]
    @State private var showMIDI = false

    private static let glassPadding: CGFloat = 12
    private static let bezel: CGFloat = 4

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            left.frame(width: 178, alignment: .leading)
            VStack(spacing: 6) {
                glass
                HStack(spacing: 8) {
                    ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                        Button(action: key.action) { EmptyView() }
                            .buttonStyle(HardwareKeyStyle(width: 64, height: 15))
                            .frame(maxWidth: .infinity)
                            .disabled(!key.enabled)
                            .opacity(key.label.isEmpty ? 0.35 : 1)
                            .accessibilityLabel(key.label.isEmpty ? "Unused key" : key.label)
                            .help(key.help.isEmpty ? [key.label, key.detail].filter { !$0.isEmpty }.joined(separator: ": ") : key.help)
                    }
                }
                .padding(.horizontal, Self.glassPadding + Self.bezel)
            }
            .frame(maxWidth: 900)
            right.frame(width: 150, alignment: .trailing)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(Theme.chassis)
    }

    /// Always six, whatever the page asked for.
    private var keys: [SoftKey] {
        Array((softKeys + Array(repeating: SoftKey.blank, count: 6)).prefix(6))
    }

    // MARK: Glass

    private var glass: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                DotText(mode, color: Theme.lcdGlass)
                Spacer(minLength: 8)
                if onSynth { DotText("ON THE SYNTH", color: Theme.lcdGlass) }
                if model.liveEdit { DotText("LIVE", color: Theme.lcdGlass) }
                DotText(place, color: Theme.lcdGlass)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Theme.lcdInk)
            HStack(alignment: .center, spacing: 12) {
                if let slot = model.selectedSlot, model.selection.flatMap({ model.names($0) }) != nil {
                    DotText(String(format: "%02d", slot), pitch: 4, color: Theme.lcdGlass)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 4)
                        .background(Theme.lcdInk)
                }
                DotLine(text: title, pitch: 4)
            }
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                    softLabel(key)
                }
            }
        }
        .padding(.horizontal, Self.glassPadding)
        .padding(.top, 9)
        .padding(.bottom, 8)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(Theme.lcdGlass)
                .overlay(LinearGradient(colors: [Color.black.opacity(0.22), .clear, .clear, Color.black.opacity(0.1)],
                                        startPoint: .top, endPoint: .bottom).clipShape(RoundedRectangle(cornerRadius: 4)))
        )
        .padding(Self.bezel)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(hex: 0x08090A)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.lineBright, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func softLabel(_ key: SoftKey) -> some View {
        VStack(spacing: 3) {
            DotLine(text: key.detail, pitch: 1.5, alignment: .center)
            if key.label.isEmpty {
                Color.clear.frame(height: 20)
            } else {
                DotLine(text: key.label, pitch: 2, alignment: .center, color: key.lit ? Theme.lcdGlass : Theme.lcdInk)
                    .padding(.vertical, 3)
                    .padding(.horizontal, 2)
                    .background(key.lit ? Theme.lcdInk : Color.clear)
                    .overlay(Rectangle().stroke(Theme.lcdInk, lineWidth: key.lit ? 0 : 1.5))
            }
        }
        .frame(maxWidth: .infinity)
        .opacity(key.enabled || key.label.isEmpty ? 1 : 0.4)
    }

    // MARK: What the glass says

    private var mode: String {
        guard let list = model.selection else { return "WAVESTATION EDITOR" }
        let kind: String
        switch list.kind {
        case .performance: kind = "PERFORMANCE"
        case .patch: kind = "PATCH"
        case .waveSequence: kind = "WAVE SEQUENCE"
        }
        return "\(kind) \(model.page == .edit && model.selectedSlot != nil ? "EDIT" : "SELECT")"
    }

    private var place: String {
        guard let list = model.selection else { return "" }
        return "Memory Bank: \(WSBanks.name(wire: list.bank))"
    }

    private var onSynth: Bool {
        guard let list = model.selection, list.kind == .performance, let slot = model.selectedSlot else { return false }
        return model.synthPerformance == AppModel.PatchSlot(bank: list.bank, slot: slot)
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

    // MARK: Chassis

    private var left: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 2) {
                Text("WAVESTATION")
                    .font(Theme.silkscreen(22, weight: .bold))
                    .tracking(4.5)
                    .foregroundStyle(Theme.silk)
                    .fixedSize()
                SilkLabel("Editor · A/D", size: 10.5, weight: .medium, color: Theme.silkDim)
            }
            midiButton
            HStack(spacing: 12) {
                KeyCap(label: "Dec") { model.step(-1) }
                    .help("Previous slot")
                KeyCap(label: "Inc") { model.step(1) }
                    .help("Next slot")
            }
            .disabled(model.selection.flatMap { model.names($0) } == nil)
        }
    }

    private var right: some View {
        HStack(alignment: .bottom, spacing: 14) {
            KeyCap(label: "Exit") {
                if model.returnTo != nil { model.goBack() } else { model.page = .browser }
            }
            .disabled(model.page == .browser)
            .help(model.returnTo != nil ? "Back to the performance this patch was opened from" : "Back to the browser")
            KeyCap(label: "Live", led: Theme.accent, lit: model.liveEdit) { model.liveEdit.toggle() }
                .help("While on, the Wavestation follows the editor: clicking a performance selects it on the synth, and an open patch is put on part 1 and follows every edit. Only the synth's edit buffer changes.")
                .accessibilityValue(model.liveEdit ? "on" : "off")
        }
    }

    private var midiButton: some View {
        Button { showMIDI = true } label: {
            HStack(spacing: 7) {
                LED(color: Theme.ledGreen, on: model.midiActive, size: 7)
                VStack(alignment: .leading, spacing: 1) {
                    SilkLabel("MIDI indicator", size: 10.5)
                    Text("\(portName) · ch \(model.channel)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.silkDim)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("MIDI ports and channel. The light is green while MIDI is arriving from the synth.")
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
