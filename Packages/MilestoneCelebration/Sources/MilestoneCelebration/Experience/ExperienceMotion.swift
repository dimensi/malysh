import Foundation

struct ExperienceFlight {
    static let travel = 1.22
    static let impactTail = 0.24
    static let trailCount = 8
    let item: ExperienceItem
    let landing: Double
    let age: Double
    let weight: Double
    let side: Double
    let phase: Double

    static func active(
        payload: MilestoneCelebrationPayload, time: Double, seed: UInt64,
        intensity: Double, effect: CelebrationEffect?
    ) -> [Self] {
        guard time >= ExperienceProgress.fillStart, time < ExperienceProgress.burst, intensity > 0 else {
            return []
        }
        if let item = ExperienceItem(effect: effect) {
            let index = Int((time - ExperienceProgress.fillStart) / 1.2)
            let end = ExperienceProgress.fillStart + Double(index) * 1.2 + 0.9
            guard end <= ExperienceProgress.full, time <= end + impactTail else { return [] }

            return [Self(item: item, landing: 0.7, age: time - end, weight: 0.8, side: 1, phase: 0.35)]
        }
        guard effect == nil, payload.totalDays > 0 else { return [] }

        let level = Motion.unit(intensity)
        let limit = 2 + Int(level * 5)
        let weekly = payload.totalDays <= 7
        let stride = !weekly && level < 0.5 ? 2 : 1
        var slotEnds: [Double] = []
        var flights: [Self] = []
        for (index, day) in payload.daily.prefix(payload.totalDays).enumerated() {
            guard index % stride == 0 else { continue }

            let dayNumber = index + 1
            let end = ExperienceProgress.arrival(after: dayNumber, total: payload.totalDays)
            let launch = end - travel
            let finish = end + impactTail
            if time < launch {
                break
            }

            // Reserve slots at launch, not at the sampled frame. Later days cannot evict a flight.
            slotEnds.removeAll { $0 <= launch }
            let available = limit - slotEnds.count
            guard available > 0 else { continue }

            var choices = ExperienceItem.allCases.map { (item: $0, weight: $0.load(in: day)) }
                .filter { $0.weight > 0 }
            var random = SeededRandom(seed: seed &+ UInt64(dayNumber) &* 7919)
            let count = min(available, choices.count, weekly && level >= 0.5 ? 2 : 1)
            let side = random.unit() < 0.5 ? -1.0 : 1.0
            for lane in 0 ..< count {
                var ticket = random.unit() * choices.reduce(0) { $0 + $1.weight }
                let selected = choices.firstIndex {
                    ticket -= $0.weight
                    return ticket < 0
                } ?? choices.index(before: choices.endIndex)
                let choice = choices.remove(at: selected)
                let phase = random.unit()
                slotEnds.append(finish)
                guard time < finish else { continue }

                flights.append(
                    Self(item: choice.item, landing: Double(dayNumber) / Double(payload.totalDays),
                         age: time - end, weight: choice.weight, side: lane == 0 ? side : -side, phase: phase)
                )
            }
        }

        return flights
    }

    var particleCount: Int {
        age < 0 ? Self.trailCount + 1 : 6
    }
}

struct ExperienceEnergy {
    let flights: [ExperienceFlight]
    let floaters: [ExperienceItem]
    let frontCount: Int
    let fragmentCount: Int
    let confettiCount: Int
    let wave: Bool

    init(
        payload: MilestoneCelebrationPayload, time: Double, seed: UInt64,
        intensity: Double, effect: CelebrationEffect?
    ) {
        let level = Motion.unit(intensity)
        let showsBar = effect == nil || effect == .bar
        let showsBurst = effect == nil || effect == .explosion
        floaters = effect == nil && level > 0 && (0.08 ..< 5.8).contains(time)
            ? ExperienceItem.allCases.filter { item in payload.daily.contains { item.load(in: $0) > 0 } }
            : []
        flights = ExperienceFlight.active(payload: payload, time: time, seed: seed, intensity: level, effect: effect)
        frontCount =
            showsBar && time >= ExperienceProgress.fillStart && time < ExperienceProgress.burst
                ? Int((time >= ExperienceProgress.full ? 26 : 15) * level) : 0
        wave = showsBurst && level > 0 && time >= ExperienceProgress.burst && time < ExperienceProgress.burstEnd
        let segments = min(max(payload.totalDays, 1), 36)
        fragmentCount = wave ? Int(Double(segments * 3) * level) : 0
        confettiCount =
            showsBurst && time >= ExperienceProgress.burst && time < 8.65
                ? Int(26 * level) : 0
    }

    var particleCount: Int {
        flights.reduce(0) { $0 + $1.particleCount } + floaters
            .count + frontCount + fragmentCount + confettiCount + (wave ? 1 : 0)
    }
}
