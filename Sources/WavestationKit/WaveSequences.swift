import Foundation

// A wave sequence bank holds 32 sequence headers, a pool of 501 steps shared
// by all of them, and 32 names. Each sequence is a doubly linked chain through
// the pool:
//
//   header (16 bytes)  link, start link, loop start, loop end, loop count,
//                      start step, mod source, mod amount, dyno mod,
//                      start time, total time
//   step (16 bytes)    forward link, back link, loop link, wave, coarse, fine,
//                      crossfade, duration, level, mod index
//
// Step 0 ends every chain and is never part of one. A free step has FFFF as
// its forward link. The loop-start step carries FFFE as its loop link, the
// loop-end step carries the pool index of the loop-start step, every other
// step FFFF. Checked against the four banks of an A/D (OS 1.25): rewriting any
// of the 128 sequences unchanged reproduces the bank byte for byte, bar one
// factory sequence whose start link is stale.

/// One step of a wave sequence.
public struct WSWaveStep: Equatable {
    public static let gate = 500

    /// Wave number as oscillators use it: 32 is the first ROM wave.
    public var wave: Int
    /// Semitones, -24…24.
    public var coarse: Int
    public var fine: Int
    /// 0…998.
    public var crossfade: Int
    /// 1…499, or 500 for a step that lasts as long as the key is held (GATE).
    public var duration: Int
    /// 0…99.
    public var level: Int

    /// Bits of the wave field other than the number, kept as found.
    var waveFlags: UInt8 = 0x80
    /// Position table for start modulation. The synth derives it; it is kept as found.
    var modIndex: UInt8 = 127
    /// Whether the step was stored with the "expanded" wave encoding.
    var expanded = false

    public init(wave: Int = WSWaveNames.firstWaveNumber, coarse: Int = 0, fine: Int = 0,
                crossfade: Int = 0, duration: Int = 24, level: Int = 99) {
        self.wave = wave
        self.coarse = coarse
        self.fine = fine
        self.crossfade = crossfade
        self.duration = duration
        self.level = level
    }

    public var isGate: Bool { duration >= Self.gate }

    /// Two steps are the same when they sound the same; how the wave number
    /// happens to be encoded does not count.
    public static func == (a: WSWaveStep, b: WSWaveStep) -> Bool {
        a.wave == b.wave && a.coarse == b.coarse && a.fine == b.fine && a.crossfade == b.crossfade
            && a.duration == b.duration && a.level == b.level && a.waveFlags == b.waveFlags && a.modIndex == b.modIndex
    }

    init(record: ArraySlice<UInt8>) {
        let r = Array(record)
        var number = (Int(r[6] & 1) << 8) | Int(r[7])
        var tune = Int(Int8(bitPattern: r[8]))
        // Coarse values of 48 and up mark the expanded encoding: the real
        // tuning is 72 lower and the wave number 365 higher.
        expanded = tune >= 48
        if expanded {
            tune -= 72
            number += 365
        }
        wave = number
        coarse = tune
        fine = Int(Int8(bitPattern: r[9]))
        crossfade = (Int(r[10]) << 8) | Int(r[11])
        duration = (Int(r[12]) << 8) | Int(r[13])
        level = Int(r[14])
        waveFlags = r[6] & 0xFE
        modIndex = r[15]
    }

    /// The ten bytes after the three links.
    var recordTail: [UInt8] {
        let tune = max(-24, min(24, coarse))
        let number = max(0, wave)
        // Waves past 396 only fit the expanded encoding; a step that already
        // used it for a wave in its range keeps it.
        let useExpanded = number > 396 || (expanded && number >= 365)
        let stored = useExpanded ? number - 365 : number
        let fade = max(0, min(998, crossfade))
        let length = max(1, min(Self.gate, duration))
        return [
            waveFlags | UInt8((stored >> 8) & 1), UInt8(stored & 0xFF),
            UInt8(bitPattern: Int8(useExpanded ? tune + 72 : tune)),
            UInt8(bitPattern: Int8(max(-99, min(99, fine)))),
            UInt8(fade >> 8), UInt8(fade & 0xFF),
            UInt8(length >> 8), UInt8(length & 0xFF),
            UInt8(max(0, min(99, level))),
            modIndex,
        ]
    }
}

/// One wave sequence: its steps in playing order and how it loops.
public struct WSWaveSequence: Equatable {
    public static let infiniteRepeats = 127

    public var steps: [WSWaveStep]
    /// First and last step of the loop, counted from 0.
    public var loopStart: Int
    public var loopEnd: Int
    /// 0 is off, 1…126 a count, 127 forever.
    public var loopRepeats: Int
    public var backAndForth: Bool
    /// The step playback starts from, counted from 0.
    public var startStep: Int
    /// Index into `WSPatchParams.sources`.
    public var modSource: Int
    /// -127…127: how far the modulation source moves the start step.
    public var modAmount: Int

    /// The top bit of the source byte, kept as found.
    var modSourceFlag: UInt8 = 0x80

    public init(steps: [WSWaveStep] = [WSWaveStep()]) {
        self.steps = steps
        loopStart = 0
        loopEnd = max(0, steps.count - 1)
        loopRepeats = Self.infiniteRepeats
        backAndForth = false
        startStep = 0
        modSource = 0
        modAmount = 0
    }

    /// Sum of the durations plus half the last crossfade, as the synth counts it.
    public var totalTime: Int {
        steps.reduce(0) { $0 + $1.duration } + (steps.last?.crossfade ?? 0) / 2
    }

    /// Keeps the loop and start markers inside the sequence after steps come or go.
    public mutating func clampMarkers() {
        let last = max(0, steps.count - 1)
        loopEnd = max(0, min(last, loopEnd))
        loopStart = max(0, min(loopEnd, loopStart))
        startStep = max(0, min(last, startStep))
    }
}

extension WSWaveSequenceBank {
    /// Steps a bank can hold across all of its sequences.
    public static let usableSteps = stepCount - 1

    private static let stepBase = sequenceCount * 16
    private static let namesAt = sequenceCount * 16 + stepCount * 16
    private static let freeLink = 0xFFFF

    private func word(_ at: Int) -> Int { (Int(raw[at]) << 8) | Int(raw[at + 1]) }

    private mutating func setWord(_ at: Int, _ value: Int) {
        raw[at] = UInt8((value >> 8) & 0xFF)
        raw[at + 1] = UInt8(value & 0xFF)
    }

    /// Pool indexes of a sequence's steps in playing order.
    private func chain(_ sequence: Int) -> [Int] {
        var indexes = [Int]()
        var seen = Set<Int>()
        var next = word(sequence * 16)
        while next != 0, next < Self.stepCount, !seen.contains(next) {
            indexes.append(next)
            seen.insert(next)
            next = word(Self.stepBase + next * 16)
        }
        return indexes
    }

    private var freeSteps: [Int] {
        (1 ..< Self.stepCount).filter { word(Self.stepBase + $0 * 16) == Self.freeLink }
    }

    /// Steps not used by any sequence.
    public var freeStepCount: Int { freeSteps.count }

    public func stepCount(of sequence: Int) -> Int { chain(sequence).count }

    public func sequence(_ index: Int) -> WSWaveSequence {
        let at = index * 16
        let steps = chain(index).map { WSWaveStep(record: raw[Self.stepBase + $0 * 16 ..< Self.stepBase + $0 * 16 + 16]) }
        var sequence = WSWaveSequence(steps: steps)
        sequence.loopStart = Int(raw[at + 4])
        sequence.loopEnd = Int(raw[at + 5])
        sequence.loopRepeats = Int(raw[at + 6] & 0x7F)
        sequence.backAndForth = raw[at + 6] & 0x80 != 0
        sequence.startStep = Int(raw[at + 7])
        sequence.modSource = Int(raw[at + 8] & 0x7F)
        sequence.modSourceFlag = raw[at + 8] & 0x80
        sequence.modAmount = Int(Int8(bitPattern: raw[at + 9]))
        return sequence
    }

    /// Stores a sequence. Only that sequence's header and steps change; the
    /// steps it no longer needs go back to the pool, new ones come out of it.
    public mutating func setSequence(_ index: Int, _ new: WSWaveSequence) throws {
        guard (0 ..< Self.sequenceCount).contains(index) else { return }
        var sequence = new
        guard !sequence.steps.isEmpty else {
            throw WSError.device("a wave sequence needs at least one step")
        }
        sequence.clampMarkers()

        let old = chain(index)
        let available = old.count + freeStepCount
        guard sequence.steps.count <= available else {
            throw WSError.device("this bank has no room for \(sequence.steps.count) steps here: its 32 wave sequences share \(Self.usableSteps) steps and only \(available) are available to this one")
        }

        // Release the old steps, then take as many as needed: the sequence's
        // own first, in their old order, then the lowest free ones.
        for step in old { release(step) }
        let oldSet = Set(old)
        let pool = old + freeSteps.filter { !oldSet.contains($0) }
        let used = Array(pool.prefix(sequence.steps.count))

        for (position, step) in sequence.steps.enumerated() {
            let at = Self.stepBase + used[position] * 16
            setWord(at, position + 1 < used.count ? used[position + 1] : 0)
            setWord(at + 2, position > 0 ? used[position - 1] : 0)
            let loopLink: Int
            if position == sequence.loopStart {
                loopLink = 0xFFFE
            } else if position == sequence.loopEnd {
                loopLink = used[sequence.loopStart]
            } else {
                loopLink = 0xFFFF
            }
            setWord(at + 4, loopLink)
            raw.replaceSubrange(at + 6 ..< at + 16, with: step.recordTail)
        }

        let at = index * 16
        let time = sequence.totalTime
        let amount = max(-127, min(127, sequence.modAmount))
        setWord(at, used[0])
        setWord(at + 2, used[sequence.startStep])
        raw[at + 4] = UInt8(sequence.loopStart)
        raw[at + 5] = UInt8(sequence.loopEnd)
        raw[at + 6] = UInt8(max(0, min(127, sequence.loopRepeats))) | (sequence.backAndForth ? 0x80 : 0)
        raw[at + 7] = UInt8(sequence.startStep)
        raw[at + 8] = sequence.modSourceFlag | UInt8(max(0, min(127, sequence.modSource)))
        raw[at + 9] = UInt8(bitPattern: Int8(amount))
        // Derived by the synth: time × amount / 127, the time before the
        // start step, and the total time.
        setWord(at + 10, Int(UInt16(bitPattern: Int16(clamping: time * amount / 127))))
        setWord(at + 12, min(0xFFFF, sequence.steps.prefix(sequence.startStep).reduce(0) { $0 + $1.duration }))
        setWord(at + 14, min(0xFFFF, time))
    }

    /// Marks a pool step free, the way unused steps look in the factory banks.
    private mutating func release(_ step: Int) {
        let at = Self.stepBase + step * 16
        setWord(at, Self.freeLink)
        setWord(at + 2, step - 1)
        setWord(at + 4, 0xFFFF)
        raw.replaceSubrange(at + 6 ..< at + 16, with: [0x00, 0x1F, 0, 0, 0, 0, 0, 0x0A, 0, 0])
    }

    /// Seven characters at most.
    public mutating func setName(_ index: Int, _ name: String) {
        guard (0 ..< Self.sequenceCount).contains(index) else { return }
        var bytes = name.unicodeScalars.prefix(7).map { scalar -> UInt8 in
            (32 ... 126).contains(scalar.value) ? UInt8(scalar.value) : 0x20
        }
        while bytes.count < 7 { bytes.append(0x20) }
        bytes.append(0)
        let at = Self.namesAt + index * 8
        raw.replaceSubrange(at ..< at + 8, with: bytes)
    }

    /// A bank in which every sequence is a single step, as after initialising.
    public static func blank() -> WSWaveSequenceBank {
        var bank = try! WSWaveSequenceBank(raw: [UInt8](repeating: 0, count: size))
        for step in 1 ..< stepCount { bank.release(step) }
        for index in 0 ..< sequenceCount {
            try! bank.setSequence(index, WSWaveSequence())
            bank.setName(index, "Init")
        }
        return bank
    }
}
