import Foundation

// Record layouts (bytes, after de-nibblizing):
//
//   Performance  181 = 16 name + 21 effects + 8 parts × 18
//   Patch        426 = 16 name + 74 settings + 4 oscillators × 84
//   Wave sequence bank 8784 = 32 headers × 16 + 501 steps × 16 + 32 names × 8
//
// Only the fields the librarian needs are interpreted. Everything else is kept
// byte-for-byte, so a record read from the synth is written back unchanged.

enum WSName {
    static let length = 16

    static func decode(_ field: ArraySlice<UInt8>) -> String {
        var chars = [Character]()
        for byte in field {
            if byte == 0 { break }
            chars.append((32 ... 126).contains(byte) ? Character(UnicodeScalar(byte)) : " ")
        }
        var text = String(chars)
        while text.hasSuffix(" ") { text.removeLast() }
        return text
    }

    /// Encodes into a 16-byte field, keeping the padding convention the existing
    /// field uses: patches are space-padded to 16; performances are 15 characters
    /// plus a NUL.
    static func encode(_ name: String, existing: ArraySlice<UInt8>, nulTerminated defaultNul: Bool) -> [UInt8] {
        let firstNul = existing.firstIndex(of: 0).map { $0 - existing.startIndex }
        let blank = existing.allSatisfy { $0 == 0 }
        let usesNul = blank ? defaultNul : firstNul != nil
        let padWithNul = !blank && firstNul != nil && firstNul! < length - 1
        let limit = usesNul ? length - 1 : length

        var bytes = name.unicodeScalars.prefix(limit).map { scalar -> UInt8 in
            (32 ... 126).contains(scalar.value) ? UInt8(scalar.value) : 0x20
        }
        while bytes.count < limit { bytes.append(padWithNul ? 0 : 0x20) }
        if usesNul { bytes.append(0) }
        return bytes
    }
}

private func u16(_ raw: [UInt8], _ at: Int) -> Int {
    (Int(raw[at]) << 8) | Int(raw[at + 1])
}

// MARK: - Patch

public struct WSWaveRef: Equatable {
    public let oscillator: Int
    /// Bank in the records' own numbering; see `WSBanks.wire(forInterior:)`.
    public let interiorBank: Int
    public let number: Int
    /// Numbers below 32 select a wave sequence in that bank; 32 and up are ROM waves.
    public var isWaveSequence: Bool { number >= 0 && number < 32 }
}

public struct WSPatch: Equatable {
    public static let size = 426
    static let oscBase = 90
    static let oscSize = 84

    public internal(set) var raw: [UInt8]

    public init(raw: [UInt8]) throws {
        guard raw.count == Self.size else {
            throw WSError.unexpectedSize(what: "Patch", expected: Self.size, got: raw.count)
        }
        self.raw = raw
    }

    public var name: String {
        get { WSName.decode(raw[0 ..< WSName.length]) }
        set { raw.replaceSubrange(0 ..< WSName.length, with: WSName.encode(newValue, existing: raw[0 ..< WSName.length], nulTerminated: false)) }
    }

    /// 1 (single), 2 (double) or 4 (quad) oscillators.
    public var oscillatorCount: Int {
        switch raw[86] {
        case 0: return 1
        case 1: return 2
        default: return 4
        }
    }

    /// Indexes of the oscillators in use: A; A and C; or all four.
    public var activeWaves: [Int] {
        switch oscillatorCount {
        case 1: return [0]
        case 2: return [0, 2]
        default: return [0, 1, 2, 3]
        }
    }

    /// The waves of the oscillators that are in use.
    public var waves: [WSWaveRef] {
        let bankExp = raw[88]
        return activeWaves.map { osc in
            let at = Self.oscBase + osc * Self.oscSize
            let low = Int(raw[at + 2] & 3)
            let bitA = (bankExp >> UInt8(osc)) & 1
            let bitB = (bankExp >> UInt8(osc + 4)) & 1
            let bank = low + (bitB == 1 ? 8 : (bitA == 1 ? 4 : 0))
            let number = u16(raw, at + 3) + Int(Int8(bitPattern: raw[at + 83]))
            return WSWaveRef(oscillator: osc, interiorBank: bank, number: number)
        }
    }
}

// MARK: - Performance

public struct WSPart: Equatable {
    public let index: Int
    /// Bank in the records' own numbering; see `WSBanks.wire(forInterior:)`.
    public let interiorBank: Int
    public let patch: Int
    public var isUsed: Bool { patch < WSKind.patch.slotsPerBank }
}

public struct WSPerformance: Equatable {
    public static let size = 181
    private static let partBase = 37
    private static let partSize = 18

    public private(set) var raw: [UInt8]

    public init(raw: [UInt8]) throws {
        guard raw.count == Self.size else {
            throw WSError.unexpectedSize(what: "Performance", expected: Self.size, got: raw.count)
        }
        self.raw = raw
    }

    public var name: String {
        get { WSName.decode(raw[0 ..< WSName.length]) }
        set { raw.replaceSubrange(0 ..< WSName.length, with: WSName.encode(newValue, existing: raw[0 ..< WSName.length], nulTerminated: true)) }
    }

    /// All eight parts. A part's bank is split across two fields: the low two bits
    /// of the bank byte, extended by the top two bits of the part-mode byte.
    public var parts: [WSPart] {
        (0 ..< 8).map { index in
            let at = Self.partBase + index * Self.partSize
            let bank = Int(raw[at] & 3) + Int((raw[at + 4] >> 6) & 3) * 4
            return WSPart(index: index, interiorBank: bank, patch: Int(raw[at + 1]))
        }
    }

    public var usedParts: [WSPart] { parts.filter(\.isUsed) }

    /// One raw byte of a part (0 bank, 1 patch, 2 level, 4 mode, 5 low key, 6 high key,
    /// 7 low velocity, 8 high velocity, 9 transpose, 10 detune, 16 and 17 delay).
    public func partByte(_ part: Int, _ offset: Int) -> UInt8 {
        raw[Self.partBase + part * Self.partSize + offset]
    }

    /// A part's transpose in semitones.
    public func partTranspose(_ part: Int) -> Int {
        Int(Int8(bitPattern: raw[Self.partBase + part * Self.partSize + 9]))
    }

    /// A part's level, 0–99.
    public func partLevel(_ part: Int) -> Int { Int(partByte(part, 2)) }

    /// The lowest and highest key (MIDI note numbers) a part answers to.
    public func partKeyZone(_ part: Int) -> (low: Int, high: Int) {
        (Int(partByte(part, 5)), Int(partByte(part, 6)))
    }

    /// The lowest and highest velocity a part answers to.
    public func partVelocityZone(_ part: Int) -> (low: Int, high: Int) {
        (Int(partByte(part, 7)), Int(partByte(part, 8)))
    }

    /// A part's detune in cents.
    public func partDetune(_ part: Int) -> Int {
        Int(Int8(bitPattern: partByte(part, 10)))
    }

    /// How long a part waits after the key goes down, in milliseconds.
    public func partDelay(_ part: Int) -> Int {
        Int(partByte(part, 16)) << 8 | Int(partByte(part, 17))
    }

    /// How a part's voices are given out.
    public enum KeyAssign: Equatable {
        case polyphonic, unisonRetrigger, unisonLegato, unknown
    }

    /// Bits 2 and 3 of a part's mode byte.
    public func partKeyAssign(_ part: Int) -> KeyAssign {
        switch (partByte(part, 4) >> 2) & 3 {
        case 1: return .polyphonic
        case 2: return .unisonRetrigger
        case 3: return .unisonLegato
        default: return .unknown
        }
    }

    /// A part that is not in use, as the factory performances store one.
    private static let unusedPart: [UInt8] = [0x00, 0xFF, 0x63, 0x32, 0x34, 0x00, 0x7F, 0x01, 0x7F, 0, 0, 0, 0, 0, 0xFF, 0x01, 0, 0]

    /// This performance with the given parts (counted from 0) taken out of
    /// use, for muting them. Sent to the edit buffer, such parts were silent
    /// on an A/D (OS 1.25), measured at its audio output.
    public func silencing(_ parts: Set<Int>) -> WSPerformance {
        var copy = self
        for part in parts where (0 ..< 8).contains(part) {
            let at = Self.partBase + part * Self.partSize
            copy.raw.replaceSubrange(at ..< at + Self.partSize, with: Self.unusedPart)
        }
        return copy
    }

    /// This performance reduced to part 1 alone at full level over the whole
    /// keyboard, for hearing one patch by itself. The effects stay as they are.
    /// Which patch part 1 plays is set separately.
    public func audition() -> WSPerformance {
        var copy = self
        copy.name = "WS Audition"
        // A plain part in use, as the factory performances store one.
        let unused = Self.unusedPart
        let plain: [UInt8] = [0x00, 0x00, 0x63, 0x32, 0x35, 0x00, 0x7F, 0x01, 0x7F, 0, 0, 0, 0, 0, 0x09, 0x00, 0, 0]
        for part in 0 ..< 8 {
            let at = Self.partBase + part * Self.partSize
            copy.raw.replaceSubrange(at ..< at + Self.partSize, with: part == 0 ? plain : unused)
        }
        return copy
    }
}

// MARK: - Wave sequences

public struct WSWaveSequenceBank: Equatable {
    public static let size = 8784
    public static let sequenceCount = 32
    public static let stepCount = 501
    private static let nameBase = 32 * 16 + 501 * 16 // 8528
    private static let nameSize = 8

    public internal(set) var raw: [UInt8]

    public init(raw: [UInt8]) throws {
        guard raw.count == Self.size else {
            throw WSError.unexpectedSize(what: "Wave sequence bank", expected: Self.size, got: raw.count)
        }
        self.raw = raw
    }

    public var names: [String] {
        (0 ..< Self.sequenceCount).map { index in
            let at = Self.nameBase + index * Self.nameSize
            return WSName.decode(raw[at ..< at + Self.nameSize])
        }
    }

    /// Start step and loop points of one sequence (indexes into the shared step pool).
    public func header(_ sequence: Int) -> (startStep: Int, loopStart: Int, loopEnd: Int, loopCount: Int) {
        let at = sequence * 16
        return (Int(raw[at + 7]), Int(raw[at + 4]), Int(raw[at + 5]), Int(raw[at + 6]))
    }
}
