import Foundation

/// A verified Runway identity, including its workspace. Never key by display name.
struct Owner: Equatable, Codable {
    let profile: UUID
    let accountID: String
}

/// Decode the result of account/rateLimits/read, never a derived dashboard balance.
struct QuotaRead: Decodable {
    struct Window: Decodable {
        let usedPercent: Double
        let resetsAt: Int?
        let windowDurationMins: Int?
    }
    struct Bucket: Decodable {
        let limitId: String?
        let primary: Window?
        let secondary: Window?
    }
    let accountId: String?
    let rateLimits: Bucket
    let rateLimitsByLimitId: [String: Bucket]?

    func weeklyWindow() -> Window? {
        let bucket: Bucket
        if let buckets = rateLimitsByLimitId, !buckets.isEmpty {
            guard let codex = buckets["codex"], codex.limitId == nil || codex.limitId == "codex" else { return nil }
            bucket = codex
        } else {
            guard rateLimits.limitId == "codex" else { return nil }
            bucket = rateLimits
        }
        let weekly = [bucket.primary, bucket.secondary].compactMap { $0 }
            .filter { $0.windowDurationMins == 7 * 24 * 60 }
        return weekly.count == 1 ? weekly.first : nil
    }
}

enum Admission: Equatable {
    case allow
    case verify
    case reserved(Int)

    /// UserPromptSubmit accepts {} or an explicit denial. Never echo the prompt.
    var hookOutput: [String: String] {
        let reason: String
        switch self {
        case .allow: return [:]
        case .verify: reason = "Coding paused. Check the weekly balance in Runway and retry."
        case .reserved(let percent):
            reason = "Weekly \(percent)% reserve reached. Switch accounts in Runway or wait for the weekly reset, then retry."
        }
        return ["decision": "block", "reason": reason]
    }
}

struct WeeklyReserve: Codable {
    let owner: Owner
    let percent: Int
    private(set) var lockedUntil: Int?
    private var lastRead: Int?
    private var validThrough: Int?

    // Only the lock survives restarts. A new monitor must re-verify the login
    // and read current usage before admitting work.
    private enum CodingKeys: String, CodingKey { case owner, percent, lockedUntil }

    init?(owner: Owner, percent: Int) {
        guard !owner.accountID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...99).contains(percent) else { return nil }
        self.owner = owner
        self.percent = percent
    }

    /// The caller verifies the active identity before and after the read, serializes
    /// observations, and invalidates the short permit on any change of login.
    mutating func invalidatePermit() { validThrough = nil }

    /// Returns true only for the transition that should deliver a warning.
    /// Timestamps are Unix seconds. A stale or incomplete read never orders a stop.
    mutating func observe(_ read: QuotaRead, active: Owner, started: Int, now: Int) -> Bool {
        guard active == owner, read.accountId == owner.accountID,
              started >= 0, started <= now, now - started <= 30,
              lastRead.map({ started >= $0 }) ?? true,
              let window = read.weeklyWindow(), (0...100).contains(window.usedPercent),
              let reset = window.resetsAt, reset > now, reset - started <= 604_860
        else { return false }

        let reached = window.usedPercent >= Double(100 - percent)
        // A second read in the same second can tighten, never relax, the gate.
        guard lastRead != started || reached else { return false }
        lastRead = started
        if reached {
            let first = lockedUntil == nil
            lockedUntil = max(lockedUntil ?? reset, reset)
            invalidatePermit()
            return first
        }
        // Never reopen based on a timer, an assumed refill, or percent jitter.
        if let boundary = lockedUntil, started < boundary { return false }
        lockedUntil = nil
        validThrough = min(reset - 1, started + 30)
        return false
    }

    func admission(for active: Owner?, now: Int) -> Admission {
        guard let active else { return .verify }
        guard active == owner else { return .allow }
        if lockedUntil != nil { return .reserved(percent) }
        guard let lastRead, let validThrough, (lastRead...validThrough).contains(now) else { return .verify }
        return .allow
    }

    /// Call immediately before dispatch. Both identities must be positively
    /// verified by the owning client. Being loaded on the same Mac isn't enough.
    func shouldInterrupt(active: Owner?, codingTurnOwner: Owner?, now: Int) -> Bool {
        active == owner && codingTurnOwner == owner && admission(for: active, now: now) == .reserved(percent)
    }
}
