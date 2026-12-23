import CryptoKit
import Foundation

/// Device-local opt-in. The same email in another workspace is a separate rule.
struct WeeklyReserve {
    static let threshold = 5
    static let frequentCheckThreshold = 15
    static let frequentCheckMinutes = 5
    static let frequentCheckInterval = TimeInterval(frequentCheckMinutes * 60)
    let defaults: UserDefaults

    struct Reading: Codable, Equatable {
        let remaining: Double
        let reset: Date
        let checked: Date
    }

    enum Outcome: String, Codable {
        case requested, quit, alreadyClosed, unconfirmed
    }

    struct Notice: Codable, Equatable {
        let reading: Reading
        var outcome: Outcome
    }

    static func key(_ account: CodexAccount) -> String? {
        let email = account.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let id = account.externalAccountID, !id.isEmpty, !email.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data((id + "\0" + email).utf8))
        return "codex-runway.reserve.v1." + digest.map { String(format: "%02x", $0) }.joined()
    }

    func enabled(_ account: CodexAccount) -> Bool {
        guard let key = Self.key(account) else { return false }
        return defaults.bool(forKey: key)
    }

    func setEnabled(_ enabled: Bool, for account: CodexAccount) {
        guard let key = Self.key(account) else { return }
        // Toggling off and back on must not quit a reopened chat a second time.
        defaults.set(enabled, forKey: key)
    }

    func notice(_ account: CodexAccount) -> Notice? {
        guard let key = Self.key(account), let data = defaults.data(forKey: key + ".notice") else { return nil }
        return try? JSONDecoder().decode(Notice.self, from: data)
    }

    func record(_ notice: Notice, for account: CodexAccount) {
        guard let key = Self.key(account), let data = try? JSONEncoder().encode(notice) else { return }
        defaults.set(data, forKey: key + ".notice")
    }

    /// The caller supplies only fresh active reads and rechecks the live login.
    func reading(_ response: ActiveCodexAccount, for account: CodexAccount, started: Date, now: Date) -> Reading? {
        let limits = response.rateLimits
        guard enabled(account), (0...60).contains(now.timeIntervalSince(started)),
              response.identity.account?.type == "chatgpt",
              response.identity.account?.email?.lowercased() == account.email.lowercased(),
              limits.accountId == account.externalAccountID else { return nil }

        let bucket: RateLimitSnapshot
        if let buckets = limits.rateLimitsByLimitId, !buckets.isEmpty {
            guard let codex = buckets["codex"], codex.limitId == nil || codex.limitId == "codex" else { return nil }
            bucket = codex
        } else {
            guard limits.rateLimits.limitId == "codex" else { return nil }
            bucket = limits.rateLimits
        }
        let windows = [bucket.primary, bucket.secondary].compactMap { $0 }.filter { $0.windowDurationMins == 10080 }
        guard windows.count == 1, let window = windows.first, (0...100).contains(window.usedPercent),
              let seconds = window.resetsAt, seconds.isFinite else { return nil }
        let reset = Date(timeIntervalSince1970: seconds)
        guard reset > now, reset.timeIntervalSince(started) <= 604860 else { return nil }
        return Reading(remaining: 100 - window.usedPercent, reset: reset, checked: now)
    }

    /// Persist before asking macOS to quit. The next valid window rearms the rule.
    func claim(_ reading: Reading, for account: CodexAccount) -> Notice? {
        guard let key = Self.key(account), enabled(account) else { return nil }
        if let previous = notice(account) {
            guard reading.checked >= previous.reading.reset, reading.reset > previous.reading.reset else { return nil }
            defaults.removeObject(forKey: key + ".notice")
        }
        guard reading.remaining <= Double(Self.threshold) else { return nil }
        let notice = Notice(reading: reading, outcome: .requested)
        record(notice, for: account)
        return notice
    }
}
