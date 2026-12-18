import Foundation

enum HistoryRetention {
    static func cutoff(now: Date) -> Date { now.addingTimeInterval(-365 * 86_400) }
}

struct ProfileSummary: Codable, Equatable {
    var lifetimeTokens: Int64?
    var peakDailyTokens: Int64?
    var longestRunningTurnSec: Int64?
    var currentStreakDays: Int64?
    var longestStreakDays: Int64?
}

struct ProfileDay: Codable, Equatable {
    let startDate: String
    let tokens: Int64
}

struct ProfileUsageResponse: Decodable {
    let summary: ProfileSummary
    let dailyUsageBuckets: [ProfileDay]?
}

struct AccountProfile: Codable, Equatable {
    var summary: ProfileSummary
    var dailyUsageBuckets: [ProfileDay]
    var fetchedAt: Date
    var hasDailyData: Bool

    static func needsRefresh(_ profile: AccountProfile?, now: Date) -> Bool {
        guard let profile else { return true }
        let age = now.timeIntervalSince(profile.fetchedAt)
        return age >= 6 * 3_600 || age < 0
    }

    static func merging(_ response: ProfileUsageResponse, into previous: AccountProfile?, now: Date) -> AccountProfile {
        var days = Dictionary((previous?.dailyUsageBuckets ?? []).map { ($0.startDate, $0.tokens) }, uniquingKeysWith: { _, new in new })
        // The service can revise delayed buckets. Replace dates, never add a
        // second copy; keep older dates omitted by a later, shorter response.
        for day in response.dailyUsageBuckets ?? [] where day.tokens >= 0 && ProfileCalendar.date(day.startDate) != nil {
            days[day.startDate] = day.tokens
        }
        let cutoff = ProfileCalendar.key(HistoryRetention.cutoff(now: now))
        let today = ProfileCalendar.key(now)
        return AccountProfile(summary: response.summary,
            dailyUsageBuckets: days.filter { $0.key >= cutoff && $0.key <= today }
                .map { ProfileDay(startDate: $0.key, tokens: $0.value) }.sorted { $0.startDate < $1.startDate },
            fetchedAt: now, hasDailyData: response.dailyUsageBuckets != nil || previous?.hasDailyData == true)
    }

    static func dailyTotals(_ profiles: [AccountProfile], from start: Date, through end: Date) -> [String: Int64] {
        var days: [String: Int64] = [:]
        let cutoff = ProfileCalendar.key(start)
        let last = ProfileCalendar.key(end)
        for profile in profiles {
            for day in profile.dailyUsageBuckets where day.startDate >= cutoff && day.startDate <= last {
                days[day.startDate, default: 0] += day.tokens
            }
        }
        return days
    }

    static func lifetimeTotal(_ profiles: [AccountProfile]) -> Int64? {
        let totals = profiles.compactMap(\.summary.lifetimeTokens)
        return !profiles.isEmpty && totals.count == profiles.count ? totals.reduce(0, +) : nil
    }

    static func combined(_ profiles: [AccountProfile], now: Date) -> AccountProfile? {
        guard !profiles.isEmpty else { return nil }
        let days = dailyTotals(profiles, from: HistoryRetention.cutoff(now: now), through: now)
        let buckets = days.map { ProfileDay(startDate: $0.key, tokens: $0.value) }.sorted { $0.startDate < $1.startDate }
        let activeDates = buckets.filter { $0.tokens > 0 }.compactMap { ProfileCalendar.date($0.startDate) }
        var longest: Int64 = 0, run: Int64 = 0
        var previous: Date?
        for date in activeDates {
            run = previous.map { date.timeIntervalSince($0) == 86_400 } == true ? run + 1 : 1
            longest = max(longest, run)
            previous = date
        }
        let today = ProfileCalendar.date(ProfileCalendar.key(now))!
        let last = activeDates.last
        let current = last.map { today.timeIntervalSince($0) <= 86_400 ? run : 0 } ?? 0
        let completeDaily = profiles.allSatisfy(\.hasDailyData)
        let summary = ProfileSummary(
            lifetimeTokens: lifetimeTotal(profiles),
            peakDailyTokens: completeDaily ? buckets.map(\.tokens).max() ?? 0 : nil,
            longestRunningTurnSec: profiles.allSatisfy { $0.summary.longestRunningTurnSec != nil } ? profiles.compactMap { $0.summary.longestRunningTurnSec }.max() : nil,
            currentStreakDays: completeDaily ? current : nil,
            longestStreakDays: completeDaily ? longest : nil)
        return AccountProfile(summary: summary, dailyUsageBuckets: buckets,
            fetchedAt: profiles.map(\.fetchedAt).min()!, hasDailyData: completeDaily)
    }
}

/// Like History, weeks in the grid start on Sunday and all dates are UTC.
struct MenuTokenUsage {
    struct Day {
        let date: Date
        let tokens: Int64?
    }

    let days: [Day]
    let weekStart: Date
    let monthStart: Date
    let cutoff: Date
    let weekly: Int64?
    let monthly: Int64?
    let lifetime: Int64?

    init(profiles: [AccountProfile], now: Date) {
        let calendar = ProfileCalendar.calendar
        let today = calendar.startOfDay(for: now)
        // The two newest buckets can be incomplete even when they have nonzero counts.
        let end = calendar.date(byAdding: .day, value: -2, to: today)!
        cutoff = end
        weekStart = calendar.date(byAdding: .day, value: -6, to: end)!
        monthStart = calendar.dateInterval(of: .month, for: end)!.start
        lifetime = AccountProfile.lifetimeTotal(profiles)

        let offset = 12 * 7 + calendar.component(.weekday, from: today) - 1
        let first = calendar.date(byAdding: .day, value: -offset, to: today)!
        let totals = AccountProfile.dailyTotals(profiles, from: first, through: end)
        let hasDailyData = profiles.allSatisfy(\.hasDailyData)
        let grid = (0...offset).map { index -> Day in
            let date = calendar.date(byAdding: .day, value: index, to: first)!
            return Day(date: date, tokens: hasDailyData ? totals[ProfileCalendar.key(date)] : nil)
        }
        days = grid
        func total(since start: Date) -> Int64? {
            let values = grid.lazy.filter { $0.date >= start }.compactMap(\.tokens)
            return values.isEmpty ? nil : values.reduce(0, +)
        }
        weekly = total(since: weekStart)
        monthly = total(since: monthStart)
    }
}

enum ProfileCalendar {
    static var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.locale = Locale(identifier: "en_GB")
        result.timeZone = TimeZone(secondsFromGMT: 0)!
        return result
    }

    static func date(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, key.count == 10,
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              self.key(date) == key else { return nil }
        return date
    }

    static func key(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}

enum ProfileFormat {
    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "d MMMM yyyy"
        return formatter.string(from: date)
    }

    static func tokens(_ value: Int64?) -> String {
        guard let value else { return "—" }
        for (scale, suffix) in [(1_000_000_000.0, "B"), (1_000_000.0, "M"), (1_000.0, "K")] {
            if Double(value) >= scale {
                let number = String(format: "%.1f", Double(value) / scale)
                return (number.hasSuffix(".0") ? String(number.dropLast(2)) : number) + suffix
            }
        }
        return String(value)
    }

    static func duration(_ seconds: Int64?) -> String {
        guard let seconds else { return "—" }
        let minutes = Int64((Double(seconds) / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    static func days(_ value: Int64?) -> String {
        guard let value else { return "—" }
        return "\(value) \(value == 1 ? "day" : "days")"
    }
}
