import Foundation

struct CapacityConsumption {
    let accountIndex: Int
    let start: Date
    let end: Date
    let units: Double

    var seconds: TimeInterval { end.timeIntervalSince(start) }

    func units(from start: Date, to end: Date) -> Double {
        units * max(0, min(self.end, end).timeIntervalSince(max(self.start, start))) / seconds
    }
}

struct CapacityDemand {
    struct Segment {
        let start: Date
        let end: Date
        let rate: Double
        var units: Double { rate * end.timeIntervalSince(start) / 3_600 }
    }

    private(set) var ratePerHour: Double
    let hourlyFactors: [Double]
    let calendar: Calendar
    private(set) var recentWeight = 0.0
    private(set) var openingMultiplier = 1.0
    private(set) var opening: DateInterval?

    init(ratePerHour: Double, hourlyFactors: [Double]? = nil, calendar: Calendar = .current) {
        self.ratePerHour = ratePerHour.isFinite ? max(0, ratePerHour) : 0
        if let factors = hourlyFactors, factors.count == 24,
           factors.allSatisfy({ $0.isFinite && $0 >= 0 }), factors.reduce(0, +) > 0 {
            let average = factors.reduce(0, +) / 24
            self.hourlyFactors = factors.map { $0 / average }
        } else {
            self.hourlyFactors = Array(repeating: 1, count: 24)
        }
        self.calendar = calendar
    }

    func scaled(by factor: Double) -> CapacityDemand {
        var copy = self
        copy.ratePerHour *= factor
        return copy
    }

    // Calendar hour boundaries handle fractional time zones and repeated/skipped
    // daylight-saving hours. Never step by a wall-clock hour label.
    func segments(from start: Date, to end: Date) -> [Segment] {
        var result: [Segment] = []
        var date = start
        while date < end {
            let boundary = calendar.dateInterval(of: .hour, for: date)?.end ?? date.addingTimeInterval(3_600)
            var next = min(end, boundary > date ? boundary : date.addingTimeInterval(3_600))
            var multiplier = 1.0
            if let opening, date < opening.end {
                if date < opening.start {
                    next = min(next, opening.start)
                } else {
                    next = min(next, opening.end)
                    multiplier = openingMultiplier
                }
            }
            result.append(Segment(start: date, end: next,
                rate: ratePerHour * hourlyFactors[calendar.component(.hour, from: date)] * multiplier))
            date = next
        }
        return result
    }

    func units(from start: Date, to end: Date) -> Double {
        segments(from: start, to: end).reduce(0) { $0 + $1.units }
    }

    static func observations(accounts: [CodexAccount], snapshots: [[UsageSnapshot]]) -> [CapacityConsumption] {
        observations(weights: accounts.map(\.capacityUnits), snapshots: snapshots)
    }

    static func observations(weights: [Double?], snapshots: [[UsageSnapshot]]) -> [CapacityConsumption] {
        weights.indices.flatMap { index -> [CapacityConsumption] in
            guard let fallbackWeight = weights[index] else { return [] }
            return zip(snapshots[index], snapshots[index].dropFirst()).compactMap { older, newer in
                let weight = newer.capacityUnits ?? fallbackWeight
                guard newer.capturedAt > older.capturedAt,
                      older.resetAt > newer.capturedAt,
                      (abs(older.resetAt.timeIntervalSince(newer.resetAt)) < 60
                       || CapacityForecast.continuesUnusedWindow(from: older, to: newer)),
                      (older.capacityUnits ?? fallbackWeight) == weight,
                      newer.usedPercent >= older.usedPercent else { return nil }
                return CapacityConsumption(accountIndex: index, start: older.capturedAt, end: newer.capturedAt,
                    units: max(0, CapacityForecast.remaining(older, weight: weight) - CapacityForecast.remaining(newer, weight: weight)))
            }
        }
    }

    // Give each complete rolling day half the influence of a day two days newer.
    // Whole 24h blocks avoid favoring whichever part of the day just ended.
    // An interval crossing a block boundary contributes only its overlap.
    func adapting(to observations: [CapacityConsumption], since start: Date, now: Date) -> CapacityDemand {
        let day = CapacityForecast.day
        let span = min(30, now.timeIntervalSince(start) / day)
        guard span >= 3, ratePerHour > 0 else { return self }
        let recent = now.addingTimeInterval(-3 * day)
        let session = now.addingTimeInterval(-2 * 3_600)
        let reliable = observations.filter { $0.end > recent && $0.end <= now && $0.seconds <= 2 * 3_600 }
            .sorted { $0.start < $1.start }
        let spans = Self.mergedSpans(reliable)
        func coverage(since date: Date) -> Double {
            spans.reduce(0) { $0 + max(0, $1.end.timeIntervalSince(max(date, $1.start))) }
                / now.timeIntervalSince(date)
        }

        // Ease back to the calendar baseline when polling is sparse. Concurrent
        // accounts add consumption, but never count the same hour twice.
        let weight = min(1, max(0, (coverage(since: recent) - 0.25) / 0.50))
        guard weight > 0 else { return self }
        var daily = Array(repeating: 0.0, count: Int(ceil(span)))
        for observation in observations where observation.end <= now && observation.end > start && observation.units > 0 {
            var age = now.timeIntervalSince(observation.end) / day
            let limit = min(span, now.timeIntervalSince(observation.start) / day)
            while age < limit {
                let index = Int(age)
                let next = min(limit, Double(index + 1))
                daily[index] += observation.units * ((next - age) * day / observation.seconds)
                age = next
            }
        }
        var amount = 0.0, days = 0.0
        for (index, units) in daily.enumerated() {
            let decay = exp2(-Double(index) / 2)
            amount += decay * units
            days += decay * min(1, span - Double(index))
        }
        let rate = ratePerHour * (1 - weight) + weight * amount / (24 * days)
        var result = CapacityDemand(ratePerHour: rate, hourlyFactors: hourlyFactors, calendar: calendar)
        result.recentWeight = weight

        // Compare with these same clock hours. A burst can at most double
        // demand for three hours, and never repeats at this time tomorrow.
        if coverage(since: session) >= 0.8 {
            let expected = result.units(from: session, to: now)
            if expected > 0 {
                let actual = reliable.reduce(0) { $0 + $1.units(from: session, to: now) }
                result.openingMultiplier = 1 + 0.5 * (min(3, actual / expected) - 1)
                result.opening = DateInterval(start: now, duration: 3 * 3_600)
            }
        }
        return result
    }

    private static func mergedSpans(_ sorted: [CapacityConsumption]) -> [(start: Date, end: Date)] {
        var spans: [(start: Date, end: Date)] = []
        for observation in sorted {
            if let last = spans.last, observation.start <= last.end {
                spans[spans.count - 1].end = max(last.end, observation.end)
            } else {
                spans.append((observation.start, observation.end))
            }
        }
        return spans
    }

    // Learn timing from well-localized consumption, using all retained history.
    // Missing hours get the pooled prior, not fabricated zero consumption.
    static func learnHourlyFactors(_ observations: [CapacityConsumption], calendar: Calendar = .current) -> [Double]? {
        let reliable = observations.filter { $0.seconds <= 2 * 3_600 }.sorted { $0.start < $1.start }
        guard let first = reliable.first, let last = reliable.max(by: { $0.end < $1.end }),
              last.end.timeIntervalSince(first.start) >= 48 * 3_600 else { return nil }
        let clock = CapacityDemand(ratePerHour: 1, calendar: calendar)
        var amounts = Array(repeating: 0.0, count: 24)
        for observation in reliable {
            for part in clock.segments(from: observation.start, to: observation.end) {
                amounts[calendar.component(.hour, from: part.start)] += observation.units(from: part.start, to: part.end)
            }
        }
        let spans = mergedSpans(reliable)
        var exposure = Array(repeating: 0.0, count: 24)
        for span in spans {
            for part in clock.segments(from: span.start, to: span.end) {
                exposure[calendar.component(.hour, from: part.start)] += part.end.timeIntervalSince(part.start) / 3_600
            }
        }
        let hours = exposure.reduce(0, +)
        guard hours >= 24, amounts.reduce(0, +) > 0 else { return nil }
        let pooled = amounts.reduce(0, +) / hours
        let rates = zip(amounts, exposure).map { ($0 + 4 * pooled) / ($1 + 4) }
        let average = rates.reduce(0, +) / 24
        return rates.map { $0 / average }
    }
}
