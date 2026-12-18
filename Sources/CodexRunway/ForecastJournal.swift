import Foundation

// A separate local archive of immutable forecast origins, not another source of
// account balances. Nothing here is sent to a server or used to switch accounts.
struct ForecastJournal {
    struct AccountState: Codable {
        let id: UUID
        let capacityUnits: Double
        let snapshot: UsageSnapshot
    }

    struct Prediction: Codable {
        let horizonHours: Int
        let units: Double
    }

    struct ResetBalance: Codable {
        let date: Date
        let before: Double
        let after: Double
    }

    struct Candidate: Codable {
        let model: String
        let ratePerHour: Double
        let hourlyFactors: [Double]
        let predictions: [Prediction]
        let exhaustedAt: Date?
        let shortfallUnits: Double?
        let shortfallAt: Date?
        let resetBalances: [ResetBalance]
        var openingMultiplier: Double? = nil
    }

    struct Record: Codable {
        let schemaVersion: Int
        let origin: Date
        let timeZone: String
        let usesTimeOfDay: Bool
        let accounts: [AccountState]
        let candidates: [Candidate]
    }

    let directory: URL
    static let interval: TimeInterval = 3 * 3_600

    init(directory: URL = URL.applicationSupportDirectory
        .appendingPathComponent("Codex Runway/Forecasts", isDirectory: true)) {
        self.directory = directory
    }

    // At most one successful origin per three-hour UTC bucket, including across
    // relaunches. Called only after a real quota refresh, never by view rendering.
    @discardableResult
    func record(accounts: [CodexAccount], now: Date, calendar: Calendar = .current,
                analytics: [UUID: AnalyticsArchive] = [:]) throws -> Bool {
        let bucket = Int(floor(now.timeIntervalSince1970 / Self.interval))
        let file = directory.appendingPathComponent("forecast-\(bucket).json")
        let manager = FileManager.default
        guard !manager.fileExists(atPath: file.path) else { return false }
        let active = accounts.filter(\.isEnabled)
        let report = CapacityForecast.report(accounts: active, now: now, calendar: calendar)
        guard report.issue == nil, let demand = report.demand else { return false }
        let states = active.map { account in
            AccountState(id: account.id, capacityUnits: account.capacityUnits!,
                snapshot: account.snapshots.filter { $0.capturedAt <= now }.max(by: { $0.capturedAt < $1.capturedAt })!)
        }
        var models = report.shadowDemands
        models["adaptive-v1"] = demand
        if let scale = Self.modelMixScale(accounts: active, analytics: analytics, now: now) {
            models["model-mix-v1"] = demand.scaled(by: scale)
        }
        let candidates = models.keys.sorted().map { name in
            let model = models[name]!
            let simulation = CapacityForecast.simulate(accounts: active, snapshots: states.map(\.snapshot),
                demand: model, now: now)
            return Candidate(model: name, ratePerHour: model.ratePerHour, hourlyFactors: model.hourlyFactors,
                predictions: [3, 6, 12, 24, 48].map {
                    Prediction(horizonHours: $0, units: model.units(from: now, to: now.addingTimeInterval(Double($0) * 3_600)))
                }, exhaustedAt: simulation.exhaustedAt, shortfallUnits: simulation.shortfallUnits,
                shortfallAt: simulation.shortfallAt,
                resetBalances: simulation.resets.map { ResetBalance(date: $0.date, before: $0.before, after: $0.after) },
                openingMultiplier: model.opening == nil ? nil : model.openingMultiplier)
        }
        let record = Record(schemaVersion: 1, origin: now, timeZone: calendar.timeZone.identifier,
            usesTimeOfDay: report.usesTimeOfDay, accounts: states, candidates: candidates)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Publish a complete file without replacing an existing origin. A crash
        // during encoding/writing cannot leave a partial forecast at its final
        // name, and a second app instance cannot overwrite the first one's data.
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).pending")
        defer { try? manager.removeItem(at: temporary) }
        try encoder.encode(record).write(to: temporary, options: .atomic)
        do {
            try manager.linkItem(at: temporary, to: file)
        } catch CocoaError.fileWriteFileExists {
            return false
        }
        // Only remove this archive's own expired files. Quota/profile history is
        // retained independently; forecast records cannot modify that history.
        let cutoff = HistoryRetention.cutoff(now: now).timeIntervalSince1970
        for url in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "json", name.hasPrefix("forecast-"),
                  let oldBucket = Int(name.dropFirst("forecast-".count)),
                  Double(oldBucket + 1) * Self.interval < cutoff else { continue }
            try manager.removeItem(at: url)
        }
        return true
    }
}

extension ForecastJournal {
    // Comparison only. The displayed forecast already measures actual allowance
    // draw, including model, speed, caching and reasoning costs. Test whether
    // changes in the reported model mix add information beyond that signal.
    static func modelMixScale(accounts: [CodexAccount], analytics: [UUID: AnalyticsArchive], now: Date) -> Double? {
        let day = CapacityForecast.day
        let earliest = now.addingTimeInterval(-20 * day)
        var usage: [String: [String: Double]] = [:]
        var turns: [String: [String: Double]] = [:]
        for account in accounts where account.isEnabled {
            guard let archive = analytics[account.id], archive.accountID == account.externalAccountID,
                  let usageDate = archive.usageFetchedAt, let messageDate = archive.messagesFetchedAt,
                  max(usageDate, messageDate) <= now else { continue }
            // Both feeds must have had time to settle. Ignore days with
            // ambiguous historical capacity, and never backfill a missing model.
            let cutoff = ProfileCalendar.key(min(usageDate, messageDate).addingTimeInterval(-2 * day))
            var weights: [String: Set<Double>] = [:]
            for sample in account.snapshots where sample.capturedAt >= earliest && sample.capturedAt <= now {
                if let units = sample.capacityUnits {
                    weights[ProfileCalendar.key(sample.capturedAt), default: []].insert(units)
                }
            }
            let messages = Dictionary(archive.messages.map { ($0.date, $0) }, uniquingKeysWith: { _, latest in latest })
            for row in archive.usage where row.date <= cutoff {
                guard let capacities = weights[row.date], capacities.count == 1, let capacity = capacities.first,
                      let models = messages[row.date]?.models else { continue }
                // Speed is broken out in the usage feed only. Sum all speeds
                // for the matching model before comparing with its turn count.
                for model in row.models where model.credits > 0 {
                    usage[row.date, default: [:]][model.model, default: 0] += model.credits * capacity / 100
                }
                for model in models {
                    if let count = model.turns, count > 0 {
                        turns[row.date, default: [:]][model.model, default: 0] += Double(count)
                    }
                }
            }
        }
        guard let latest = usage.keys.max(), let date = ProfileCalendar.date(latest),
              latest >= ProfileCalendar.key(now.addingTimeInterval(-5 * day)) else { return nil }
        let start = ProfileCalendar.key(date.addingTimeInterval(-13 * day))
        let recent = ProfileCalendar.key(date.addingTimeInterval(-day))
        guard usage.keys.filter({ $0 >= start }).count >= 5 else { return nil }
        let draw = AnalyticsUsageBreakdown.totals(usage.filter { $0.key >= start })
        let counts = AnalyticsUsageBreakdown.totals(turns.filter { $0.key >= start })
        let latestCounts = AnalyticsUsageBreakdown.totals(turns.filter { $0.key >= recent })
        let total = counts.values.reduce(0, +)
        guard total > 0, !latestCounts.isEmpty else { return nil }
        let pooled = draw.values.reduce(0, +) / total
        // Shrink small samples toward the pooled draw per turn. Limit the
        // experiment to a 25% change, without saving any model or chat names.
        func cost(_ mix: [String: Double]) -> Double {
            mix.reduce(0) { sum, pair in
                let estimate = (draw[pair.key, default: 0] + 20 * pooled) / (counts[pair.key, default: 0] + 20)
                return sum + pair.value * estimate
            } / mix.values.reduce(0, +)
        }
        let ratio = cost(latestCounts) / cost(counts)
        return ratio.isFinite ? min(1.25, max(0.75, (1 + ratio) / 2)) : nil
    }
}
