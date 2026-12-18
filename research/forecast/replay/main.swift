// Replay the production demand model from local, immutable forecast origins.
// Only the clock shape is reused. No future reading can enter the fit.
import Foundation

struct ReplayRow: Encodable {
    let origin: Date
    let hours: Int
    let coverage: Double
    let observed: Double
    let clock: Double
    let blend: Double?
    let adaptive: Double
    let paceOnly: Double
    let beforeScheduledReset: Bool
}

let preferences = URL(fileURLWithPath: NSHomeDirectory())
    .appendingPathComponent("Library/Preferences/com.casperkristiansson.codex-runway.plist")
let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: preferences), format: nil) as! [String: Any]
let decoder = JSONDecoder()
let accounts = try decoder.decode([CodexAccount].self, from: plist["codex-runway.accounts.v1"] as! Data)
let directory = ForecastJournal().directory
let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    .filter { $0.lastPathComponent.hasPrefix("forecast-") && $0.pathExtension == "json" }
let encoder = JSONEncoder()
let asOf = accounts.flatMap(\.snapshots).map(\.capturedAt).max()!
var rows: [ReplayRow] = []
for file in files.sorted(by: { $0.path < $1.path }) {
    let record = try decoder.decode(ForecastJournal.Record.self, from: Data(contentsOf: file))
    let origin = record.origin
    guard record.schemaVersion == 1, origin <= asOf, let zone = TimeZone(identifier: record.timeZone),
          let clock = record.candidates.first(where: { $0.model == "clock-v1" }) else { continue }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let blend = record.candidates.first { $0.model == "clock-recent-v1" }
    let scoped = record.accounts.compactMap { state -> CodexAccount? in
        guard var account = accounts.first(where: { $0.id == state.id }) else { return nil }
        // Keep the frozen start, historic weights and account roster, even
        // for accounts which have since changed plans or been disabled.
        account.snapshots.removeAll { $0.id == state.snapshot.id || ($0.capturedAt > state.snapshot.capturedAt && $0.capturedAt <= origin) }
        account.snapshots.append(state.snapshot)
        account.snapshots.sort { $0.capturedAt < $1.capturedAt }
        return account
    }
    guard scoped.count == record.accounts.count else { continue }
    let intervals = CapacityDemand.observations(weights: record.accounts.map(\.capacityUnits), snapshots: scoped.map(\.snapshots))
    let cutoff = origin.addingTimeInterval(-30 * 86_400)
    let train = intervals.filter { $0.end <= origin && $0.end > cutoff }
    guard let first = train.map(\.start).min() else { continue }
    let start = max(cutoff, first)
    let rate = train.reduce(0) { $0 + $1.units(from: start, to: origin) } * 3600 / origin.timeIntervalSince(start)
    let baseline = CapacityDemand(ratePerHour: rate, hourlyFactors: clock.hourlyFactors, calendar: calendar)
    let demand = baseline.adapting(to: train, since: start, now: origin)
    let paceOnly = CapacityDemand(ratePerHour: demand.ratePerHour, hourlyFactors: clock.hourlyFactors, calendar: calendar)
    let future = intervals.filter { $0.end > origin && $0.seconds <= 7200 && $0.start < origin.addingTimeInterval(48 * 3600) }
        .sorted { $0.start < $1.start }
    for p in clock.predictions {
        let end = origin.addingTimeInterval(Double(p.horizonHours) * 3600)
        guard end <= asOf else { continue }
        var frontier = origin, observed = 0.0, seconds = 0.0
        for reading in future where reading.start < end {
            observed += reading.units(from: origin, to: end)
            seconds += max(0, min(end, reading.end).timeIntervalSince(max(frontier, reading.start)))
            frontier = max(frontier, reading.end)
        }
        let coverage = seconds / end.timeIntervalSince(origin)
        guard coverage >= 0.8 else { continue }
        rows.append(ReplayRow(origin: origin, hours: p.horizonHours, coverage: coverage,
            observed: observed, clock: p.units,
            blend: blend?.predictions.first { $0.horizonHours == p.horizonHours }?.units,
            adaptive: demand.units(from: origin, to: end), paceOnly: paceOnly.units(from: origin, to: end),
            beforeScheduledReset: record.accounts.allSatisfy { $0.snapshot.resetAt > end }))
    }
}
let output = try encoder.encode(rows)
FileHandle.standardOutput.write(output)
