import Foundation

public struct WSIdentity: Equatable {
    /// Global MIDI channel the unit reported, 0-based.
    public let channel: UInt8
    public let isWavestation: Bool
}

/// Request/reply conversations with the synth. One transfer at a time.
@MainActor
public final class WSDevice {
    public let midi: MIDIManager
    /// Global MIDI channel, 0-based. Requests on any other channel are ignored by the unit.
    public var channel: UInt8 = 0

    private struct Waiter {
        let id: UUID
        let match: ([UInt8]) -> Bool
        let continuation: CheckedContinuation<[UInt8]?, Never>
    }

    private var waiter: Waiter?

    public init(midi: MIDIManager) {
        self.midi = midi
        midi.onSysEx = { [weak self] bytes in
            MainActor.assumeIsolated { self?.received(bytes) }
        }
    }

    /// A Wavestation message arrived that nobody asked for — typically a dump
    /// started from the synth's own MIDI → SYSEX page.
    public var onUnsolicited: ((WSMessage) -> Void)?

    private func received(_ bytes: [UInt8]) {
        if let current = waiter, current.match(bytes) {
            waiter = nil
            current.continuation.resume(returning: bytes)
        } else if let message = WSMessage(bytes: bytes) {
            onUnsolicited?(message)
        }
    }

    /// Sends `bytes` and waits for the first incoming message `match` accepts.
    /// Returns nil on timeout.
    private func exchange(send bytes: [UInt8], timeout: TimeInterval, match: @escaping ([UInt8]) -> Bool) async throws -> [UInt8]? {
        guard waiter == nil else { throw WSError.busy }
        guard midi.hasDestination else { throw WSError.midi("No MIDI output is selected.") }
        guard midi.hasSource else { throw WSError.midi("No MIDI input is selected.") }

        var sendError: Error?
        let reply: [UInt8]? = await withCheckedContinuation { continuation in
            // The waiter is registered before anything is sent, so a fast reply cannot be missed.
            let id = UUID()
            waiter = Waiter(id: id, match: match, continuation: continuation)
            do {
                try midi.send(bytes)
            } catch {
                sendError = error
                waiter = nil
                continuation.resume(returning: nil)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let current = self.waiter, current.id == id else { return }
                    self.waiter = nil
                    current.continuation.resume(returning: nil)
                }
            }
        }
        if let sendError { throw sendError }
        return reply
    }

    private static func isWavestation(_ bytes: [UInt8], functions: Set<UInt8>) -> Bool {
        guard let message = WSMessage(bytes: bytes) else { return false }
        return functions.contains(message.function)
    }

    // MARK: Operations

    /// Reads one bank of one kind. Nothing on the synth changes.
    public func fetch(_ kind: WSKind, bank: UInt8) async throws -> WSDecodedDump {
        let expected = WSRequest.reply(for: kind)
        let request = WSRequest.bank(kind, bank: bank, channel: channel)
        // The longest dump (patches, ~30 kB) takes about ten seconds at MIDI speed.
        let reply = try await exchange(send: request.bytes, timeout: 30) {
            Self.isWavestation($0, functions: WSFunction.errors.union([expected]))
        }
        guard let reply, let message = WSMessage(bytes: reply) else {
            throw WSError.timeout("\(WSBanks.name(wire: bank)) \(kind.title.lowercased())")
        }
        if WSFunction.errors.contains(message.function) {
            throw WSError.device(WSFunction.name(message.function))
        }
        do {
            guard let decoded = try WSDump.decode(message) else {
                throw WSError.device("an unexpected \(WSFunction.name(message.function))")
            }
            return decoded
        } catch WSError.unexpectedSize(let what, let expected, let got) where got < expected {
            throw WSError.dataLost(what: what, expected: expected, got: got)
        }
    }

    /// Reads one stored patch. Nothing on the synth changes.
    public func fetchPatch(bank: UInt8, number: UInt8) async throws -> WSPatch {
        let request = WSMessage(channel: channel, function: WSFunction.singlePatchRequest, body: [bank, number])
        let reply = try await exchange(send: request.bytes, timeout: 3) {
            Self.isWavestation($0, functions: WSFunction.errors.union([WSFunction.singlePatchDump]))
        }
        guard let reply, let message = WSMessage(bytes: reply) else {
            throw WSError.timeout("\(WSBanks.name(wire: bank)) patch \(number)")
        }
        if WSFunction.errors.contains(message.function) { throw WSError.device(WSFunction.name(message.function)) }
        guard case .singlePatch(_, _, let patch)? = try WSDump.decode(message)?.dump else {
            throw WSError.device("an unexpected \(WSFunction.name(message.function))")
        }
        return patch
    }

    /// The system setup block as raw bytes. Read-only.
    public func fetchSystemSetup() async throws -> [UInt8] {
        let request = WSMessage(channel: channel, function: WSFunction.systemSetupRequest)
        let reply = try await exchange(send: request.bytes, timeout: 2) {
            Self.isWavestation($0, functions: [WSFunction.systemSetupDump])
        }
        guard let reply, let message = WSMessage(bytes: reply), message.body.count >= 3 else {
            throw WSError.timeout("system setup")
        }
        return try SysEx.denibblize(message.body[0 ..< (message.body.count - 1) / 2 * 2])
    }

    public enum SendOutcome: Equatable {
        /// The synth confirmed it loaded the data.
        case acknowledged
        /// Everything was sent but the synth stayed silent.
        case noReply
    }

    /// Sends a dump to the synth. A bank dump overwrites that bank in the unit.
    public func send(_ dump: WSDump) async throws -> SendOutcome {
        let bytes = dump.message(channel: channel).bytes
        let done: Set<UInt8> = [WSFunction.dataLoadCompleted, WSFunction.writeCompleted]
        // Transmission time at MIDI speed (3125 bytes/s) plus time for the unit to store it.
        let timeout = Double(bytes.count) / 3125 + 8
        let reply = try await exchange(send: bytes, timeout: timeout) {
            Self.isWavestation($0, functions: WSFunction.errors.union(done))
        }
        guard let reply, let message = WSMessage(bytes: reply) else { return .noReply }
        if WSFunction.errors.contains(message.function) {
            throw WSError.device(WSFunction.name(message.function))
        }
        return .acknowledged
    }

    /// Universal Device Inquiry. The reply carries the unit's global channel.
    /// Korg documents the inquiry as addressed to a channel, so after the
    /// all-channels form each channel is tried in turn.
    public func identify() async throws -> WSIdentity? {
        for target in [UInt8(0x7F)] + Array(UInt8(0) ..< 16) {
            let request: [UInt8] = [0xF0, 0x7E, target, 0x06, 0x01, 0xF7]
            let reply = try await exchange(send: request, timeout: target == 0x7F ? 0.6 : 0.25) { bytes in
                bytes.count >= 8 && bytes[1] == 0x7E && bytes[3] == 0x06 && bytes[4] == 0x02
            }
            if let reply {
                return WSIdentity(channel: reply[2] & 0x0F, isWavestation: reply[5] == 0x42 && reply[6] == 0x28)
            }
        }
        return nil
    }

    /// Finds the unit's global channel (0-based): by identity inquiry, and failing
    /// that by asking for the small system setup dump on every channel. Read-only.
    public func findChannel() async throws -> UInt8? {
        if let identity = try await identify(), identity.isWavestation { return identity.channel }
        for candidate in UInt8(0) ..< 16 {
            let request = WSMessage(channel: candidate, function: WSFunction.systemSetupRequest).bytes
            let reply = try await exchange(send: request, timeout: 0.5) { WSMessage(bytes: $0) != nil }
            if let reply, let message = WSMessage(bytes: reply) { return message.channel }
        }
        return nil
    }
}
