import SwiftUI
import WavestationKit

/// The wave sequence editor. The sequence is a row of blocks, one per step:
/// a block's width is the step's duration, its filled height the level, the
/// shaded wedge at its right the crossfade into the next step. Blocks are
/// dragged to reorder them, waves are dragged in from the list at the right,
/// and the bracket above the row is the loop.
struct WaveSequenceView: View {
    @EnvironmentObject private var model: AppModel
    let bank: UInt8
    let slot: Int

    @State private var draftName = ""
    /// The sequence as it was when the editor opened, for Revert.
    @State private var original: WSWaveSequence?
    /// Points per unit of duration.
    @State private var zoom: CGFloat = 4
    @State private var reorder: (index: Int, offset: CGFloat, target: Int)?
    @State private var resizeBase: (index: Int, duration: Int)?
    @State private var levelBase: (index: Int, level: Int)?
    @State private var waveDrag: (wave: Int, location: CGPoint, target: Int?)?
    @State private var geometry = TimelineGeometry()
    @State private var waveSearch = ""

    static let space = "wave-sequence-editor"
    static let timeline = "wave-sequence-timeline"

    private enum Lane {
        static let loop: CGFloat = 24
        static let blocks: CGFloat = 170
        static let foot: CGFloat = 20
        static let gap: CGFloat = 2
        static let minWidth: CGFloat = 28
        static let maxWidth: CGFloat = 280
        static let gateWidth: CGFloat = 96
        static let inset: CGFloat = 8
    }

    private var list: SlotList { SlotList(bank: bank, kind: .waveSequence) }
    private var sequence: WSWaveSequence? { model.waveSequence(bank: bank, slot: slot) }
    private var editable: Bool { model.isWritable(bank) }

    var body: some View {
        if let sequence, !sequence.steps.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header(sequence)
                    if !editable { readOnlyNote }
                    if let note = model.waveLiveNote(bank: bank, slot: slot) { liveNote(note) }
                    GroupBox { timelineBox(sequence) }
                    HStack(alignment: .top, spacing: 12) {
                        GroupBox(stepTitle(sequence)) { stepControls(sequence).disabled(!editable) }
                            .frame(width: 340)
                        GroupBox("Sequence") { sequenceControls(sequence).disabled(!editable) }
                            .frame(width: 320)
                        if editable {
                            GroupBox("Waves") { palette(sequence) }
                                .frame(minWidth: 240, maxWidth: 360)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .coordinateSpace(name: Self.space)
            .overlay(alignment: .topLeading) { waveGhost }
            .onAppear {
                draftName = model.names(list)?[slot] ?? ""
                original = sequence
                model.selectedSteps = [0]
            }
            .onChange(of: model.names(list)?[slot] ?? "") { draftName = $0 }
            .onDisappear { model.stopAuditionNote() }
        } else {
            Text("This wave sequence has no steps.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Editing helpers

    private func edit(_ name: String, continuous: Bool = false, _ change: (inout WSWaveSequence) -> Void) {
        guard editable else { return }
        model.editWaveSequence(bank: bank, slot: slot, name, continuous: continuous, change)
    }

    /// Applies a change to every selected step.
    private func editSteps(_ name: String, continuous: Bool = false, _ change: (inout WSWaveStep) -> Void) {
        let chosen = model.selectedSteps
        edit(name, continuous: continuous) { sequence in
            for index in sequence.steps.indices where chosen.contains(index) { change(&sequence.steps[index]) }
        }
    }

    private func select(_ index: Int) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            model.selectedSteps.formSymmetricDifference([index])
        } else if flags.contains(.shift), let anchor = model.selectedSteps.min() {
            model.selectedSteps = Set(min(anchor, index) ... max(anchor, index))
        } else {
            model.selectedSteps = [index]
        }
    }

    /// A new step takes its timing from its neighbour so that it fits the rhythm.
    private func insert(wave: Int?, at position: Int, in sequence: WSWaveSequence) {
        let neighbour = sequence.steps[max(0, min(sequence.steps.count - 1, position - 1))]
        var step = neighbour
        if let wave {
            step = WSWaveStep(wave: wave, crossfade: neighbour.crossfade,
                              duration: neighbour.isGate ? 24 : neighbour.duration, level: neighbour.level)
        }
        let before = model.library.banks[bank]?.waveSequences
        edit(wave == nil ? "Duplicate Step" : "Add Step") { sequence in
            sequence.steps.insert(step, at: position)
            // A loop that reached the end keeps reaching it; otherwise the
            // markers stay on the steps they were on.
            let reachedEnd = sequence.loopEnd == sequence.steps.count - 2
            if position <= sequence.loopStart { sequence.loopStart += 1 }
            if position <= sequence.loopEnd || reachedEnd { sequence.loopEnd += 1 }
            if position <= sequence.startStep, sequence.startStep > 0 { sequence.startStep += 1 }
        }
        if model.library.banks[bank]?.waveSequences != before { model.selectedSteps = [position] }
    }

    private func move(_ from: Int, to destination: Int) {
        guard from != destination else { return }
        edit("Move Step") { sequence in
            let step = sequence.steps.remove(at: from)
            sequence.steps.insert(step, at: destination)
        }
        model.selectedSteps = [destination]
    }

    private var readOnlyNote: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
            Text("\(WSBanks.name(wire: bank)) cannot be changed on the synth, so this wave sequence is shown as it is. To build on it, go back to the Browser, right-click it, choose Copy, then Paste Here on a slot in a RAM bank.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.color(wire: bank).opacity(0.12)))
    }

    /// Shown while Live is on: what the synth is doing with this sequence,
    /// and a button that holds a note for listening without a keyboard.
    private func liveNote(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(.green)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if model.canOfferWaveWriting(bank: bank, slot: slot) {
                Button("Write Edits to Synth…") { model.offerWaveWriting(bank: bank, slot: slot) }
                    .help("Compares the bank with the synth, then asks before anything is written")
            }
            Button("Play Alone Again") { model.playWaveSequenceAlone(bank: bank, slot: slot) }
                .help("Makes the synth play this wave sequence by itself again, for when it has gone back to a performance of its own")
                .disabled(model.busy)
            Button { model.toggleAuditionNote() } label: {
                Label(model.auditionNoteOn ? "Stop Note" : "Hold a Note", systemImage: model.auditionNoteOn ? "stop.fill" : "play.fill")
            }
            .help("Holds middle C on the synth until you press again")
        }
        .font(.callout)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.green.opacity(0.12)))
    }

    // MARK: Header

    private func header(_ sequence: WSWaveSequence) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            BankTag(wire: bank)
            Text("wave sequence \(String(format: "%02d", slot))")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Name", text: $draftName)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .frame(width: 150)
                .onSubmit {
                    model.rename(list, slot: slot, to: draftName)
                    draftName = model.names(list)?[slot] ?? draftName
                }
                .disabled(!editable)
                .help("7 characters at most. Press Return to rename.")
            Text("\(sequence.steps.count) step\(sequence.steps.count == 1 ? "" : "s") · total time \(sequence.totalTime)")
                .foregroundStyle(.secondary)
            Spacer()
            poolMeter
            Button("Revert") {
                if let original { edit("Revert Wave Sequence") { $0 = original } }
                model.selectedSteps = [0]
            }
            .disabled(original == nil || original == sequence)
            .help("Undo every change made since this wave sequence was opened")
        }
    }

    /// All 32 sequences of a bank share one pool of steps.
    @ViewBuilder private var poolMeter: some View {
        if let sequences = model.library.banks[bank]?.waveSequences {
            let free = sequences.freeStepCount
            let total = WSWaveSequenceBank.usableSteps
            HStack(spacing: 6) {
                ProgressView(value: Double(total - free), total: Double(total))
                    .frame(width: 90)
                    .tint(free < 20 ? .red : .accentColor)
                Text("\(free) steps free in \(WSBanks.name(wire: bank))")
                    .font(.caption)
                    .foregroundStyle(free < 20 ? Color.red : Color.secondary)
            }
            .help("The 32 wave sequences of a bank share \(total) steps. \(total - free) are in use.")
        }
    }

    // MARK: Timeline

    private func width(_ step: WSWaveStep) -> CGFloat {
        step.isGate ? Lane.gateWidth : min(Lane.maxWidth, max(Lane.minWidth, CGFloat(step.duration) * zoom))
    }

    /// Left edge of every block, and the right edge of the last one.
    private func layout(_ steps: [WSWaveStep]) -> (origins: [CGFloat], widths: [CGFloat], end: CGFloat) {
        var origins = [CGFloat](), widths = [CGFloat]()
        var x = Lane.inset
        for step in steps {
            origins.append(x)
            widths.append(width(step))
            x += widths[widths.count - 1] + Lane.gap
        }
        return (origins, widths, x - Lane.gap)
    }

    /// The step under a horizontal position.
    private func stepIndex(at x: CGFloat, _ frame: (origins: [CGFloat], widths: [CGFloat], end: CGFloat)) -> Int {
        frame.origins.indices.first { x < frame.origins[$0] + frame.widths[$0] + Lane.gap } ?? max(0, frame.origins.count - 1)
    }

    /// Where a dropped step would land: before the first block whose middle is right of x.
    private func insertionIndex(at x: CGFloat, _ frame: (origins: [CGFloat], widths: [CGFloat], end: CGFloat), skipping: Int? = nil) -> Int {
        frame.origins.indices.filter { $0 != skipping && x > frame.origins[$0] + frame.widths[$0] / 2 }.count
    }

    private func timelineBox(_ sequence: WSWaveSequence) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button { insert(wave: WSWaveNames.firstWaveNumber, at: sequence.steps.count, in: sequence) } label: {
                    Label("Add Step", systemImage: "plus")
                }
                .help("Add a step at the end. Dragging a wave in from the list puts it wherever you drop it.")
                Button {
                    if let last = model.selectedSteps.max() { insertCopy(of: last, in: sequence) }
                } label: {
                    Label("Duplicate", systemImage: "plus.square.on.square")
                }
                .disabled(model.selectedSteps.isEmpty)
                Button { model.deleteSelectedSteps() } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(model.selectedSteps.isEmpty || sequence.steps.count <= 1)
                Text(editable ? "Drag a block to move it, its right edge to change its length, its top line to change its level." : "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
                Slider(value: $zoom, in: 1 ... 14).frame(width: 130)
                Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
            }
            .controlSize(.small)
            .disabled(!editable)

            ScrollView(.horizontal) {
                timeline(sequence)
            }
            .background(GeometryReader { proxy in
                let frame = proxy.frame(in: .named(Self.space))
                Color.clear
                    .onAppear { geometry.visible = frame }
                    .onChange(of: frame) { geometry.visible = $0 }
            })
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor).opacity(0.5)))
        }
        .padding(4)
    }

    private func insertCopy(of index: Int, in sequence: WSWaveSequence) {
        guard sequence.steps.indices.contains(index) else { return }
        model.selectedSteps = [index]
        // `insert` copies the neighbour before the position, which is the step itself.
        insert(wave: nil, at: index + 1, in: sequence)
    }

    private func timeline(_ sequence: WSWaveSequence) -> some View {
        let frame = layout(sequence.steps)
        let height = Lane.loop + Lane.blocks + Lane.foot
        return ZStack(alignment: .topLeading) {
            loopBracket(sequence, frame)

            ForEach(Array(sequence.steps.enumerated()), id: \.offset) { index, step in
                let dragged = reorder?.index == index
                StepBlock(step: step, zoom: zoom, selected: model.selectedSteps.contains(index))
                    .frame(width: frame.widths[index], height: Lane.blocks)
                    .opacity(dragged ? 0.8 : 1)
                    .offset(x: frame.origins[index] + (dragged ? reorder?.offset ?? 0 : 0), y: Lane.loop)
                    .zIndex(dragged ? 2 : 0)
                    .onTapGesture { select(index) }
                    .gesture(reorderGesture(index, frame))
                    .contextMenu { stepMenu(index, sequence) }

                footer(index, sequence)
                    .frame(width: frame.widths[index], height: Lane.foot)
                    .offset(x: frame.origins[index], y: Lane.loop + Lane.blocks)

                // The top line of the level: drag it up or down.
                Color.clear
                    .frame(width: max(8, frame.widths[index] - 12), height: 9)
                    .contentShape(Rectangle())
                    .offset(x: frame.origins[index] + 2,
                            y: Lane.loop + Lane.blocks * (1 - CGFloat(step.level) / 99) - 4)
                    .zIndex(3)
                    .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
                    .gesture(levelGesture(index, step))

                // The right edge: drag it to change the duration.
                if !step.isGate {
                    Color.clear
                        .frame(width: 8, height: Lane.blocks)
                        .contentShape(Rectangle())
                        .offset(x: frame.origins[index] + frame.widths[index] - 5, y: Lane.loop)
                        .zIndex(4)
                        .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                        .gesture(resizeGesture(index, step))
                }
            }

            if let target = reorder?.target ?? waveDrag?.target {
                insertionMark(target, frame, skipping: reorder?.index)
            }
        }
        .frame(width: frame.end + Lane.inset + 40, height: height, alignment: .topLeading)
        .coordinateSpace(name: Self.timeline)
        .background(GeometryReader { proxy in
            let origin = proxy.frame(in: .named(Self.space)).origin
            Color.clear
                .onAppear { geometry.contentOrigin = origin }
                .onChange(of: origin) { geometry.contentOrigin = $0 }
        })
        .padding(.vertical, 6)
    }

    private func footer(_ index: Int, _ sequence: WSWaveSequence) -> some View {
        HStack(spacing: 2) {
            if index == sequence.startStep {
                Image(systemName: "play.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.green)
                    .help("Playback starts on this step")
            }
            Text("\(index + 1)")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// A line where a dragged step or wave would be put down.
    private func insertionMark(_ target: Int, _ frame: (origins: [CGFloat], widths: [CGFloat], end: CGFloat), skipping: Int?) -> some View {
        let others = frame.origins.indices.filter { $0 != skipping }
        let x: CGFloat = target < others.count
            ? frame.origins[others[target]] - Lane.gap / 2 - 1.5
            : (others.last.map { frame.origins[$0] + frame.widths[$0] } ?? Lane.inset) + Lane.gap / 2 - 1.5
        return RoundedRectangle(cornerRadius: 1.5)
            .fill(Color.accentColor)
            .frame(width: 3, height: Lane.blocks + 8)
            .offset(x: x, y: Lane.loop - 4)
            .zIndex(5)
            .allowsHitTesting(false)
    }

    // MARK: Gestures

    private func reorderGesture(_ index: Int, _ frame: (origins: [CGFloat], widths: [CGFloat], end: CGFloat)) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(Self.timeline))
            .onChanged { value in
                guard editable else { return }
                if reorder == nil { model.selectedSteps = [index] }
                reorder = (index, value.translation.width, insertionIndex(at: value.location.x, frame, skipping: index))
            }
            .onEnded { _ in
                if let reorder { move(reorder.index, to: reorder.target) }
                reorder = nil
            }
    }

    private func resizeGesture(_ index: Int, _ step: WSWaveStep) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.timeline))
            .onChanged { value in
                if resizeBase == nil {
                    resizeBase = (index, step.duration)
                    model.selectedSteps = [index]
                }
                guard let base = resizeBase else { return }
                let duration = max(1, min(499, base.duration + Int((value.translation.width / zoom).rounded())))
                edit("Change Duration", continuous: true) { $0.steps[index].duration = duration }
            }
            .onEnded { _ in
                resizeBase = nil
                model.finishWaveSequenceEdit("Change Duration")
            }
    }

    private func levelGesture(_ index: Int, _ step: WSWaveStep) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.timeline))
            .onChanged { value in
                if levelBase == nil {
                    levelBase = (index, step.level)
                    if !model.selectedSteps.contains(index) { model.selectedSteps = [index] }
                }
                guard let base = levelBase else { return }
                let level = max(0, min(99, base.level - Int((value.translation.height / Lane.blocks * 99).rounded())))
                // Dragging one of several selected steps sets the level of all of them.
                editSteps("Change Level", continuous: true) { $0.level = level }
            }
            .onEnded { _ in
                levelBase = nil
                model.finishWaveSequenceEdit("Change Level")
            }
    }

    // MARK: Loop

    private func loopBracket(_ sequence: WSWaveSequence, _ frame: (origins: [CGFloat], widths: [CGFloat], end: CGFloat)) -> some View {
        let start = min(sequence.loopStart, sequence.steps.count - 1)
        let end = min(max(start, sequence.loopEnd), sequence.steps.count - 1)
        let left = frame.origins[start]
        let right = frame.origins[end] + frame.widths[end]
        let on = sequence.loopRepeats > 0
        let color: Color = on ? .green : .secondary
        let label = !on ? "loop off"
            : (sequence.loopRepeats == WSWaveSequence.infiniteRepeats ? "loop ∞" : "loop ×\(sequence.loopRepeats)")
                + (sequence.backAndForth ? "  ⇄" : "  →")
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 4)
                .fill(color.opacity(on ? 0.30 : 0.15))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(color.opacity(0.8), lineWidth: 1))
                .overlay(
                    Text(label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(on ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .opacity(right - left > 54 ? 1 : 0))
                .frame(width: max(10, right - left), height: 16)
                .offset(x: left, y: 3)
                .allowsHitTesting(false)
            loopHandle(color).offset(x: left - 3, y: 0)
                .gesture(loopGesture(frame) { sequence, index in sequence.loopStart = min(index, sequence.loopEnd) })
                .help("Drag to move the start of the loop")
            loopHandle(color).offset(x: right - 9, y: 0)
                .gesture(loopGesture(frame) { sequence, index in sequence.loopEnd = max(index, sequence.loopStart) })
                .help("Drag to move the end of the loop")
        }
    }

    private func loopHandle(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(color)
            .frame(width: 6, height: 22)
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .zIndex(6)
    }

    private func loopGesture(_ frame: (origins: [CGFloat], widths: [CGFloat], end: CGFloat),
                             _ apply: @escaping (inout WSWaveSequence, Int) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.timeline))
            .onChanged { value in
                let index = stepIndex(at: value.location.x, frame)
                edit("Move Loop", continuous: true) { apply(&$0, index) }
            }
            .onEnded { _ in model.finishWaveSequenceEdit("Move Loop") }
    }

    // MARK: Step menu

    @ViewBuilder private func stepMenu(_ index: Int, _ sequence: WSWaveSequence) -> some View {
        if editable {
            Button("Duplicate") { insertCopy(of: index, in: sequence) }
            Button("Delete") {
                if !model.selectedSteps.contains(index) { model.selectedSteps = [index] }
                model.deleteSelectedSteps()
            }
            .disabled(sequence.steps.count <= 1)
            Divider()
        }
        Button("Loop Starts Here") { edit("Move Loop") { $0.loopStart = index; $0.loopEnd = max($0.loopEnd, index) } }
        Button("Loop Ends Here") { edit("Move Loop") { $0.loopEnd = index; $0.loopStart = min($0.loopStart, index) } }
        Button("Start Playback Here") { edit("Change Start Step") { $0.startStep = index } }
    }

    // MARK: Step controls

    private func stepTitle(_ sequence: WSWaveSequence) -> String {
        let chosen = model.selectedSteps.filter { sequence.steps.indices.contains($0) }.sorted()
        switch chosen.count {
        case 0: return "Step"
        case 1: return "Step \(chosen[0] + 1)"
        default: return "\(chosen.count) steps"
        }
    }

    @ViewBuilder private func stepControls(_ sequence: WSWaveSequence) -> some View {
        let chosen = model.selectedSteps.filter { sequence.steps.indices.contains($0) }.sorted()
        VStack(alignment: .leading, spacing: 6) {
            if let first = chosen.first {
                let step = sequence.steps[first]
                HStack(spacing: 6) {
                    Text("Wave").frame(width: StepNumberRow.labelWidth, alignment: .leading)
                    Text("\(step.wave)").monospacedDigit().foregroundStyle(.secondary)
                    Text(WSWaveNames.name(step.wave) ?? "Wave").lineLimit(1)
                    Spacer(minLength: 0)
                    Stepper("Wave", value: Binding(
                        get: { step.wave },
                        set: { wave in editSteps("Change Wave") { $0.wave = wave } }),
                        in: WSWaveNames.firstWaveNumber ... WSWaveNames.firstWaveNumber + WSWaveNames.all.count - 1)
                        .labelsHidden()
                }
                .help("Double-click a wave in the list at the right to use it for the selected steps.")
                StepNumberRow(label: "Coarse tune", value: step.coarse, range: -24 ... 24, slider: -24 ... 24, signed: true,
                              set: { value, moving in editSteps("Change Tuning", continuous: moving) { $0.coarse = value } },
                              done: { model.finishWaveSequenceEdit("Change Tuning") })
                StepNumberRow(label: "Fine tune", value: step.fine, range: -99 ... 99, slider: -99 ... 99, signed: true,
                              set: { value, moving in editSteps("Change Tuning", continuous: moving) { $0.fine = value } },
                              done: { model.finishWaveSequenceEdit("Change Tuning") })
                StepNumberRow(label: "Level", value: step.level, range: 0 ... 99, slider: 0 ... 99,
                              set: { value, moving in editSteps("Change Level", continuous: moving) { $0.level = value } },
                              done: { model.finishWaveSequenceEdit("Change Level") })
                StepNumberRow(label: "Duration", value: min(499, step.duration), range: 1 ... 499, slider: 1 ... 96,
                              set: { value, moving in editSteps("Change Duration", continuous: moving) { $0.duration = value } },
                              done: { model.finishWaveSequenceEdit("Change Duration") })
                    .disabled(step.isGate)
                StepNumberRow(label: "Crossfade", value: step.crossfade, range: 0 ... 998, slider: 0 ... 96,
                              set: { value, moving in editSteps("Change Crossfade", continuous: moving) { $0.crossfade = value } },
                              done: { model.finishWaveSequenceEdit("Change Crossfade") })
                Toggle("Gate: hold this step for as long as the key is down", isOn: Binding(
                    get: { step.isGate },
                    set: { gate in editSteps("Change Duration") { $0.duration = gate ? WSWaveStep.gate : 24 } }))
                    .toggleStyle(.checkbox)
                if chosen.count > 1 {
                    Text("Changes apply to all \(chosen.count) selected steps.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Click a step to change it.").foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
    }

    // MARK: Sequence controls

    private func sequenceControls(_ sequence: WSWaveSequence) -> some View {
        let count = sequence.steps.count
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("Loop").frame(width: StepNumberRow.labelWidth, alignment: .leading)
                Text("step").foregroundStyle(.secondary)
                stepper(sequence.loopStart + 1, 1 ... sequence.loopEnd + 1, "Move Loop") { $0.loopStart = $1 - 1 }
                Text("to").foregroundStyle(.secondary)
                stepper(sequence.loopEnd + 1, sequence.loopStart + 1 ... count, "Move Loop") { $0.loopEnd = $1 - 1 }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Text("Repeats").frame(width: StepNumberRow.labelWidth, alignment: .leading)
                Picker("Repeats", selection: Binding(
                    get: { sequence.loopRepeats == 0 ? 0 : (sequence.loopRepeats == WSWaveSequence.infiniteRepeats ? 2 : 1) },
                    set: { mode in edit("Change Loop") { $0.loopRepeats = [0, min(126, max(1, $0.loopRepeats == 127 ? 2 : $0.loopRepeats)), 127][mode] } })) {
                    Text("Off").tag(0)
                    Text("Count").tag(1)
                    Text("Forever").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                if (1 ... 126).contains(sequence.loopRepeats) {
                    stepper(sequence.loopRepeats, 1 ... 126, "Change Loop") { $0.loopRepeats = $1 }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Text("Direction").frame(width: StepNumberRow.labelWidth, alignment: .leading)
                Picker("Direction", selection: Binding(
                    get: { sequence.backAndForth },
                    set: { value in edit("Change Loop") { $0.backAndForth = value } })) {
                    Text("Forward").tag(false)
                    Text("Back and forth").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 0)
            }
            Divider()
            HStack(spacing: 6) {
                Text("Start step").frame(width: StepNumberRow.labelWidth, alignment: .leading)
                stepper(sequence.startStep + 1, 1 ... count, "Change Start Step") { $0.startStep = $1 - 1 }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Text("Start moved by").frame(width: StepNumberRow.labelWidth, alignment: .leading)
                Picker("Source", selection: Binding(
                    get: { min(sequence.modSource, WSPatchParams.sources.count - 1) },
                    set: { source in edit("Change Modulation") { $0.modSource = source } })) {
                    ForEach(Array(WSPatchParams.sources.enumerated()), id: \.offset) { index, name in
                        Text(name).tag(index)
                    }
                }
                .labelsHidden()
            }
            StepNumberRow(label: "Amount", value: sequence.modAmount, range: -127 ... 127, slider: -127 ... 127, signed: true,
                          set: { value, moving in edit("Change Modulation", continuous: moving) { $0.modAmount = value } },
                          done: { model.finishWaveSequenceEdit("Change Modulation") })
            if sequence.modAmount != 0 {
                Text("The synth keeps a position table for this modulation. It is left as stored, so after steps are moved or retimed the modulated start can land slightly off.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
    }

    private func stepper(_ value: Int, _ range: ClosedRange<Int>, _ name: String,
                         _ apply: @escaping (inout WSWaveSequence, Int) -> Void) -> some View {
        HStack(spacing: 3) {
            Text("\(value)").monospacedDigit().frame(minWidth: 22, alignment: .trailing)
            Stepper(name, value: Binding(get: { value }, set: { new in edit(name) { apply(&$0, new) } }), in: range)
                .labelsHidden()
        }
    }

    // MARK: Wave list

    private var waveMatches: [Int] {
        let all = Array(WSWaveNames.firstWaveNumber ..< WSWaveNames.firstWaveNumber + WSWaveNames.all.count)
        let query = waveSearch.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return all }
        return all.filter { "\($0) \(WSWaveNames.name($0) ?? "")".localizedCaseInsensitiveContains(query) }
    }

    private func palette(_ sequence: WSWaveSequence) -> some View {
        let used = Set(sequence.steps.map(\.wave))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search waves", text: $waveSearch).textFieldStyle(.plain)
                if !waveSearch.isEmpty {
                    Button { waveSearch = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(waveMatches, id: \.self) { wave in
                        WaveRow(wave: wave, used: used.contains(wave))
                            .gesture(waveDragGesture(wave, sequence))
                            .simultaneousGesture(TapGesture(count: 2).onEnded {
                                editSteps("Change Wave") { $0.wave = wave }
                            })
                    }
                }
            }
            .frame(height: 232)
            Text("Drag a wave onto the row of steps to add it there. Double-click to use it for the selected steps.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
    }

    private func waveDragGesture(_ wave: Int, _ sequence: WSWaveSequence) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(Self.space))
            .onChanged { value in
                var target: Int?
                if geometry.visible.insetBy(dx: 0, dy: -20).contains(value.location) {
                    target = insertionIndex(at: value.location.x - geometry.contentOrigin.x, layout(sequence.steps))
                }
                waveDrag = (wave, value.location, target)
            }
            .onEnded { _ in
                if let target = waveDrag?.target { insert(wave: wave, at: target, in: sequence) }
                waveDrag = nil
            }
    }

    @ViewBuilder private var waveGhost: some View {
        if let waveDrag {
            HStack(spacing: 6) {
                Text("\(waveDrag.wave)").monospacedDigit().foregroundStyle(.secondary)
                Text(WSWaveNames.name(waveDrag.wave) ?? "Wave")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.accentColor, lineWidth: 1.5))
            .shadow(radius: 6, y: 2)
            .fixedSize()
            .position(x: waveDrag.location.x + 14, y: waveDrag.location.y - 18)
            .allowsHitTesting(false)
        }
    }
}

/// Where the row of steps is on screen, for dropping a wave on it. Kept out of
/// view state so that scrolling does not redraw anything.
final class TimelineGeometry {
    var visible = CGRect.zero
    var contentOrigin = CGPoint.zero
}

// MARK: - Pieces

/// One step: filled to its level in a colour that belongs to its wave, with
/// the crossfade shaded at the right.
struct StepBlock: View {
    let step: WSWaveStep
    let zoom: CGFloat
    let selected: Bool

    /// The same wave always gets the same colour, so repeats stand out.
    static func color(_ wave: Int) -> Color {
        Color(hue: Double((wave * 47) % 360) / 360, saturation: 0.50, brightness: 0.82)
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let top = size.height * (1 - CGFloat(step.level) / 99)
            let fade = min(size.width, CGFloat(step.crossfade) * zoom)
            let color = Self.color(step.wave)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07))
                Path { path in
                    path.addRoundedRect(in: CGRect(x: 0, y: top, width: size.width, height: max(2, size.height - top)),
                                        cornerSize: CGSize(width: 4, height: 4))
                }
                .fill(color.opacity(0.85))
                if fade > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: size.width - fade, y: size.height))
                        path.addLine(to: CGPoint(x: size.width, y: top))
                        path.addLine(to: CGPoint(x: size.width, y: size.height))
                        path.closeSubpath()
                    }
                    .fill(Color.black.opacity(0.30))
                }
                Rectangle()
                    .fill(Color.primary.opacity(0.55))
                    .frame(width: size.width, height: 1.5)
                    .offset(y: top - 0.75)
                label(size)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(selected ? Color.accentColor : Color.primary.opacity(0.15),
                                                               lineWidth: selected ? 2.5 : 1))
        }
        .contentShape(Rectangle())
    }

    private var name: String { WSWaveNames.name(step.wave) ?? "Wave \(step.wave)" }
    private var tuning: String? { step.coarse == 0 ? nil : (step.coarse > 0 ? "+\(step.coarse)" : "\(step.coarse)") }

    @ViewBuilder private func label(_ size: CGSize) -> some View {
        if size.width >= 84 {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.caption.weight(.medium)).lineLimit(1)
                Text(step.isGate ? "gate" : "\(step.duration)").font(.caption2).foregroundStyle(.secondary)
                if let tuning { Text(tuning).font(.caption2).foregroundStyle(.secondary) }
            }
            .padding(5)
            .frame(width: size.width, alignment: .leading)
        } else {
            // Narrow steps carry their name upright.
            let length = size.height - (tuning == nil ? 10 : 26)
            VStack(spacing: 0) {
                Text(name)
                    .font(.caption)
                    .lineLimit(1)
                    .frame(width: length, alignment: .trailing)
                    .rotationEffect(.degrees(-90))
                    .frame(width: size.width, height: length)
                if let tuning {
                    Text(tuning)
                        .font(.system(size: 9))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(width: size.width, height: 14)
                }
            }
            .padding(.top, 4)
        }
    }
}

struct WaveRow: View {
    let wave: Int
    let used: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2)
                .fill(StepBlock.color(wave).opacity(used ? 1 : 0.35))
                .frame(width: 9, height: 9)
            Text("\(wave)").monospacedDigit().foregroundStyle(.secondary).frame(width: 30, alignment: .trailing)
            Text(WSWaveNames.name(wave) ?? "Wave").lineLimit(1)
            Spacer(minLength: 0)
            if used { Image(systemName: "checkmark").font(.caption2).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 6)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(hovering ? 0.10 : 0.03)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(used ? "Used in this wave sequence" : "")
    }
}

/// A labelled number with a slider, a field for typing it and a stepper.
/// `moving` is true while the slider is being dragged.
struct StepNumberRow: View {
    static let labelWidth: CGFloat = 96
    let label: String
    let value: Int
    let range: ClosedRange<Int>
    /// The slider can cover less than the full range, for values that are usually small.
    let slider: ClosedRange<Int>
    var signed = false
    let set: (Int, Bool) -> Void
    let done: () -> Void
    @State private var text = ""

    var body: some View {
        let upper = max(slider.upperBound, min(range.upperBound, value))
        HStack(spacing: 6) {
            Text(label).frame(width: Self.labelWidth, alignment: .leading).lineLimit(1)
            Slider(value: Binding(get: { Double(value) }, set: { set(clamp(Int($0.rounded())), true) }),
                   in: Double(slider.lowerBound) ... Double(upper),
                   onEditingChanged: { editing in if !editing { done() } })
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 52)
                .onSubmit {
                    let typed = Int(text.replacingOccurrences(of: "+", with: "")).map(clamp)
                    if let typed { set(typed, false) }
                    text = shown(typed ?? value)
                }
            Stepper(label, value: Binding(get: { value }, set: { set(clamp($0), false) }), in: range)
                .labelsHidden()
        }
        .onAppear { text = shown(value) }
        .onChange(of: value) { text = shown($0) }
    }

    private func shown(_ number: Int) -> String { signed && number > 0 ? "+\(number)" : "\(number)" }
    private func clamp(_ number: Int) -> Int { max(range.lowerBound, min(range.upperBound, number)) }
}

/// A wave sequence at a glance: one bar per step, as wide as the step is
/// long and as tall as it is loud.
struct SequenceStrip: View {
    let sequence: WSWaveSequence

    var body: some View {
        Canvas { context, size in
            let lengths = sequence.steps.map { CGFloat($0.isGate ? 48 : $0.duration) }
            let total = max(1, lengths.reduce(0, +))
            var x: CGFloat = 0
            for (step, length) in zip(sequence.steps, lengths) {
                let width = length / total * size.width
                let height = max(2, size.height * CGFloat(step.level) / 99)
                let bar = CGRect(x: x, y: size.height - height, width: max(1, width - 1), height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(StepBlock.color(step.wave)))
                x += width
            }
        }
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.06)))
    }
}
