import Foundation

// Korg Wavestation System Exclusive wire format.
//
//   F0 42 3n 28 <function> [bank] [number] <nibble data ...> <checksum> F7
//
//   42h = Korg, 3n = format 3 + global MIDI channel n (0-based), 28h = Wavestation family.
//
// Data bytes travel as two MIDI bytes each, LOW nibble first. The checksum is the
// sum of the nibble bytes, masked to 7 bits. 16-bit values inside the records are
// big-endian.
//
// Provenance: the header, message type codes, nibble format and request layouts
// are checked against Korg's "MIDI System Exclusive Format" appendix (Annexe 3 of
// the reference guide, the edition covering the keyboard, EX, A/D and SR). Record
// sizes and the checksum rule (the appendix names a checksum byte but not how it
// is computed) come from two open-source implementations that agree and were
// tested by their authors on hardware: Edisyn's Wavestation SR editor and kwsed.

public enum WSError: Error, LocalizedError, Equatable {
    case badNibble(UInt8)
    case unexpectedSize(what: String, expected: Int, got: Int)
    /// A dump from the synth arrived with bytes missing.
    case dataLost(what: String, expected: Int, got: Int)
    case timeout(String)
    case device(String)
    case midi(String)
    case busy

    public var errorDescription: String? {
        switch self {
        case .badNibble(let b):
            return String(format: "Corrupt dump: 0x%02X is not a nibble.", b)
        case .unexpectedSize(let what, let expected, let got):
            return "\(what) has the wrong size: expected \(expected) bytes of data, got \(got)."
        case .dataLost(let what, let expected, let got):
            return "\(what) arrived incomplete: \(got) of \(expected) bytes of data. The synth sent it, but bytes were lost on the way in. Some MIDI interfaces cannot keep up with long SysEx dumps; try another interface or MIDI input."
        case .timeout(let what):
            return "No reply from the Wavestation (\(what)). Check the MIDI cables, the selected ports and the global channel."
        case .device(let text):
            return "The Wavestation reported: \(text)."
        case .midi(let text):
            return text
        case .busy:
            return "Another MIDI transfer is still running."
        }
    }
}

/// Function codes (the byte after the 28h model ID).
public enum WSFunction {
    // Requests
    public static let multiSetupRequest: UInt8 = 0x06
    public static let waveSequenceBankRequest: UInt8 = 0x0C
    public static let systemSetupRequest: UInt8 = 0x0E
    public static let allDataRequest: UInt8 = 0x0F
    public static let singlePatchRequest: UInt8 = 0x10
    public static let patchWrite: UInt8 = 0x11
    public static let singlePerformanceRequest: UInt8 = 0x19
    public static let performanceWrite: UInt8 = 0x1A
    public static let patchBankRequest: UInt8 = 0x1C
    public static let performanceBankRequest: UInt8 = 0x1D
    // Status replies
    public static let writeCompleted: UInt8 = 0x21
    public static let writeError: UInt8 = 0x22
    public static let dataLoadCompleted: UInt8 = 0x23
    public static let dataLoadError: UInt8 = 0x24
    // Dumps
    public static let singlePatchDump: UInt8 = 0x40
    public static let parameterChange: UInt8 = 0x41
    public static let parameterChangeExpanded: UInt8 = 0x42
    public static let singlePerformanceDump: UInt8 = 0x49
    public static let patchBankDump: UInt8 = 0x4C
    public static let performanceBankDump: UInt8 = 0x4D
    public static let allDataDump: UInt8 = 0x50
    public static let systemSetupDump: UInt8 = 0x51
    public static let waveSequenceBankDump: UInt8 = 0x54
    public static let multiSetupDump: UInt8 = 0x55
    public static let multiSetupExpandedDump: UInt8 = 0x5E

    public static let errors: Set<UInt8> = [writeError, dataLoadError]

    public static func name(_ function: UInt8) -> String {
        switch function {
        case multiSetupRequest: return "multi setup request"
        case waveSequenceBankRequest: return "wave sequence bank request"
        case systemSetupRequest: return "system setup request"
        case allDataRequest: return "all data request"
        case singlePatchRequest: return "single patch request"
        case patchWrite: return "patch write"
        case singlePerformanceRequest: return "single performance request"
        case performanceWrite: return "performance write"
        case patchBankRequest: return "patch bank request"
        case performanceBankRequest: return "performance bank request"
        case writeCompleted: return "write completed"
        case writeError: return "write error"
        case dataLoadCompleted: return "data load completed"
        case dataLoadError: return "data load error"
        case singlePatchDump: return "single patch dump"
        case parameterChange: return "parameter change"
        case parameterChangeExpanded: return "parameter change (expanded)"
        case singlePerformanceDump: return "single performance dump"
        case patchBankDump: return "patch bank dump"
        case performanceBankDump: return "performance bank dump"
        case allDataDump: return "all data dump"
        case systemSetupDump: return "system setup dump"
        case waveSequenceBankDump: return "wave sequence bank dump"
        case multiSetupDump: return "multi setup dump"
        case multiSetupExpandedDump: return "multi setup dump (expanded)"
        default: return String(format: "function 0x%02X", function)
        }
    }
}

/// One Wavestation SysEx message, with the F0 42 3n 28 header and F7 stripped.
public struct WSMessage: Equatable {
    /// Global MIDI channel, 0-based.
    public var channel: UInt8
    public var function: UInt8
    /// Everything between the function byte and F7.
    public var body: [UInt8]

    public init(channel: UInt8 = 0, function: UInt8, body: [UInt8] = []) {
        self.channel = channel & 0x0F
        self.function = function
        self.body = body
    }

    /// Parses a complete F0…F7 message. Returns nil for anything that is not a
    /// Wavestation message (other Korg models share the 42h manufacturer byte).
    public init?(bytes: [UInt8]) {
        guard bytes.count >= 6,
              bytes[0] == 0xF0, bytes[bytes.count - 1] == 0xF7,
              bytes[1] == 0x42, bytes[2] & 0xF0 == 0x30, bytes[3] == 0x28
        else { return nil }
        channel = bytes[2] & 0x0F
        function = bytes[4]
        body = Array(bytes[5 ..< bytes.count - 1])
    }

    public var bytes: [UInt8] {
        [0xF0, 0x42, 0x30 | (channel & 0x0F), 0x28, function] + body + [0xF7]
    }
}

public enum SysEx {
    /// Universal Device Inquiry, sent to all channels.
    public static let identityRequest: [UInt8] = [0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7]

    /// Each byte becomes two: low nibble, then high nibble.
    public static func nibblize(_ data: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(data.count * 2)
        for byte in data {
            out.append(byte & 0x0F)
            out.append(byte >> 4)
        }
        return out
    }

    public static func denibblize(_ nibbles: ArraySlice<UInt8>) throws -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(nibbles.count / 2)
        var index = nibbles.startIndex
        while index + 1 < nibbles.endIndex {
            let low = nibbles[index], high = nibbles[index + 1]
            guard low <= 0x0F else { throw WSError.badNibble(low) }
            guard high <= 0x0F else { throw WSError.badNibble(high) }
            out.append(low | (high << 4))
            index += 2
        }
        return out
    }

    /// 7-bit sum of the nibble bytes.
    public static func checksum(_ nibbles: ArraySlice<UInt8>) -> UInt8 {
        UInt8(nibbles.reduce(0) { ($0 + Int($1)) & 0x7F })
    }

    /// Splits a raw byte stream (for example a .syx file) into complete F0…F7
    /// messages, ignoring anything between them.
    public static func split(_ data: Data) -> [[UInt8]] {
        var messages = [[UInt8]]()
        var current: [UInt8]?
        for byte in data {
            if byte == 0xF0 {
                current = [0xF0]
            } else if byte == 0xF7 {
                if var message = current {
                    message.append(0xF7)
                    messages.append(message)
                }
                current = nil
            } else if byte >= 0x80 {
                // Real-time bytes may be interleaved; any other status byte aborts.
                if byte < 0xF8 { current = nil }
            } else {
                current?.append(byte)
            }
        }
        return messages
    }
}
