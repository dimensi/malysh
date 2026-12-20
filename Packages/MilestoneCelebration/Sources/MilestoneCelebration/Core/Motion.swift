enum Motion {
    static func unit(_ x: Double) -> Double {
        min(max(x, 0), 1)
    }

    static func smooth(_ a: Double, _ b: Double, _ t: Double) -> Double {
        let fraction = unit((t - a) / (b - a))

        return fraction * fraction * (3 - 2 * fraction)
    }
}

struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func unit() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var bits = state
        bits = (bits ^ (bits >> 30)) &* 0xBF58_476D_1CE4_E5B9
        bits = (bits ^ (bits >> 27)) &* 0x94D0_49BB_1331_11EB

        return Double((bits ^ (bits >> 31)) >> 11) * 0x1p-53
    }
}
