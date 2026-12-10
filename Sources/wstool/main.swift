import CoreMIDI
import Foundation
import WavestationKit

// wstool — command-line companion to the app.
//
//   wstool selftest          run the codec and data-model checks
//   wstool info FILE.syx     list what a .syx file contains
//   wstool ports             list MIDI inputs and outputs
//   wstool demo FILE.syx     write a made-up RAM1 bank for trying the app without a synth

var failures = 0

func check(_ condition: @autoclosure () throws -> Bool, _ what: String) {
    let ok = (try? condition()) ?? false
    if !ok { failures += 1 }
    print("\(ok ? "ok  " : "FAIL") \(what)")
}

/// Deterministic filler so every byte of a record is exercised.
func filler(_ count: Int, seed: Int) -> [UInt8] {
    var state = UInt32(truncatingIfNeeded: seed &* 2654435761 &+ 1)
    return (0 ..< count).map { _ in
        state = state &* 1664525 &+ 1013904223
        return UInt8(truncatingIfNeeded: state >> 24)
    }
}

func demoPatch(_ index: Int) -> WSPatch {
    var raw = [UInt8](repeating: 0, count: WSPatch.size)
    raw.replaceSubrange(0 ..< 16, with: Array(String(format: "Demo Patch %02d", index).padding(toLength: 16, withPad: " ", startingAt: 0).utf8))
    raw[86] = UInt8(index % 3) // single / double / quad
    for osc in 0 ..< 4 {
        let wave = 32 + (index * 7 + osc * 13) % 300
        raw[90 + osc * 84 + 3] = UInt8(wave >> 8)
        raw[90 + osc * 84 + 4] = UInt8(wave & 0xFF)
    }
    return try! WSPatch(raw: raw)
}

func demoPerformance(_ index: Int) -> WSPerformance {
    var raw = [UInt8](repeating: 0, count: WSPerformance.size)
    let name = Array(String(format: "Demo Perf %02d", index).padding(toLength: 15, withPad: " ", startingAt: 0).utf8) + [0]
    raw.replaceSubrange(0 ..< 16, with: name)
    for part in 0 ..< 8 {
        let at = 37 + part * 18
        raw[at] = 0
        raw[at + 1] = part <= index % 3 ? UInt8((index + part * 5) % 35) : 0xFF
    }
    return try! WSPerformance(raw: raw)
}

func demoSequences() -> WSWaveSequenceBank {
    var bank = WSWaveSequenceBank.blank()
    for index in 0 ..< 32 {
        var sequence = WSWaveSequence(steps: (0 ... index % 9 + 1).map { step in
            WSWaveStep(wave: 32 + (index * 7 + step * 13) % 300, coarse: [0, 0, 12, -12, 7][(index + step) % 5],
                       crossfade: step % 3 * 4, duration: 6 + (index + step * 5) % 30, level: 99 - step % 4 * 15)
        })
        sequence.loopStart = index % 2
        sequence.loopEnd = sequence.steps.count - 1
        sequence.backAndForth = index % 3 == 0
        try! bank.setSequence(index, sequence)
        bank.setName(index, String(format: "Demo %02d", index))
    }
    return bank
}

/// A stand-in for the synth's wave sequence memory that understands the
/// parameter changes the editor sends and limits crossfades the way the A/D
/// was seen to. Like the A/D it ignores the insert and delete commands.
struct FakeSequenceMemory {
    var steps: [WSWaveStep]
    var loopStart = 0, loopEnd = 0, repeats = 0, direction = 0, startStep = 0, modSource = 0, modAmount = 0
    var current = 0

    init(_ sequence: WSWaveSequence) {
        steps = sequence.steps
        loopStart = sequence.loopStart
        loopEnd = sequence.loopEnd
        repeats = sequence.loopRepeats
        direction = sequence.backAndForth ? 1 : 0
        startStep = sequence.startStep
        modSource = sequence.modSource
        modAmount = sequence.modAmount
    }

    mutating func receive(_ message: WSWaveSequenceMessage) {
        let value = message.value
        switch message.number {
        case WSWaveSequenceEdit.sequenceBank, WSWaveSequenceEdit.sequenceNumber: break
        case WSWaveSequenceEdit.step: current = max(0, min(steps.count - 1, value - 1))
        case WSWaveSequenceEdit.waveNumber: steps[current].wave = value
        case WSWaveSequenceEdit.coarse: steps[current].coarse = value
        case WSWaveSequenceEdit.fine: steps[current].fine = value
        case WSWaveSequenceEdit.level: steps[current].level = value
        case WSWaveSequenceEdit.duration:
            steps[current].duration = value
            // The crossfade into the step gives way last.
            if current > 0 { steps[current - 1].crossfade = min(steps[current - 1].crossfade, 2 * value) }
            steps[current].crossfade = max(0, min(steps[current].crossfade, 2 * value - (current > 0 ? steps[current - 1].crossfade : 0)))
        case WSWaveSequenceEdit.crossfade:
            var limit = 2 * steps[current].duration - (current > 0 ? steps[current - 1].crossfade : 0)
            if current + 1 < steps.count { limit = min(limit, 2 * steps[current + 1].duration - steps[current + 1].crossfade) }
            if current == loopEnd, loopStart != loopEnd { limit = min(limit, 2 * steps[loopStart].duration - steps[loopStart].crossfade) }
            steps[current].crossfade = max(0, min(value, limit))
        // Neither end of the loop may cross the other.
        case WSWaveSequenceEdit.loopStart: loopStart = max(0, min(loopEnd, value - 1))
        case WSWaveSequenceEdit.loopEnd: loopEnd = max(loopStart, min(steps.count - 1, value - 1))
        case WSWaveSequenceEdit.repeats: repeats = value
        case WSWaveSequenceEdit.loopDirection: direction = value
        case WSWaveSequenceEdit.startStep: startStep = max(0, min(steps.count - 1, value - 1))
        case WSWaveSequenceEdit.modSource: modSource = value
        case WSWaveSequenceEdit.modAmount: modAmount = value
        default: break
        }
    }

    var sequence: WSWaveSequence {
        var result = WSWaveSequence(steps: steps)
        result.loopStart = loopStart
        result.loopEnd = loopEnd
        result.loopRepeats = repeats
        result.backAndForth = direction == 1
        result.startStep = startStep
        result.modSource = modSource
        result.modAmount = modAmount
        return result
    }
}

/// Sends everything needed to turn `mirror` into `target` to a fake synth and
/// returns the number of messages, or nil if it does not get there.
func converge(_ memory: inout FakeSequenceMemory, from mirror: WSWaveSequenceMirror, to target: WSWaveSequence) -> Int? {
    var mirror = mirror
    var count = 0
    for _ in 0 ..< 2000 {
        guard let batch = WSWaveSequenceEdit.nextBatch(bank: 0, number: 0, mirror: mirror, target: target) else {
            if memory.sequence != target { print("   synth:  \(describe(memory.sequence))\n   editor: \(describe(target))") }
            return memory.sequence == target ? count : nil
        }
        for message in batch.messages { memory.receive(message) }
        count += batch.messages.count
        mirror = batch.result
    }
    return nil
}

/// One edit to a wave sequence, written as text: level:STEP:VALUE,
/// duration:STEP:VALUE, crossfade:STEP:VALUE, coarse:STEP:VALUE, fine:STEP:VALUE,
/// wave:STEP:NUMBER, insert:STEP:WAVE (the new step becomes STEP),
/// delete:STEP, move:FROM:TO, loop:START:END, repeats:N, direction:0|1,
/// start:STEP, source:N, amount:N. Steps count from 1.
func applyEdit(_ text: String, to sequence: inout WSWaveSequence) -> Bool {
    let parts = text.split(separator: ":").map(String.init)
    let numbers = parts.dropFirst().compactMap { Int($0) }
    guard let name = parts.first, numbers.count == parts.count - 1 else { return false }
    func step(_ number: Int) -> Int? { sequence.steps.indices.contains(number - 1) ? number - 1 : nil }
    let before = sequence
    switch (name, numbers.count) {
    case ("level", 2): guard let i = step(numbers[0]) else { return false }; sequence.steps[i].level = numbers[1]
    case ("duration", 2): guard let i = step(numbers[0]) else { return false }; sequence.steps[i].duration = numbers[1]
    case ("crossfade", 2): guard let i = step(numbers[0]) else { return false }; sequence.steps[i].crossfade = numbers[1]
    case ("coarse", 2): guard let i = step(numbers[0]) else { return false }; sequence.steps[i].coarse = numbers[1]
    case ("fine", 2): guard let i = step(numbers[0]) else { return false }; sequence.steps[i].fine = numbers[1]
    case ("wave", 2): guard let i = step(numbers[0]) else { return false }; sequence.steps[i].wave = numbers[1]
    case ("insert", 2):
        guard (1 ... sequence.steps.count + 1).contains(numbers[0]) else { return false }
        sequence.steps.insert(WSWaveStep(wave: numbers[1], duration: 12), at: numbers[0] - 1)
        sequence.loopEnd = min(sequence.loopEnd + 1, sequence.steps.count - 1)
    case ("delete", 1):
        guard let i = step(numbers[0]), sequence.steps.count > 1 else { return false }
        sequence.steps.remove(at: i)
    case ("move", 2):
        guard let from = step(numbers[0]), let to = step(numbers[1]) else { return false }
        sequence.steps.insert(sequence.steps.remove(at: from), at: to)
    case ("loop", 2): sequence.loopStart = numbers[0] - 1; sequence.loopEnd = numbers[1] - 1
    case ("repeats", 1): sequence.loopRepeats = numbers[0]
    case ("direction", 1): sequence.backAndForth = numbers[0] == 1
    case ("start", 1): sequence.startStep = numbers[0] - 1
    case ("source", 1): sequence.modSource = numbers[0]
    case ("amount", 1): sequence.modAmount = numbers[0]
    default: return false
    }
    sequence.clampMarkers()
    sequence.fitCrossfades(editedFrom: before)
    return true
}

func describe(_ sequence: WSWaveSequence) -> String {
    let steps = sequence.steps.enumerated().map { index, step in
        "\(index + 1):\(WSWaveNames.name(step.wave) ?? "wave \(step.wave)") d\(step.duration) x\(step.crossfade) l\(step.level)"
            + (step.coarse == 0 ? "" : " c\(step.coarse)") + (step.fine == 0 ? "" : " f\(step.fine)")
    }
    return steps.joined(separator: " | ")
        + "  [loop \(sequence.loopStart + 1)–\(sequence.loopEnd + 1) ×\(sequence.loopRepeats)\(sequence.backAndForth ? " b/f" : "") start \(sequence.startStep + 1) mod \(sequence.modSource):\(sequence.modAmount)]"
}

/// Compares the wave sequences of two files by what they play, not by how
/// their steps are laid out in the pool.
func compareWaveSequences(_ first: String, _ second: String) {
    func load(_ path: String) -> WSLibrary {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { print("Cannot read \(path)"); exit(1) }
        var library = WSLibrary()
        _ = library.importSyx(data)
        return library
    }
    let a = load(first), b = load(second)
    var compared = 0, different = 0
    for bank in a.banks.keys.sorted() {
        guard let left = a.banks[bank]?.waveSequences, let right = b.banks[bank]?.waveSequences else { continue }
        compared += 1
        for index in 0 ..< WSWaveSequenceBank.sequenceCount {
            let one = left.sequence(index), two = right.sequence(index)
            // The second file may be a readback that carries spare steps.
            let same = WSWaveSequenceEdit.plays(two, as: one)
            if same, one.steps.count != two.steps.count {
                print("\(WSBanks.name(wire: bank)) \(String(format: "%02d", index)) “\(left.names[index])” plays the same; the second file has \(two.steps.count - one.steps.count) spare steps after it")
            }
            if !same || left.names[index] != right.names[index] {
                different += 1
                print("\(WSBanks.name(wire: bank)) \(String(format: "%02d", index)) “\(left.names[index])”\(left.names[index] != right.names[index] ? " / “\(right.names[index])”" : "") differs:")
                if !same {
                    print("   \(first): \(describe(one))")
                    print("   \(second): \(describe(two))")
                }
            }
        }
        print("\(WSBanks.name(wire: bank)): steps free \(left.freeStepCount) / \(right.freeStepCount)")
    }
    if compared == 0 { print("The files have no wave sequence bank in common."); exit(1) }
    print(different == 0 ? "All wave sequences play the same." : "\(different) wave sequence(s) differ.")
}

/// Tests of live wave sequence work against the synth.
///   audition  sets up a one-part performance and patch that play the
///             sequence and plays a few notes. Only edit buffers change.
///   edit      applies EDITS (see applyEdit) to the sequence with parameter
///             changes, or by sending the bank when the number of steps
///             changes. This changes the sequence stored on the synth. The
///             file must hold what the synth holds. With --expect OUT the
///             bank as it should then read back is written to OUT.
///   session   applies the EDITS one at a time the way the app's Live does,
///             with spare steps. Changes the stored sequence on the synth.
///   restore   sends the file's wave sequences for the bank to the synth.
@MainActor
func waveLiveTest(stage: String, file: String, bank: UInt8, slot: Int, edits: [String], expect: String?, port: String?, channel: String?) async {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)) else { print("Cannot read \(file)"); exit(1) }
    var library = WSLibrary()
    _ = library.importSyx(data)
    guard var sequences = library.banks[bank]?.waveSequences, (0 ..< WSWaveSequenceBank.sequenceCount).contains(slot) else {
        print("That file has no wave sequence \(slot) for bank \(bank)."); exit(1)
    }
    let device = connect(port: port)
    await resolveChannel(device, channel: channel)
    device.onUnsolicited = { message in
        print("   <- \(WSFunction.name(message.function)) (\(message.bytes.count) bytes)")
    }
    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    let label = "\(WSBanks.name(wire: bank)) \(String(format: "%02d", slot)) “\(sequences.names[slot])”"

    switch stage {
    case "audition":
        let allPatches = library.banks.keys.sorted().flatMap { library.banks[$0]?.patches ?? [] }
        let allPerformances = library.banks.keys.sorted().flatMap { library.banks[$0]?.performances ?? [] }
        guard let template = allPatches.first, let patch = WSPatch.audition(template: template, sequenceBank: bank, sequence: slot),
              let performance = allPerformances.first?.audition() else {
            print("The file needs at least one patch and one performance to build the audition on."); return
        }
        do {
            let first = try await device.send(.singlePerformance(bank: 0, number: 0, performance: performance))
            print("audition performance: \(first == .acknowledged ? "the synth answered data load completed" : "no reply")")
            await pause(0.3)
            for (number, value) in [(56, 0), (57, 0), (58, 0)] {
                try device.midi.send(WSParameterChange.message(number: number, value: value, channel: device.channel))
                await pause(0.08)
            }
            await pause(0.3)
            let second = try await device.send(.singlePatch(bank: 0, number: 0, patch: patch))
            print("audition patch for \(label): \(second == .acknowledged ? "the synth answered data load completed" : "no reply")")
        } catch { print("failed: \(error.localizedDescription)"); return }
        await pause(0.5)
        for note in [48, 55, 60] as [UInt8] {
            print("note \(note)")
            try? device.midi.sendPacket([0x90 | device.channel, note, 100])
            await pause(2.5)
            try? device.midi.sendPacket([0x80 | device.channel, note, 0])
            await pause(0.4)
        }
    case "edit":
        let before = sequences.sequence(slot)
        var target = before
        for edit in edits {
            guard applyEdit(edit, to: &target) else { print("Cannot apply “\(edit)”."); return }
        }
        print("\(label)\n  from: \(describe(before))\n  to:   \(describe(target))")
        var mirror = WSWaveSequenceMirror(before)
        var sent = 0
        let started = Date()
        if WSWaveSequenceEdit.needsBankSend(mirror, target) {
            // The A/D cannot insert or delete a step by message.
            do {
                try sequences.setSequence(slot, target)
                let outcome = try await device.send(.waveSequenceBank(bank: bank, sequences: sequences))
                print(String(format: "  the number of steps changed: sent the whole bank, %@, %.1f s",
                             outcome == .acknowledged ? "the synth answered data load completed" : "no reply", Date().timeIntervalSince(started)))
            } catch { print("failed: \(error.localizedDescription)"); return }
            mirror = WSWaveSequenceMirror(target)
        }
        while let batch = WSWaveSequenceEdit.nextBatch(bank: bank, number: slot, mirror: mirror, target: target) {
            print("  \(batch.summary): " + batch.messages.map { "\($0.number)=\($0.value)" }.joined(separator: " "))
            for message in batch.messages {
                do { try device.midi.send(message.bytes(channel: device.channel)) } catch { print("failed: \(error.localizedDescription)"); return }
                await pause(message.pause)
            }
            sent += batch.messages.count
            mirror = batch.result
        }
        print(String(format: "sent %d messages in %.1f s", sent, Date().timeIntervalSince(started)))
        if let expect {
            do {
                try sequences.setSequence(slot, target)
                var expected = WSLibrary()
                expected.apply(.waveSequenceBank(bank: bank, sequences: sequences))
                try expected.syx().write(to: URL(fileURLWithPath: expect))
                print("wrote the expected bank to \(expect)")
            } catch { print("could not write \(expect): \(error.localizedDescription)") }
        }
        await pause(0.5)
    case "session":
        // The edits one at a time, as the app's Live does it: by message
        // where the synth has the steps for it, otherwise by sending the
        // bank, with spare steps where they would never be played.
        let library = sequences
        var current = library.sequence(slot)
        var mirror = WSWaveSequenceMirror(current)
        print("\(label)\n  from: \(describe(current))")
        for edit in edits {
            guard applyEdit(edit, to: &current) else { print("Cannot apply “\(edit)”."); return }
            let started = Date()
            var how = ""
            let seconds = WSWaveSequenceEdit.messageTime(bank: bank, number: slot, mirror: mirror, target: current)
            if seconds == nil || seconds! > 7 {
                var outgoing = library
                var held = current
                if WSWaveSequenceEdit.allowsSpareSteps(current) {
                    var spare = WSWaveSequenceEdit.spareSteps
                    while spare > 0 {
                        var attempt = library
                        let padded = WSWaveSequenceEdit.withSpareSteps(current, count: spare)
                        if (try? attempt.setSequence(slot, padded)) != nil { outgoing = attempt; held = padded; break }
                        spare -= 1
                    }
                }
                if held.steps.count == current.steps.count {
                    do { try outgoing.setSequence(slot, current) } catch { print("failed: \(error.localizedDescription)"); return }
                }
                do {
                    let outcome = try await device.send(.waveSequenceBank(bank: bank, sequences: outgoing))
                    how = "bank with \(held.steps.count - current.steps.count) spare steps, \(outcome == .acknowledged ? "confirmed" : "NO REPLY")"
                } catch { print("failed: \(error.localizedDescription)"); return }
                mirror = WSWaveSequenceMirror(held)
            }
            guard let wanted = WSWaveSequenceEdit.synthTarget(for: current, mirror: mirror) else { print("no way to reach the target"); return }
            var sent = 0
            while let batch = WSWaveSequenceEdit.nextBatch(bank: bank, number: slot, mirror: mirror, target: wanted, naming: sent == 0) {
                for message in batch.messages {
                    do { try device.midi.send(message.bytes(channel: device.channel)) } catch { print("failed: \(error.localizedDescription)"); return }
                    await pause(message.pause)
                }
                sent += batch.messages.count
                mirror = batch.result
            }
            if sent > 0 { how += (how.isEmpty ? "" : ", then ") + "\(sent) messages" }
            print(String(format: "  %@: %@, %.1f s", edit, how, Date().timeIntervalSince(started)))
        }
        print("  to:   \(describe(current))\n  the synth holds \(mirror.steps.count) steps for it")
        if let expect {
            do {
                var final = library
                try final.setSequence(slot, current)
                var expected = WSLibrary()
                expected.apply(.waveSequenceBank(bank: bank, sequences: final))
                try expected.syx().write(to: URL(fileURLWithPath: expect))
                print("wrote the bank as the library would have it to \(expect)")
            } catch { print("could not write \(expect): \(error.localizedDescription)") }
        }
        await pause(0.5)
    case "restore":
        // Sends the file's wave sequences for the bank as they are.
        do {
            let outcome = try await device.send(.waveSequenceBank(bank: bank, sequences: sequences))
            print("sent the \(WSBanks.name(wire: bank)) wave sequences from \(file): \(outcome == .acknowledged ? "the synth answered data load completed" : "no reply")")
        } catch { print("failed: \(error.localizedDescription)") }
        await pause(0.5)
    default:
        print("Unknown stage \(stage).")
    }
}

/// Lists, for every wave sequence of one bank, the performances that play it
/// through one of their patches.
func waveUsers(bankName: String, paths: [String]) {
    guard let target = bankNames[bankName] else { print("Unknown bank \(bankName)"); exit(1) }
    var library = WSLibrary()
    for path in paths {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { print("Cannot read \(path)"); exit(1) }
        _ = library.importSyx(data)
    }
    guard let names = library.banks[target]?.waveSequences?.names else { print("No wave sequences for \(bankName) in those files."); exit(1) }
    var users = [Int: [String]]()
    for bank in library.banks.keys.sorted() {
        for (slot, performance) in (library.banks[bank]?.performances ?? []).enumerated() {
            for part in performance.parts {
                guard let patchBank = WSBanks.wire(forInterior: part.interiorBank),
                      let patches = library.banks[patchBank]?.patches, patches.indices.contains(part.patch) else { continue }
                let patch = patches[part.patch]
                for wave in patch.waves where wave.isWaveSequence && WSBanks.wire(forInterior: wave.interiorBank) == target {
                    let line = "\(WSBanks.name(wire: bank)) \(String(format: "%02d", slot)) \(performance.name) (part \(part.index + 1): \(WSBanks.name(wire: patchBank)) patch \(part.patch) \(patch.name), osc \(wave.oscillator + 1))"
                    users[wave.number, default: []].append(line)
                }
            }
        }
    }
    for (index, name) in names.enumerated() {
        let lines = users[index] ?? []
        print("\(String(format: "%02d", index)) \(name): " + (lines.isEmpty ? "not used by any performance in these files" : ""))
        for line in lines.prefix(4) { print("      \(line)") }
        if lines.count > 4 { print("      … and \(lines.count - 4) more") }
    }
}

/// Rewrites every wave sequence of every bank in the files unchanged and
/// reports whether the bank's bytes survive, then exercises an edit.
func checkWaveSequences(_ paths: [String]) {
    var banks = 0
    for path in paths {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { print("Cannot read \(path)"); exit(1) }
        var library = WSLibrary()
        _ = library.importSyx(data)
        for bank in library.banks.keys.sorted() {
            guard let original = library.banks[bank]?.waveSequences else { continue }
            banks += 1
            var copy = original
            var steps = 0, changedSequences = [String]()
            for index in 0 ..< WSWaveSequenceBank.sequenceCount {
                let before = copy
                let sequence = copy.sequence(index)
                steps += sequence.steps.count
                do { try copy.setSequence(index, sequence) } catch { print("  \(index): \(error.localizedDescription)"); continue }
                if copy != before {
                    let differing = zip(copy.raw, before.raw).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
                    changedSequences.append("\(index) “\(original.names[index])” (bytes \(differing.map(String.init).joined(separator: ", ")))")
                }
            }
            // An edit and its reverse must also leave nothing behind but the same sequence.
            var edited = copy
            var grown = edited.sequence(0)
            let room = edited.freeStepCount
            if room > 0 {
                grown.steps.insert(WSWaveStep(wave: 40), at: 0)
                try? edited.setSequence(0, grown)
                grown.steps.removeFirst()
                try? edited.setSequence(0, grown)
            }
            let editOK = (0 ..< WSWaveSequenceBank.sequenceCount).allSatisfy { edited.sequence($0) == copy.sequence($0) }
                && edited.freeStepCount == copy.freeStepCount
            // On the synth the crossfade into a step and the one out of it
            // together never take more than twice the step's length.
            var long = [String]()
            for index in 0 ..< WSWaveSequenceBank.sequenceCount {
                let sequence = original.sequence(index)
                for (at, step) in sequence.steps.enumerated() {
                    let into = at > 0 ? sequence.steps[at - 1].crossfade : 0
                    if into + step.crossfade > 2 * step.duration {
                        long.append("\(index) “\(original.names[index])” step \(at + 1)/\(sequence.steps.count): in x\(into) out x\(step.crossfade) d\(step.duration)")
                    }
                }
            }
            print("\(WSBanks.name(wire: bank)): \(long.count) step(s) whose crossfades do not fit" + (long.isEmpty ? "" : ": " + long.prefix(12).joined(separator: "; ")))
            print("\(WSBanks.name(wire: bank)): \(steps) steps in use, \(original.freeStepCount) free. "
                + (changedSequences.isEmpty ? "Every sequence rewrites byte for byte." : "Rewriting changed: \(changedSequences.joined(separator: "; "))")
                + (editOK ? " Insert and remove leaves the sequences as they were." : " INSERT/REMOVE CHANGED SOMETHING."))
        }
    }
    if banks == 0 { print("No wave sequence banks found in those files."); exit(1) }
}

func demoLibrary() -> WSLibrary {
    var library = WSLibrary()
    library.apply(.waveSequenceBank(bank: 0, sequences: demoSequences()))
    library.apply(.patchBank(bank: 0, patches: (0 ..< 35).map(demoPatch)))
    library.apply(.performanceBank(bank: 0, performances: (0 ..< 50).map(demoPerformance)))
    return library
}

func selftest() {
    // Nibbles and checksum
    check(SysEx.nibblize([0xA5, 0x0F]) == [0x05, 0x0A, 0x0F, 0x00], "nibblize is low nibble first")
    check(try SysEx.denibblize([0x05, 0x0A, 0x0F, 0x00][...]) == [0xA5, 0x0F], "denibblize inverts nibblize")
    check((try? SysEx.denibblize([0x10, 0x00][...])) == nil, "denibblize rejects a non-nibble")
    check(SysEx.checksum([0x0F, 0x0F, 0x0F, 0x0F, 0x0F, 0x0F, 0x0F, 0x0F, 0x0F][...]) == 0x07, "checksum is the 7-bit sum of the nibbles")

    // Message framing
    let request = WSRequest.bank(.patch, bank: 4, channel: 2)
    check(request.bytes == [0xF0, 0x42, 0x32, 0x28, 0x1C, 0x04, 0xF7], "patch bank request for RAM3 on channel 3")
    check(WSRequest.bank(.performance, bank: 0, channel: 0).bytes == [0xF0, 0x42, 0x30, 0x28, 0x1D, 0x00, 0xF7], "performance bank request")
    check(WSRequest.bank(.waveSequence, bank: 3, channel: 0).bytes == [0xF0, 0x42, 0x30, 0x28, 0x0C, 0x03, 0xF7], "wave sequence bank request for the card")
    check(WSMessage(bytes: request.bytes) == request, "message parse round trip")
    check(WSMessage(bytes: [0xF0, 0x42, 0x30, 0x36, 0x4C, 0x00, 0xF7]) == nil, "other Korg models are not Wavestation messages")

    // Patch bank
    let patches = (0 ..< 35).map { try! WSPatch(raw: filler(WSPatch.size, seed: $0)) }
    let patchMessage = WSDump.patchBank(bank: 1, patches: patches).message(channel: 0)
    check(patchMessage.bytes.count == 29828, "patch bank dump is 29828 bytes on the wire")
    let patchDecoded = try? WSDump.decode(patchMessage)
    check(patchDecoded?.dump == .patchBank(bank: 1, patches: patches), "patch bank round trip is byte-exact")
    check(patchDecoded?.checksumValid == true, "patch bank checksum verifies")

    var corrupt = patchMessage
    corrupt.body[100] ^= 0x01
    check((try? WSDump.decode(corrupt))?.checksumValid == false, "a flipped bit fails the checksum")
    var short = patchMessage
    short.body.removeLast(3)
    check((try? WSDump.decode(short)) == nil, "a truncated dump is rejected")

    // Performance bank
    let performances = (0 ..< 50).map { try! WSPerformance(raw: filler(WSPerformance.size, seed: 100 + $0)) }
    let perfMessage = WSDump.performanceBank(bank: 0, performances: performances).message()
    check(perfMessage.bytes.count == 18108, "performance bank dump is 18108 bytes on the wire")
    check((try? WSDump.decode(perfMessage))?.dump == .performanceBank(bank: 0, performances: performances), "performance bank round trip is byte-exact")

    // Wave sequence bank
    let sequences = try! WSWaveSequenceBank(raw: filler(WSWaveSequenceBank.size, seed: 7))
    let seqMessage = WSDump.waveSequenceBank(bank: 0, sequences: sequences).message()
    check(seqMessage.bytes.count == 17576, "wave sequence bank dump is 17576 bytes on the wire")
    check((try? WSDump.decode(seqMessage))?.dump == .waveSequenceBank(bank: 0, sequences: sequences), "wave sequence bank round trip is byte-exact")
    check(demoSequences().names[5] == "Demo 05", "wave sequence names decode")

    // Single dumps
    let single = WSDump.singlePatch(bank: 4, number: 12, patch: patches[3]).message()
    check(single.bytes.count == 861, "single patch dump is 861 bytes on the wire")
    check((try? WSDump.decode(single))?.dump == .singlePatch(bank: 4, number: 12, patch: patches[3]), "single patch round trip")
    let singlePerf = WSDump.singlePerformance(bank: 0, number: 49, performance: performances[9]).message()
    check((try? WSDump.decode(singlePerf))?.dump == .singlePerformance(bank: 0, number: 49, performance: performances[9]), "single performance round trip")

    // Names
    var patch = demoPatch(3)
    check(patch.name == "Demo Patch 03", "patch name decodes")
    let before = patch.raw
    patch.name = "Glass Bells"
    check(Array(patch.raw[0 ..< 16]) == Array("Glass Bells     ".utf8), "patch rename is space-padded to 16")
    check(Array(patch.raw[16...]) == Array(before[16...]), "patch rename leaves the rest of the record alone")
    patch.name = "A name much longer than sixteen characters"
    check(patch.name == "A name much long", "patch names are cut at 16 characters")

    var performance = demoPerformance(4)
    check(performance.name == "Demo Perf 04", "performance name decodes")
    performance.name = "Sixteen chars!!!"
    check(performance.name == "Sixteen chars!!" && performance.raw[15] == 0, "performance names keep 15 characters and the NUL")

    // References
    let parts = demoPerformance(2).parts
    check(parts.filter(\.isUsed).count == 3 && parts[1].patch == 7, "performance parts decode")
    var perfRaw = [UInt8](repeating: 0, count: WSPerformance.size)
    perfRaw[37] = 2
    perfRaw[37 + 4] = 0x40
    perfRaw[38] = 9
    let extended = try! WSPerformance(raw: perfRaw).parts[0]
    check(extended.interiorBank == 6 && WSBanks.name(interior: 6) == "RAM3", "a part's bank spans two fields")
    check(demoPatch(2).waves.count == 4 && demoPatch(1).waves.count == 2 && demoPatch(0).waves.count == 1, "patch structure sets the oscillator count")
    check(demoPatch(0).waves[0].number == 32 && !demoPatch(0).waves[0].isWaveSequence, "oscillator wave numbers are big-endian")

    // Library
    let library = demoLibrary()
    let syx = library.syx()
    var reloaded = WSLibrary()
    let junk = Data([0x00, 0xFE, 0xF0, 0x41, 0x10, 0xF7]) // another maker's message
    let report = reloaded.importSyx(junk + syx)
    check(reloaded == library, "library .syx round trip is exact")
    check(report.applied.count == 3 && report.skipped.count == 1 && report.checksumFailures == 0, "import reports what it applied and skipped")
    check(reloaded.syx() == syx, "re-exported .syx is byte-identical")
    var empty = WSLibrary()
    check(empty.importSyx(Data(single.bytes)).skipped.count == 1, "a single dump for an unloaded bank is skipped, not invented")

    // All Data dump: global blocks of unknown size, then RAM1/RAM2 performances, patches, wave sequences.
    let performances2 = (0 ..< 50).map { try! WSPerformance(raw: filler(WSPerformance.size, seed: 300 + $0)) }
    let patches2 = (0 ..< 35).map { try! WSPatch(raw: filler(WSPatch.size, seed: 400 + $0)) }
    let sequences2 = try! WSWaveSequenceBank(raw: filler(WSWaveSequenceBank.size, seed: 8))
    let globals = filler(1234, seed: 99)
    let allBytes = globals + performances.flatMap(\.raw) + performances2.flatMap(\.raw)
        + patches.flatMap(\.raw) + patches2.flatMap(\.raw) + sequences.raw + sequences2.raw
    let allNibbles = SysEx.nibblize(allBytes)
    let allMessage = WSMessage(function: WSFunction.allDataDump, body: allNibbles + [SysEx.checksum(allNibbles[...])])
    let allDecoded = (try? WSDump.decodeAllData(allMessage)) ?? []
    check(allDecoded.map(\.dump) == [
        .performanceBank(bank: 0, performances: performances), .performanceBank(bank: 1, performances: performances2),
        .patchBank(bank: 0, patches: patches), .patchBank(bank: 1, patches: patches2),
        .waveSequenceBank(bank: 0, sequences: sequences), .waveSequenceBank(bank: 1, sequences: sequences2),
    ], "all-data dump yields RAM1 and RAM2 performances, patches and wave sequences")
    check(allDecoded.allSatisfy(\.checksumValid), "all-data checksum verifies")
    var fromAll = WSLibrary()
    check(fromAll.importSyx(Data(allMessage.bytes)).applied.count == 6 && fromAll.has(.patch, bank: 1), "an all-data dump imports into the library")

    patchParameterChecks()
    wavePlaybackChecks()
    partSettingChecks()

    print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
    exit(failures == 0 ? 0 : 1)
}

/// The patch parameter catalogue: every parameter reads back what was written,
/// and writing one leaves every other parameter alone.
/// The settings of a performance's part that are only shown.
func partSettingChecks() {
    var raw = demoPerformance(3).raw
    let at = 37 + 2 * 18
    raw[at + 4] = 0x38 // both play modes, unison re-trigger, low note
    raw[at + 10] = UInt8(bitPattern: -7)
    raw[at + 16] = 0x01
    raw[at + 17] = 0xF4
    let performance = try? WSPerformance(raw: raw)
    check(performance?.partDetune(2) == -7, "part detune is read as signed cents")
    check(performance?.partDelay(2) == 500, "part delay is read as milliseconds")
    check(performance?.partKeyAssign(2) == .unisonRetrigger, "part key assign is read from the mode byte")
    raw[at + 4] = 0x34
    check((try? WSPerformance(raw: raw))?.partKeyAssign(2) == .polyphonic, "a polyphonic part is read as one")
}

/// Where a wave sequence is after some time, followed through its loop.
func wavePlaybackChecks() {
    func at(_ sequence: WSWaveSequence, _ time: Double, released: Double? = nil) -> WSWavePlayback {
        WSWavePlayback.position(in: sequence, at: time, releasedAt: released)
    }
    var plain = WSWaveSequence(steps: [10, 20, 30].map { WSWaveStep(duration: $0) })
    plain.loopRepeats = 0
    check(at(plain, 5).step == 0 && at(plain, 5).progress == 0.5, "playback: halfway through the first step")
    check(at(plain, 10).step == 1 && at(plain, 10).progress == 0, "playback: the next step starts when the first ends")
    check(at(plain, 59).step == 2 && !at(plain, 59).finished, "playback: the last step plays")
    check(at(plain, 60).finished && at(plain, 60).step == 2 && at(plain, 500).finished, "playback: without a loop it rests on the last step")

    var started = plain
    started.startStep = 1
    check(at(started, 0).step == 1 && at(started, 20).step == 2, "playback: starts on the start step")

    var forever = plain
    forever.loopStart = 1
    forever.loopEnd = 2
    forever.loopRepeats = WSWaveSequence.infiniteRepeats
    check(at(forever, 60).step == 1 && at(forever, 60).repeatsDone == 1 && at(forever, 60).sinceTurn == 0, "playback: the loop goes back to its first step")
    check(at(forever, 10 + 50 * 3 + 5).step == 1 && at(forever, 165).repeatsDone == 3 && at(forever, 165).progress == 0.25, "playback: a loop set to forever keeps going")
    check(at(forever, 10 + 50 * 40 + 25).step == 2, "playback: forty passes on it is still in the loop")

    var counted = plain
    counted.loopStart = 0
    counted.loopEnd = 1
    counted.loopRepeats = 2
    check(at(counted, 35).step == 0 && at(counted, 35).repeatsDone == 1, "playback: first repeat of a counted loop")
    check(at(counted, 75).step == 1 && at(counted, 75).repeatsDone == 2, "playback: second repeat of a counted loop")
    check(at(counted, 95).step == 2 && at(counted, 119).step == 2 && at(counted, 120).finished, "playback: after its repeats the loop is left and the sequence ends")

    var bounce = plain
    bounce.loopStart = 0
    bounce.loopEnd = 2
    bounce.loopRepeats = WSWaveSequence.infiniteRepeats
    bounce.backAndForth = true
    check(at(bounce, 65).step == 1 && at(bounce, 65).backwards, "playback: back and forth runs back from the loop's end")
    check(at(bounce, 85).step == 0 && at(bounce, 85).backwards, "playback: back and forth reaches the loop's start")
    check(at(bounce, 95).step == 1 && !at(bounce, 95).backwards && at(bounce, 95).repeatsDone == 2, "playback: back and forth turns forwards again")

    var gated = WSWaveSequence(steps: [WSWaveStep(duration: 10), WSWaveStep(duration: WSWaveStep.gate), WSWaveStep(duration: 10)])
    gated.loopRepeats = 0
    check(at(gated, 400).step == 1 && at(gated, 400).waiting, "playback: a gate step waits while the key is down")
    check(at(gated, 55, released: 50).step == 2 && at(gated, 55, released: 50).progress == 0.5, "playback: a gate step ends when the key comes up")
    check(at(gated, 60, released: 50).finished, "playback: the sequence ends after the gate step is let go")

    var allGates = WSWaveSequence(steps: [WSWaveStep(duration: WSWaveStep.gate), WSWaveStep(duration: WSWaveStep.gate)])
    allGates.loopRepeats = WSWaveSequence.infiniteRepeats
    check(at(allGates, 90, released: 50).step < 2, "playback: a loop of nothing but released gate steps does not hang")
}

func patchParameterChecks() {
    let slots: [(WSPatchParam, Int)] = WSPatchParams.common.map { ($0, 0) }
        + (0 ..< 4).flatMap { wave in WSPatchParams.wave.map { ($0, wave) } }
    check(Set(WSPatchParams.all.map(\.id)).count == WSPatchParams.all.count, "patch parameter names are unique")
    do {
        var bank = demoSequences()
        let untouched = (1 ..< 32).map { bank.sequence($0) }
        let free = bank.freeStepCount
        var sequence = bank.sequence(0)
        check(sequence.steps.count == 2 && sequence.steps[1].coarse == 0 && sequence.steps[1].duration == 11, "wave sequence steps decode in playing order")
        sequence.steps.insert(WSWaveStep(wave: 400, coarse: -5, crossfade: 7, duration: WSWaveStep.gate, level: 50), at: 1)
        sequence.steps.swapAt(0, 2)
        sequence.loopStart = 1
        sequence.loopEnd = 2
        sequence.loopRepeats = 3
        sequence.startStep = 2
        sequence.modSource = 9
        sequence.modAmount = -40
        try! bank.setSequence(0, sequence)
        check(bank.sequence(0) == sequence, "an edited wave sequence reads back as written")
        check(bank.sequence(0).steps[1].wave == 400 && bank.sequence(0).steps[1].isGate, "expanded waves and gate steps survive")
        check((1 ..< 32).map { bank.sequence($0) } == untouched && bank.freeStepCount == free - 1, "editing one wave sequence leaves the others and the pool intact")
        sequence.steps = Array(repeating: WSWaveStep(), count: 600)
        check((try? bank.setSequence(0, sequence)) == nil, "a wave sequence that does not fit the shared pool is refused")
        bank.setName(3, "LongNameHere")
        check(bank.names[3] == "LongNam", "wave sequence names are cut to seven characters")
    }
    do {
        // Live wave sequence edits: whatever the edit, and whichever way the
        // synth inserts a step, the messages must leave it with the target.
        let base = demoSequences().sequence(7)
        var edits = [(String, [String])]()
        edits.append(("one value", ["level:2:40"]))
        edits.append(("several values", ["duration:1:30", "wave:3:115", "coarse:3:-12", "crossfade:5:9"]))
        edits.append(("move forward", ["move:2:6"]))
        edits.append(("move backward", ["move:7:1"]))
        edits.append(("loop and start", ["loop:3:5", "repeats:4", "direction:1", "start:4", "source:9", "amount:-30"]))
        edits.append(("long crossfades", ["crossfade:1:400", "crossfade:2:400", "crossfade:3:400", "crossfade:4:7"]))
        edits.append(("shorter steps under crossfades", ["crossfade:2:30", "crossfade:3:30", "duration:3:4", "duration:2:40", "crossfade:1:60"]))
        edits.append(("loop end crossfade", ["loop:2:\(base.steps.count)", "crossfade:\(base.steps.count):300", "duration:2:5"]))
        edits.append(("a bit of everything", ["move:1:5", "level:4:10", "loop:2:6", "crossfade:6:90", "duration:6:3", "move:6:2", "crossfade:1:12"]))
        var failures = [String]()
        var valueCost = 0
        for (name, script) in edits {
            var target = base
            for edit in script where !applyEdit(edit, to: &target) { failures.append("\(name): bad script") }
            // From the start, and step by step as a user would get there.
            var memory = FakeSequenceMemory(base)
            if let count = converge(&memory, from: WSWaveSequenceMirror(base), to: target) {
                if name == "one value" { valueCost = count }
            } else { failures.append(name) }
            var stepwise = FakeSequenceMemory(base), current = base
            for edit in script {
                var next = current
                _ = applyEdit(edit, to: &next)
                if converge(&stepwise, from: WSWaveSequenceMirror(current), to: next) == nil { failures.append("\(name), at \(edit)"); break }
                current = next
            }
        }
        check(failures.isEmpty, "live wave sequence edits reach the target" + (failures.isEmpty ? "" : ": " + failures.joined(separator: "; ")))
        check(valueCost == 4, "a single value costs four messages (bank, sequence, step, value)")
        var two = base
        _ = applyEdit("level:2:40", to: &two)
        _ = applyEdit("level:3:41", to: &two)
        var following = WSWaveSequenceMirror(base)
        let first = WSWaveSequenceEdit.nextBatch(bank: 0, number: 0, mirror: following, target: two)
        following = first?.result ?? following
        let second = WSWaveSequenceEdit.nextBatch(bank: 0, number: 0, mirror: following, target: two, naming: false)
        check(first?.messages.count == 4 && second?.messages.count == 2, "a group that follows at once does not name the sequence again")
        check(WSWaveSequenceEdit.nextBatch(bank: 0, number: 0, mirror: WSWaveSequenceMirror(base), target: base) == nil, "nothing is sent when the synth is in step")
        var longer = base
        _ = applyEdit("insert:3:200", to: &longer)
        check(WSWaveSequenceEdit.needsBankSend(WSWaveSequenceMirror(base), longer)
              && WSWaveSequenceEdit.nextBatch(bank: 0, number: 0, mirror: WSWaveSequenceMirror(base), target: longer) == nil,
              "a different number of steps asks for the bank to be sent")
        do {
            // Spare steps: a session of adding, removing and moving steps on
            // a sequence the synth holds with four spare steps after it.
            var memory = FakeSequenceMemory(WSWaveSequenceEdit.withSpareSteps(base, count: 4))
            var mirror = WSWaveSequenceMirror(memory.sequence)
            var current = base
            var problems = [String]()
            let session = ["insert:\(base.steps.count + 1):200", "crossfade:\(base.steps.count + 1):40", "insert:3:150", "delete:1",
                           "move:2:5", "insert:1:77", "delete:\(base.steps.count + 1)", "delete:2", "delete:2", "duration:1:9",
                           "insert:2:300", "insert:2:301", "insert:2:302", "loop:2:5"]
            for edit in session {
                guard applyEdit(edit, to: &current) else { problems.append("bad edit \(edit)"); break }
                guard let wanted = WSWaveSequenceEdit.synthTarget(for: current, mirror: mirror) else { problems.append("no way to \(edit)"); break }
                while let batch = WSWaveSequenceEdit.nextBatch(bank: 0, number: 0, mirror: mirror, target: wanted) {
                    for message in batch.messages { memory.receive(message) }
                    mirror = batch.result
                }
                if !WSWaveSequenceEdit.plays(memory.sequence, as: current) || !WSWaveSequenceEdit.settled(mirror, current) {
                    problems.append("after \(edit)")
                    print("   synth:  \(describe(memory.sequence))\n   editor: \(describe(current))")
                    break
                }
            }
            check(problems.isEmpty, "steps come and go through spare steps without sending the bank" + (problems.isEmpty ? "" : ": " + problems.joined(separator: "; ")))
            var full = current
            for _ in 0 ..< 6 { full.steps.append(WSWaveStep()) }
            full.loopEnd = full.steps.count - 1
            check(WSWaveSequenceEdit.synthTarget(for: full, mirror: mirror) == nil, "more steps than the synth has spare asks for the bank")
            var once = current
            once.loopRepeats = 3
            check(WSWaveSequenceEdit.synthTarget(for: once, mirror: mirror) == nil && !WSWaveSequenceEdit.plays(memory.sequence, as: once),
                  "a sequence that does not loop forever may not keep spare steps")
            check(WSWaveSequenceEdit.plays(base, as: base) && !WSWaveSequenceEdit.plays(WSWaveSequenceEdit.withSpareSteps(base, count: 2), as: current),
                  "a sequence with spare steps is only taken for the one it plays")
        }
        var squeezed = WSWaveSequence(steps: [WSWaveStep(crossfade: 16, duration: 8), WSWaveStep(crossfade: 16, duration: 16), WSWaveStep(duration: 8)])
        let wide = squeezed
        squeezed.steps[1].duration = 4
        squeezed.fitCrossfades(editedFrom: wide)
        check(squeezed.steps.map(\.crossfade) == [8, 0, 0], "shortening a step cuts the crossfade into it, then the one out of it, as the synth does")

        let template = demoPatch(3)
        let patch = WSPatch.audition(template: template, sequenceBank: 4, sequence: 12)
        check(patch?.waves.count == 1 && patch?.waves.first?.number == 12 && patch?.waves.first.flatMap { WSBanks.wire(forInterior: $0.interiorBank) } == 4,
              "the audition patch plays the wave sequence on a single oscillator")
        let performance = demoPerformance(5).audition()
        check(performance.usedParts.count == 1 && performance.partLevel(0) == 99 && performance.partKeyZone(0) == (0, 127),
              "the audition performance has one full-range part")
    }
    check(WSPerformanceSelect.channelMessages(bank: 1, number: 3, channel: 0) == [[0xB0, 0, 0], [0xB0, 32, 0], [0xC0, 53]]
        && WSPerformanceSelect.channelMessages(bank: 4, number: 7, channel: 2) == [[0xB2, 0, 0], [0xB2, 32, 2], [0xC2, 7]]
        && WSPerformanceSelect.channelMessages(bank: 2, number: 10, channel: 0).last == [0xC0, 10]
        && WSPerformanceSelect.channelMessages(bank: 0, number: 50, channel: 0).isEmpty,
        "performance select uses the bank and program numbers confirmed on the A/D")

    // A patch in which every parameter holds a mid-range value.
    var base = try! WSPatch(raw: [UInt8](repeating: 0, count: WSPatch.size))
    for (param, wave) in slots {
        let middle = param.range.lowerBound + (param.range.upperBound - param.range.lowerBound) / 3
        base.set(param, wave: wave, to: param.id == "waveBank" ? 1 : middle)
    }

    var readBack = 0, isolated = 0
    for (param, wave) in slots {
        // "Other" is a display-only wave bank value.
        let top = param.id == "waveBank" ? param.range.upperBound - 1 : param.range.upperBound
        for target in [param.range.lowerBound, top] {
            var edited = base
            edited.set(param, wave: wave, to: target)
            if edited.value(param, wave: wave) == target { readBack += 1 }
            let disturbed = slots.contains { other, otherWave in
                if other.id == param.id && otherWave == wave { return false }
                // Editing a module by hand turns its macro into "User".
                if other.id.hasSuffix("Macro") && other.group == param.group && otherWave == wave { return false }
                return edited.value(other, wave: otherWave) != base.value(other, wave: otherWave)
            }
            if !disturbed { isolated += 1 }
        }
    }
    check(readBack == slots.count * 2, "every patch parameter reads back its lowest and highest value (\(readBack) of \(slots.count * 2))")
    check(isolated == slots.count * 2, "editing one patch parameter leaves the others alone (\(isolated) of \(slots.count * 2))")

    var patch = base
    patch.set(WSPatchParams.named("cutoff"), wave: 2, to: 500)
    check(patch.value(WSPatchParams.named("cutoff"), wave: 2) == 99, "values are clamped to the parameter's range")
    patch.set(WSPatchParams.named("envMacro"), wave: 1, to: 2)
    patch.set(WSPatchParams.named("ampMacro"), wave: 1, to: 3)
    patch.set(WSPatchParams.named("envLevel1"), wave: 1, to: 10)
    check(patch.value(WSPatchParams.named("envMacro"), wave: 1) == -1 && patch.value(WSPatchParams.named("ampMacro"), wave: 1) == 3,
          "editing a module by hand turns its macro, and only its macro, into User")
    patch.set(WSPatchParams.named("waveNumber"), wave: 3, to: 450)
    check(patch.value(WSPatchParams.named("waveNumber"), wave: 3) == 450 && patch.waves.count == 1, "wave numbers past 396 survive the split into two fields")

    // Derived fields, against values seen in patches from a Wavestation A/D.
    check(WSPatch.mixCycles(rate: 10) == 11 && WSPatch.mixCycles(rate: 86) == 110 && WSPatch.mixCycles(rate: 90) == 150 && WSPatch.mixCycles(rate: 99) == 700,
          "mix-envelope cycle counts match the synth's")
    check(WSPatch.lfoIncrement(amount: 55, fade: 20) == 172_993 && WSPatch.lfoIncrement(amount: 127, fade: 0) == 8_388_607,
          "LFO fade increments match the synth's")
    check(abs(Int(WSPatch.mixSlope(from: 127, to: 160, cycles: 11)) - 50_135_037) <= 5, "mix-envelope slopes match the synth's")

    // Parameter-change messages.
    let cutoff = WSPatchParams.named("cutoff").liveMessages(value: 42, wave: 2, channel: 0)
    check(cutoff == [[0xF0, 0x42, 0x30, 0x28, 0x41, 79, 0, 0x2B, 0x32, 0x00, 0xF7], [0xF0, 0x42, 0x30, 0x28, 0x41, 93, 0, 0x2B, 0x34, 0x32, 0x00, 0xF7]],
          "a per-wave parameter change selects the wave, then sends the value as text")
    let bus = WSPatchParams.named("busC").liveMessages(value: 0, wave: 1, channel: 3)
    check(bus == [[0xF0, 0x42, 0x33, 0x28, 0x41, UInt8(368 & 0x7F), UInt8(368 >> 7), 0x30, 0x00, 0xF7]], "parameter numbers above 127 are split into two bytes")
    let rate = WSPatchParams.named("envVelocityRate").liveMessages(value: -5, wave: 0, channel: 0)
    check(rate.count == 2 && rate[1] == [0xF0, 0x42, 0x30, 0x28, 0x41, UInt8(347 & 0x7F), UInt8(347 >> 7), 0x2D, 0x35, 0x00, 0xF7], "negative values are sent with a minus sign")
    let point = WSPatchParams.named("mixX2").liveMessages(value: -27, wave: 0, channel: 0)
    check(point.count == 2 && point[0][5] == 193 - 128 && point[0][6] == 1 && Array(point[1][7 ..< 11]) == Array("+100".utf8), "mix points are sent as 0…254 after selecting the point")
}

/// Checks the patch parameter model against real patches: every value inside
/// its declared range, and the derived fields reproducible from the others.
func checkPatches(_ paths: [String]) {
    var patches = [(String, WSPatch)]()
    for path in paths {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { print("Cannot read \(path)"); exit(1) }
        var library = WSLibrary()
        _ = library.importSyx(data)
        for bank in library.banks.keys.sorted() {
            for (index, patch) in (library.banks[bank]?.patches ?? []).enumerated() {
                patches.append(("\(WSBanks.name(wire: bank)) \(String(format: "%02d", index)) \(patch.name)", patch))
            }
        }
    }
    guard !patches.isEmpty else { print("No patch banks found in those files."); exit(1) }

    var values = 0
    var outOfRange = [String]()
    var derived = WSPatch.DerivedCheck()
    var unchanged = 0
    for (label, patch) in patches {
        let slots: [(WSPatchParam, Int)] = WSPatchParams.common.map { ($0, 0) }
            + patch.activeWaves.flatMap { wave in WSPatchParams.wave.map { ($0, wave) } }
        var rewritten = patch
        for (param, wave) in slots {
            let value = patch.value(param, wave: wave)
            values += 1
            if !param.range.contains(value) {
                outOfRange.append("\(label): \(param.perWave ? WSPatchParams.waveLetters[wave] + " " : "")\(param.group.title) \(param.label) = \(value), range \(param.range.lowerBound)…\(param.range.upperBound)")
            } else if !param.id.hasSuffix("Macro") {
                rewritten.set(param, wave: wave, to: value)
            }
        }
        patch.checkDerived(into: &derived)
        // Writing every value back must not change what the parameters read as.
        if slots.allSatisfy({ param, wave in
            param.id.hasSuffix("Macro") || !param.range.contains(patch.value(param, wave: wave))
                || rewritten.value(param, wave: wave) == patch.value(param, wave: wave)
        }) { unchanged += 1 }
    }
    print("\(patches.count) patches, \(values) parameter values")
    print("in range: \(values - outOfRange.count) of \(values)")
    for line in outOfRange.prefix(40) { print("  " + line) }
    if outOfRange.count > 40 { print("  … and \(outOfRange.count - 40) more") }
    print("rewriting every value keeps it: \(unchanged) of \(patches.count) patches")
    print("mix-envelope cycle counts reproduced: \(derived.countExact) of \(derived.countTotal)")
    print("mix-envelope slopes reproduced within ±5: \(derived.slopeClose) of \(derived.slopeTotal)")
    print("LFO fade increments reproduced: \(derived.lfoExact) of \(derived.lfoTotal)")
}

func info(_ path: String) {
    guard let data = FileManager.default.contents(atPath: path) else {
        print("Cannot read \(path)")
        exit(1)
    }
    let messages = SysEx.split(data)
    print("\(path): \(data.count) bytes, \(messages.count) SysEx message(s)")
    for bytes in messages {
        guard let message = WSMessage(bytes: bytes) else {
            print("  \(bytes.count) bytes — not a Wavestation message")
            continue
        }
        let label = "  \(bytes.count) bytes — \(WSFunction.name(message.function)), channel \(message.channel + 1)"
        do {
            guard let decoded = try WSDump.decode(message) else {
                print("\(label) (not decoded)")
                continue
            }
            print("\(label): \(decoded.dump.summary), checksum \(decoded.checksumValid ? "ok" : "MISMATCH")")
            switch decoded.dump {
            case .patchBank(_, let patches):
                for (index, patch) in patches.enumerated() { print(String(format: "    %02d  %@", index, patch.name)) }
            case .performanceBank(_, let performances):
                for (index, performance) in performances.enumerated() { print(String(format: "    %02d  %@", index, performance.name)) }
            case .waveSequenceBank(_, let sequences):
                for (index, name) in sequences.names.enumerated() { print(String(format: "    %02d  %@", index, name)) }
            default:
                break
            }
        } catch {
            print("\(label): \(error.localizedDescription)")
        }
    }
}

func ports() {
    let midi = MIDIManager()
    print("Inputs:")
    for port in midi.sources() { print("  \(port.name)") }
    print("Outputs:")
    for port in midi.destinations() { print("  \(port.name)") }
}

// MARK: - Talking to the synth (read-only)

/// Pulls `--name value` out of the argument list.
func option(_ name: String, in arguments: inout [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index ... index + 1)
    return value
}

@MainActor var liveDevice: WSDevice?

/// Opens the MIDI ports: the first ones, or those whose name contains `port`.
/// `--in` and `--out` override it for one direction, so the synth can be heard
/// through one interface and addressed through another.
@MainActor
func connect(port: String?) -> WSDevice {
    let midi = MIDIManager()
    func matching(_ name: String?) -> (MIDIEndpointInfo) -> Bool {
        { name == nil || $0.name.localizedCaseInsensitiveContains(name!) }
    }
    guard let input = midi.sources().first(where: matching(inOption ?? port)),
          let output = midi.destinations().first(where: matching(outOption ?? port)) else {
        print("No matching MIDI input and output. Run `wstool ports` to see what is available.")
        exit(1)
    }
    midi.selectSource(input.id)
    midi.selectDestination(output.id)
    print("MIDI in: \(input.name)   out: \(output.name)")
    let device = WSDevice(midi: midi)
    liveDevice = device
    return device
}

/// Uses `--channel` when given, otherwise asks the unit.
@MainActor
func resolveChannel(_ device: WSDevice, channel: String?) async {
    if let channel, let number = Int(channel), (1 ... 16).contains(number) {
        device.channel = UInt8(number - 1)
        return
    }
    do {
        if let identity = try await device.identify() {
            print("Identity reply: \(identity.isWavestation ? "Wavestation" : "not a Wavestation"), global channel \(identity.channel + 1)")
            device.channel = identity.channel
        } else {
            print("No identity reply; using channel 1. Pass --channel N to override.")
        }
    } catch {
        print("Identify failed: \(error.localizedDescription)")
        exit(1)
    }
}

let bankNames: [String: UInt8] = ["ram1": 0, "ram2": 1, "ram3": 4, "rom": 2, "card": 3]
let kindNames: [String: WSKind] = ["perf": .performance, "patch": .patch, "waveseq": .waveSequence]

func printNames(_ dump: WSDump) {
    let names: [String]
    switch dump {
    case .patchBank(_, let patches): names = patches.map(\.name)
    case .performanceBank(_, let performances): names = performances.map(\.name)
    case .waveSequenceBank(_, let sequences): names = sequences.names
    default: return
    }
    for row in stride(from: 0, to: names.count, by: 4) {
        print("    " + (row ..< min(row + 4, names.count)).map {
            String(format: "%02d ", $0) + names[$0].padding(toLength: 17, withPad: " ", startingAt: 0)
        }.joined())
    }
}

/// Reads banks from the unit into `directory`, one .syx per bank and kind.
@MainActor
func survey(directory: String, banks: [String], kinds: [String], port: String?, channel: String?) async {
    let device = connect(port: port)
    await resolveChannel(device, channel: channel)
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    for bankName in banks {
        guard let bank = bankNames[bankName] else { print("Unknown bank \(bankName)"); continue }
        for kindName in kinds {
            guard let kind = kindNames[kindName] else { print("Unknown kind \(kindName)"); continue }
            let started = Date()
            do {
                let decoded = try await device.fetch(kind, bank: bank)
                let bytes = decoded.dump.message(channel: device.channel).bytes
                let path = "\(directory)/\(bankName)-\(kindName).syx"
                try Data(bytes).write(to: URL(fileURLWithPath: path))
                print(String(format: "%@ %@: %d bytes in %.1fs, checksum %@ -> %@",
                             bankName, kindName, bytes.count, Date().timeIntervalSince(started),
                             decoded.checksumValid ? "ok" : "MISMATCH", path))
                printNames(decoded.dump)
            } catch {
                print(String(format: "%@ %@: FAILED after %.1fs — %@", bankName, kindName, Date().timeIntervalSince(started), error.localizedDescription))
            }
        }
    }
}

/// Sends raw bytes and prints whatever SysEx comes back, undecoded. For probing.
@MainActor
func raw(hex: String, seconds: Double, port: String?) async {
    let bytes = hex.split(separator: " ").compactMap { UInt8($0, radix: 16) }
    let device = connect(port: port)
    device.midi.onSysEx = { message in
        let head = message.prefix(24).map { String(format: "%02X", $0) }.joined(separator: " ")
        print("<- \(message.count) bytes: \(head)\(message.count > 24 ? " …" : "")")
    }
    do { try device.midi.send(bytes) } catch { print("Send failed: \(error.localizedDescription)"); exit(1) }
    print("-> " + bytes.map { String(format: "%02X", $0) }.joined(separator: " "))
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

/// Proves the CoreMIDI layer without any hardware: sends a full-size dump to a
/// virtual destination and feeds one back in through a virtual source.
@MainActor
func loopback() async {
    var client = MIDIClientRef()
    MIDIClientCreate("wstool loopback" as CFString, nil, nil, &client)

    final class Sink: @unchecked Sendable { var bytes = [UInt8]() }
    let sink = Sink()
    var virtualDestination = MIDIEndpointRef()
    MIDIDestinationCreateWithBlock(client, "wstool loop out" as CFString, &virtualDestination) { list, _ in
        MIDIManager.forEachPacket(in: list) { sink.bytes.append(contentsOf: $0) }
    }
    var virtualSource = MIDIEndpointRef()
    MIDISourceCreate(client, "wstool loop in" as CFString, &virtualSource)

    let midi = MIDIManager()
    guard let output = midi.destinations().first(where: { $0.name.contains("wstool loop out") }),
          let input = midi.sources().first(where: { $0.name.contains("wstool loop in") })
    else {
        print("FAIL virtual ports did not appear")
        exit(1)
    }
    midi.selectDestination(output.id)
    midi.selectSource(input.id)

    // Outbound: a patch bank dump, the largest message the app sends.
    let patches = (0 ..< 35).map { try! WSPatch(raw: filler(WSPatch.size, seed: $0)) }
    let dump = WSDump.patchBank(bank: 0, patches: patches).message().bytes
    var sendFinished: Bool?
    do { try midi.send(dump) { sendFinished = $0 } } catch { print("FAIL send threw: \(error.localizedDescription)"); exit(1) }
    for _ in 0 ..< 200 where sendFinished == nil || sink.bytes.count < dump.count {
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    check(sendFinished == true, "send completion reports success")
    check(sink.bytes == dump, "all \(dump.count) bytes of a patch bank dump arrive intact (got \(sink.bytes.count))")

    // Inbound: the same dump, delivered in 200-byte packets with a real-time byte mixed in.
    var received: [UInt8]?
    var activity = 0
    midi.onSysEx = { received = $0 }
    midi.onActivity = { activity += $0 }
    var offset = 0
    var clockSent = false
    while offset < dump.count {
        // A MIDI clock byte arrives as its own packet in the middle of the SysEx.
        let sendClock = offset == 400 && !clockSent
        let chunk = sendClock ? [UInt8(0xF8)] : Array(dump[offset ..< min(offset + 200, dump.count)])
        if sendClock { clockSent = true } else { offset += 200 }
        var list = MIDIPacketList()
        let packet = MIDIPacketListInit(&list)
        _ = MIDIPacketListAdd(&list, MemoryLayout<MIDIPacketList>.size, packet, 0, chunk.count, chunk)
        MIDIReceived(virtualSource, &list)
    }
    for _ in 0 ..< 50 where received == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
    check(received == dump, "a dump split across packets is reassembled (got \(received?.count ?? 0) bytes)")
    check(activity == dump.count + 1, "activity counter saw every byte (\(activity))")
    print(failures == 0 ? "\nMIDI layer works." : "\n\(failures) check(s) failed.")
    exit(failures == 0 ? 0 : 1)
}

/// Finds the global channel the hard way: asks for RAM1's performances on each
/// channel and watches for a burst of data. Read-only.
@MainActor
func probe(port: String?) async {
    let device = connect(port: port)
    final class Counter: @unchecked Sendable {
        let lock = NSLock()
        var bytes = 0
        var kinds = [UInt8: Int]()
        func add(_ data: [UInt8]) {
            lock.lock()
            bytes += data.count
            if data.count == 1 { kinds[data[0], default: 0] += 1 }
            lock.unlock()
        }
        func take() -> (Int, [UInt8: Int]) {
            lock.lock()
            defer { bytes = 0; kinds = [:]; lock.unlock() }
            return (bytes, kinds)
        }
    }
    let counter = Counter()
    var complete: [UInt8]?
    device.midi.onRawBytes = { counter.add($0) }
    device.midi.onSysEx = { complete = $0 }

    try? await Task.sleep(nanoseconds: 1_500_000_000)
    let (idleBytes, idleKinds) = counter.take()
    let described = idleKinds.map { String(format: "%02X×%d", $0.key, $0.value) }.sorted().joined(separator: " ")
    print("Idle for 1.5 s: \(idleBytes) bytes\(described.isEmpty ? "" : " (single bytes: \(described))")")

    for channel in UInt8(0) ..< 16 {
        complete = nil
        do {
            // Identity request addressed to this channel, then the bank request by
            // both send routes.
            try device.midi.sendPacket([0xF0, 0x7E, channel, 0x06, 0x01, 0xF7])
            try? await Task.sleep(nanoseconds: 300_000_000)
            if let reply = complete {
                print("channel \(channel + 1): identity reply " + reply.map { String(format: "%02X", $0) }.joined(separator: " "))
                complete = nil
            }
            let request = WSRequest.bank(.performance, bank: 0, channel: channel).bytes
            try device.midi.sendPacket(request)
            try? await Task.sleep(nanoseconds: 300_000_000)
            if counter.bytes < 100 { try device.midi.send(request) }
        } catch {
            print("Send failed: \(error.localizedDescription)")
            exit(1)
        }
        try? await Task.sleep(nanoseconds: 700_000_000)
        let (bytes, _) = counter.take()
        guard bytes > 100 else {
            print("channel \(channel + 1): no reply (\(bytes) bytes)")
            continue
        }
        print("channel \(channel + 1): data is arriving (\(bytes) bytes in the first second)…")
        for _ in 0 ..< 150 where complete == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        if let complete, let message = WSMessage(bytes: complete) {
            print("  complete message: \(complete.count) bytes, \(WSFunction.name(message.function)), channel \(message.channel + 1)")
            if let decoded = try? WSDump.decode(message) {
                print("  checksum \(decoded.checksumValid ? "ok" : "MISMATCH")")
                printNames(decoded.dump)
            } else {
                print("  could not decode it")
            }
        } else {
            print("  the message never completed (\(complete?.count ?? 0) bytes)")
        }
        return
    }
    print("No channel answered.")
}

/// Waits for dumps started on the synth itself (MIDI → SYSEX → EXECUTE), saves
/// each one exactly as received and prints what it decodes to. Needs only the
/// cable from the Wavestation's MIDI OUT. Stops 6 s after the last dump, or
/// after `seconds` with nothing.
@MainActor
func capture(directory: String, seconds: Double, port: String?) async {
    let device = connect(port: port)
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    var count = 0
    var lastArrival: Date?
    var inProgress = 0
    device.midi.onProgress = { inProgress = $0; lastArrival = Date() }
    device.midi.onSysEx = { bytes in
        count += 1
        inProgress = 0
        lastArrival = Date()
        let path = "\(directory)/capture-\(String(format: "%02d", count)).syx"
        try? Data(bytes).write(to: URL(fileURLWithPath: path))
        guard let message = WSMessage(bytes: bytes) else {
            print("#\(count): \(bytes.count) bytes, not a Wavestation message -> \(path)")
            return
        }
        print("#\(count): \(bytes.count) bytes, \(WSFunction.name(message.function)), channel \(message.channel + 1) -> \(path)")
        do {
            let decoded = try WSDump.decodeAny(message)
            if decoded.isEmpty { print("    (not a bank or slot dump; saved undecoded)") }
            for item in decoded {
                print("  \(item.dump.summary), checksum \(item.checksumValid ? "ok" : "MISMATCH")")
                printNames(item.dump)
            }
        } catch {
            print("    could not decode: \(error.localizedDescription)")
        }
    }
    print("Waiting up to \(Int(seconds)) s for a dump from the Wavestation's front panel…")
    let started = Date()
    while true {
        try? await Task.sleep(nanoseconds: 250_000_000)
        if let lastArrival {
            if count > 0, inProgress == 0, Date().timeIntervalSince(lastArrival) > 6 { break }
            if Date().timeIntervalSince(lastArrival) > 20 { print("Transfer stalled with \(inProgress) bytes of an unfinished message."); break }
        } else if Date().timeIntervalSince(started) > seconds {
            print("Nothing arrived.")
            break
        }
    }
    print("Captured \(count) message(s).")
}

/// Sends a message and writes every raw byte that comes back to FILE, with no
/// parsing at all. For working out what the unit really sends.
@MainActor
func rawCapture(file: String, hex: String, seconds: Double, port: String?) async {
    let bytes = hex.split(separator: " ").compactMap { UInt8($0, radix: 16) }
    let device = connect(port: port)
    final class Tape: @unchecked Sendable {
        let lock = NSLock()
        var bytes = [UInt8]()
        var deliveries = [(Double, Int)]()
        let start = Date()
        func add(_ data: [UInt8]) { lock.lock(); bytes += data; deliveries.append((Date().timeIntervalSince(start), data.count)); lock.unlock() }
    }
    let tape = Tape()
    device.midi.onRawBytes = { tape.add($0) }
    do { try device.midi.send(bytes) } catch { print("Send failed: \(error.localizedDescription)"); exit(1) }
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    tape.lock.lock()
    let data = tape.bytes
    let deliveries = tape.deliveries
    tape.lock.unlock()
    try? Data(data).write(to: URL(fileURLWithPath: file))
    // Sidecar: one "milliseconds bytes" line per delivery, to see where bytes go missing.
    let index = deliveries.map { String(format: "%.3f %d", $0.0 * 1000, $0.1) }.joined(separator: "\n")
    try? index.write(toFile: file + ".idx", atomically: true, encoding: .utf8)
    let sizes = Dictionary(grouping: deliveries.map(\.1), by: { $0 }).mapValues(\.count).sorted { $0.key < $1.key }
    print("\(data.count) raw bytes in \(deliveries.count) deliveries -> \(file)")
    print("delivery sizes (size×count): " + sizes.map { "\($0.key)×\($0.value)" }.joined(separator: " "))
    if let first = deliveries.first(where: { $0.1 > 1 }), let last = deliveries.last(where: { $0.1 > 1 }) {
        print(String(format: "data from %.2fs to %.2fs", first.0, last.0))
    }
    print("first deliveries (ms:bytes): " + deliveries.prefix(24).map { "\(Int($0.0 * 1000)):\($0.1)" }.joined(separator: " "))
}

/// Asks for one performance (a 371-byte reply) and reports whether every byte
/// made it. The quickest check that the MIDI interface can carry SysEx dumps:
/// some pass short messages but drop bytes from anything longer.
@MainActor
func linkTest(port: String?, channel: String?) async {
    let device = connect(port: port)
    await resolveChannel(device, channel: channel)
    final class Tape: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = [UInt8]()
        func add(_ data: [UInt8]) { lock.lock(); bytes += data.filter { $0 < 0xF8 }; lock.unlock() }
        func take() -> [UInt8] { lock.lock(); defer { bytes = []; lock.unlock() }; return bytes }
    }
    let tape = Tape()
    device.midi.onRawBytes = { tape.add($0) }
    let expected = 7 + WSPerformance.size * 2 + 2
    var good = 0
    var received = 0
    let rounds = 5
    for round in 1 ... rounds {
        _ = tape.take()
        do {
            try device.midi.send([0xF0, 0x42, 0x30 | device.channel, 0x28, WSFunction.singlePerformanceRequest, 0x00, 0x00, 0xF7])
        } catch {
            print("Send failed: \(error.localizedDescription)")
            exit(1)
        }
        try? await Task.sleep(nanoseconds: 900_000_000)
        let bytes = tape.take()
        received += bytes.count
        guard let start = bytes.firstIndex(of: 0xF0), let end = bytes[start...].firstIndex(of: 0xF7) else {
            print("read \(round): no complete reply (\(bytes.count) bytes)")
            continue
        }
        let message = bytes[start ... end]
        let checksumOK = message.count > 9 && SysEx.checksum(message.dropFirst(7).dropLast(2)) == message[end - 1]
        let complete = message.count == expected && checksumOK
        if complete { good += 1 }
        print("read \(round): \(message.count) of \(expected) bytes, checksum \(checksumOK ? "ok" : "wrong")")
    }
    if good == rounds {
        print("PASS: every reply arrived whole. This MIDI input can carry Wavestation dumps.")
    } else if received == 0 {
        print("FAIL: nothing arrived at all. Either the requests are not reaching the synth, or its replies are not reaching this input. Check the cabling and the chosen ports.")
    } else {
        print("FAIL: \(rounds - good) of \(rounds) replies lost bytes on the way in. The synth sent them; the MIDI interface dropped them.")
    }
}

/// For a cable looped from the chosen output straight into the chosen input:
/// sends a note and SysEx messages of growing length and reports what comes back.
/// The SysEx uses the non-commercial manufacturer ID 7D, which synths ignore, so
/// nothing is changed if the cable still leads to an instrument.
@MainActor
func cableTest(port: String?) async {
    let device = connect(port: port)
    final class Tape: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = [UInt8]()
        func add(_ data: [UInt8]) { lock.lock(); bytes += data.filter { $0 < 0xF8 }; lock.unlock() }
        func take() -> [UInt8] { lock.lock(); defer { bytes = []; lock.unlock() }; return bytes }
    }
    let tape = Tape()
    device.midi.onRawBytes = { tape.add($0) }
    func sysEx(_ length: Int) -> [UInt8] {
        [0xF0, 0x7D] + (0 ..< length - 3).map { UInt8($0 % 0x80) } + [0xF7]
    }
    /// Sends one message and returns what came back within a second.
    func roundTrip(_ bytes: [UInt8], asPackets: [[UInt8]]? = nil) async -> [UInt8] {
        _ = tape.take()
        do {
            if let asPackets {
                for packet in asPackets { try device.midi.sendPacket(packet) }
            } else {
                try device.midi.send(bytes)
            }
        } catch {
            print("Send failed: \(error.localizedDescription)")
            exit(1)
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        return tape.take()
    }
    func report(_ name: String, _ sent: [UInt8], _ back: [UInt8]) -> Bool {
        let ok = back == sent
        print("\(name): sent \(sent.count) bytes, got back \(back.count)\(ok ? ", identical" : back.isEmpty ? "" : ", NOT identical")")
        return ok
    }
    let noteOn: [UInt8] = [0x90, 60, 100], noteOff: [UInt8] = [0x80, 60, 0]
    let noteOK = report("note on and off", noteOn + noteOff, await roundTrip(noteOn + noteOff, asPackets: [noteOn, noteOff]))
    // Growing SysEx lengths, to find where the route gives up. 371 is one
    // Wavestation performance; 861 one patch.
    var largest = 0
    var failedAt: Int?
    for length in [8, 16, 32, 64, 96, 128, 192, 256, 371, 861] {
        let message = sysEx(length)
        if report("SysEx of \(length) bytes", message, await roundTrip(message)) {
            largest = length
        } else {
            failedAt = length
            break
        }
    }
    if let failedAt {
        // Does the route still work for small messages after the failure?
        let probe = sysEx(8)
        let alive = await roundTrip(probe) == probe
        print("after the failure, an 8-byte SysEx \(alive ? "still comes back" : "no longer comes back: the route has stopped passing data")")
        print("FAIL: SysEx came back intact up to \(largest) bytes and failed at \(failedAt)\(noteOK ? "" : "; the note did not come back intact either").")
    } else {
        print(noteOK ? "PASS: this route carries notes and long SysEx intact."
            : "SysEx passed at every length, but the note did not come back intact.")
    }
}

/// Hardware checks for the patch editor's sending paths, one stage at a time.
/// `file` is a .syx holding the bank the test patch comes from.
///
///   setup   read the system setup block (read-only)
///   dump    send one stored patch back unchanged and report the synth's reply
///   stored  send the same patch renamed, then read the stored slot to see
///           whether the dump went to the edit buffer or to memory; puts the
///           original back either way
///   notes   play a note, raise wave A an octave by parameter change, play it
///           again, restore, play it again, then resend the original patch
@MainActor
func liveTest(stage: String, file: String, bank: UInt8, slot: Int, port: String?, channel: String?) async {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)) else { print("Cannot read \(file)"); exit(1) }
    var library = WSLibrary()
    _ = library.importSyx(data)
    guard let original = library.banks[bank]?.patches?[slot] else { print("That file has no patch \(slot) for bank \(bank)."); exit(1) }
    let device = connect(port: port)
    await resolveChannel(device, channel: channel)
    let where_ = "\(WSBanks.name(wire: bank)) \(String(format: "%02d", slot)) “\(original.name)”"

    // Everything the synth says during the test is shown.
    device.onUnsolicited = { message in
        print("   <- \(WSFunction.name(message.function)) (\(message.bytes.count) bytes)")
    }
    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    func sendPatch(_ patch: WSPatch, _ label: String) async -> Bool {
        do {
            let outcome = try await device.send(.singlePatch(bank: bank, number: UInt8(slot), patch: patch))
            print("sent \(label): \(outcome == .acknowledged ? "the synth answered data load completed" : "no reply from the synth")")
            return outcome == .acknowledged
        } catch {
            print("sent \(label): \(error.localizedDescription)")
            return false
        }
    }
    func stored() async -> WSPatch? {
        do { return try await device.fetchPatch(bank: bank, number: UInt8(slot)) } catch {
            print("could not read the stored patch: \(error.localizedDescription)")
            return nil
        }
    }

    switch stage {
    case "setup":
        do {
            let system = try await device.fetchSystemSetup()
            print("system setup, \(system.count) bytes: " + system.map { String(format: "%02X", $0) }.joined(separator: " "))
            if system.count > 10 {
                print("MIDI mode \(system[6]), base channel \(Int(system[7]) + 1), MIDI page “Parameters” setting: \(system[10]) (\(system[10] == 0 ? "OFF — parameter changes are ignored" : "not OFF"))")
            }
        } catch { print("failed: \(error.localizedDescription)") }

    case "dump":
        guard let before = await stored() else { return }
        print("stored \(where_) \(before == original ? "matches" : "DIFFERS from") the file")
        _ = await sendPatch(before, "the stored patch, unchanged")

    case "stored":
        guard let before = await stored() else { return }
        var renamed = before
        renamed.name = "EDIT BUFFER TEST"
        guard await sendPatch(renamed, "the patch renamed “\(renamed.name)”") else { return }
        await pause(0.5)
        guard let after = await stored() else { return }
        if after == before {
            print("RESULT: the stored patch is unchanged, so the dump went to the edit buffer only.")
        } else if after == renamed {
            print("RESULT: reading the slot now returns the renamed patch: the dump reached memory, or reads return the edit buffer.")
        } else {
            print("RESULT: the slot reads back as neither version (name “\(after.name)”).")
        }
        _ = await sendPatch(before, "the original patch again")
        await pause(0.5)
        if let final = await stored() {
            print(final == before ? "the slot reads back identical to how it started." : "WARNING: the slot does not read back as it started (name “\(final.name)”).")
        }

    case "notes":
        guard await sendPatch(original, "the original patch") else { return }
        await pause(0.5)
        let coarse = WSPatchParams.named("coarse")
        let home = original.value(coarse, wave: 0)
        func note() async {
            try? device.midi.sendPacket([0x90 | device.channel, 60, 100])
            await pause(1.2)
            try? device.midi.sendPacket([0x80 | device.channel, 60, 0])
            await pause(0.5)
        }
        func change(_ value: Int) async {
            for message in coarse.liveMessages(value: value, wave: 0, channel: device.channel) {
                print("   -> " + message.map { String(format: "%02X", $0) }.joined(separator: " "))
                try? device.midi.send(message)
            }
            await pause(0.3)
        }
        print("note 1: middle C, wave A coarse tune \(home)")
        await note()
        await change(min(24, home + 12))
        print("note 2: middle C, wave A coarse tune \(min(24, home + 12)) — should sound an octave higher")
        await note()
        await change(home)
        print("note 3: middle C, wave A coarse tune \(home) again")
        await note()
        _ = await sendPatch(original, "the original patch again")

    case "transpose":
        // BANK SLOT name a performance here; it must be the one selected on the synth.
        guard let performance = library.banks[bank]?.performances?[slot] else {
            print("That file has no performance \(slot) for bank \(bank)."); return
        }
        let parts = performance.usedParts.map(\.index)
        print("performance “\(performance.name)”, parts \(parts.map { String($0 + 1) }.joined(separator: " "))")
        func hold() async {
            try? device.midi.sendPacket([0x90 | device.channel, 60, 100])
            await pause(2.5)
            try? device.midi.sendPacket([0x80 | device.channel, 60, 0])
            await pause(0.8)
        }
        func transpose(by amount: Int) async {
            for part in parts {
                let value = max(-24, min(24, performance.partTranspose(part) + amount))
                for (number, v) in [(56, part), (67, value)] {
                    let message = WSParameterChange.message(number: number, value: v, channel: device.channel)
                    print("   -> " + message.map { String(format: "%02X", $0) }.joined(separator: " "))
                    try? device.midi.send(message)
                    await pause(0.08)
                }
            }
            await pause(0.3)
        }
        print("note 1: middle C as stored")
        await hold()
        await transpose(by: 12)
        print("note 2: middle C with every part transposed up an octave")
        await hold()
        await transpose(by: 0)
        print("note 3: middle C with the stored transpose again")
        await hold()

    case "select":
        // BANK SLOT name a performance; the synth should switch to it.
        guard let performance = library.banks[bank]?.performances?[slot] else {
            print("That file has no performance \(slot) for bank \(bank)."); return
        }
        print("selecting \(WSBanks.name(wire: bank)) \(String(format: "%02d", slot)) “\(performance.name)”")
        for message in WSPerformanceSelect.channelMessages(bank: bank, number: slot, channel: device.channel) {
            print("   -> " + message.map { String(format: "%02X", $0) }.joined(separator: " "))
            try? device.midi.sendPacket(message)
            await pause(0.05)
        }
        await pause(0.3)
        for message in WSPerformanceSelect.parameterMessages(bank: bank, number: slot, channel: device.channel) {
            print("   -> " + message.map { String(format: "%02X", $0) }.joined(separator: " "))
            try? device.midi.send(message)
            await pause(0.08)
        }
        await pause(0.3)
        try? device.midi.sendPacket([0x90 | device.channel, 60, 100])
        await pause(2.0)
        try? device.midi.sendPacket([0x80 | device.channel, 60, 0])
        await pause(0.5)

    case "mute":
        // BANK SLOT name a performance. Plays a chord, silences every part
        // and plays the chord again, to hear whether the synth obeys. Add
        // "levels" to try part levels of 0 instead. Only edit buffers are touched.
        guard let performance = library.banks[bank]?.performances?[slot] else {
            print("That file has no performance \(slot) for bank \(bank)."); return
        }
        let parts = performance.usedParts
        func param(_ number: Int, _ value: Int) async {
            try? device.midi.send(WSParameterChange.message(number: number, value: value, channel: device.channel))
            await pause(0.08)
        }
        func select() async {
            for message in WSPerformanceSelect.channelMessages(bank: bank, number: slot, channel: device.channel) {
                try? device.midi.sendPacket(message)
                await pause(0.05)
            }
            await pause(0.3)
            for message in WSPerformanceSelect.parameterMessages(bank: bank, number: slot, channel: device.channel) {
                try? device.midi.send(message)
                await pause(0.08)
            }
            await pause(0.5)
        }
        func chord(_ label: String) async {
            print(label)
            for key in [UInt8(55), 67] { try? device.midi.sendPacket([0x90 | device.channel, key, 100]) }
            await pause(2.0)
            for key in [UInt8(55), 67] { try? device.midi.sendPacket([0x80 | device.channel, key, 0]) }
            await pause(1.5)
        }
        let variant = arguments.dropFirst(5).first
        print("performance “\(performance.name)”, parts \(parts.map { String($0.index + 1) }.joined(separator: " "))")
        await select()
        await chord("chord 1: the performance as selected")
        if variant == "levels" {
            // Part levels of 0, by parameter change and in a performance sent.
            for part in parts { await param(56, part.index); await param(61, 0) }
            await pause(0.3)
            await chord("chord 2: every part's level set to 0 by parameter change")
            await select()
            var raw = performance.raw
            for part in parts { raw[37 + part.index * 18 + 2] = 0 }
            if let quiet = try? WSPerformance(raw: raw) {
                let outcome = try? await device.send(.singlePerformance(bank: 0, number: 0, performance: quiet))
                print("sent the performance with every level 0: \(outcome == .acknowledged ? "the synth answered data load completed" : "no reply from the synth")")
            }
            await pause(0.5)
            await chord("chord 3: the whole performance sent to the edit buffer with every level 0")
        } else {
            // Every part taken out of use, as the editor's mutes do it.
            let silent = performance.silencing(Set(parts.map(\.index)))
            let outcome = try? await device.send(.singlePerformance(bank: 0, number: 0, performance: silent))
            print("sent the performance with no part in use: \(outcome == .acknowledged ? "the synth answered data load completed" : "no reply from the synth")")
            await pause(1.0)
            await chord("chord 2: after the performance was sent with no part in use")
        }
        await select()
        print("the performance is selected again, as stored")

    case "audition":
        // FILE must hold both the selected performance (RAM1 00 here) and the
        // patch BANK SLOT. Part 1 is pointed at that patch and the other parts
        // are silenced, all in the synth's edit buffer.
        guard let performance = library.banks[0]?.performances?[0] else { print("no RAM1 performance 00 in the file"); return }
        let parts = performance.usedParts.map(\.index)
        func param(_ number: Int, _ value: Int) async {
            let message = WSParameterChange.message(number: number, value: value, channel: device.channel)
            try? device.midi.send(message)
            await pause(0.08)
        }
        func hold(_ label: String) async {
            print(label)
            try? device.midi.sendPacket([0x90 | device.channel, 60, 100])
            await pause(2.0)
            try? device.midi.sendPacket([0x80 | device.channel, 60, 0])
            await pause(0.8)
        }
        print("part 1 of “\(performance.name)”: keys \(performance.partByte(0, 5))…\(performance.partByte(0, 6)), level \(performance.partByte(0, 2)), transpose \(performance.partTranspose(0))")
        for part in parts where part != 0 { await param(56, part); await param(61, 0) }
        await param(56, 0)
        await param(57, Int(bank)); await param(58, slot)
        await param(61, 99); await param(67, 0)
        await pause(0.4)
        let coarse = WSPatchParams.named("coarse")
        await hold("note 1: part 1 alone on \(where_), as stored")
        for message in coarse.liveMessages(value: 12, wave: 0, channel: device.channel) { try? device.midi.send(message) }
        await pause(0.4)
        await hold("note 2: after a live parameter change, wave A up an octave")
        var lowered = original
        for wave in original.activeWaves { lowered.set(coarse, wave: wave, to: -12) }
        _ = await sendPatch(lowered, "the whole patch with every wave an octave DOWN")
        await pause(0.5)
        await hold("note 3: after sending the whole patch, an octave below note 1")
        // Put the edit buffers back as stored.
        _ = await sendPatch(original, "the original patch again")
        for part in parts {
            await param(56, part)
            await param(61, Int(performance.partByte(part, 2)))
        }
        await param(56, 0)
        await param(57, Int(performance.partByte(0, 0) & 3)); await param(58, Int(performance.partByte(0, 1)))
        await param(67, performance.partTranspose(0))
        print("restored part levels and part 1's patch; reselect the performance on the synth to be sure.")

    default:
        print("stages: setup, dump, stored, notes, transpose, audition, select, mute")
    }
}

/// Plays middle C on every channel, one after another. If the Wavestation makes
/// a sound, the Mac → synth direction works.
@MainActor
func note(port: String?) async {
    let device = connect(port: port)
    do {
        for channel in UInt8(0) ..< 16 {
            try device.midi.sendPacket([0x90 | channel, 60, 100])
            try? await Task.sleep(nanoseconds: 250_000_000)
            try device.midi.sendPacket([0x80 | channel, 60, 0])
        }
        print("Sent middle C on channels 1–16. Did the Wavestation play?")
    } catch {
        print("Send failed: \(error.localizedDescription)")
    }
}

/// Measures the gaps between incoming single bytes (active sensing).
@MainActor
func heartbeat(seconds: Double, port: String?) async {
    let device = connect(port: port)
    final class Log: @unchecked Sendable { var times = [(UInt8, Double)]() }
    let log = Log()
    let start = Date()
    device.midi.onRawBytes = { bytes in if bytes.count == 1 { log.times.append((bytes[0], Date().timeIntervalSince(start))) } }
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    let gaps = zip(log.times.dropFirst(), log.times).map { Int(($0.0.1 - $0.1.1) * 1000) }
    print("\(log.times.count) single bytes; gaps in ms: " + gaps.prefix(30).map(String.init).joined(separator: " "))
}

/// Prints every MIDI delivery from the input for a while, whatever it is.
@MainActor
func listen(seconds: Double, port: String?) async {
    let device = connect(port: port)
    var total = 0
    device.midi.onActivity = { count in
        total += count
        print("  \(count) bytes (total \(total))")
    }
    device.midi.onSysEx = { message in
        print("  SysEx, \(message.count) bytes: " + message.prefix(16).map { String(format: "%02X", $0) }.joined(separator: " "))
    }
    print("Listening for \(Int(seconds)) s…")
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    print(total == 0 ? "Nothing arrived." : "\(total) bytes arrived.")
}

/// Runs a list of small steps against the synth, for trying things out:
///
///   select:BANK:SLOT          select a performance (program change)
///   param:NUMBER:VALUE        one parameter change
///   perf:BANK:SLOT[:PARTS]    send a performance from the file to the edit
///                             buffer, PARTS (like 2,3) taken out of use
///   perfraw:BANK:SLOT:PART:OFFSET:VALUE[:...]   the same with bytes of parts changed
///   patch:BANK:SLOT           send a patch from the file to the edit buffer
///   note:KEY:SECONDS          play one key
///   wait:SECONDS
///
/// Banks are wire numbers and parts count from 1. Only edit buffers are touched.
@MainActor
func sequence(file: String, steps: [String], port: String?, channel: String?) async {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)) else { print("Cannot read \(file)"); exit(1) }
    var library = WSLibrary()
    _ = library.importSyx(data)
    let device = connect(port: port)
    await resolveChannel(device, channel: channel)
    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    func sendPerformance(_ performance: WSPerformance) async {
        let outcome = try? await device.send(.singlePerformance(bank: 0, number: 0, performance: performance))
        print("  performance “\(performance.name)”: \(outcome == .acknowledged ? "confirmed" : "NOT confirmed")")
    }
    for step in steps {
        let fields = step.split(separator: ":").map(String.init)
        let numbers = fields.dropFirst().map { Int($0) ?? 0 }
        print(step)
        switch fields.first {
        case "select" where numbers.count == 2:
            for message in WSPerformanceSelect.channelMessages(bank: UInt8(numbers[0]), number: numbers[1], channel: device.channel) {
                try? device.midi.sendPacket(message)
                await pause(0.05)
            }
            await pause(0.3)
            for message in WSPerformanceSelect.parameterMessages(bank: UInt8(numbers[0]), number: numbers[1], channel: device.channel) {
                try? device.midi.send(message)
                await pause(0.08)
            }
            await pause(0.3)
        case "param" where numbers.count == 2:
            try? device.midi.send(WSParameterChange.message(number: numbers[0], value: numbers[1], channel: device.channel))
            await pause(0.08)
        case "perf" where numbers.count >= 2:
            guard let performance = library.banks[UInt8(numbers[0])]?.performances?[numbers[1]] else { print("  no such performance"); continue }
            let out = fields.count > 3 ? Set(fields[3].split(separator: ",").compactMap { Int($0) }.map { $0 - 1 }) : []
            await sendPerformance(performance.silencing(out))
        case "perfraw" where numbers.count >= 5:
            guard let performance = library.banks[UInt8(numbers[0])]?.performances?[numbers[1]] else { print("  no such performance"); continue }
            var raw = performance.raw
            var at = 2
            while at + 2 < numbers.count {
                raw[37 + (numbers[at] - 1) * 18 + numbers[at + 1]] = UInt8(truncatingIfNeeded: numbers[at + 2])
                at += 3
            }
            if let changed = try? WSPerformance(raw: raw) { await sendPerformance(changed) }
        case "patch" where numbers.count == 2:
            guard let patch = library.banks[UInt8(numbers[0])]?.patches?[numbers[1]] else { print("  no such patch"); continue }
            let outcome = try? await device.send(.singlePatch(bank: UInt8(numbers[0]), number: UInt8(numbers[1]), patch: patch))
            print("  patch “\(patch.name)”: \(outcome == .acknowledged ? "confirmed" : "NOT confirmed")")
        case "note" where fields.count == 3:
            try? device.midi.sendPacket([0x90 | device.channel, UInt8(numbers[0]), 100])
            await pause(Double(fields[2]) ?? 1)
            try? device.midi.sendPacket([0x80 | device.channel, UInt8(numbers[0]), 0])
        case "wait" where fields.count == 2:
            await pause(Double(fields[1]) ?? 1)
        default:
            print("  not understood")
        }
    }
}

func runLive(_ operation: @escaping @MainActor () async -> Void) -> Never {
    Task { @MainActor in
        await operation()
        exit(0)
    }
    RunLoop.main.run()
    exit(0)
}

var allArguments = Array(CommandLine.arguments.dropFirst())
let portOption = option("--port", in: &allArguments)
let inOption = option("--in", in: &allArguments)
let outOption = option("--out", in: &allArguments)
let channelOption = option("--channel", in: &allArguments)
let expectOption = option("--expect", in: &allArguments)
if let pace = option("--pace", in: &allArguments).flatMap(Double.init) {
    // Scales the pauses between live wave sequence messages, for finding out how fast the synth takes them.
    WSWaveSequenceEdit.valuePause *= pace
    WSWaveSequenceEdit.selectPause *= pace
}
let arguments = allArguments[...]
switch arguments.first {
case "survey" where arguments.count >= 2:
    // wstool survey DIR [banks] [kinds]   e.g. wstool survey out ram1,rom perf,patch
    let banks = arguments.count >= 3 ? arguments[2].split(separator: ",").map(String.init) : ["ram1", "ram2", "ram3", "rom", "card"]
    let kinds = arguments.count >= 4 ? arguments[3].split(separator: ",").map(String.init) : ["perf", "patch", "waveseq"]
    let directory = arguments[1]
    runLive { await survey(directory: directory, banks: banks, kinds: kinds, port: portOption, channel: channelOption) }
case "loopback":
    runLive { await loopback() }
case "probe":
    runLive { await probe(port: portOption) }
case "capture" where arguments.count >= 2:
    // wstool capture DIR [seconds]
    let directory = arguments[1]
    let seconds = arguments.count >= 3 ? Double(arguments[2]) ?? 300 : 300
    runLive { await capture(directory: directory, seconds: seconds, port: portOption) }
case "rawcapture" where arguments.count >= 3:
    // wstool rawcapture FILE "F0 .. F7" [seconds]
    let file = arguments[1], hex = arguments[2]
    let seconds = arguments.count >= 4 ? Double(arguments[3]) ?? 10 : 10
    runLive { await rawCapture(file: file, hex: hex, seconds: seconds, port: portOption) }
case "linktest":
    runLive { await linkTest(port: portOption, channel: channelOption) }
case "livetest" where arguments.count >= 3:
    // wstool livetest STAGE FILE.syx [BANK SLOT]
    let stage = arguments[1], file = arguments[2]
    let bank = arguments.count >= 5 ? UInt8(arguments[3]) ?? 0 : 0
    let slot = arguments.count >= 5 ? Int(arguments[4]) ?? 34 : 34
    runLive { await liveTest(stage: stage, file: file, bank: bank, slot: slot, port: portOption, channel: channelOption) }
case "seq" where arguments.count >= 3:
    // wstool seq FILE.syx STEP...
    let file = arguments[1], steps = Array(arguments.dropFirst(2))
    runLive { await sequence(file: file, steps: steps, port: portOption, channel: channelOption) }
case "cabletest":
    runLive { await cableTest(port: portOption) }
case "note":
    runLive { await note(port: portOption) }
case "heartbeat":
    runLive { await heartbeat(seconds: 4, port: portOption) }
case "listen":
    let seconds = arguments.count >= 2 ? Double(arguments[1]) ?? 10 : 10
    runLive { await listen(seconds: seconds, port: portOption) }
case "identify":
    runLive {
        let device = connect(port: portOption)
        await resolveChannel(device, channel: nil)
    }
case "raw" where arguments.count >= 2:
    // wstool raw "F0 7E 7F 06 01 F7" [seconds]
    let hex = arguments[1]
    let seconds = arguments.count >= 3 ? Double(arguments[2]) ?? 3 : 3
    runLive { await raw(hex: hex, seconds: seconds, port: portOption) }
case "selftest":
    selftest()
case "info" where arguments.count == 2:
    info(arguments.last!)
case "ports":
    ports()
case "comparewaveseqs" where arguments.count == 3:
    compareWaveSequences(arguments[1], arguments[2])
case "wavelive" where arguments.count >= 5:
    // wstool wavelive audition|edit|session|restore FILE.syx BANK SLOT [EDIT...] [--expect OUT.syx]
    guard let bank = bankNames[arguments[3]], let slot = Int(arguments[4]) else { print("Unknown bank or slot."); exit(1) }
    let stage = arguments[1], file = arguments[2], edits = Array(arguments.dropFirst(5)), expect = expectOption
    runLive { await waveLiveTest(stage: stage, file: file, bank: bank, slot: slot, edits: edits, expect: expect, port: portOption, channel: channelOption) }
case "waveusers" where arguments.count >= 3:
    waveUsers(bankName: arguments[1], paths: Array(arguments.dropFirst(2)))
case "checkwaveseqs" where arguments.count >= 2:
    checkWaveSequences(Array(arguments.dropFirst()))
case "checkpatches" where arguments.count >= 2:
    checkPatches(Array(arguments.dropFirst()))
case "demo" where arguments.count == 2:
    let data = demoLibrary().syx()
    do {
        try data.write(to: URL(fileURLWithPath: arguments.last!))
        print("Wrote \(data.count) bytes of made-up RAM1 data to \(arguments.last!)")
    } catch {
        print("Cannot write: \(error.localizedDescription)")
        exit(1)
    }
default:
    print("""
    usage: wstool selftest | info FILE.syx | ports | demo FILE.syx
           wstool checkpatches FILE.syx...
           wstool checkwaveseqs FILE.syx...
           wstool waveusers BANK FILE.syx...
           wstool comparewaveseqs A.syx B.syx
           wstool wavelive audition|edit|session|restore FILE.syx BANK SLOT [EDIT...] [--expect OUT.syx]
           wstool identify [--port NAME]
           wstool linktest [--port NAME] [--channel N]
           wstool cabletest --in NAME --out NAME
           wstool livetest setup|dump|stored|notes|transpose|audition|select|mute FILE.syx [BANK SLOT] [--port NAME] [--channel N]
           wstool seq FILE.syx STEP... [--port NAME] [--channel N]
           wstool survey DIR [ram1,ram2,ram3,rom,card] [perf,patch,waveseq] [--port NAME] [--channel N]
           wstool raw "F0 .. F7" [SECONDS] [--port NAME]
           --in NAME and --out NAME pick the input and output separately.
    """)
    exit(2)
}
