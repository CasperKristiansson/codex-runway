import Foundation

@MainActor
private final class Fixture {
    var now = Date(timeIntervalSince1970: 1_798_000_000)
    var reset: Date { now.addingTimeInterval(3600) }
    var used = 94.99
    var live = true
    var closes = 0
    var fail = false
    var probes = 0
    var warnings = [WeeklyReserve.Outcome]()
    let account = CodexAccount(name: "Main", email: "person@example.com", planName: "Pro Max 50×", externalAccountID: "one")

    func response(id: String? = "one") -> ActiveCodexAccount {
        let weekly = LimitWindow(usedPercent: used, resetsAt: reset.timeIntervalSince1970, windowDurationMins: 10080)
        let short = LimitWindow(usedPercent: 100, resetsAt: reset.timeIntervalSince1970, windowDurationMins: 300)
        let bucket = RateLimitSnapshot(primary: short, planType: "promax", secondary: weekly, limitId: "codex")
        return ActiveCodexAccount(
            identity: AccountReadResponse(account: ChatGPTAccount(type: "chatgpt", email: account.email, planType: "promax")),
            rateLimits: RateLimitsReadResponse(accountId: id, rateLimits: bucket, rateLimitResetCredits: nil))
    }
}

@main
struct ReserveChecks {
    @MainActor static func main() async throws {
        let f = Fixture()
        let suite = "runway-reserve-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        defaults.set(try JSONEncoder().encode([f.account]), forKey: "codex-runway.accounts.v1")
        func store() -> RunwayStore {
            let store = RunwayStore(defaults: defaults, forecastJournal: ForecastJournal(directory: directory),
                analyticsArchiveStore: AnalyticsArchiveStore(directory: directory), analyticsEnabled: false,
                isCurrentAccount: { _ in f.live }, synchronizeSavedLogin: {},
                closeDesktop: {
                    f.closes += 1
                    if f.fail { throw LoginSwitchError.quitFailed }
                    return true
                }, readReserveUsage: { f.probes += 1; return f.response() },
                now: { f.now }, readProfile: { throw CodexAppServerError.invalidResponse }, readAccount: { f.response() })
            store.onReserveReached = { _, notice in f.warnings.append(notice.outcome) }
            return store
        }
        let first = store()
        let rules = first.reserve
        precondition(!rules.enabled(f.account))
        rules.setEnabled(true, for: f.account)
        var other = f.account
        other.externalAccountID = "two"
        precondition(!rules.enabled(other))
        other = f.account
        other.email = "other@example.com"
        precondition(!rules.enabled(other))
        for id in ["two", nil] {
            precondition(rules.reading(f.response(id: id), for: f.account, started: f.now, now: f.now) == nil)
        }
        precondition(rules.reading(f.response(), for: f.account, started: f.now.addingTimeInterval(-61), now: f.now) == nil)
        let raw = Data(#"{"accountId":"one","rateLimits":{"limitId":"other"},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":96,"windowDurationMins":10080,"resetsAt":1798003600}}}}"#.utf8)
        let data = try JSONDecoder().decode(RateLimitsReadResponse.self, from: raw)
        let primary = ActiveCodexAccount(identity: f.response().identity, rateLimits: data)
        precondition(rules.reading(primary, for: f.account, started: f.now, now: f.now)?.remaining == 4)
        var invalid = data
        invalid.rateLimitsByLimitId = ["other": data.rateLimits]
        precondition(rules.reading(ActiveCodexAccount(identity: primary.identity, rateLimits: invalid),
                                   for: f.account, started: f.now, now: f.now) == nil)

        f.used = 84.99
        await first.refreshActiveAccount()
        f.now.addTimeInterval(300)
        await first.checkReserve()
        precondition(f.probes == 0, "Above 15% only the ordinary refresh is needed")
        f.used = 85
        await first.refreshActiveAccount()
        precondition(f.closes == 0 && first.reserveReading != nil)
        f.now.addTimeInterval(299)
        await first.checkReserve()
        precondition(f.probes == 0)
        f.now.addTimeInterval(1)
        f.used = 94.99
        await first.checkReserve()
        precondition(f.probes == 1 && f.closes == 0)
        f.used = 95
        f.now.addTimeInterval(299)
        await first.checkReserve()
        precondition(f.probes == 1 && f.closes == 0, "A probe also starts a new five-minute interval")
        f.now.addTimeInterval(1)
        f.live = false
        await first.checkReserve()
        await first.refreshActiveAccount()
        precondition(f.closes == 0 && rules.notice(f.account) == nil)
        f.live = true
        await first.checkReserve()
        precondition(f.probes == 2 && f.closes == 1 && f.warnings == [.quit])
        let second = store()
        f.used = 100
        rules.setEnabled(false, for: f.account)
        rules.setEnabled(true, for: f.account)
        await second.refreshActiveAccount()
        precondition(f.closes == 1, "Reopening chat or relaunching Runway must not retrigger")
        f.now.addTimeInterval(3700)
        f.used = 10
        await second.refreshActiveAccount()
        precondition(rules.notice(f.account) == nil)
        f.used = 98
        f.fail = true
        await second.refreshActiveAccount()
        await second.refreshActiveAccount()
        precondition(f.closes == 2 && f.warnings == [.quit, .unconfirmed])
        print("Weekly reserve checks passed")
    }
}
