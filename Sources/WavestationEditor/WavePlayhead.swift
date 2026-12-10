import SwiftUI
import WavestationKit

/// A wave sequence being played, as far as the picture is concerned: when the
/// key went down, when it came up, and how fast the steps go by.
struct WavePlayRun: Equatable {
    /// The picture stays this long after the key comes up, fading.
    static let tail = 1.2

    var start: Date
    var release: Date?
    /// Units of step duration per second.
    var unitsPerSecond: Double

    func position(in sequence: WSWaveSequence, at date: Date) -> WSWavePlayback {
        WSWavePlayback.position(
            in: sequence,
            at: max(0, date.timeIntervalSince(start)) * unitsPerSecond,
            releasedAt: release.map { max(0, $0.timeIntervalSince(start)) * unitsPerSecond })
    }

    /// 1 while the key is down, falling to 0 over the tail after it comes up.
    func strength(at date: Date) -> Double {
        guard let release else { return 1 }
        return max(0, 1 - date.timeIntervalSince(release) / Self.tail)
    }
}

/// The playhead on the row of steps: the step that is playing lights up, a
/// line sweeps through it, and a spark runs along the loop bracket each time
/// playing goes back to the start of the loop or turns round.
///
/// It is drawn from the sequence's settings and a clock, not from the synth.
struct WavePlayheadOverlay: View {
    let sequence: WSWaveSequence
    let origins: [CGFloat]
    let widths: [CGFloat]
    /// Top and height of the blocks.
    let top: CGFloat
    let height: CGFloat
    let run: WavePlayRun
    let loopColor: Color
    /// Called when playing reaches another step.
    var onStep: (Int) -> Void = { _ in }

    var body: some View {
        TimelineView(.animation) { timeline in
            let now: Date = timeline.date
            let place: WSWavePlayback = run.position(in: sequence, at: now)
            Canvas { context, _ in
                draw(&context, place, now)
            }
            .onChange(of: place.step) { onStep($0) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(_ context: inout GraphicsContext, _ place: WSWavePlayback, _ now: Date) {
        guard origins.indices.contains(place.step), widths.indices.contains(place.step),
              sequence.steps.indices.contains(place.step) else { return }
        let strength: Double = run.strength(at: now)
        guard strength > 0 else { return }
        context.opacity = strength

        let color: Color = StepBlock.color(sequence.steps[place.step].wave)
        let left: CGFloat = origins[place.step]
        let width: CGFloat = widths[place.step]
        let block = CGRect(x: left, y: top, width: width, height: height)
        let shape = Path(roundedRect: block, cornerRadius: 6)

        // The playing step lights up; a gate step that is waiting breathes.
        let pulse: Double = place.waiting ? 0.5 + 0.5 * sin(now.timeIntervalSinceReferenceDate * 5) : 1
        context.fill(shape, with: .color(.white.opacity(0.08 + 0.12 * pulse)))
        var halo = context
        halo.addFilter(.shadow(color: color, radius: 9))
        halo.stroke(shape, with: .color(.white.opacity(0.55 + 0.4 * pulse)), lineWidth: 2)

        drawTurn(&context, place)
        guard !place.waiting else { return }

        // The line sweeps the way playing is going.
        let along: Double = place.finished ? 1 : (place.backwards ? 1 - place.progress : place.progress)
        let x: CGFloat = left + width * CGFloat(along)
        let trail: CGFloat = min(40, place.backwards ? block.maxX - x : x - left)
        if trail > 1, !place.finished {
            let rect = CGRect(x: place.backwards ? x : x - trail, y: top, width: trail, height: height)
            let faint = CGPoint(x: place.backwards ? rect.maxX : rect.minX, y: top)
            let bright = CGPoint(x: place.backwards ? rect.minX : rect.maxX, y: top)
            context.fill(Path(rect), with: .linearGradient(
                Gradient(colors: [.white.opacity(0), .white.opacity(0.38)]), startPoint: faint, endPoint: bright))
        }
        var line = Path()
        line.move(to: CGPoint(x: x, y: top - 3))
        line.addLine(to: CGPoint(x: x, y: top + height + 3))
        var glow = context
        glow.addFilter(.shadow(color: .white, radius: 5))
        glow.stroke(line, with: .color(.white), style: StrokeStyle(lineWidth: 2, lineCap: .round))

        // An arrowhead on top shows the direction.
        let way: CGFloat = place.backwards ? -1 : 1
        var head = Path()
        head.move(to: CGPoint(x: x - 4 * way, y: top - 8))
        head.addLine(to: CGPoint(x: x + 5 * way, y: top - 4))
        head.addLine(to: CGPoint(x: x - 4 * way, y: top))
        head.closeSubpath()
        glow.fill(head, with: .color(.white))
    }

    /// A spark along the loop bracket just after playing went back or turned.
    private func drawTurn(_ context: inout GraphicsContext, _ place: WSWavePlayback) {
        guard let since = place.sinceTurn, run.unitsPerSecond > 0, !origins.isEmpty else { return }
        let seconds: Double = since / run.unitsPerSecond
        let length = 0.32
        guard seconds < length else { return }
        let t: Double = seconds / length
        let eased: Double = 1 - (1 - t) * (1 - t)
        let last: Int = origins.count - 1
        let end: Int = min(last, max(0, sequence.loopEnd))
        let start: Int = min(end, max(0, sequence.loopStart))
        let leftX: CGFloat = origins[start]
        let rightX: CGFloat = origins[end] + widths[end]
        let y: CGFloat = 11
        var spark = context
        spark.addFilter(.shadow(color: loopColor, radius: 6))

        if sequence.backAndForth, end > start {
            // Turning round: a ring opens at the end that was reached.
            let at: CGFloat = place.backwards ? rightX : leftX
            let radius: CGFloat = 4 + 12 * CGFloat(eased)
            let ring = Path(ellipseIn: CGRect(x: at - radius, y: y - radius, width: radius * 2, height: radius * 2))
            spark.stroke(ring, with: .color(.white.opacity(1 - t)), lineWidth: 2)
        } else {
            // Going back: a spark flies from the loop's end to its start.
            let x: CGFloat = rightX + (leftX - rightX) * CGFloat(eased)
            var path = Path()
            path.move(to: CGPoint(x: rightX, y: y))
            path.addLine(to: CGPoint(x: x, y: y))
            spark.stroke(path, with: .linearGradient(
                Gradient(colors: [.white.opacity(0), .white.opacity(0.9 * (1 - t * 0.5))]),
                startPoint: CGPoint(x: rightX, y: y), endPoint: CGPoint(x: x, y: y)),
                style: StrokeStyle(lineWidth: 3, lineCap: .round))
            spark.fill(Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8)), with: .color(.white))
        }
    }
}

/// In words, where playing is: the step, the pass through the loop, the direction.
struct WavePlayReadout: View {
    let sequence: WSWaveSequence
    let run: WavePlayRun
    let color: Color

    var body: some View {
        TimelineView(.periodic(from: run.start, by: 0.1)) { timeline in
            let place: WSWavePlayback = run.position(in: sequence, at: timeline.date)
            Text(Self.words(place, sequence))
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(color.opacity(0.18)))
                .opacity(run.strength(at: timeline.date) > 0 ? 1 : 0)
        }
    }

    static func words(_ place: WSWavePlayback, _ sequence: WSWaveSequence) -> String {
        let step = "step \(place.step + 1)"
        if place.finished { return "\(step): the end, it rests here" }
        if place.waiting { return "\(step): held until the key comes up" }
        var text = step
        if sequence.loopRepeats > 0, place.repeatsDone > 0 {
            let pass = place.repeatsDone + 1
            if sequence.loopRepeats >= WSWaveSequence.infiniteRepeats {
                text += " · loop pass \(pass)"
            } else {
                text += " · loop pass \(min(pass, sequence.loopRepeats + 1)) of \(sequence.loopRepeats + 1)"
            }
        }
        if place.backwards { text += " · going back" }
        return text
    }
}
