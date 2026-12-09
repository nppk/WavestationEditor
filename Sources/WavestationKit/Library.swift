import Foundation

/// What is known about one bank. Each kind is nil until it has been received
/// from the synth or imported from a file.
public struct WSBankData: Equatable {
    public var performances: [WSPerformance]?
    public var patches: [WSPatch]?
    public var waveSequences: WSWaveSequenceBank?

    public init() {}

    public var isEmpty: Bool { performances == nil && patches == nil && waveSequences == nil }

    public func has(_ kind: WSKind) -> Bool {
        switch kind {
        case .performance: return performances != nil
        case .patch: return patches != nil
        case .waveSequence: return waveSequences != nil
        }
    }
}

/// The working set of banks, keyed by wire bank byte. Its file format is a plain
/// .syx file: one bank dump per kind per bank, exactly what the synth sends.
public struct WSLibrary: Equatable {
    public var banks: [UInt8: WSBankData] = [:]

    public init() {}

    public func has(_ kind: WSKind, bank: UInt8) -> Bool {
        banks[bank]?.has(kind) ?? false
    }

    /// Stores a dump. Returns false when a single-slot dump targets a bank that
    /// has not been loaded, since there is nothing to put the rest of the bank in.
    @discardableResult
    public mutating func apply(_ dump: WSDump) -> Bool {
        switch dump {
        case .patchBank(let bank, let patches):
            banks[bank, default: WSBankData()].patches = patches
        case .performanceBank(let bank, let performances):
            banks[bank, default: WSBankData()].performances = performances
        case .waveSequenceBank(let bank, let sequences):
            banks[bank, default: WSBankData()].waveSequences = sequences
        case .singlePatch(let bank, let number, let patch):
            guard banks[bank]?.patches?.indices.contains(Int(number)) == true else { return false }
            banks[bank]?.patches?[Int(number)] = patch
        case .singlePerformance(let bank, let number, let performance):
            guard banks[bank]?.performances?.indices.contains(Int(number)) == true else { return false }
            banks[bank]?.performances?[Int(number)] = performance
        }
        return true
    }

    public func dump(_ kind: WSKind, bank: UInt8) -> WSDump? {
        guard let data = banks[bank] else { return nil }
        switch kind {
        case .performance: return data.performances.map { .performanceBank(bank: bank, performances: $0) }
        case .patch: return data.patches.map { .patchBank(bank: bank, patches: $0) }
        case .waveSequence: return data.waveSequences.map { .waveSequenceBank(bank: bank, sequences: $0) }
        }
    }

    /// Dumps for one bank, or for every bank. Wave sequences go first, then
    /// patches, then performances, so each dump's references already exist when
    /// the synth loads it.
    public func dumps(bank only: UInt8? = nil) -> [WSDump] {
        let order: [WSKind] = [.waveSequence, .patch, .performance]
        return banks.keys.sorted()
            .filter { only == nil || $0 == only }
            .flatMap { bank in order.compactMap { dump($0, bank: bank) } }
    }

    public func syx(bank only: UInt8? = nil, channel: UInt8 = 0) -> Data {
        Data(dumps(bank: only).flatMap { $0.message(channel: channel).bytes })
    }

    public struct ImportReport: Equatable {
        public var applied: [String] = []
        public var skipped: [String] = []
        public var checksumFailures = 0

        public init() {}

        public var isEmpty: Bool { applied.isEmpty && skipped.isEmpty }
    }

    /// Merges every dump in a .syx stream, replacing whatever the library held for
    /// the same bank and kind.
    public mutating func importSyx(_ data: Data) -> ImportReport {
        var report = ImportReport()
        for bytes in SysEx.split(data) {
            guard let message = WSMessage(bytes: bytes) else {
                report.skipped.append("a message that is not for a Wavestation")
                continue
            }
            ingest(message, into: &report)
        }
        return report
    }

    /// Stores whatever bank or slot data one message carries, recording the outcome.
    public mutating func ingest(_ message: WSMessage, into report: inout ImportReport) {
        do {
            let decoded = try WSDump.decodeAny(message)
            if decoded.isEmpty {
                report.skipped.append("\(WSFunction.name(message.function)) (not supported yet)")
                return
            }
            if decoded.contains(where: { !$0.checksumValid }) { report.checksumFailures += 1 }
            for item in decoded {
                if apply(item.dump) {
                    report.applied.append(item.dump.summary)
                } else {
                    report.skipped.append("\(item.dump.summary): its bank is not loaded")
                }
            }
        } catch {
            report.skipped.append("\(WSFunction.name(message.function)): \(error.localizedDescription)")
        }
    }
}
