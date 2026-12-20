struct CelebrationCue {
    enum Kind: String {
        case number, firstSegment, accent, energyBuild, explosion, award, candleIgnite, candleOut
    }

    let kind: Kind
    let energy: Double

    static func crossed(
        scene: CelebrationScene,
        effect: CelebrationEffect?,
        from oldTime: Double,
        to time: Double,
        days: Int
    ) -> Self? {
        let crossed: (Double) -> Bool = { oldTime < $0 && $0 <= time }

        if effect == .cake || (effect == nil && scene == .birthday) {
            if crossed(effect == .cake ? 3.3 : 25.3) {
                return Self(kind: .candleOut, energy: 0.45)
            }
            if crossed(effect == .cake ? 0.8 : 22.8) {
                return Self(kind: .candleIgnite, energy: 0.65)
            }

            return nil
        }

        let experience = effect == nil && scene == .experience
        if experience, crossed(8) {
            return Self(kind: .award, energy: 0.85)
        }
        if experience || effect == .explosion {
            if crossed(6.3) {
                return Self(kind: .explosion, energy: 1)
            }
            if crossed(6.16) {
                return Self(kind: .energyBuild, energy: 0.8)
            }
            if crossed(5.92) {
                return Self(kind: .energyBuild, energy: 0.65)
            }
        }
        if effect == .number || (effect == nil && scene == .greeting), crossed(1.02) {
            return Self(kind: .number, energy: 0.5)
        }

        guard experience || effect == .bar, days > 0 else { return nil }
        let previous = ExperienceProgress.days(at: oldTime, total: days)
        let current = ExperienceProgress.days(at: time, total: days)
        if previous < 1, current >= 1 {
            return Self(kind: .firstSegment, energy: 0.35)
        }

        let stride = Double(max(3, days / 5))
        if (current / stride).rounded(.down) > (previous / stride).rounded(.down) {
            return Self(kind: .accent, energy: 0.25 + 0.45 * Motion.unit(current / Double(days)))
        }

        return nil
    }
}
