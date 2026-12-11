import SwiftUI
import WavestationKit

// The pictures in the patch editor. Each one is drawn from the patch's own
// settings and most can be dragged to change them. They are sketches: they show
// the shape of a setting, not measured times or frequencies.

private func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
    max(range.lowerBound, min(range.upperBound, value))
}

extension GraphicsContext {
    /// Faint guide lines behind a graph.
    func grid(_ size: CGSize, columns: Int = 8, rows: Int = 4) {
        var lines = Path()
        for column in 1 ..< columns {
            let x = size.width * CGFloat(column) / CGFloat(columns)
            lines.move(to: CGPoint(x: x, y: 0))
            lines.addLine(to: CGPoint(x: x, y: size.height))
        }
        for row in 1 ..< rows {
            let y = size.height * CGFloat(row) / CGFloat(rows)
            lines.move(to: CGPoint(x: 0, y: y))
            lines.addLine(to: CGPoint(x: size.width, y: y))
        }
        stroke(lines, with: .color(.white.opacity(0.06)), lineWidth: 1)
    }

    /// A line with a soft halo of its own colour.
    func glow(_ path: Path, _ color: Color, lineWidth: CGFloat = 2) {
        var halo = self
        halo.addFilter(.blur(radius: 4))
        halo.stroke(path, with: .color(color.opacity(0.8)), lineWidth: lineWidth + 2)
        stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
    }

    func handle(at point: CGPoint, _ color: Color, radius: CGFloat = 4.5) {
        let box = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        fill(Path(ellipseIn: box), with: .color(color))
        stroke(Path(ellipseIn: box), with: .color(.white.opacity(0.9)), lineWidth: 1.2)
    }

    func caption(_ text: String, at point: CGPoint, anchor: UnitPoint = .center, opacity: Double = 0.45) {
        draw(Text(text).font(.system(size: 9, weight: .medium)).foregroundColor(.white.opacity(opacity)), at: point, anchor: anchor)
    }
}

/// The recessed screen a graph is drawn on.
struct GraphPanel<Content: View>: View {
    let color: Color
    var height: CGFloat = 96
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .background(Theme.screen)
            // Set back into the card: darker along its top edge.
            .overlay(LinearGradient(colors: [Color.black.opacity(0.55), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.18))
                .allowsHitTesting(false))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(color.opacity(0.28), lineWidth: 1))
    }
}

// MARK: - Filter

/// The low-pass filter as a response curve: lows on the left, highs on the
/// right. Drag sideways to move the cutoff. The exciter is the dashed lift at
/// the top end.
struct FilterGraph: View {
    let cutoff: Int
    let exciter: Int
    let color: Color
    let setCutoff: (Int) -> Void

    private static let lead: CGFloat = 0.08
    private static let span: CGFloat = 0.84

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in draw(&context, size) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let fraction = (drag.location.x / max(1, proxy.size.width) - Self.lead) / Self.span
                    setCutoff(clamp(Int((fraction * 99).rounded()), 0 ... 99))
                })
        }
        .help("Drag left and right to move the cutoff")
        .accessibilityLabel("Filter curve")
        .accessibilityValue("Cutoff \(cutoff), exciter \(exciter)")
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        context.grid(size)
        let flat = size.height * 0.30, floor = size.height + 4
        let centre = Self.lead + Self.span * CGFloat(cutoff) / 99

        // Four poles: 24 dB for every octave past the cutoff, ten octaves across.
        func y(at x: CGFloat) -> CGFloat {
            let octaves = Double(x / size.width - centre) * 10
            let decibels = 10 * log10(1 + pow(2, 8 * octaves))
            return min(floor, flat + CGFloat(decibels) / 60 * (size.height - flat))
        }
        var curve = Path()
        curve.move(to: CGPoint(x: 0, y: y(at: 0)))
        for x in stride(from: CGFloat(2), through: size.width, by: 2) {
            curve.addLine(to: CGPoint(x: x, y: y(at: x)))
        }
        var area = curve
        area.addLine(to: CGPoint(x: size.width, y: size.height))
        area.addLine(to: CGPoint(x: 0, y: size.height))
        area.closeSubpath()
        context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.5), color.opacity(0.04)]),
                                                 startPoint: CGPoint(x: 0, y: flat), endPoint: CGPoint(x: 0, y: size.height)))

        if exciter > 0 {
            let lift = CGFloat(exciter) / 99 * (flat - 8)
            var air = Path()
            air.move(to: CGPoint(x: size.width * 0.5, y: flat))
            for x in stride(from: size.width * 0.5, through: size.width, by: 2) {
                let t = min(1, max(0, (x / size.width - 0.5) / 0.4))
                air.addLine(to: CGPoint(x: x, y: flat - lift * t * t * (3 - 2 * t)))
            }
            context.stroke(air, with: .color(.white.opacity(0.75)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 4]))
            context.caption("exciter", at: CGPoint(x: size.width - 6, y: flat - lift - 2), anchor: .bottomTrailing, opacity: 0.6)
        }

        context.glow(curve, color)
        let knee = CGPoint(x: centre * size.width, y: y(at: centre * size.width))
        var drop = Path()
        drop.move(to: knee)
        drop.addLine(to: CGPoint(x: knee.x, y: size.height))
        context.stroke(drop, with: .color(color.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
        context.handle(at: knee, color)
        context.caption("LOW", at: CGPoint(x: 6, y: size.height - 4), anchor: .bottomLeading)
        context.caption("HIGH", at: CGPoint(x: size.width - 6, y: size.height - 4), anchor: .bottomTrailing)
    }
}

// MARK: - Envelopes

/// An envelope with handles. Each handle sets a level (up and down) and the
/// time taken to reach it (left and right). The dashed stretch is the note
/// being held; what follows it happens once the key is let go.
struct EnvelopeEditor: View {
    /// Level 0 onwards. The amp envelope always ends in silence, so it has one
    /// level fewer and sets `endsAtZero`.
    let levels: [Int]
    /// The four times.
    let times: [Int]
    let endsAtZero: Bool
    let color: Color
    let setLevel: (_ index: Int, _ value: Int) -> Void
    let setTime: (_ index: Int, _ value: Int) -> Void

    @State private var dragging: Int?
    /// The scale the drag started at, so the point stays under the pointer
    /// instead of the picture re-fitting itself with every change.
    @State private var heldUnit: CGFloat?

    private struct Frame {
        var points: [CGPoint]
        /// Where the held stretch ends and the release starts.
        var release: CGPoint
        var unit: CGFloat
        var top: CGFloat
        var height: CGFloat
    }

    private static let inset: CGFloat = 10
    private static let shortest: CGFloat = 0.12
    private static let hold: CGFloat = 0.6

    private func frame(_ size: CGSize) -> Frame {
        let top: CGFloat = 18, height = size.height - top - 18
        func share(_ time: Int) -> CGFloat { Self.shortest + (1 - Self.shortest) * CGFloat(time) / 99 }
        // The whole envelope is fitted to the width, whatever its times add up to.
        let fitted = (size.width - Self.inset * 2) / times.reduce(Self.hold) { $0 + share($1) }
        let unit = min(heldUnit ?? fitted, fitted)
        func y(_ level: Int) -> CGFloat { top + (1 - CGFloat(level) / 99) * height }
        func width(_ time: Int) -> CGFloat { unit * share(time) }
        var points = [CGPoint(x: Self.inset, y: y(levels[0]))]
        for index in 1 ... 3 {
            points.append(CGPoint(x: points[index - 1].x + width(times[index - 1]), y: y(levels[index])))
        }
        let release = CGPoint(x: points[3].x + unit * Self.hold, y: points[3].y)
        points.append(CGPoint(x: release.x + width(times[3]), y: y(endsAtZero ? 0 : levels[4])))
        return Frame(points: points, release: release, unit: unit, top: top, height: height)
    }

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in draw(&context, size) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let frame = frame(proxy.size)
                        if dragging == nil {
                            heldUnit = frame.unit
                            dragging = frame.points.indices.min {
                                distance(frame.points[$0], drag.startLocation) < distance(frame.points[$1], drag.startLocation)
                            }
                        }
                        guard let index = dragging else { return }
                        if !(index == 4 && endsAtZero) {
                            let level = (1 - (drag.location.y - frame.top) / frame.height) * 99
                            setLevel(index, clamp(Int(level.rounded()), 0 ... 99))
                        }
                        if index > 0 {
                            let from = index == 4 ? frame.release.x : frame.points[index - 1].x
                            let time = ((drag.location.x - from) / frame.unit - Self.shortest) / (1 - Self.shortest) * 99
                            setTime(index - 1, clamp(Int(time.rounded()), 0 ... 99))
                        }
                    }
                    .onEnded { _ in
                        dragging = nil
                        heldUnit = nil
                    })
        }
        .help("Drag a point: up and down for its level, left and right for the time to reach it")
        .accessibilityLabel("Envelope shape")
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        context.grid(size)
        let frame = frame(size)
        let points = frame.points

        var outline = Path()
        outline.move(to: points[0])
        for point in points[1 ... 3] { outline.addLine(to: point) }
        outline.addLine(to: frame.release)
        outline.addLine(to: points[4])
        var area = outline
        let base = frame.top + frame.height
        area.addLine(to: CGPoint(x: points[4].x, y: base))
        area.addLine(to: CGPoint(x: points[0].x, y: base))
        area.closeSubpath()
        context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.45), color.opacity(0.05)]),
                                                 startPoint: CGPoint(x: 0, y: frame.top), endPoint: CGPoint(x: 0, y: base)))

        var rising = Path()
        rising.move(to: points[0])
        for point in points[1 ... 3] { rising.addLine(to: point) }
        var held = Path()
        held.move(to: points[3])
        held.addLine(to: frame.release)
        var falling = Path()
        falling.move(to: frame.release)
        falling.addLine(to: points[4])
        context.glow(rising, color)
        context.stroke(held, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 4]))
        context.glow(falling, color)

        var keyUp = Path()
        keyUp.move(to: CGPoint(x: frame.release.x, y: frame.top - 6))
        keyUp.addLine(to: CGPoint(x: frame.release.x, y: base))
        context.stroke(keyUp, with: .color(.white.opacity(0.3)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))

        let labels = size.height - 6
        for index in 1 ... 3 {
            context.caption("T\(index)", at: CGPoint(x: (points[index - 1].x + points[index].x) / 2, y: labels))
        }
        context.caption("held", at: CGPoint(x: (points[3].x + frame.release.x) / 2, y: labels))
        context.caption("T4", at: CGPoint(x: (frame.release.x + points[4].x) / 2, y: labels))
        context.caption("key up", at: CGPoint(x: frame.release.x, y: 3), anchor: .top)

        for (index, point) in points.enumerated() {
            context.handle(at: point, color, radius: dragging == index ? 6 : 4.5)
        }
    }
}

// MARK: - LFO

/// An LFO from the moment a key goes down: the wait, the fade-in and then the
/// wave at its full depth. Drag sideways for the rate and up or down for the
/// depth.
struct LFOGraph: View {
    let shape: Int
    let rate: Int
    let amount: Int
    let delay: Int
    let fade: Int
    let color: Color
    let setRate: (Int) -> Void
    let setAmount: (Int) -> Void

    @State private var start: (rate: Int, amount: Int)?

    var body: some View {
        Canvas { context, size in draw(&context, size) }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    if start == nil { start = (rate, amount) }
                    guard let start else { return }
                    setRate(clamp(start.rate + Int((drag.translation.width / 2).rounded()), 0 ... 99))
                    setAmount(clamp(start.amount - Int((drag.translation.height * 1.5).rounded()), 0 ... 127))
                }
                .onEnded { _ in start = nil })
            .help("Drag left and right for the rate, up and down for the amount")
            .accessibilityLabel("LFO wave")
            .accessibilityValue("\(WSPatchParams.lfoShapes.indices.contains(shape) ? WSPatchParams.lfoShapes[shape] : "Wave"), rate \(rate), amount \(amount)")
    }

    /// The wave at a phase of 0…1 within one cycle, from −1 to 1.
    private func wave(_ phase: Double, cycle: Int) -> Double {
        switch shape {
        case 1: return phase < 0.5 ? 1 : -1 // square
        case 2: return 1 - 2 * phase // sawtooth, falling
        case 3: return 2 * phase - 1 // ramp, rising
        case 4:
            // Random: one fixed value per cycle, the same on every redraw.
            var seed = UInt32(truncatingIfNeeded: cycle &* 747_796_405 &+ 2_891_336_453)
            seed ^= seed >> 15
            seed = seed &* 2_246_822_519
            seed ^= seed >> 13
            return Double(seed % 2001) / 1000 - 1
        default: // triangle
            return phase < 0.25 ? 4 * phase : phase < 0.75 ? 2 - 4 * phase : 4 * phase - 4
        }
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        context.grid(size)
        let middle = size.height / 2, reach = size.height / 2 - 12
        let wait = CGFloat(delay) / 99 * size.width * 0.3
        let ramp = CGFloat(fade) / 99 * size.width * 0.3
        let cycles = 2 + Double(rate) / 99 * 10
        let depth = CGFloat(amount) / 127

        func path(depth: CGFloat) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: 0, y: middle))
            var x = wait
            path.addLine(to: CGPoint(x: x, y: middle))
            var last = 0
            while x <= size.width {
                let turns = Double((x - wait) / size.width) * cycles
                let cycle = Int(turns)
                let level = ramp > 0 ? min(1, (x - wait) / ramp) : 1
                let y = middle - CGFloat(wave(turns - Double(cycle), cycle: cycle)) * reach * depth * level
                // Square and random waves jump; draw the jump as a vertical edge.
                if shape == 1 || shape == 4 || (shape == 2 || shape == 3) && cycle != last {
                    path.addLine(to: CGPoint(x: x, y: path.currentPoint?.y ?? y))
                }
                path.addLine(to: CGPoint(x: x, y: y))
                last = cycle
                x += 1
            }
            return path
        }

        var axis = Path()
        axis.move(to: CGPoint(x: 0, y: middle))
        axis.addLine(to: CGPoint(x: size.width, y: middle))
        context.stroke(axis, with: .color(.white.opacity(0.15)), lineWidth: 1)
        // The wave at full depth, faintly, so the shape shows even at amount 0.
        context.stroke(path(depth: 1), with: .color(color.opacity(0.22)), lineWidth: 1)
        context.glow(path(depth: depth), color)

        // The wait and the fade-in, marked along the top.
        var marks = Path()
        if delay > 0 {
            marks.move(to: CGPoint(x: 2, y: 5))
            marks.addLine(to: CGPoint(x: wait - 2, y: 5))
            if wait > 34 { context.caption("delay", at: CGPoint(x: wait / 2, y: 8), anchor: .top) }
        }
        if fade > 0 {
            marks.move(to: CGPoint(x: wait + 2, y: 5))
            marks.addLine(to: CGPoint(x: wait + ramp - 2, y: 5))
            if ramp > 40 { context.caption("fade in", at: CGPoint(x: wait + ramp / 2, y: 8), anchor: .top) }
        }
        context.stroke(marks, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
}

// MARK: - Pitch

/// The pitch ramp: where a note starts, relative to its real pitch, and how
/// long it takes to glide there. Drag up and down for the amount, sideways for
/// the time.
struct PitchRampGraph: View {
    let amount: Int
    let time: Int
    let color: Color
    let setAmount: (Int) -> Void
    let setTime: (Int) -> Void

    @State private var start: (amount: Int, time: Int)?

    var body: some View {
        Canvas { context, size in draw(&context, size) }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    if start == nil { start = (amount, time) }
                    guard let start else { return }
                    setAmount(clamp(start.amount - Int((drag.translation.height * 4).rounded()), -127 ... 127))
                    setTime(clamp(start.time + Int((drag.translation.width / 2).rounded()), 0 ... 99))
                }
                .onEnded { _ in start = nil })
            .help("Drag up and down for the ramp amount, left and right for the ramp time")
            .accessibilityLabel("Pitch ramp")
            .accessibilityValue("Amount \(amount), time \(time)")
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        context.grid(size)
        let middle = size.height / 2, reach = size.height / 2 - 10
        var note = Path()
        note.move(to: CGPoint(x: 0, y: middle))
        note.addLine(to: CGPoint(x: size.width, y: middle))
        context.stroke(note, with: .color(.white.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        context.caption("note pitch", at: CGPoint(x: size.width - 6, y: middle - 3), anchor: .bottomTrailing)

        let begin = CGPoint(x: 10, y: middle - CGFloat(amount) / 127 * reach)
        let arrive = CGPoint(x: 10 + (0.08 + 0.72 * CGFloat(time) / 99) * (size.width - 20), y: middle)
        var glide = Path()
        glide.move(to: begin)
        // Eases in to the note.
        glide.addQuadCurve(to: arrive, control: CGPoint(x: (begin.x + arrive.x) / 2, y: middle))
        glide.addLine(to: CGPoint(x: size.width, y: middle))
        var area = Path()
        area.move(to: begin)
        area.addQuadCurve(to: arrive, control: CGPoint(x: (begin.x + arrive.x) / 2, y: middle))
        area.addLine(to: CGPoint(x: begin.x, y: middle))
        area.closeSubpath()
        context.fill(area, with: .color(color.opacity(0.22)))
        context.glow(glide, color)
        context.handle(at: begin, color)
        if amount != 0 {
            context.caption(amount > 0 ? "starts sharp" : "starts flat",
                            at: CGPoint(x: begin.x + 9, y: begin.y), anchor: amount > 0 ? .topLeading : .bottomLeading, opacity: 0.6)
        } else {
            context.caption("no ramp", at: CGPoint(x: begin.x + 9, y: middle + 4), anchor: .topLeading)
        }
    }
}

// MARK: - Pan

/// Where notes land between left and right: one row for low and high keys, one
/// for soft and hard playing. Positive amounts are drawn sending high keys and
/// hard notes to the right.
struct PanGraph: View {
    let key: Int
    let velocity: Int
    let color: Color

    var body: some View {
        Canvas { context, size in
            let left: CGFloat = 26, right = size.width - 26
            let middle = (left + right) / 2, half = (right - left) / 2
            var centre = Path()
            centre.move(to: CGPoint(x: middle, y: 6))
            centre.addLine(to: CGPoint(x: middle, y: size.height - 6))
            context.stroke(centre, with: .color(.white.opacity(0.15)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            context.draw(Text("L").font(.system(size: 13, weight: .bold)).foregroundColor(.white.opacity(0.55)),
                         at: CGPoint(x: 12, y: size.height / 2))
            context.draw(Text("R").font(.system(size: 13, weight: .bold)).foregroundColor(.white.opacity(0.55)),
                         at: CGPoint(x: size.width - 12, y: size.height / 2))

            func row(_ amount: Int, y: CGFloat, from: String, to: String) {
                var track = Path()
                track.move(to: CGPoint(x: left, y: y))
                track.addLine(to: CGPoint(x: right, y: y))
                context.stroke(track, with: .color(.white.opacity(0.1)), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                let shift = CGFloat(amount) / 127 * half
                let a = CGPoint(x: middle - shift, y: y), b = CGPoint(x: middle + shift, y: y)
                var spread = Path()
                spread.move(to: a)
                spread.addLine(to: b)
                context.glow(spread, color, lineWidth: 4)
                context.handle(at: a, color.opacity(0.6), radius: 4)
                context.handle(at: b, color, radius: 5)
                if amount == 0 {
                    context.caption("\(from) and \(to) together", at: CGPoint(x: middle, y: y - 8), anchor: .bottom)
                } else {
                    context.caption(from, at: CGPoint(x: a.x, y: y - 8), anchor: .bottom, opacity: 0.6)
                    context.caption(to, at: CGPoint(x: b.x, y: y - 8), anchor: .bottom, opacity: 0.6)
                }
            }
            row(key, y: size.height * 0.36, from: "low keys", to: "high keys")
            row(velocity, y: size.height * 0.80, from: "soft", to: "hard")
        }
        .accessibilityLabel("Pan spread")
        .accessibilityValue("Keyboard \(key), velocity \(velocity)")
    }
}

// MARK: - Wave

/// A picture to tell waves apart at a glance. The plain shapes (sine,
/// triangle, square, pulse, saw) are drawn as they are; every other wave gets a
/// squiggle worked out from its number, which is the same every time but is
/// not the real waveform. Its height follows the oscillator's level.
struct WaveSignature: View {
    let number: Int
    let level: Int
    let color: Color
    /// How many cycles are drawn across the width.
    var cycles: Double = 3
    /// Small pictures are drawn as a plain line, without the halo or the axis.
    var plain = false

    private enum Kind { case sine, triangle, square, pulse(Double), saw, made }

    private var kind: Kind {
        let name = (WSWaveNames.name(number) ?? "").lowercased()
        if name == "sine" { return .sine }
        if name == "triangle" { return .triangle }
        if name == "square" { return .square }
        if name == "saw" { return .saw }
        if name.hasPrefix("pulse"), let width = Double(name.dropFirst(5)) { return .pulse(width / 64) }
        return .made
    }

    /// Five harmonics whose strengths and phases come from the wave number.
    private var harmonics: [(strength: Double, phase: Double)] {
        var seed = UInt32(truncatingIfNeeded: number &* 2_654_435_761 &+ 12345)
        func next() -> Double {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Double(seed >> 8) / Double(1 << 24)
        }
        var list = [(strength: Double, phase: Double)]()
        for harmonic in 1 ... 5 {
            let strength: Double = next() / Double(harmonic) + (harmonic == 1 ? 0.5 : 0)
            let phase: Double = next() * 2 * Double.pi
            list.append((strength, phase))
        }
        return list
    }

    private func value(_ turns: Double, _ kind: Kind, _ harmonics: [(strength: Double, phase: Double)], _ total: Double) -> Double {
        let phase = turns - turns.rounded(.down)
        switch kind {
        case .sine: return sin(turns * 2 * .pi)
        case .triangle: return phase < 0.25 ? 4 * phase : phase < 0.75 ? 2 - 4 * phase : 4 * phase - 4
        case .square: return phase < 0.5 ? 1 : -1
        case .pulse(let width): return phase < width ? 1 : -1
        case .saw: return 1 - 2 * phase
        case .made:
            var sum = 0.0
            for (index, harmonic) in harmonics.enumerated() {
                let angle: Double = turns * 2 * .pi * Double(index + 1) + harmonic.phase
                sum += harmonic.strength * sin(angle)
            }
            return sum / max(0.001, total)
        }
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        let middle: CGFloat = size.height / 2
        let scale: CGFloat = 0.2 + 0.8 * CGFloat(level) / 99
        let reach: CGFloat = (size.height / 2 - (plain ? 2 : 6)) * scale
        let kind = kind, harmonics = harmonics
        let total: Double = harmonics.reduce(0) { $0 + $1.strength }
        var edges = false
        switch kind {
        case .square, .pulse, .saw: edges = true
        default: break
        }

        if !plain {
            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: middle))
            axis.addLine(to: CGPoint(x: size.width, y: middle))
            context.stroke(axis, with: .color(.white.opacity(0.12)), lineWidth: 1)
        }

        var path = Path()
        var x: CGFloat = 0
        while x <= size.width {
            let turns = Double(x / size.width) * cycles
            let y: CGFloat = middle - CGFloat(value(turns, kind, harmonics, total)) * reach
            if x == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                // Hard edges for square, pulse and saw.
                if edges { path.addLine(to: CGPoint(x: x, y: path.currentPoint?.y ?? y)) }
                path.addLine(to: CGPoint(x: x, y: y))
            }
            x += 1
        }
        if plain {
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
        } else {
            context.glow(path, color, lineWidth: 1.6)
        }
    }

    var body: some View {
        Canvas { context, size in draw(&context, size) }
        .help("A picture to tell waves apart. Except for the plain shapes it is not the real waveform. Its height follows the level.")
        .accessibilityHidden(true)
    }
}
