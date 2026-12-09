import Foundation

// A patch record carries values the synth works out from other fields: how many
// update cycles each mix-envelope segment lasts, how far the mix point moves per
// cycle, and how fast each LFO fades in. The synth fills them in when a patch is
// edited on its panel; an editor that changes the source fields has to do the
// same, or the stored patch plays the old envelope.
//
// The formulas below were worked out from the 140 patches of a Wavestation A/D
// (OS 1.25) and are checked against them by `wstool selftest`:
//
//   LFO increment   = (amount × 0x7FFFFF / 127) / cycles(fade)         exact
//   segment cycles  = a 100-entry table indexed by rate                exact
//   mix slope       = (next point − this point) × 0xFF0000 / cycles    within ±5
//
// The cycle table is the one in Edisyn's Wavestation editor; every rate that
// occurs in those patches agrees with it.

extension WSPatch {
    static let mixRateBase = 16
    static let mixCountBase = 20
    static let mixXSlopeBase = 34
    static let mixYSlopeBase = 50
    static let mixXBase = 66
    static let mixYBase = 71

    /// Update cycles a mix-envelope segment lasts, by rate 0…99: one more than
    /// the rate up to 80, then progressively longer.
    static let mixCycleTable: [Int] = Array(1 ... 81)
        + [83, 85, 90, 95, 100, 110, 120, 130, 140, 150, 180, 210, 240, 270, 300, 400, 500, 600, 700]

    public static func mixCycles(rate: Int) -> Int {
        mixCycleTable[max(0, min(mixCycleTable.count - 1, rate))]
    }

    public static func mixSlope(from: Int, to: Int, cycles: Int) -> Int32 {
        Int32(clamping: (to - from) * 0xFF0000 / max(1, cycles))
    }

    public static func lfoIncrement(amount: Int, fade: Int) -> Int32 {
        Int32(clamping: (amount * 0x7FFFFF / 127) / mixCycles(rate: fade))
    }

    private mutating func put16(_ value: Int, at offset: Int) {
        raw[offset] = UInt8((value >> 8) & 0xFF)
        raw[offset + 1] = UInt8(value & 0xFF)
    }

    private mutating func put32(_ value: Int32, at offset: Int) {
        let bits = UInt32(bitPattern: value)
        for index in 0 ..< 4 { raw[offset + index] = UInt8((bits >> UInt32(24 - index * 8)) & 0xFF) }
    }

    func get16(at offset: Int) -> Int { (Int(raw[offset]) << 8) | Int(raw[offset + 1]) }

    func get32(at offset: Int) -> Int32 {
        var bits: UInt32 = 0
        for index in 0 ..< 4 { bits = (bits << 8) | UInt32(raw[offset + index]) }
        return Int32(bitPattern: bits)
    }

    /// Recomputes the cycle counts and slopes of the mix envelope from its rates
    /// and points.
    mutating func refreshMixEnvelope() {
        let cycles = (0 ..< 4).map { Self.mixCycles(rate: Int(raw[Self.mixRateBase + $0])) }
        // Stored order: Count1, Count2, Count3, Count3B, Count2B, Count1B, Count4.
        // The B counts are the same segments played backwards by the loop.
        for (slot, segment) in [0, 1, 2, 2, 1, 0, 3].enumerated() {
            put16(cycles[segment], at: Self.mixCountBase + slot * 2)
        }
        for segment in 0 ..< 4 {
            let x0 = Int(raw[Self.mixXBase + segment]), x1 = Int(raw[Self.mixXBase + segment + 1])
            let y0 = Int(raw[Self.mixYBase + segment]), y1 = Int(raw[Self.mixYBase + segment + 1])
            put32(Self.mixSlope(from: x0, to: x1, cycles: cycles[segment]), at: Self.mixXSlopeBase + segment * 4)
            put32(Self.mixSlope(from: y0, to: y1, cycles: cycles[segment]), at: Self.mixYSlopeBase + segment * 4)
        }
    }

    /// Recomputes the fade-in increment of one LFO (1 or 2) of one oscillator.
    mutating func refreshLFOIncrement(wave: Int, lfo: Int) {
        let base = Self.oscBase + wave * Self.oscSize
        let fields = lfo == 1 ? (amount: 7, fade: 9, increment: 74) : (amount: 16, fade: 18, increment: 78)
        put32(Self.lfoIncrement(amount: Int(raw[base + fields.amount]), fade: Int(raw[base + fields.fade])),
              at: base + fields.increment)
    }

    /// What the derived fields would be if recomputed, for checking the formulas
    /// against patches that came from the synth.
    public struct DerivedCheck {
        public var lfoTotal = 0, lfoExact = 0
        public var slopeTotal = 0, slopeClose = 0
        public var countTotal = 0, countExact = 0

        public init() {}
    }

    public func checkDerived(into check: inout DerivedCheck) {
        var fresh = self
        fresh.refreshMixEnvelope()
        for slot in 0 ..< 7 {
            // Patches whose mix envelope was never touched keep the initial patch's
            // 12 cycles at rate 10, where the table gives 11; those say nothing.
            let stored = get16(at: Self.mixCountBase + slot * 2)
            if stored == 12, raw[Self.mixRateBase + [0, 1, 2, 2, 1, 0, 3][slot]] == 10 { continue }
            check.countTotal += 1
            if stored == fresh.get16(at: Self.mixCountBase + slot * 2) { check.countExact += 1 }
        }
        for base in [Self.mixXSlopeBase, Self.mixYSlopeBase] {
            for segment in 0 ..< 4 {
                // Only meaningful where the stored count is the one the formula gives.
                let slot = [0, 1, 2, 6][segment]
                guard get16(at: Self.mixCountBase + slot * 2) == fresh.get16(at: Self.mixCountBase + slot * 2) else { continue }
                check.slopeTotal += 1
                let stored = Int(get32(at: base + segment * 4)), computed = Int(fresh.get32(at: base + segment * 4))
                if abs(stored - computed) <= 5 { check.slopeClose += 1 }
            }
        }
        for wave in activeWaves {
            for lfo in [1, 2] {
                fresh.refreshLFOIncrement(wave: wave, lfo: lfo)
                let at = Self.oscBase + wave * Self.oscSize + (lfo == 1 ? 74 : 78)
                check.lfoTotal += 1
                if get32(at: at) == fresh.get32(at: at) { check.lfoExact += 1 }
            }
        }
    }
}
