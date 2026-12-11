import SwiftUI
import WavestationKit

/// Colours, type and small shared pieces. The look follows the instrument:
/// a matte charcoal chassis, white silkscreen capitals, LEDs, and recessed
/// screens that glow in the colour of what they show. The window is dark
/// whatever the system appearance is, like the unit itself.
///
/// Each kind of bank has its own colour, and the same colour is used wherever
/// a bank is mentioned: the bank buttons, the tags in part lists and the dots
/// in the slot grid.
enum Theme {
    // MARK: Materials

    /// The body of the instrument: the window's own background.
    static let chassis = Color(hex: 0x121317)
    /// A module on the chassis: cards and panels.
    static let card = Color(hex: 0x1A1C22)
    /// The hairline around a card.
    static let line = Color(hex: 0x2B2E37)
    /// A brighter hairline, for what is selected or raised.
    static let lineBright = Color(hex: 0x3A3D47)
    /// A recessed screen: graphs, the step row, value wells.
    static let screen = Color(hex: 0x0C0D10)
    /// Labels printed on the chassis.
    static let silk = Color(hex: 0xE9EAEE)
    /// Printed labels that matter less.
    static let silkDim = Color(hex: 0xA3A8B3)
    /// The one accent: what is chosen, what is live, the main button.
    static let accent = Color(hex: 0xFF6B2C)
    /// The glass of the display at the top of the window, and its ink.
    static let lcdGlass = Color(hex: 0xA7BBAD)
    static let lcdInk = Color(hex: 0x16221D)
    static let ledGreen = Color(hex: 0x47D16C)
    static let ledRed = Color(hex: 0xFF3B30)

    // MARK: Type

    /// Narrow capitals, as printed on the front panel: titles and key names.
    static func silkscreen(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight).width(.condensed)
    }

    /// Fixed-width figures, for every number that is read off a control.
    static func number(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func color(wire bank: UInt8) -> Color {
        switch bank {
        case 0, 1, 4: return Color(hex: 0xFFA24A) // RAM
        case 2: return Color(hex: 0xB98CFF) // ROM
        case 3: return Color(hex: 0xFF7AA8) // CARD
        default: return .gray
        }
    }

    static func color(interior bank: Int) -> Color {
        WSBanks.wire(forInterior: bank).map(color(wire:)) ?? .gray
    }

    /// Background of the graphs in the editors: a recessed screen.
    static let panel = screen

    /// One colour per oscillator, used on the wave tabs and the mix diamond.
    static let waveColors = [
        Color(hex: 0xFF6B6B), // A
        Color(hex: 0xFFB347), // B
        Color(hex: 0x3FD0C0), // C
        Color(hex: 0xB98CFF), // D
    ]

    /// One colour per part of a performance, used wherever that part shows:
    /// its row, its bars in the zone pictures and its card.
    static let partColors: [Color] = [0.99, 0.08, 0.155, 0.35, 0.48, 0.59, 0.74, 0.87].map {
        Color(hue: $0, saturation: 0.60, brightness: 0.95)
    }

    static func partColor(_ part: Int) -> Color {
        partColors.indices.contains(part) ? partColors[part] : .gray
    }

    static func waveColor(_ wave: Int) -> Color {
        waveColors.indices.contains(wave) ? waveColors[wave] : .gray
    }

    /// Note name with the synth's own numbering: note 0 is C-1, 60 is C4.
    static func noteName(_ note: Int) -> String {
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        let clamped = max(0, min(127, note))
        return "\(names[clamped % 12])\(clamped / 12 - 1)"
    }
}

extension Color {
    /// A colour from its hexadecimal RGB value, as written in the design.
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// A small light: on in its colour with a glow, or dark.
struct LED: View {
    let color: Color
    var on = true
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(on ? color : color.opacity(0.22))
            .frame(width: size, height: size)
            .shadow(color: on ? color.opacity(0.9) : .clear, radius: size * 0.6)
            .accessibilityHidden(true)
    }
}

/// A label as printed on the chassis: narrow capitals, spaced out.
struct SilkLabel: View {
    let text: String
    var size: CGFloat = 13
    var weight = Font.Weight.semibold
    var color = Theme.silk

    init(_ text: String, size: CGFloat = 13, weight: Font.Weight = .semibold, color: Color = Theme.silk) {
        self.text = text
        self.size = size
        self.weight = weight
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .font(Theme.silkscreen(size, weight: weight))
            .tracking(size * 0.13)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

/// A bank's name in its colour, outlined.
struct BankTag: View {
    let name: String
    let color: Color

    init(wire bank: UInt8) {
        name = WSBanks.name(wire: bank)
        color = Theme.color(wire: bank)
    }

    init(interior bank: Int) {
        name = WSBanks.name(interior: bank)
        color = Theme.color(interior: bank)
    }

    var body: some View {
        Text(name)
            .font(Theme.silkscreen(12))
            .tracking(1.4)
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(color.opacity(0.8), lineWidth: 1))
            .fixedSize()
    }
}

// MARK: - Patch sections

/// Each section of a patch has its own colour, used for its card, its graph and
/// its controls, so a section can be found by colour as well as by name.
extension WSParamGroup {
    var color: Color {
        switch self {
        case .structure: return Color(hex: 0xA3A8B3)
        case .mix: return Color(hex: 0x57B8FF)
        case .mixMod: return Color(hex: 0x8F9BFF)
        case .wave: return Color(hex: 0x3FD0C0)
        case .pitch: return Color(hex: 0x6FB1FF)
        case .filter: return Color(hex: 0xFFA24A)
        case .ampEnvelope: return Color(hex: 0xFF7AA8)
        case .amp: return Color(hex: 0xFF8E6B)
        case .envelope1: return Color(hex: 0xB98CFF)
        case .lfo1: return Color(hex: 0x7DDC6C)
        case .lfo2: return Color(hex: 0xC6E05A)
        case .pan: return Color(hex: 0xFFD166)
        }
    }

    /// What the section does, in a few words, shown under its title.
    var hint: String {
        switch self {
        case .structure: return "How many oscillators play"
        case .mix: return "How the waves blend over time"
        case .mixMod: return "What else moves the blend"
        case .wave: return "What this oscillator plays"
        case .pitch: return "Bend, glide-in and pitch modulation"
        case .filter: return "Brightness"
        case .ampEnvelope: return "Loudness over the life of a note"
        case .amp: return "What else moves the loudness"
        case .envelope1: return "A free envelope to use as a source"
        case .lfo1, .lfo2: return "A repeating wobble to use as a source"
        case .pan: return "Where notes sit between left and right"
        }
    }
}

/// The small picture that stands for a section: a drawn curve where one says
/// more than a stock symbol (a filter slope, an envelope, an LFO wave).
struct SectionGlyph: View {
    let group: WSParamGroup

    var body: some View {
        switch group {
        case .wave: Image(systemName: "waveform")
        case .pitch: Image(systemName: "tuningfork")
        case .amp: Image(systemName: "speaker.wave.2.fill")
        case .pan: Image(systemName: "arrow.left.and.right")
        case .structure: Image(systemName: "square.stack.3d.up.fill")
        case .mixMod: Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
        default: GlyphShape(group: group).stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        }
    }
}

private struct GlyphShape: Shape {
    let group: WSParamGroup

    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        var path = Path()
        switch group {
        case .filter:
            // A low-pass slope: flat, then falling away.
            path.move(to: point(0, 0.3))
            path.addLine(to: point(0.45, 0.3))
            path.addQuadCurve(to: point(1, 0.95), control: point(0.75, 0.3))
        case .ampEnvelope:
            path.move(to: point(0, 0.95))
            path.addLine(to: point(0.22, 0.1))
            path.addLine(to: point(0.42, 0.5))
            path.addLine(to: point(0.75, 0.5))
            path.addLine(to: point(1, 0.95))
        case .envelope1:
            path.move(to: point(0, 0.7))
            path.addLine(to: point(0.25, 0.1))
            path.addLine(to: point(0.5, 0.8))
            path.addLine(to: point(0.75, 0.35))
            path.addLine(to: point(1, 0.6))
        case .lfo1:
            path.move(to: point(0, 0.5))
            path.addCurve(to: point(0.5, 0.5), control1: point(0.17, -0.25), control2: point(0.33, -0.25))
            path.addCurve(to: point(1, 0.5), control1: point(0.67, 1.25), control2: point(0.83, 1.25))
        case .lfo2:
            path.move(to: point(0, 0.5))
            path.addLine(to: point(0.17, 0.08))
            path.addLine(to: point(0.5, 0.92))
            path.addLine(to: point(0.83, 0.08))
            path.addLine(to: point(1, 0.5))
        default:
            // The mix diamond.
            path.move(to: point(0.5, 0))
            path.addLine(to: point(1, 0.5))
            path.addLine(to: point(0.5, 1))
            path.addLine(to: point(0, 0.5))
            path.closeSubpath()
        }
        return path
    }
}

/// The dark tile a badge sits on, with a hairline in the badge's colour.
private struct BadgeTile: ViewModifier {
    let color: Color
    let size: CGFloat

    func body(content: Content) -> some View {
        content
            .foregroundStyle(color)
            .shadow(color: color.opacity(0.75), radius: size * 0.16)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.26).fill(Theme.screen))
            .overlay(RoundedRectangle(cornerRadius: size * 0.26).stroke(color.opacity(0.45), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// A section's glyph, lit in its colour on a dark tile.
struct SectionBadge: View {
    let group: WSParamGroup
    var size: CGFloat = 26

    var body: some View {
        SectionGlyph(group: group)
            .font(.system(size: size * 0.5, weight: .semibold))
            .frame(width: size * 0.58, height: size * 0.5)
            .modifier(BadgeTile(color: group.color, size: size))
    }
}

/// A stock symbol, or a short piece of text, lit in a colour on a dark tile.
struct IconBadge: View {
    var systemName: String?
    var text: String?
    let color: Color
    var size: CGFloat = 26

    var body: some View {
        Group {
            if let systemName {
                Image(systemName: systemName).font(.system(size: size * 0.48, weight: .semibold))
            } else {
                Text(text ?? "").font(.system(size: size * 0.5, weight: .heavy, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
            }
        }
        .modifier(BadgeTile(color: color, size: size))
    }
}

/// The card the editors are built from, a module on the chassis: a lit badge,
/// a title in silkscreen capitals and a line of explanation, then whatever
/// the card holds. The card's colour shows only as light: in its badge, and
/// around the card for a moment when it is jumped to.
struct Card<Badge: View, Accessory: View, Content: View>: View {
    let color: Color
    let title: String
    let hint: String
    var flashed = false
    @ViewBuilder var badge: Badge
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                badge
                VStack(alignment: .leading, spacing: 1) {
                    SilkLabel(title, size: 14.5)
                    Text(hint).font(.system(size: 10.5)).foregroundStyle(Theme.silkDim).lineLimit(2)
                }
                Spacer(minLength: 4)
                accessory
            }
            content
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Theme.card)
                .overlay(RoundedRectangle(cornerRadius: 10).fill(color.opacity(flashed ? 0.12 : 0)))
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        )
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(flashed ? color : Theme.line, lineWidth: flashed ? 2 : 1))
    }
}

extension Card where Accessory == EmptyView {
    init(color: Color, title: String, hint: String, flashed: Bool = false,
         @ViewBuilder badge: () -> Badge, @ViewBuilder content: () -> Content) {
        self.init(color: color, title: title, hint: hint, flashed: flashed, badge: badge, accessory: { EmptyView() }, content: content)
    }
}
