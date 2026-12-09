import Foundation

/// A decoded data dump.
public enum WSDump: Equatable {
    case patchBank(bank: UInt8, patches: [WSPatch])
    case performanceBank(bank: UInt8, performances: [WSPerformance])
    case waveSequenceBank(bank: UInt8, sequences: WSWaveSequenceBank)
    case singlePatch(bank: UInt8, number: UInt8, patch: WSPatch)
    case singlePerformance(bank: UInt8, number: UInt8, performance: WSPerformance)

    public var summary: String {
        switch self {
        case .patchBank(let bank, let patches):
            return "\(WSBanks.name(wire: bank)) patches (\(patches.count))"
        case .performanceBank(let bank, let performances):
            return "\(WSBanks.name(wire: bank)) performances (\(performances.count))"
        case .waveSequenceBank(let bank, _):
            return "\(WSBanks.name(wire: bank)) wave sequences"
        case .singlePatch(let bank, let number, let patch):
            return "patch \(WSBanks.name(wire: bank)):\(number) “\(patch.name)”"
        case .singlePerformance(let bank, let number, let performance):
            return "performance \(WSBanks.name(wire: bank)):\(number) “\(performance.name)”"
        }
    }
}

public struct WSDecodedDump: Equatable {
    public let dump: WSDump
    /// False when the trailing checksum is missing or does not match.
    public let checksumValid: Bool
}

extension WSDump {
    /// Decodes a dump message. Returns nil for message types this app does not
    /// interpret (system setup, multi setups, all-data dumps, parameter changes…).
    public static func decode(_ message: WSMessage) throws -> WSDecodedDump? {
        let body = message.body
        switch message.function {
        case WSFunction.patchBankDump:
            let count = WSKind.patch.slotsPerBank
            let (data, ok) = try payload(body, header: 1, bytes: count * WSPatch.size, what: "Patch bank dump")
            let patches = try (0 ..< count).map { try WSPatch(raw: Array(data[$0 * WSPatch.size ..< ($0 + 1) * WSPatch.size])) }
            return WSDecodedDump(dump: .patchBank(bank: body[0], patches: patches), checksumValid: ok)

        case WSFunction.performanceBankDump:
            let count = WSKind.performance.slotsPerBank
            let (data, ok) = try payload(body, header: 1, bytes: count * WSPerformance.size, what: "Performance bank dump")
            let performances = try (0 ..< count).map {
                try WSPerformance(raw: Array(data[$0 * WSPerformance.size ..< ($0 + 1) * WSPerformance.size]))
            }
            return WSDecodedDump(dump: .performanceBank(bank: body[0], performances: performances), checksumValid: ok)

        case WSFunction.waveSequenceBankDump:
            let (data, ok) = try payload(body, header: 1, bytes: WSWaveSequenceBank.size, what: "Wave sequence bank dump")
            return WSDecodedDump(dump: .waveSequenceBank(bank: body[0], sequences: try WSWaveSequenceBank(raw: data)), checksumValid: ok)

        case WSFunction.singlePatchDump:
            let (data, ok) = try payload(body, header: 2, bytes: WSPatch.size, what: "Patch dump")
            return WSDecodedDump(dump: .singlePatch(bank: body[0], number: body[1], patch: try WSPatch(raw: data)), checksumValid: ok)

        case WSFunction.singlePerformanceDump:
            let (data, ok) = try payload(body, header: 2, bytes: WSPerformance.size, what: "Performance dump")
            return WSDecodedDump(
                dump: .singlePerformance(bank: body[0], number: body[1], performance: try WSPerformance(raw: data)),
                checksumValid: ok)

        default:
            return nil
        }
    }

    /// Decodes an All Data dump (function 50h) into the six bank dumps it carries.
    ///
    /// Korg's all_data structure is: system, multi setups, micro-tune scales and
    /// performance map, followed by RAM1 and RAM2 performances, RAM1 and RAM2
    /// patches, and RAM1 and RAM2 wave sequences. The six banks are read from the
    /// end of the structure, so the sizes of the global blocks in front of them do
    /// not need to be known. (RAM3 travels in separate bank dumps that follow.)
    public static func decodeAllData(_ message: WSMessage) throws -> [WSDecodedDump] {
        let perfBytes = WSKind.performance.slotsPerBank * WSPerformance.size
        let patchBytes = WSKind.patch.slotsPerBank * WSPatch.size
        let tail = 2 * perfBytes + 2 * patchBytes + 2 * WSWaveSequenceBank.size

        let body = message.body
        guard body.count % 2 == 1, body.count - 1 >= tail * 2 else {
            throw WSError.unexpectedSize(what: "All data dump", expected: tail, got: max(0, body.count - 1) / 2)
        }
        let nibbles = body[0 ..< body.count - 1]
        let ok = body[body.count - 1] == SysEx.checksum(nibbles)
        let data = try SysEx.denibblize(nibbles)

        var offset = data.count - tail
        func take(_ count: Int) -> [UInt8] {
            defer { offset += count }
            return Array(data[offset ..< offset + count])
        }
        func performances() throws -> [WSPerformance] {
            let block = take(perfBytes)
            return try stride(from: 0, to: perfBytes, by: WSPerformance.size).map {
                try WSPerformance(raw: Array(block[$0 ..< $0 + WSPerformance.size]))
            }
        }
        func patches() throws -> [WSPatch] {
            let block = take(patchBytes)
            return try stride(from: 0, to: patchBytes, by: WSPatch.size).map {
                try WSPatch(raw: Array(block[$0 ..< $0 + WSPatch.size]))
            }
        }
        let dumps: [WSDump] = [
            .performanceBank(bank: 0, performances: try performances()),
            .performanceBank(bank: 1, performances: try performances()),
            .patchBank(bank: 0, patches: try patches()),
            .patchBank(bank: 1, patches: try patches()),
            .waveSequenceBank(bank: 0, sequences: try WSWaveSequenceBank(raw: take(WSWaveSequenceBank.size))),
            .waveSequenceBank(bank: 1, sequences: try WSWaveSequenceBank(raw: take(WSWaveSequenceBank.size))),
        ]
        return dumps.map { WSDecodedDump(dump: $0, checksumValid: ok) }
    }

    /// Every bank or slot dump a message carries: one for the ordinary dumps, six
    /// for an All Data dump, none for message types this app does not interpret.
    public static func decodeAny(_ message: WSMessage) throws -> [WSDecodedDump] {
        if message.function == WSFunction.allDataDump { return try decodeAllData(message) }
        return try decode(message).map { [$0] } ?? []
    }

    /// The dump as a message ready to send or save, nibblized and checksummed.
    public func message(channel: UInt8 = 0) -> WSMessage {
        switch self {
        case .patchBank(let bank, let patches):
            return Self.build(WSFunction.patchBankDump, header: [bank], data: patches.flatMap(\.raw), channel: channel)
        case .performanceBank(let bank, let performances):
            return Self.build(WSFunction.performanceBankDump, header: [bank], data: performances.flatMap(\.raw), channel: channel)
        case .waveSequenceBank(let bank, let sequences):
            return Self.build(WSFunction.waveSequenceBankDump, header: [bank], data: sequences.raw, channel: channel)
        case .singlePatch(let bank, let number, let patch):
            return Self.build(WSFunction.singlePatchDump, header: [bank, number], data: patch.raw, channel: channel)
        case .singlePerformance(let bank, let number, let performance):
            return Self.build(WSFunction.singlePerformanceDump, header: [bank, number], data: performance.raw, channel: channel)
        }
    }

    private static func build(_ function: UInt8, header: [UInt8], data: [UInt8], channel: UInt8) -> WSMessage {
        let nibbles = SysEx.nibblize(data)
        return WSMessage(channel: channel, function: function, body: header + nibbles + [SysEx.checksum(nibbles[...])])
    }

    /// `header` is the number of bank/number bytes before the nibble data. Getting
    /// it wrong by one pairs every nibble with the wrong partner and still decodes,
    /// so the size check here is strict.
    private static func payload(_ body: [UInt8], header: Int, bytes expected: Int, what: String) throws -> ([UInt8], Bool) {
        let nibbleCount = expected * 2
        let available = body.count - header
        guard available == nibbleCount || available == nibbleCount + 1 else {
            throw WSError.unexpectedSize(what: what, expected: expected, got: max(0, available - 1) / 2)
        }
        let nibbles = body[header ..< header + nibbleCount]
        let data = try SysEx.denibblize(nibbles)
        let ok = available == nibbleCount + 1 && body[header + nibbleCount] == SysEx.checksum(nibbles)
        return (data, ok)
    }
}

// MARK: - Requests

public enum WSRequest {
    public static func bank(_ kind: WSKind, bank: UInt8, channel: UInt8) -> WSMessage {
        let function: UInt8
        switch kind {
        case .patch: function = WSFunction.patchBankRequest
        case .performance: function = WSFunction.performanceBankRequest
        case .waveSequence: function = WSFunction.waveSequenceBankRequest
        }
        return WSMessage(channel: channel, function: function, body: [bank])
    }

    /// The dump function a bank request is answered with.
    public static func reply(for kind: WSKind) -> UInt8 {
        switch kind {
        case .patch: return WSFunction.patchBankDump
        case .performance: return WSFunction.performanceBankDump
        case .waveSequence: return WSFunction.waveSequenceBankDump
        }
    }
}
