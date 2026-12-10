import Foundation

/// Where a wave sequence is some time after a key went down: which step is
/// playing and how far through it, followed through the loop the way the
/// sequence is set up.
///
/// This is worked out from the stored settings, not read from the synth. Time
/// is counted in the units of a step's duration. The start step is taken as
/// stored; modulation that moves it is not followed.
///
/// How the loop is followed:
/// - Playing starts on the start step and moves forwards.
/// - At the end of the loop's last step, while repeats are left, one repeat
///   is used up and playing goes back to the loop's first step (forwards), or
///   turns round and runs back through the loop (back and forth). A turn at
///   the loop's first step uses up a repeat too.
/// - With no repeats left, playing runs forwards out of the loop and rests on
///   the last step of the sequence.
/// - A gate step lasts until the key comes up.
public struct WSWavePlayback: Equatable {
    /// The step that is playing, counted from 0.
    public var step: Int
    /// How far through the step, 0…1. A gate step stays at 0.
    public var progress: Double
    /// Whether playing is running back through the loop.
    public var backwards: Bool
    /// How many repeats of the loop have been used up so far.
    public var repeatsDone: Int
    /// Waiting on a gate step for the key to come up.
    public var waiting: Bool
    /// Resting on the last step: the sequence has run out.
    public var finished: Bool
    /// Time since playing last went back or turned round in the loop.
    public var sinceTurn: Double?

    public static func position(in sequence: WSWaveSequence, at time: Double, releasedAt: Double? = nil) -> WSWavePlayback {
        let steps = sequence.steps
        guard !steps.isEmpty else {
            return WSWavePlayback(step: 0, progress: 0, backwards: false, repeatsDone: 0, waiting: false, finished: true, sinceTurn: nil)
        }
        let last = steps.count - 1
        let loopEnd = min(last, max(0, sequence.loopEnd))
        let loopStart = min(loopEnd, max(0, sequence.loopStart))
        let forever = sequence.loopRepeats >= WSWaveSequence.infiniteRepeats
        var repeatsLeft = forever ? Int.max : max(0, sequence.loopRepeats)
        var step = min(last, max(0, sequence.startStep))
        var forwards = true
        var clock = 0.0
        var done = 0
        var turned: Double?

        func place(_ progress: Double, waiting: Bool = false, finished: Bool = false) -> WSWavePlayback {
            WSWavePlayback(step: step, progress: progress, backwards: !forwards, repeatsDone: done,
                           waiting: waiting, finished: finished, sinceTurn: turned.map { max(0, time - $0) })
        }

        // The bound keeps a sequence of nothing but released gate steps from spinning.
        for _ in 0 ..< 200_000 {
            let current = steps[step]
            let end: Double
            if current.isGate {
                end = releasedAt.map { max($0, clock) } ?? .infinity
            } else {
                end = clock + Double(max(1, current.duration))
            }
            if time < end {
                return current.isGate ? place(0, waiting: true) : place((time - clock) / (end - clock))
            }
            clock = end
            if forwards {
                if step == loopEnd, repeatsLeft > 0 {
                    if !forever { repeatsLeft -= 1 }
                    done += 1
                    turned = clock
                    if sequence.backAndForth, loopEnd > loopStart {
                        forwards = false
                        step -= 1
                    } else {
                        step = loopStart
                    }
                } else if step == last {
                    return place(1, finished: true)
                } else {
                    step += 1
                }
            } else if step <= loopStart {
                if repeatsLeft > 0 {
                    if !forever { repeatsLeft -= 1 }
                    done += 1
                }
                turned = clock
                forwards = true
                step = min(loopEnd, step + 1)
            } else {
                step -= 1
            }
        }
        return place(0)
    }
}
