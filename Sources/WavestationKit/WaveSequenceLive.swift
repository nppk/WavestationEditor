import Foundation

// Editing a wave sequence on the synth as it is edited here.
//
// The Wavestation has no edit buffer for wave sequences. Parameter-change
// messages for a wave sequence act on the sequence stored in RAM, at once and
// for good, and that is the only way to change one short of sending the whole
// bank. This file turns "the synth holds this, the editor wants that" into
// the fewest such messages.
//
// Found on an A/D with OS 1.25: every value of a step, the loop, the start
// step and its modulation can be written this way, steps counting from 1.
// The commands that insert and delete a step (parameters 459 and 460, in the
// "SR expanded" message) are ignored by the A/D, so a change in the number of
// steps needs the whole bank to be sent. A step that moves keeps the number
// of steps and is written as new values for the steps in between.
//
// The synth limits crossfades as they are written; see
// `WSWaveSequence.fitCrossfades`. Messages are ordered so that no limit is
// hit on the way from one valid sequence to another.

/// What the synth is believed to hold for one wave sequence. `nil` marks a
/// value that is not known and has to be sent before it can be relied on.
public struct WSWaveSequenceMirror: Equatable {
    public var steps: [WSWaveStep?]
    public var loopStart: Int?
    public var loopEnd: Int?
    public var loopRepeats: Int?
    public var backAndForth: Bool?
    public var startStep: Int?
    public var modSource: Int?
    public var modAmount: Int?

    public init(_ sequence: WSWaveSequence) {
        steps = sequence.steps
        loopStart = sequence.loopStart
        loopEnd = sequence.loopEnd
        loopRepeats = sequence.loopRepeats
        backAndForth = sequence.backAndForth
        startStep = sequence.startStep
        modSource = sequence.modSource
        modAmount = sequence.modAmount
    }
}

/// One parameter-change message and how long the synth needs afterwards.
public struct WSWaveSequenceMessage: Equatable {
    public let number: Int
    public let value: Int
    public let pause: Double

    public func bytes(channel: UInt8) -> [UInt8] {
        WSParameterChange.message(number: number, value: value, channel: channel)
    }
}

/// A group of messages that belongs together, and what the synth holds once
/// they have all arrived.
public struct WSWaveSequenceBatch {
    public let messages: [WSWaveSequenceMessage]
    public let result: WSWaveSequenceMirror
    public let summary: String
}

public enum WSWaveSequenceEdit {
    // Parameter numbers from the Wavestation's parameter table.
    public static let sequenceNumber = 175
    public static let sequenceBank = 176
    public static let step = 178
    public static let waveNumber = 180
    public static let coarse = 182
    public static let fine = 183
    public static let level = 184
    public static let duration = 185
    public static let crossfade = 186
    public static let loopStart = 187
    public static let loopEnd = 188
    public static let repeats = 189
    public static let startStep = 190
    public static let modSource = 191
    public static let modAmount = 192
    public static let loopDirection = 338

    /// Seconds to wait after a value and after a message that only selects
    /// what the next one acts on. On the A/D (OS 1.25) runs of 70 to 90
    /// messages arrived whole at these pauses, at 0.7 and at half of them;
    /// at a fifth of them values went missing.
    public static var valuePause = 0.04
    public static var selectPause = 0.015

    /// The values of a step that can be told apart by ear.
    static func values(_ step: WSWaveStep) -> [(number: Int, value: Int)] {
        [(waveNumber, step.wave), (coarse, step.coarse), (fine, step.fine),
         (level, step.level), (duration, step.duration), (crossfade, step.crossfade)]
    }

    static func same(_ a: WSWaveStep?, _ b: WSWaveStep) -> Bool {
        guard let a else { return false }
        return values(a).map(\.value) == values(b).map(\.value)
    }

    /// Whether the synth already holds the target, as far as is known.
    public static func inStep(_ mirror: WSWaveSequenceMirror, _ target: WSWaveSequence) -> Bool {
        mirror.steps.count == target.steps.count
            && zip(mirror.steps, target.steps).allSatisfy { same($0, $1) }
            && mirror.loopStart == target.loopStart && mirror.loopEnd == target.loopEnd
            && mirror.loopRepeats == target.loopRepeats && mirror.backAndForth == target.backAndForth
            && mirror.startStep == target.startStep && mirror.modSource == target.modSource
            && mirror.modAmount == target.modAmount
    }

    /// True when the synth cannot be brought to `target` with parameter
    /// messages: the number of steps differs, so the bank has to be sent.
    public static func needsBankSend(_ mirror: WSWaveSequenceMirror, _ target: WSWaveSequence) -> Bool {
        mirror.steps.count != target.steps.count
    }

    // MARK: Spare steps
    //
    // The A/D cannot add or remove a step by message, and sending the bank
    // takes about six seconds. While a sequence loops forever, steps after
    // the end of its loop are never played. So when the bank has to be sent
    // anyway, the sequence goes out with some unused steps after its last
    // one. From then on a step is added by writing its values into the first
    // spare step and removed by leaving it behind as a spare, all with
    // parameter messages. The library keeps the sequence without the spares.

    /// How many spare steps go out with a sequence, pool permitting.
    public static let spareSteps = 16
    /// The first spare step is long, so that it never limits the crossfade
    /// of the last real step before it.
    static let spareDuration = 499

    /// Whether steps after the end of the sequence would never be played:
    /// it loops forever, starts no later than the end of its loop, and its
    /// start is not moved by a controller.
    public static func allowsSpareSteps(_ sequence: WSWaveSequence) -> Bool {
        sequence.loopRepeats == WSWaveSequence.infiniteRepeats && sequence.modAmount == 0
            && sequence.startStep <= sequence.loopEnd
    }

    /// `sequence` followed by `count` spare steps, for sending with its bank.
    public static func withSpareSteps(_ sequence: WSWaveSequence, count: Int) -> WSWaveSequence {
        var padded = sequence
        for index in 0 ..< max(0, count) {
            padded.steps.append(WSWaveStep(duration: index == 0 ? spareDuration : 24))
        }
        return padded
    }

    /// What the synth should hold so that it plays `target`, given what it
    /// holds now: `target` itself, or `target` followed by the spare steps
    /// that are already there. Nil when only sending the bank will do.
    public static func synthTarget(for target: WSWaveSequence, mirror: WSWaveSequenceMirror) -> WSWaveSequence? {
        let wanted = target.steps.count, held = mirror.steps.count
        if held == wanted { return target }
        guard held > wanted, allowsSpareSteps(target) else { return nil }
        var result = target
        for index in wanted ..< held {
            var spare = mirror.steps[index] ?? WSWaveStep()
            if index == wanted {
                spare.duration = spareDuration
                spare.crossfade = 0
            }
            result.steps.append(spare)
        }
        return result
    }

    /// Whether the synth, holding `mirror`, plays `target`: the same
    /// sequence, or the same followed by spare steps that are never reached.
    public static func plays(_ mirror: WSWaveSequenceMirror, as target: WSWaveSequence) -> Bool {
        guard synthTarget(for: target, mirror: mirror) != nil else { return false }
        var front = mirror
        front.steps = Array(mirror.steps.prefix(target.steps.count))
        return inStep(front, target)
    }

    public static func plays(_ synth: WSWaveSequence, as target: WSWaveSequence) -> Bool {
        plays(WSWaveSequenceMirror(synth), as: target)
    }

    /// Whether nothing is left to send: the synth holds `target`, spare
    /// steps included where it has them.
    public static func settled(_ mirror: WSWaveSequenceMirror, _ target: WSWaveSequence) -> Bool {
        guard let wanted = synthTarget(for: target, mirror: mirror) else { return false }
        return inStep(mirror, wanted)
    }

    /// The seconds it takes to bring the synth from `mirror` to `target`
    /// with parameter messages, or nil if that is not possible.
    public static func messageTime(bank: UInt8, number: Int, mirror: WSWaveSequenceMirror, target: WSWaveSequence) -> Double? {
        guard let wanted = synthTarget(for: target, mirror: mirror) else { return nil }
        var mirror = mirror
        var seconds = 0.0
        while let batch = nextBatch(bank: bank, number: number, mirror: mirror, target: wanted, naming: seconds == 0) {
            seconds += batch.messages.reduce(0) { $0 + $1.pause }
            mirror = batch.result
        }
        return seconds
    }

    /// The next group of messages that brings the synth closer to `target`,
    /// or nil when nothing is left to send or the bank has to be sent
    /// instead. `bank` is the bank's wire number.
    ///
    /// The group names the sequence first. `naming: false` leaves that out,
    /// for a group that follows another one for the same sequence at once.
    public static func nextBatch(bank: UInt8, number: Int, mirror: WSWaveSequenceMirror,
                                 target: WSWaveSequence, naming: Bool = true) -> WSWaveSequenceBatch? {
        guard !target.steps.isEmpty, !mirror.steps.isEmpty else { return nil }
        let select = naming ? [
            WSWaveSequenceMessage(number: sequenceBank, value: Int(bank), pause: selectPause),
            WSWaveSequenceMessage(number: sequenceNumber, value: number, pause: selectPause),
        ] : []
        func goTo(_ index: Int) -> WSWaveSequenceMessage {
            WSWaveSequenceMessage(number: step, value: index + 1, pause: selectPause)
        }
        var result = mirror
        let old = mirror.steps, new = target.steps
        guard old.count == new.count else { return nil }

        // 1. Loop, start and modulation. The loop goes first because the
        // crossfade of its last step is limited by its first.
        var messages = [WSWaveSequenceMessage]()
        func value(_ number: Int, _ value: Int) { messages.append(WSWaveSequenceMessage(number: number, value: value, pause: valuePause)) }
        if mirror.loopStart != target.loopStart || mirror.loopEnd != target.loopEnd {
            // The start is moved out of the way first so that neither end is
            // ever asked to cross the other.
            value(loopStart, 1)
            value(loopEnd, target.loopEnd + 1)
            value(loopStart, target.loopStart + 1)
            result.loopStart = target.loopStart
            result.loopEnd = target.loopEnd
        }
        if mirror.loopRepeats != target.loopRepeats {
            value(repeats, target.loopRepeats)
            result.loopRepeats = target.loopRepeats
        }
        if mirror.backAndForth != target.backAndForth {
            value(loopDirection, target.backAndForth ? 1 : 0)
            result.backAndForth = target.backAndForth
        }
        if mirror.startStep != target.startStep {
            value(startStep, target.startStep + 1)
            result.startStep = target.startStep
        }
        if mirror.modSource != target.modSource {
            value(modSource, target.modSource)
            result.modSource = target.modSource
        }
        if mirror.modAmount != target.modAmount {
            value(modAmount, target.modAmount)
            result.modAmount = target.modAmount
        }
        if !messages.isEmpty {
            return WSWaveSequenceBatch(messages: select + messages, result: result, summary: "loop and start")
        }

        // 2. Crossfades that get shorter, so that a duration that follows
        // never meets a crossfade too long for it.
        for index in new.indices {
            guard let known = old[index], new[index].crossfade < known.crossfade else { continue }
            result.steps[index]?.crossfade = new[index].crossfade
            return WSWaveSequenceBatch(
                messages: select + [goTo(index), WSWaveSequenceMessage(number: crossfade, value: new[index].crossfade, pause: valuePause)],
                result: result, summary: "step \(index + 1)")
        }

        // 3. Everything but the crossfade of the first step that differs.
        for index in new.indices {
            let known = old[index].map(values)
            var stepMessages = [WSWaveSequenceMessage]()
            for (position, item) in values(new[index]).enumerated()
            where item.number != crossfade && known?[position].value != item.value {
                stepMessages.append(WSWaveSequenceMessage(number: item.number, value: item.value, pause: valuePause))
            }
            guard !stepMessages.isEmpty else { continue }
            var written = new[index]
            // The crossfade is still the old one, or not known.
            written.crossfade = old[index]?.crossfade ?? -1
            result.steps[index] = written
            return WSWaveSequenceBatch(messages: select + [goTo(index)] + stepMessages, result: result, summary: "step \(index + 1)")
        }

        // 4. Crossfades that get longer, now that every duration is in place.
        for index in new.indices where old[index]?.crossfade != new[index].crossfade {
            result.steps[index]?.crossfade = new[index].crossfade
            return WSWaveSequenceBatch(
                messages: select + [goTo(index), WSWaveSequenceMessage(number: crossfade, value: new[index].crossfade, pause: valuePause)],
                result: result, summary: "step \(index + 1)")
        }
        return nil
    }
}

extension WSWaveSequence {
    /// Shortens crossfades the way the synth does when they are written.
    ///
    /// Found on an A/D with OS 1.25, and true of all 128 factory sequences of
    /// that unit: the crossfade into a step and the one out of it together
    /// never take more than twice the step's duration. When a crossfade is
    /// set it is cut to what fits; when a duration is shortened the crossfade
    /// into the step is cut first, then the one out of it. A crossfade set on
    /// the last step of the loop is also limited by the loop's first step.
    /// The synth applies that last rule only when that crossfade is set, and
    /// two factory sequences do not keep to it. Here it is applied whenever
    /// the edit touches that crossfade, the loop's first step or the loop
    /// itself, so that the result is one the synth takes as it is in
    /// whatever order the values reach it; other edits leave it alone.
    ///
    /// `old` is the sequence before the edit, which tells which value the
    /// user changed and so which one gives way.
    public mutating func fitCrossfades(editedFrom old: WSWaveSequence?) {
        guard !steps.isEmpty else { return }
        let before = old.flatMap { $0.steps.count == steps.count ? $0.steps : nil }
        if let before, let old, steps.indices.contains(loopEnd), steps.indices.contains(loopStart), loopStart != loopEnd,
           before[loopEnd].crossfade != steps[loopEnd].crossfade
            || before[loopStart].crossfade != steps[loopStart].crossfade
            || before[loopStart].duration != steps[loopStart].duration
            || old.loopStart != loopStart || old.loopEnd != loopEnd {
            let limit = 2 * steps[loopStart].duration - steps[loopStart].crossfade
            steps[loopEnd].crossfade = max(0, min(steps[loopEnd].crossfade, limit))
        }
        for index in steps.indices {
            let limit = 2 * steps[index].duration
            let into = index > 0 ? steps[index - 1].crossfade : 0
            guard into + steps[index].crossfade > limit else { continue }
            if index > 0, let before, before[index - 1].crossfade != steps[index - 1].crossfade,
               before[index].crossfade == steps[index].crossfade, before[index].duration == steps[index].duration {
                // The crossfade into this step is the one being set.
                steps[index - 1].crossfade = max(0, limit - steps[index].crossfade)
            } else {
                if index > 0 { steps[index - 1].crossfade = min(steps[index - 1].crossfade, limit) }
                steps[index].crossfade = max(0, limit - (index > 0 ? steps[index - 1].crossfade : 0))
            }
        }
    }
}

// MARK: - Hearing a wave sequence on its own

extension WSPatch {
    /// A plain one-oscillator patch that plays one wave sequence: full level,
    /// filter open, organ-like envelope, no modulation. Built on `template`
    /// so that everything not set here holds valid values.
    public static func audition(template: WSPatch, sequenceBank wire: UInt8, sequence: Int) -> WSPatch? {
        guard let bankChoice = WSPatchParams.waveBankInteriors.firstIndex(where: { WSBanks.wire(forInterior: $0) == wire }),
              (0 ..< WSWaveSequenceBank.sequenceCount).contains(sequence) else { return nil }
        var patch = template
        patch.name = "WS Audition"
        func set(_ id: String, _ value: Int) { _ = patch.set(WSPatchParams.named(id), wave: 0, to: value) }
        set("structure", 0)
        set("hardSync", 0)
        set("waveBank", bankChoice)
        set("waveNumber", sequence)
        set("level", 99)
        set("coarse", 0)
        set("fine", 0)
        set("slope", 50)
        set("busA", 1)
        set("busB", 1)
        for id in ["lfo1Amount", "lfo2Amount", "rampAmount", "pitchAmount1", "pitchAmount2",
                   "exciter", "filterAmount1", "filterAmount2", "keyTracking",
                   "ampVelocityAmount", "ampVelocityRate", "ampKeyRate", "ampAmount1", "ampAmount2",
                   "panVelocity", "panKey"] {
            set(id, 0)
        }
        set("cutoff", 99)
        for level in 0 ... 3 { set("ampLevel\(level)", 99) }
        for rate in 1 ... 3 { set("ampRate\(rate)", 0) }
        set("ampRate4", 12)
        return patch
    }
}
