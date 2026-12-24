struct CelebrationCue {
    enum Kind: String {
        case number, firstSegment, accent, energyBuild, explosion, award, candleIgnite, candleOut
    }

    let kind: Kind
    let energy: Double

    static let numberTime = 1.02
    static let energyBuildTime = 5.92
    static let energyCriticalTime = 6.16
    static let galleryCandleIgniteTime = 0.8
    static let galleryCandleOutTime = 3.3
    static let birthdayCandleIgniteTime = 34.8
    static let birthdayCandleOutTime = 37.3

    static func accentStride(days: Int) -> Int {
        max(3, days / 5)
    }

    static func crossed(
        scene: CelebrationScene,
        effect: CelebrationEffect?,
        from oldTime: Double,
        to time: Double,
        days: Int
    ) -> Self? {
        let crossed: (Double) -> Bool = { oldTime < $0 && $0 <= time }

        if effect == .cake || (effect == nil && scene == .birthday) {
            if crossed(effect == .cake ? galleryCandleOutTime : birthdayCandleOutTime) {
                return Self(kind: .candleOut, energy: 0.45)
            }
            if crossed(effect == .cake ? galleryCandleIgniteTime : birthdayCandleIgniteTime) {
                return Self(kind: .candleIgnite, energy: 0.65)
            }

            return nil
        }

        let experience = effect == nil && scene == .experience
        if experience, crossed(CelebrationScene.experience.duration) {
            return Self(kind: .award, energy: 0.85)
        }
        if experience || effect == .explosion {
            if crossed(ExperienceProgress.burst) {
                return Self(kind: .explosion, energy: 1)
            }
            if crossed(energyCriticalTime) {
                return Self(kind: .energyBuild, energy: 0.8)
            }
            if crossed(energyBuildTime) {
                return Self(kind: .energyBuild, energy: 0.65)
            }
        }
        if effect == .number || (effect == nil && scene == .greeting), crossed(numberTime) {
            return Self(kind: .number, energy: 0.5)
        }

        guard experience || effect == .bar, days > 0 else { return nil }
        let previous = ExperienceProgress.days(at: oldTime, total: days)
        let current = ExperienceProgress.days(at: time, total: days)
        if previous < 1, current >= 1 {
            return Self(kind: .firstSegment, energy: 0.35)
        }

        let stride = Double(accentStride(days: days))
        if (current / stride).rounded(.down) > (previous / stride).rounded(.down) {
            return Self(kind: .accent, energy: 0.25 + 0.45 * Motion.unit(current / Double(days)))
        }

        return nil
    }
}
