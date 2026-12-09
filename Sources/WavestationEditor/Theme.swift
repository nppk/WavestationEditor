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
