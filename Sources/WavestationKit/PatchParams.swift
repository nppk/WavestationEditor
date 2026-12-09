import Foundation

// Every editable patch parameter: where it lives in the 426-byte record, its
// range, how to show it, and which parameter-change message tells the synth
// about it.
//
// Offsets follow Korg's `patch` and `indiv` structures (SysEx appendix, 5.2).
// Parameter numbers are Korg's "Parameter Number Table" (5.15). Which numbers
// need CURRENT_WAVE or MIX_ENV_POINT sent first, and the value quirks (tuning
// slope doubled, mix points sent as 0…254), follow Edisyn's Wavestation SR
// editor, which was tested on hardware by its author.

public enum WSParamGroup: String, CaseIterable, Identifiable {
    case structure, mix, mixMod
    case wave, pitch, filter, amp, ampEnvelope, envelope1, lfo1, lfo2, pan

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .structure: return "Structure"
        case .mix: return "Mix Envelope"
        case .mixMod: return "Mix Modulation"
        case .wave: return "Wave"
        case .pitch: return "Pitch"
        case .filter: return "Filter"
        case .amp: return "Amp Modulation"
        case .ampEnvelope: return "Amp Envelope"
        case .envelope1: return "Envelope 1"
        case .lfo1: return "LFO 1"
        case .lfo2: return "LFO 2"
        case .pan: return "Pan"
        }
    }
}

public struct WSPatchParam: Identifiable {
    /// How the value is kept in the record. Offsets are from the start of the
    /// record for common parameters and from the oscillator block for per-wave ones.
    enum Storage {
        case byte(Int, signed: Bool)
        /// Byte holding value + bias (mix points: 127 is the centre).
        case biased(Int, bias: Int)
        case lfoShape(Int)
        case lfoSync(Int)
        case bus(Int)
        case waveNumber
        case waveBank
    }

    /// The parameter-change message(s) that make the same edit on the synth.
    enum Live {
        case none
        /// One message.
        case plain(Int)
        /// One message; the number given is wave A's, each further wave adds `stride`.
        case perWave(Int, stride: Int)
        /// CURRENT_WAVE first, then this number.
        case currentWave(Int)
        /// MIX_ENV_POINT first, then this number.
        case mixPoint(Int, number: Int)
    }

    public let id: String
    public let label: String
    public let group: WSParamGroup
    public let range: ClosedRange<Int>
    /// Names for `range.lowerBound`, the next value, and so on. Nil for plain numbers.
    public let options: [String]?
    public let perWave: Bool
    let storage: Storage
    let live: Live
    /// Shows a value that has no option name.
    let format: ((Int) -> String)?

    public var isToggle: Bool { range == 0 ... 1 && options == nil }
    public var isLive: Bool { if case .none = live { return false } else { return true } }

    public func display(_ value: Int) -> String {
        if let options, options.indices.contains(value - range.lowerBound) { return options[value - range.lowerBound] }
        if let format { return format(value) }
        return range.lowerBound < 0 && value > 0 ? "+\(value)" : "\(value)"
    }
}

// MARK: - Catalogue

public enum WSPatchParams {
    public static let sources = ["Linear Keyboard", "Centered Keyboard", "Linear Velocity", "Exponential Velocity",
                                 "LFO 1", "LFO 2", "Envelope 1", "Aftertouch", "AT + Mod Wheel", "Mod Wheel",
                                 "MIDI 1", "MIDI 2", "MIDI Mod Pedal"]
    public static let lfoShapes = ["Triangle", "Square", "Sawtooth", "Ramp", "Random"]
    public static let loops = ["Off", "0 → 3", "1 → 3", "2 → 3", "0 ↔ 3", "1 ↔ 3", "2 ↔ 3"]
    public static let structures = ["Single (A)", "Double (A C)", "Quad (A B C D)"]
    public static let waveLetters = ["A", "B", "C", "D"]

    // Macro names by number; −1 is "User", meaning the module was edited by hand.
    static let pitchMacros = ["Default", "Envelope 1 Bend", "Descending", "Ascending", "Aftertouch Bend",
                              "MIDI Bend", "Aftertouch + MIDI Bend"]
    static let filterMacros = ["Bypass", "Low Pass", "Low Pass / LFO", "Aftertouch Sweep"]
    static let envelopeMacros = ["Default", "Piano", "Organ", "Organ Release", "Brass", "String", "Clav",
                                 "Drum", "Ramp", "On", "Off"]
    static let panMacros = ["Keyboard", "Velocity", "Keyboard + Velocity", "Off"]

    /// The banks an A/D patch can take a wave sequence from, in display order,
    /// as the bank numbers records use.
    static let waveBankInteriors = [0, 1, 6, 2, 3]
    public static let waveBankNames = waveBankInteriors.map { WSBanks.name(interior: $0) } + ["Other"]

    private static func number(_ id: String, _ label: String, _ group: WSParamGroup, _ range: ClosedRange<Int>,
                               _ storage: WSPatchParam.Storage, _ live: WSPatchParam.Live, perWave: Bool = true,
                               format: ((Int) -> String)? = nil) -> WSPatchParam {
        WSPatchParam(id: id, label: label, group: group, range: range, options: nil, perWave: perWave,
                     storage: storage, live: live, format: format)
    }

    private static func choice(_ id: String, _ label: String, _ group: WSParamGroup, _ options: [String], from lower: Int = 0,
                               _ storage: WSPatchParam.Storage, _ live: WSPatchParam.Live, perWave: Bool = true) -> WSPatchParam {
        WSPatchParam(id: id, label: label, group: group, range: lower ... lower + options.count - 1, options: options,
                     perWave: perWave, storage: storage, live: live, format: nil)
    }

    private static func u(_ offset: Int) -> WSPatchParam.Storage { .byte(offset, signed: false) }
    private static func s(_ offset: Int) -> WSPatchParam.Storage { .byte(offset, signed: true) }

    /// Parameters of the patch as a whole.
    public static let common: [WSPatchParam] = {
        var list = [
            choice("structure", "Oscillators", .structure, structures, u(86), .plain(77), perWave: false),
            number("hardSync", "Hard sync", .structure, 0 ... 1, u(87), .plain(78), perWave: false),
        ]
        for point in 0 ... 4 {
            // 127 is the documented limit, but a factory patch holds 128.
            list.append(number("mixX\(point)", "Point \(point) X", .mix, -127 ... 128, .biased(66 + point, bias: 127),
                               .mixPoint(point, number: 195), perWave: false))
            list.append(number("mixY\(point)", "Point \(point) Y", .mix, -127 ... 128, .biased(71 + point, bias: 127),
                               .mixPoint(point, number: 196), perWave: false))
        }
        for segment in 1 ... 4 {
            list.append(number("mixRate\(segment)", "Time \(segment)", .mix, 0 ... 99, u(15 + segment),
                               .mixPoint(segment, number: 194), perWave: false))
        }
        list += [
            choice("mixLoop", "Loop", .mix, loops, u(77), .plain(201), perWave: false),
            number("mixRepeats", "Repeats", .mix, 0 ... 127, u(76), .plain(202), perWave: false) {
                $0 == 0 ? "Off" : $0 == 127 ? "Infinite" : "\($0)"
            },
            choice("mixXSource1", "X source 1", .mixMod, sources, u(78), .plain(203), perWave: false),
            number("mixXAmount1", "X amount 1", .mixMod, -127 ... 127, s(79), .plain(204), perWave: false),
            choice("mixXSource2", "X source 2", .mixMod, sources, u(80), .plain(205), perWave: false),
            number("mixXAmount2", "X amount 2", .mixMod, -127 ... 127, s(81), .plain(206), perWave: false),
            choice("mixYSource1", "Y source 1", .mixMod, sources, u(82), .plain(207), perWave: false),
            number("mixYAmount1", "Y amount 1", .mixMod, -127 ... 127, s(83), .plain(208), perWave: false),
            choice("mixYSource2", "Y source 2", .mixMod, sources, u(84), .plain(209), perWave: false),
            number("mixYAmount2", "Y amount 2", .mixMod, -127 ... 127, s(85), .plain(210), perWave: false),
        ]
        return list
    }()

    /// Parameters each oscillator has its own copy of.
    public static let wave: [WSPatchParam] = {
        func lfo(_ n: Int, _ group: WSParamGroup, at base: Int, live first: Int) -> [WSPatchParam] {
            [
                number("lfo\(n)Rate", "Rate", group, 0 ... 99, u(base), .currentWave(first)),
                number("lfo\(n)Amount", "Amount", group, 0 ... 127, u(base + 1), .currentWave(first + 1)),
                choice("lfo\(n)Shape", "Shape", group, lfoShapes, .lfoShape(base + 4), .currentWave(first + 2)),
                number("lfo\(n)Sync", "Key sync", group, 0 ... 1, .lfoSync(base + 4), .currentWave(first + 3)),
                number("lfo\(n)Delay", "Delay", group, 0 ... 99, u(base + 2), .currentWave(first + 4)),
                number("lfo\(n)Fade", "Fade in", group, 0 ... 99, u(base + 3), .currentWave(first + 5)),
                choice("lfo\(n)DepthSource", "Depth mod source", group, sources, u(base + 7), .currentWave(first + 6)),
                number("lfo\(n)DepthAmount", "Depth mod amount", group, -127 ... 127, s(base + 8), .currentWave(first + 7)),
                choice("lfo\(n)RateSource", "Rate mod source", group, sources, u(base + 5), .currentWave(first + 8)),
                number("lfo\(n)RateAmount", "Rate mod amount", group, -127 ... 127, s(base + 6), .currentWave(first + 9)),
            ]
        }

        var list = [
            // Wave
            choice("waveBank", "Wave sequence bank", .wave, waveBankNames, .waveBank, .perWave(147, stride: 7)),
            number("waveNumber", "Wave", .wave, 0 ... 517, .waveNumber, .perWave(148, stride: 7)),
            number("level", "Level", .wave, 0 ... 99, u(73), .perWave(150, stride: 7)),
            number("coarse", "Coarse tune", .wave, -24 ... 24, s(0), .perWave(151, stride: 7)),
            number("fine", "Fine tune", .wave, -99 ... 99, s(1), .perWave(152, stride: 7)),
            number("slope", "Pitch slope", .wave, -100 ... 100, s(5), .perWave(153, stride: 7)) {
                String(format: "%+.2f", Double($0) / 50)
            },
        ]
        for (bit, letter) in waveLetters.enumerated() {
            list.append(number("bus\(letter)", "Bus \(letter)", .wave, 0 ... 1, .bus(bit), .perWave(362 + bit, stride: 4)))
        }

        list += [
            // Pitch
            choice("pitchMacro", "Macro", .pitch, ["User"] + pitchMacros, from: -1, s(42), .none),
            choice("bendRange", "Bend range", .pitch, ["Global", "Off"] + (1 ... 12).map(String.init), from: -1, s(47), .currentWave(85)),
            number("rampAmount", "Ramp amount", .pitch, -127 ... 127, s(70), .currentWave(86)),
            number("rampRate", "Ramp time", .pitch, 0 ... 99, u(71), .currentWave(87)),
            number("rampVelocity", "Velocity → ramp", .pitch, -127 ... 127, s(72), .currentWave(88)),
            choice("pitchSource1", "Source 1", .pitch, sources, u(48), .currentWave(89)),
            number("pitchAmount1", "Amount 1", .pitch, -127 ... 127, s(49), .currentWave(90)),
            choice("pitchSource2", "Source 2", .pitch, sources, u(50), .currentWave(91)),
            number("pitchAmount2", "Amount 2", .pitch, -127 ... 127, s(51), .currentWave(92)),

            // Filter
            choice("filterMacro", "Macro", .filter, ["User"] + filterMacros, from: -1, s(43), .none),
            number("cutoff", "Cutoff", .filter, 0 ... 99, u(66), .currentWave(93)),
            number("keyTracking", "Key tracking", .filter, -127 ... 127, s(52), .currentWave(94)),
            number("exciter", "Exciter", .filter, 0 ... 99, u(67), .currentWave(95)),
            choice("filterSource1", "Source 1", .filter, sources, u(53), .currentWave(96)),
            number("filterAmount1", "Amount 1", .filter, -127 ... 127, s(54), .currentWave(97)),
            choice("filterSource2", "Source 2", .filter, sources, u(55), .currentWave(98)),
            number("filterAmount2", "Amount 2", .filter, -127 ... 127, s(56), .currentWave(99)),

            // Envelope 1
            choice("envMacro", "Macro", .envelope1, ["User"] + envelopeMacros, from: -1, s(46), .none),
        ]
        for level in 0 ... 4 {
            list.append(number("envLevel\(level)", "Level \(level)", .envelope1, 0 ... 99, u(28 + level), .currentWave(100 + level)))
        }
        for rate in 1 ... 4 {
            list.append(number("envRate\(rate)", "Time \(rate)", .envelope1, 0 ... 99, u(23 + rate), .currentWave(104 + rate)))
        }
        list += [
            number("envVelocityAmount", "Velocity → amount", .envelope1, -127 ... 127, s(33), .currentWave(109)),
            number("envVelocityRate", "Velocity → attack", .envelope1, -127 ... 127, s(68), .currentWave(347)),
            number("envKeyRate", "Keyboard → rate", .envelope1, -127 ... 127, s(69), .currentWave(348)),

            // Amp envelope
            choice("ampMacro", "Macro", .ampEnvelope, ["User"] + envelopeMacros, from: -1, s(44), .none),
        ]
        for level in 0 ... 3 {
            list.append(number("ampLevel\(level)", "Level \(level)", .ampEnvelope, 0 ... 99, u(38 + level), .currentWave(110 + level)))
        }
        for rate in 1 ... 4 {
            list.append(number("ampRate\(rate)", "Time \(rate)", .ampEnvelope, 0 ... 99, u(33 + rate), .currentWave(113 + rate)))
        }
        list += [
            number("ampVelocityAmount", "Velocity → amount", .ampEnvelope, -127 ... 127, s(57), .currentWave(118)),
            number("ampVelocityRate", "Velocity → attack", .ampEnvelope, -127 ... 127, s(58), .currentWave(123)),
            number("ampKeyRate", "Keyboard → decay", .ampEnvelope, -127 ... 127, s(59), .currentWave(124)),

            // Amp modulation
            choice("ampSource1", "Source 1", .amp, sources, u(60), .currentWave(119)),
            number("ampAmount1", "Amount 1", .amp, -127 ... 127, s(61), .currentWave(120)),
            choice("ampSource2", "Source 2", .amp, sources, u(62), .currentWave(121)),
            number("ampAmount2", "Amount 2", .amp, -127 ... 127, s(63), .currentWave(122)),
        ]

        list += lfo(1, .lfo1, at: 6, live: 125)
        list += lfo(2, .lfo2, at: 15, live: 135)

        list += [
            // Pan
            choice("panMacro", "Macro", .pan, ["User"] + panMacros, from: -1, s(45), .none),
            number("panVelocity", "Velocity → pan", .pan, -127 ... 127, s(65), .currentWave(145)),
            number("panKey", "Keyboard → pan", .pan, -127 ... 127, s(64), .currentWave(146)),
        ]
        return list
    }()

    public static let all = common + wave
    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    public static func named(_ id: String) -> WSPatchParam {
        guard let param = byID[id] else { preconditionFailure("No patch parameter called \(id)") }
        return param
    }

    public static func inGroup(_ group: WSParamGroup) -> [WSPatchParam] { all.filter { $0.group == group } }

    /// The macro a group's parameters belong to. Editing any of them by hand
    /// turns that macro into "User", as it does on the synth.
    static func macroOffset(for group: WSParamGroup) -> Int? {
        switch group {
        case .pitch: return 42
        case .filter: return 43
        case .ampEnvelope: return 44
        case .pan: return 45
        case .envelope1: return 46
        default: return nil
        }
    }
}

// MARK: - Reading and writing values

extension WSPatch {
    private func offset(_ relative: Int, _ param: WSPatchParam, _ wave: Int) -> Int {
        param.perWave ? Self.oscBase + wave * Self.oscSize + relative : relative
    }

    /// The wave an oscillator plays: 0…31 pick a wave sequence, 32 and up a ROM wave.
    private func waveNumber(_ wave: Int) -> Int {
        let base = Self.oscBase + wave * Self.oscSize
        return get16(at: base + 3) + Int(Int8(bitPattern: raw[base + 83]))
    }

    /// The oscillator's wave-sequence bank in the records' own numbering.
    private func interiorBank(_ wave: Int) -> Int {
        let low = Int(raw[Self.oscBase + wave * Self.oscSize + 2] & 3)
        let first = (raw[88] >> UInt8(wave)) & 1, second = (raw[88] >> UInt8(wave + 4)) & 1
        return low + (second == 1 ? 8 : first == 1 ? 4 : 0)
    }

    public func value(_ param: WSPatchParam, wave: Int = 0) -> Int {
        switch param.storage {
        case .byte(let relative, let signed):
            let byte = raw[offset(relative, param, wave)]
            return signed ? Int(Int8(bitPattern: byte)) : Int(byte)
        case .biased(let relative, let bias):
            return Int(raw[offset(relative, param, wave)]) - bias
        case .lfoShape(let relative):
            return Int(raw[offset(relative, param, wave)] & 0x7F)
        case .lfoSync(let relative):
            return Int(raw[offset(relative, param, wave)] >> 7)
        case .bus(let bit):
            return Int((raw[offset(82, param, wave)] >> UInt8(bit)) & 1)
        case .waveNumber:
            return waveNumber(wave)
        case .waveBank:
            return WSPatchParams.waveBankInteriors.firstIndex(of: interiorBank(wave)) ?? WSPatchParams.waveBankInteriors.count
        }
    }

    /// Sets a parameter, clamped to its range, and brings the fields that depend
    /// on it up to date. Returns the value actually stored.
    @discardableResult
    public mutating func set(_ param: WSPatchParam, wave: Int = 0, to newValue: Int) -> Int {
        let value = max(param.range.lowerBound, min(param.range.upperBound, newValue))
        switch param.storage {
        case .byte(let relative, let signed):
            raw[offset(relative, param, wave)] = signed ? UInt8(bitPattern: Int8(clamping: value)) : UInt8(clamping: value)
        case .biased(let relative, let bias):
            raw[offset(relative, param, wave)] = UInt8(clamping: value + bias)
        case .lfoShape(let relative):
            let at = offset(relative, param, wave)
            raw[at] = (raw[at] & 0x80) | UInt8(value & 0x7F)
        case .lfoSync(let relative):
            let at = offset(relative, param, wave)
            raw[at] = (raw[at] & 0x7F) | (value == 0 ? 0 : 0x80)
        case .bus(let bit):
            let at = offset(82, param, wave)
            raw[at] = value == 0 ? raw[at] & ~(1 << UInt8(bit)) : raw[at] | (1 << UInt8(bit))
        case .waveNumber:
            // Numbers past 396 are split into the 16-bit field plus an expansion
            // byte. Where exactly the synth splits is not documented; this follows
            // Edisyn and decodes back to the same number either way.
            let base = Self.oscBase + wave * Self.oscSize
            let stored = min(value, 396)
            raw[base + 3] = UInt8(stored >> 8)
            raw[base + 4] = UInt8(stored & 0xFF)
            raw[base + 83] = UInt8(clamping: value - stored)
        case .waveBank:
            // "Other" stands for a bank the A/D does not have; it cannot be chosen.
            guard WSPatchParams.waveBankInteriors.indices.contains(value) else { return self.value(param, wave: wave) }
            let interior = WSPatchParams.waveBankInteriors[value]
            let at = Self.oscBase + wave * Self.oscSize + 2
            raw[at] = (raw[at] & ~3) | UInt8(interior & 3)
            let first: UInt8 = 1 << UInt8(wave), second: UInt8 = 1 << UInt8(wave + 4)
            raw[88] &= ~(first | second)
            if interior >= 8 { raw[88] |= second } else if interior >= 4 { raw[88] |= first }
        }

        // Derived fields and macro flags.
        if param.group == .mix, param.id.hasPrefix("mixX") || param.id.hasPrefix("mixY") || param.id.hasPrefix("mixRate") {
            refreshMixEnvelope()
        }
        if param.id == "lfo1Amount" || param.id == "lfo1Fade" { refreshLFOIncrement(wave: wave, lfo: 1) }
        if param.id == "lfo2Amount" || param.id == "lfo2Fade" { refreshLFOIncrement(wave: wave, lfo: 2) }
        if param.perWave, !param.id.hasSuffix("Macro"), let macro = WSPatchParams.macroOffset(for: param.group) {
            raw[Self.oscBase + wave * Self.oscSize + macro] = 0xFF
        }
        return self.value(param, wave: wave)
    }
}

// MARK: - Parameter-change messages

/// Selecting a performance on the synth: MIDI bank select and program change,
/// followed by the two parameter changes that tell the synth which bank and
/// number are being edited (the sequence Edisyn uses on the SR).
public enum WSPerformanceSelect {
    /// MIDI bank (controller 32) and program-change offset for a wire bank:
    /// RAM1 and RAM2 share MIDI bank 0, ROM and CARD share 1, RAM3 is 2.
    static func midiBank(wire bank: UInt8) -> (bank: UInt8, offset: Int)? {
        switch bank {
        case 0: return (0, 0)    // RAM1
        case 1: return (0, 50)   // RAM2
        case 2: return (1, 0)    // ROM
        case 3: return (1, 50)   // CARD
        case 4: return (2, 0)    // RAM3
        default: return nil
        }
    }

    /// Short channel messages (bank select, program change), to send first.
    public static func channelMessages(bank: UInt8, number: Int, channel: UInt8) -> [[UInt8]] {
        guard let midi = midiBank(wire: bank), (0 ..< 50).contains(number) else { return [] }
        return [
            [0xB0 | channel, 0, 0],
            [0xB0 | channel, 32, midi.bank],
            [0xC0 | channel, UInt8(number + midi.offset)],
        ]
    }

    /// CURRENT_BANK and CURRENT_PROG parameter changes, to send after a pause.
    public static func parameterMessages(bank: UInt8, number: Int, channel: UInt8) -> [[UInt8]] {
        [
            WSParameterChange.message(number: 0, value: Int(bank), channel: channel),
            WSParameterChange.message(number: 2, value: number, channel: channel),
        ]
    }
}

public enum WSParameterChange {
    static let currentWave = 79
    static let mixPoint = 193

    /// One parameter-change message: the number, then the value as text, NUL-terminated.
    /// Numbers from 380 and from 407 use the two "expanded" message types.
    public static func message(number: Int, value: Int, channel: UInt8) -> [UInt8] {
        let function: UInt8 = number >= 407 ? 0x43 : number >= 380 ? 0x42 : 0x41
        let text = value > 0 ? "+\(value)" : "\(value)"
        return [0xF0, 0x42, 0x30 | (channel & 0x0F), 0x28, function, UInt8(number & 0x7F), UInt8((number >> 7) & 0x7F)]
            + text.utf8.map { $0 == 0x20 ? 0x7F : $0 } + [0x00, 0xF7]
    }
}

extension WSPatchParam {
    /// The messages that apply this edit to the patch the synth is editing.
    /// Empty for parameters that cannot be changed this way.
    public func liveMessages(value: Int, wave: Int, channel: UInt8) -> [[UInt8]] {
        func change(_ number: Int, _ value: Int) -> [UInt8] {
            WSParameterChange.message(number: number, value: value, channel: channel)
        }
        var sent = value
        switch storage {
        case .biased(_, let bias): sent = value + bias
        case .waveBank:
            guard WSPatchParams.waveBankInteriors.indices.contains(value),
                  let wire = WSBanks.wire(forInterior: WSPatchParams.waveBankInteriors[value]) else { return [] }
            sent = Int(wire)
        default: break
        }
        if id == "slope" { sent = value * 2 }

        switch live {
        case .none: return []
        case .plain(let number): return [change(number, sent)]
        case .perWave(let number, let stride): return [change(number + wave * stride, sent)]
        case .currentWave(let number): return [change(WSParameterChange.currentWave, wave), change(number, sent)]
        case .mixPoint(let point, let number): return [change(WSParameterChange.mixPoint, point), change(number, sent)]
        }
    }
}
