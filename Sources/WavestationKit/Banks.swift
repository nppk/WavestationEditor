import Foundation

public enum WSKind: String, CaseIterable, Identifiable, Hashable {
    case performance, patch, waveSequence

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .performance: return "Performances"
        case .patch: return "Patches"
        case .waveSequence: return "Wave Sequences"
        }
    }

    public var singular: String {
        switch self {
        case .performance: return "performance"
        case .patch: return "patch"
        case .waveSequence: return "wave sequence"
        }
    }

    public var slotsPerBank: Int {
        switch self {
        case .performance: return 50
        case .patch: return 35
        case .waveSequence: return 32
        }
    }
}

public struct WSBank: Identifiable, Hashable {
    /// The bank byte requests and dumps carry. Not the display order:
    /// RAM3 is 4, and the card sits at 3.
    public let wire: UInt8
    public let name: String
    public let writable: Bool
    public var id: UInt8 { wire }
}

public enum WSBanks {
    /// The Wavestation A/D: three RAM banks, one ROM bank and the card slot.
    public static let ad: [WSBank] = [
        WSBank(wire: 0, name: "RAM1", writable: true),
        WSBank(wire: 1, name: "RAM2", writable: true),
        WSBank(wire: 4, name: "RAM3", writable: true),
        WSBank(wire: 2, name: "ROM", writable: false),
        WSBank(wire: 3, name: "CARD", writable: true),
    ]

    public static func name(wire: UInt8) -> String {
        ad.first { $0.wire == wire }?.name ?? "Bank \(wire)"
    }

    /// Records refer to banks with their own numbering ("Bank_Exp"), which differs
    /// from the wire byte for banks above 3. This table is the SR's mapping as
    /// decoded by kwsed; the A/D only uses the entries that land on its five banks.
    /// Not yet confirmed against an A/D, so it is used for display only.
    private static let interiorToWire: [UInt8] = [0, 1, 2, 3, 5, 6, 4, 7, 8, 9, 10, 11]

    public static func wire(forInterior bank: Int) -> UInt8? {
        interiorToWire.indices.contains(bank) ? interiorToWire[bank] : nil
    }

    public static func name(interior bank: Int) -> String {
        guard let wire = wire(forInterior: bank) else { return "Bank ?\(bank)" }
        return name(wire: wire)
    }
}
