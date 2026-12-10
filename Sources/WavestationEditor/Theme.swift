import SwiftUI
import WavestationKit

/// Colours and small shared pieces. Each kind of bank has its own colour, and
/// the same colour is used wherever a bank is mentioned: the bank buttons, the
/// tags in part lists and the dots in the slot grid.
enum Theme {
    static func color(wire bank: UInt8) -> Color {
        switch bank {
        case 0, 1, 4: return .orange // RAM
        case 2: return .purple // ROM
        case 3: return .pink // CARD
        default: return .gray
        }
    }

    static func color(interior bank: Int) -> Color {
        WSBanks.wire(forInterior: bank).map(color(wire:)) ?? .gray
    }

    /// Background of the display strip at the top of the window.
    static let display = Color(red: 0.07, green: 0.08, blue: 0.13)

    /// Background of the graphs in the patch editor. Dark in both appearances,
    /// like the display, so the coloured curves read the same everywhere.
    static let panel = Color(red: 0.09, green: 0.10, blue: 0.16)

    /// One colour per oscillator, used on the wave tabs and the mix diamond.
    static let waveColors = [
        Color(red: 0.97, green: 0.45, blue: 0.45), // A
        Color(red: 0.96, green: 0.71, blue: 0.25), // B
        Color(red: 0.22, green: 0.74, blue: 0.72), // C
        Color(red: 0.64, green: 0.53, blue: 0.96), // D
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
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(color.opacity(0.7), lineWidth: 1))
            .fixedSize()
    }
}

// MARK: - Patch sections

/// Each section of a patch has its own colour, used for its card, its graph and
/// its controls, so a section can be found by colour as well as by name.
extension WSParamGroup {
    var color: Color {
        switch self {
        case .structure: return Color(red: 0.55, green: 0.60, blue: 0.68)
        case .mix: return Color(red: 0.30, green: 0.67, blue: 0.96)
        case .mixMod: return Color(red: 0.50, green: 0.53, blue: 0.96)
        case .wave: return Color(red: 0.16, green: 0.72, blue: 0.78)
        case .pitch: return Color(red: 0.36, green: 0.57, blue: 0.97)
        case .filter: return Color(red: 0.98, green: 0.62, blue: 0.22)
        case .ampEnvelope: return Color(red: 0.95, green: 0.40, blue: 0.50)
        case .amp: return Color(red: 0.96, green: 0.52, blue: 0.38)
        case .envelope1: return Color(red: 0.68, green: 0.49, blue: 0.94)
        case .lfo1: return Color(red: 0.33, green: 0.78, blue: 0.48)
        case .lfo2: return Color(red: 0.62, green: 0.78, blue: 0.27)
        case .pan: return Color(red: 0.93, green: 0.74, blue: 0.24)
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

/// A section's glyph on a rounded tile of its colour.
struct SectionBadge: View {
    let group: WSParamGroup
    var size: CGFloat = 26

    var body: some View {
        SectionGlyph(group: group)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size * 0.58, height: size * 0.5)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.28)
                    .fill(LinearGradient(colors: [group.color, group.color.opacity(0.75)], startPoint: .top, endPoint: .bottom))
            )
            .accessibilityHidden(true)
    }
}

/// A stock symbol, or a short piece of text, on a rounded tile of a colour.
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
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(
            RoundedRectangle(cornerRadius: size * 0.28)
                .fill(LinearGradient(colors: [color, color.opacity(0.75)], startPoint: .top, endPoint: .bottom))
        )
        .accessibilityHidden(true)
    }
}

/// The card the editors are built from: a badge, a title and a line of
/// explanation in the card's colour, then whatever the card holds.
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
                    Text(title).font(.system(size: 13, weight: .bold))
                    Text(hint).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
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
                .overlay(RoundedRectangle(cornerRadius: 12).fill(color.opacity(flashed ? 0.16 : 0.05)))
                .shadow(color: .black.opacity(0.1), radius: 2.5, y: 1)
        )
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(color.opacity(flashed ? 1 : 0.35), lineWidth: flashed ? 2 : 1))
    }
}

extension Card where Accessory == EmptyView {
    init(color: Color, title: String, hint: String, flashed: Bool = false,
         @ViewBuilder badge: () -> Badge, @ViewBuilder content: () -> Content) {
        self.init(color: color, title: title, hint: hint, flashed: flashed, badge: badge, accessory: { EmptyView() }, content: content)
    }
}
