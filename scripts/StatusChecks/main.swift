import Foundation
import Security

@MainActor
private final class EmptyLoginStore: SavedLoginStore {
    var saved: [SavedLoginProfile] = []
    func profiles() throws -> [SavedLoginProfile] { saved }
    func save(_ login: SavedCodexLogin) throws {}
    func load(id: String) throws -> SavedCodexLogin { throw LoginSwitchError.missingSavedLogin }
    func remove(id: String) throws {}
}
@MainActor
private final class EmptyRecoveryStore: LoginRecoveryStore {
    var blocked = false
    var backgroundChecks: [Bool] = []
    func load() throws -> LoginRecoveryRecord? {
        backgroundChecks.append(LoginKeychain.background)
        if blocked { throw LoginSwitchError.keychain(errSecInteractionNotAllowed) }
        return nil
    }
    func save(_ record: LoginRecoveryRecord) throws {}
    func clear() throws {}
}


@MainActor
private final class RefreshFixture {
    var calls = 0
    var inFlight = 0
    var maximumInFlight = 0
    var email = "first@example.com"
    var planType: String? = "pro"
    var limitPlanType = "pro"
    var shouldFail = false
    var savedFailure: CodexAppServerError?
    var denyBackground = false
    var omitQuotaWindow = false
    var profileCalls = 0
    var profileShouldFail = false
    var profileEmail: String?
    var time = Date.now
    var benefits = AccountBenefitsUpdate()
}

@main
struct StatusChecks {
    @MainActor
    static func main() async throws {
        let now = Date(timeIntervalSince1970: 0)
        precondition(StatusDates.elapsed(since: now.addingTimeInterval(-4_200), now: now) == "1h 10min")
        precondition(StatusDates.elapsed(since: now.addingTimeInterval(-442_800), now: now) == "5d 3h")
        precondition(StatusDates.elapsed(since: now, now: now) == "Just now")
        let utc = TimeZone(secondsFromGMT: 0)!
        precondition(StatusDates.reset(now.addingTimeInterval(3.6 * 86_400), now: now, timeZone: utc) == "4 January 14:24 (4d)")
        precondition(StatusDates.reset(now.addingTimeInterval(3_600), now: now, timeZone: utc) == "1 January 01:00 (<1d)")
        precondition(StatusDates.reset(now, now: now, timeZone: utc) == "1 January 00:00 (reset due)")

        let suite = "codex-runway.checks.\(UUID().uuidString)"
        let responseData = Data(#"{"rateLimits":{"primary":{"usedPercent":20,"resetsAt":1800000000,"windowDurationMins":10080},"secondary":{"usedPercent":5,"resetsAt":null}}}"#.utf8)
        let decodedResponse = try JSONDecoder().decode(RateLimitsReadResponse.self, from: responseData)
        precondition(decodedResponse.rateLimits.primary?.windowDurationMins == 10080)
        precondition(decodedResponse.rateLimits.secondary?.usedPercent == 5)
        precondition(decodedResponse.rateLimits.secondary?.resetsAt == nil)
        let missingWindow = try JSONDecoder().decode(RateLimitsReadResponse.self, from: Data(#"{"rateLimits":{"primary":null}}"#.utf8))
        precondition(missingWindow.rateLimits.primary == nil)
        let balanceData = Data(#"{"credits":{"balance":"12345.6789000000","unlimited":false}}"#.utf8)
        let balance = try AccountBenefitsClient.balance(from: balanceData, now: now)
        precondition(balance.balance == "12345.6789000000" && balance.fetchedAt == now)
        precondition((try? AccountBenefitsClient.balance(from: Data(#"{"credits":null}"#.utf8), now: now)) == nil,
            "Missing balances must remain unavailable, never zero")
        let negative = try AccountBenefitsClient.balance(from: Data(#"{"credits":{"balance":"-2.5","unlimited":false}}"#.utf8), now: now)
        precondition(negative.balance == "-2.5", "Overage balances can be negative")
        let resetData = Data(#"{"available_count":2,"credits":[{"status":"available","granted_at":"2026-11-01T22:43:28.163033Z","expires_at":"2026-12-01T22:43:28.163033Z","is_supported_by_plan":true},{"status":"available","expires_at":"2026-11-12T10:00:00Z"},{"status":"redeemed","expires_at":"2026-11-04T10:00:00Z"}]}"#.utf8)
        let resetDetails = try AccountBenefitsClient.resets(from: resetData, now: now)
        let november = AccountBenefitsClient.parseDate("2026-11-03T09:00:00Z")!
        precondition(resetDetails.remainingCount(at: november) == 2)
        precondition(resetDetails.earliestExpiry(at: november) == AccountBenefitsClient.parseDate("2026-11-12T10:00:00Z"))
        let later = AccountBenefitsClient.parseDate("2026-11-13T09:00:00Z")!
        precondition(resetDetails.remainingCount(at: later) == 1 && resetDetails.earliestExpiry(at: later) == resetDetails.resets[0].expiresAt,
            "Expired and redeemed resets cannot be advertised as usable")
        precondition((try? AccountBenefitsClient.resets(from: Data(#"{"available_count":1,"credits":[{"status":"available","expires_at":"bad-date"}]}"#.utf8), now: now)) == nil)
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        // Cached and disabled accounts must show the new tier without signing
        // in, while past usage keeps its original capacity and identity.
        for label in ["Pro Max 25×", "Pro 25x", "ChatGPT promax", "ChatGPT Pro Max"] {
            var historical = UsageSnapshot(capturedAt: now, usedPercent: 20, resetAt: now.addingTimeInterval(86_400))
            historical.capacityUnits = 4
            let unweighted = UsageSnapshot(capturedAt: now.addingTimeInterval(60), usedPercent: 30,
                resetAt: now.addingTimeInterval(86_400))
            var latest = UsageSnapshot(capturedAt: now.addingTimeInterval(120), usedPercent: 40,
                resetAt: now.addingTimeInterval(86_400))
            latest.capacityUnits = 5
            let cached = CodexAccount(name: "Cached Max", email: "max@example.com", planName: label,
                externalAccountID: "max-id", snapshots: [historical, unweighted, latest], isEnabled: false)
            defaults.set(try JSONEncoder().encode([cached]), forKey: "codex-runway.accounts.v1")
            let migrated = RunwayStore(defaults: defaults, analyticsEnabled: false).accounts[0]
            var expected = cached
            expected.planName = "Pro Max 50×"
            expected.snapshots[1].capacityUnits = 5
            precondition(migrated == expected && migrated.capacityUnits == 10,
                "Migrate the saved tier without rewriting explicit historical weights or metadata")
            precondition(RunwayStore(defaults: defaults, analyticsEnabled: false).accounts == [expected],
                "Migration must persist and be idempotent")
        }

        let legacy = CodexAccount(name: "Renamed account", email: "first@example.com", planName: "Pro")
        var legacyJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode([legacy])) as! [[String: Any]]
        legacyJSON[0]["isEnabledForPlanning"] = false
        legacyJSON[0].removeValue(forKey: "isEnabled")
        defaults.set(try JSONSerialization.data(withJSONObject: legacyJSON), forKey: "codex-runway.accounts.v1")

        let journalDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("runway-journal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: journalDirectory) }
        let fixture = RefreshFixture()
        let store = RunwayStore(defaults: defaults, forecastJournal: ForecastJournal(directory: journalDirectory), analyticsEnabled: false, loginSwitcher: CodexLoginSwitcher(vault: EmptyLoginStore(), recovery: EmptyRecoveryStore()), isCurrentAccount: { $0.email == fixture.email }, synchronizeSavedLogin: {}, now: { fixture.time }, readProfile: {
            fixture.profileCalls += 1
            if fixture.profileShouldFail { throw CodexAppServerError.invalidResponse }
            return ActiveAccountProfile(
                identity: AccountReadResponse(account: ChatGPTAccount(type: "chatgpt", email: fixture.profileEmail ?? fixture.email, planType: "pro")),
                usage: ProfileUsageResponse(summary: ProfileSummary(lifetimeTokens: 100), dailyUsageBuckets: [ProfileDay(startDate: ProfileCalendar.key(fixture.time), tokens: 100)]))
        }) {
            fixture.calls += 1
            fixture.inFlight += 1
            fixture.maximumInFlight = max(fixture.maximumInFlight, fixture.inFlight)
            defer { fixture.inFlight -= 1 }
            try await Task.sleep(for: .milliseconds(20))
            if fixture.shouldFail { throw CodexAppServerError.invalidResponse }
            return ActiveCodexAccount(
                identity: AccountReadResponse(account: ChatGPTAccount(type: "chatgpt", email: fixture.email, planType: fixture.planType)),
                rateLimits: RateLimitsReadResponse(accountId: fixture.email, rateLimits: RateLimitSnapshot(
                    primary: fixture.omitQuotaWindow ? nil : LimitWindow(usedPercent: 42, resetsAt: Date.now.addingTimeInterval(3600).timeIntervalSince1970),
                    planType: fixture.limitPlanType
                ), rateLimitResetCredits: ResetCredits(availableCount: 2)), benefits: fixture.benefits
            )
        }
        precondition(store.accounts.first?.name == "Renamed account", "Legacy data must remain readable")
        precondition(store.accounts.first!.isEnabled, "Existing accounts default to active")
        let staleSettings = store.accounts[0]

        // The same scheduler runs without any menu or view being created.
        store.startAutomaticRefresh(interval: 0.08)
        store.startAutomaticRefresh(interval: 0.08)
        try await Task.sleep(for: .milliseconds(350))
        store.stopAutomaticRefresh()
        try await Task.sleep(for: .milliseconds(50))
        precondition(fixture.calls >= 3, "Launch and repeating refresh must run without a menu")
        precondition(fixture.maximumInFlight == 1, "Refreshes must never overlap")
        precondition(store.accounts.count == 1 && store.accounts[0].latestSnapshot?.usedPercent == 42)
        precondition(fixture.profileCalls == 1, "15-minute checks must skip profiles younger than six hours")
        let beforeUpgrade = store.accounts[0]
        fixture.benefits = AccountBenefitsUpdate(balance: balance, resets: resetDetails)
        await store.refreshActiveAccount()
        precondition(store.accounts[0].creditBalance == balance && store.accounts[0].bankedResetDetails == resetDetails)
        precondition(RunwayStore(defaults: defaults).accounts[0].creditBalance == balance, "Benefits survive relaunch")
        fixture.benefits = AccountBenefitsUpdate(failed: true)
        await store.refreshActiveAccount()
        precondition(store.accounts[0].creditBalance == balance && store.accounts[0].bankedResetDetails == resetDetails && store.accounts[0].benefitsRefreshFailed == true,
            "Supplementary failures retain balances without failing quota refresh")
        fixture.benefits = AccountBenefitsUpdate()
        let historyBeforeUpgrade = store.accounts[0].snapshots
        fixture.planType = "promax"
        await store.refreshActiveAccount()
        precondition(store.accounts[0].id == beforeUpgrade.id && store.accounts.count == 1)
        precondition(store.accounts[0].planName == "Pro Max 50×" && store.accounts[0].capacityUnits == 10)
        precondition(store.accounts[0].snapshots.last?.capacityUnits == 10)
        precondition(Array(store.accounts[0].snapshots.dropLast()) == historyBeforeUpgrade,
            "An upgrade must preserve historical capacity weights")
        precondition(RunwayStore(defaults: defaults).accounts == store.accounts, "Pro Max must persist")
        fixture.planType = nil
        fixture.limitPlanType = "promax"
        await store.refreshActiveAccount()
        precondition(store.accounts[0].planName == "Pro Max 50×", "Rate-limit plan is the identity fallback")
        fixture.planType = "pro"
        fixture.limitPlanType = "pro"
        await store.refreshActiveAccount()
        precondition(store.accounts[0].capacityUnits == 4 && store.accounts[0].snapshots.last?.capacityUnits == 4)
        fixture.time = fixture.time.addingTimeInterval(6 * 3_600)
        await store.refreshActiveAccount()
        precondition(fixture.profileCalls == 2, "Due profiles refresh on the next check, without waiting for a new six-hour timer")
        await store.refreshProfile()
        precondition(fixture.profileCalls == 3, "Manual refresh bypasses freshness")
        let profileSaved = store.accounts[0].profile
        fixture.profileShouldFail = true
        fixture.time = fixture.time.addingTimeInterval(6 * 3_600)
        await store.refreshActiveAccount()
        precondition(store.accounts[0].profile == profileSaved && store.refreshError == nil && store.profileRefreshError != nil)
        let failedCalls = fixture.profileCalls
        await store.refreshActiveAccount()
        precondition(fixture.profileCalls == failedCalls + 1, "Failed requests remain due for retry")
        fixture.profileShouldFail = false
        fixture.profileEmail = "wrong@example.com"
        await store.refreshProfile()
        precondition(store.accounts[0].profile == profileSaved, "Never save another identity's profile")
        fixture.profileEmail = nil
        await store.refreshProfile()
        let stoppedCalls = fixture.calls
        try await Task.sleep(for: .milliseconds(150))
        precondition(fixture.calls == stoppedCalls, "Stopping must invalidate the timer")

        store.update(staleSettings)
        precondition(store.accounts[0].latestSnapshot != nil, "Settings must preserve background snapshots")
        fixture.email = "second@example.com"
        await store.refreshActiveAccount()
        precondition(store.accounts.count == 2, "Switching identities must retain both accounts")
        precondition(store.activeAccountID == store.accounts[1].id)
        let saved = store.accounts
        fixture.shouldFail = true
        await store.refreshActiveAccount()
        precondition(store.refreshError != nil && !store.isRefreshing && store.activeAccountID == nil)
        precondition(store.accounts == saved, "Failed refresh must preserve saved status")
        fixture.shouldFail = false
        await store.refreshActiveAccount()
        precondition(store.refreshError == nil && store.activeAccountID == store.accounts[1].id)
        let previousQuota = store.accounts[1].latestSnapshot
        fixture.omitQuotaWindow = true
        let refreshedWithoutWindow = await store.refreshActiveAccount(forceProfile: true)
        precondition(!refreshedWithoutWindow && store.activeAccountID == store.accounts[1].id)
        precondition(store.accounts[1].latestSnapshot == previousQuota && store.profileRefreshError == nil)
        precondition(store.refreshError == CodexAppServerError.quotaWindowUnavailable.localizedDescription)
        fixture.omitQuotaWindow = false
        fixture.shouldFail = true
        let quietRefreshSucceeded = await store.refreshActiveAccount(presentFailure: false)
        precondition(!quietRefreshSucceeded && store.refreshError == nil,
            "A transient launch refresh failure must stay quiet when saved account data is available")
        fixture.shouldFail = false
        await store.refreshActiveAccount()
        let reloaded = RunwayStore(defaults: defaults)
        precondition(reloaded.accounts == store.accounts, "All account snapshots must persist")
        let beforeMove = store.accounts
        let activeBeforeMove = store.activeAccountID
        precondition(store.moveAccount(id: beforeMove[0].id, to: beforeMove[1].id))
        precondition(store.accounts == Array(beforeMove.reversed()))
        precondition(store.activeAccountID == activeBeforeMove, "Reordering must not switch the active account")
        precondition(RunwayStore(defaults: defaults).accounts == store.accounts, "Reordered accounts must persist")
        await store.refreshActiveAccount()
        precondition(store.accounts.map(\.id) == beforeMove.reversed().map(\.id), "Refresh must retain the chosen order")
        precondition(store.moveAccount(id: beforeMove[0].id, to: beforeMove[1].id))
        precondition(store.accounts.map(\.id) == beforeMove.map(\.id), "Moving upward must restore the order")
        precondition(!store.moveAccount(id: UUID(), to: beforeMove[0].id))
        precondition(!store.moveAccount(id: beforeMove[0].id, to: beforeMove[0].id))
        precondition(!store.moveAccount(id: store.accounts.first!.id, by: -1))
        precondition(!store.moveAccount(id: store.accounts.last!.id, by: 1))
        precondition(!store.moveAccount(id: UUID(), by: 1))
        let settingsOrder = store.accounts.map(\.id)
        precondition(store.moveAccount(id: settingsOrder[0], by: 1))
        precondition(store.accounts.map(\.id) == Array(settingsOrder.reversed()))
        precondition(RunwayStore(defaults: defaults).accounts == store.accounts)
        precondition(store.moveAccount(id: settingsOrder[0], by: -1))
        precondition(store.accounts.map(\.id) == settingsOrder)
        let inactiveID = store.activeAccountID!
        let preservedHistory = store.accounts.first { $0.id == inactiveID }!.snapshots
        store.setAccountEnabled(id: inactiveID, enabled: false)
        precondition(store.accounts.count == 2 && store.dashboardAccounts.count == 1)
        precondition(store.accounts.first { $0.id == inactiveID }!.snapshots == preservedHistory)
        precondition(!RunwayStore(defaults: defaults).accounts.first { $0.id == inactiveID }!.isEnabled)
        await store.refreshActiveAccount()
        precondition(!store.accounts.first { $0.id == inactiveID }!.isEnabled, "Refresh must not reactivate an account")
        store.setAccountEnabled(id: inactiveID, enabled: true)
        precondition(store.dashboardAccounts.map(\.id) == settingsOrder, "Reactivation preserves order")
        for account in store.accounts { store.setAccountEnabled(id: account.id, enabled: false) }
        precondition(store.dashboardAccounts.isEmpty && store.accounts.count == 2)
        // Background history uses enabled saved sessions on the existing timer,
        // without switching credentials or fetching their profile/Analytics.
        let bgRoot = FileManager.default.temporaryDirectory.appendingPathComponent("runway-background-\(UUID())")
        defer { try? FileManager.default.removeItem(at: bgRoot) }
        try FileManager.default.createDirectory(at: bgRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bgRoot.appendingPathComponent("auth-home"), withIntermediateDirectories: true)
        let bgDefaults = UserDefaults(suiteName: suite + ".background")!
        defer { bgDefaults.removePersistentDomain(forName: suite + ".background") }
        var reserve = CodexAccount(name: "Reserve", email: "reserve@example.com", planName: "Pro 20×", externalAccountID: "reserve-id")
        reserve.snapshots = [UsageSnapshot(capturedAt: fixture.time.addingTimeInterval(-3600), usedPercent: 10, resetAt: fixture.time.addingTimeInterval(86400))]
        var disabled = reserve; disabled = CodexAccount(name: "Disabled", email: "disabled@example.com", planName: "Pro 20×", externalAccountID: "disabled-id", isEnabled: false)
        bgDefaults.set(try JSONEncoder().encode([reserve, disabled]), forKey: "codex-runway.accounts.v1")
        let bgVault = EmptyLoginStore()
        bgVault.saved = [SavedLoginProfile(id: "reserve-login", email: reserve.email, accountID: "reserve-id", savedAt: fixture.time),
            SavedLoginProfile(id: "disabled-login", email: disabled.email, accountID: "disabled-id", savedAt: fixture.time)]
        var savedReads: [String] = []
        var savedBackground: [Bool] = []
        var syncBackground: [Bool] = []
        let bgRecovery = EmptyRecoveryStore()
        let bgStore = RunwayStore(defaults: bgDefaults,
            forecastJournal: ForecastJournal(directory: bgRoot.appendingPathComponent("Forecasts")), analyticsEnabled: false,
            loginSwitcher: CodexLoginSwitcher(home: bgRoot.appendingPathComponent("auth-home"), vault: bgVault, recovery: bgRecovery),
            readLoginConfiguration: { CodexLoginConfiguration(storage: "file") }, readSavedUsage: { id, _ in
                savedReads.append(id)
                await Task.yield()
                savedBackground.append(LoginKeychain.background)
                if fixture.denyBackground && LoginKeychain.background { throw LoginSwitchError.keychain(errSecInteractionNotAllowed) }
                if let savedFailure = fixture.savedFailure { throw savedFailure }
                return ActiveCodexAccount(identity: AccountReadResponse(account: ChatGPTAccount(type: "chatgpt", email: reserve.email, planType: "pro")),
                    rateLimits: RateLimitsReadResponse(accountId: "reserve-id", rateLimits: RateLimitSnapshot(primary: LimitWindow(usedPercent: 10, resetsAt: fixture.time.addingTimeInterval(86400).timeIntervalSince1970), planType: "pro"), rateLimitResetCredits: ResetCredits(availableCount: 0)),
                    benefits: AccountBenefitsUpdate(balance: CreditBalanceSnapshot(balance: "250", unlimited: false, fetchedAt: fixture.time)))
            }, synchronizeSavedLogin: {
                syncBackground.append(LoginKeychain.background)
                if fixture.denyBackground && LoginKeychain.background { throw LoginSwitchError.keychain(errSecInteractionNotAllowed) }
            }, now: { fixture.time }, readProfile: {
                ActiveAccountProfile(identity: AccountReadResponse(account: ChatGPTAccount(type: "chatgpt", email: "current@example.com", planType: "pro")), usage: ProfileUsageResponse(summary: ProfileSummary(), dailyUsageBuckets: []))
            }, readAccount: {
                ActiveCodexAccount(identity: AccountReadResponse(account: ChatGPTAccount(type: "chatgpt", email: "current@example.com", planType: "pro")),
                    rateLimits: RateLimitsReadResponse(accountId: "current-id", rateLimits: RateLimitSnapshot(primary: LimitWindow(usedPercent: 10, resetsAt: fixture.time.addingTimeInterval(86400).timeIntervalSince1970), planType: "pro"), rateLimitResetCredits: ResetCredits(availableCount: 0)),
                    benefits: AccountBenefitsUpdate(balance: CreditBalanceSnapshot(balance: "500", unlimited: false, fetchedAt: fixture.time)))
            })
        bgRecovery.blocked = true
        bgStore.loadSavedLoginsAtLaunch()
        precondition(bgStore.loginCheckDeferred && bgStore.loginRecoveryPending && bgRecovery.backgroundChecks == [true])
        let blockedRefresh = await bgStore.refreshActiveAccount()
        precondition(!blockedRefresh && syncBackground.isEmpty)
        bgRecovery.blocked = false
        bgStore.startAutomaticRefresh(interval: 0.08)
        try await Task.sleep(for: .milliseconds(350))
        bgStore.stopAutomaticRefresh()
        precondition(!bgStore.loginCheckDeferred && !bgStore.loginRecoveryPending && bgStore.loginStatusMessage == nil)
        precondition(bgRecovery.backgroundChecks.allSatisfy { $0 } && savedBackground == [true])
        precondition(!syncBackground.isEmpty && syncBackground.allSatisfy { $0 })
        precondition(savedReads == ["reserve-login"], "Enabled saved accounts refresh once when due; disabled/recent accounts are skipped")
        precondition(bgStore.accounts.first { $0.id == bgStore.activeAccountID }?.email == "current@example.com", "Background saved reads preserve the active identity")
        let savedReserve = bgStore.accounts.first { $0.id == reserve.id }
        fixture.savedFailure = .unauthorized
        await bgStore.refreshUsage(accountID: reserve.id)
        precondition(bgStore.savedLoginsNeedingSignIn.isEmpty && bgStore.savedUsageErrors[reserve.id] != nil)
        precondition(bgStore.savedUsageNotice(for: reserve) == "Refresh failed")
        fixture.savedFailure = .authenticationExpired
        await bgStore.refreshUsage(accountID: reserve.id)
        precondition(bgStore.savedLoginsNeedingSignIn == ["reserve-login"])
        precondition(bgStore.savedUsageNotice(for: reserve) == "Reconnect in Settings")
        fixture.time = fixture.time.addingTimeInterval(1800)
        bgStore.startAutomaticRefresh(interval: 0.08)
        try await Task.sleep(for: .milliseconds(350))
        bgStore.stopAutomaticRefresh()
        precondition(savedReads.count == 3 && bgStore.accounts.first { $0.id == reserve.id } == savedReserve)
        fixture.savedFailure = nil
        await bgStore.refreshUsage(accountID: reserve.id)
        precondition(savedReads.count == 4 && bgStore.savedLoginsNeedingSignIn.isEmpty && bgStore.savedUsageErrors[reserve.id] == nil)
        precondition(bgStore.savedUsageNotice(for: reserve) == nil)
        precondition(savedBackground == [true, false, false, false])
        let beforeDenial = bgStore.accounts.first { $0.id == reserve.id }
        fixture.time = fixture.time.addingTimeInterval(1800)
        fixture.denyBackground = true
        bgStore.startAutomaticRefresh(interval: 60)
        try await Task.sleep(for: .milliseconds(350))
        bgStore.stopAutomaticRefresh()
        precondition(bgStore.accounts.first { $0.id == reserve.id } == beforeDenial)
        precondition(bgStore.savedLoginsNeedingSignIn.isEmpty && bgStore.savedUsageErrors[reserve.id]?.contains("Keychain") == true)
        precondition(bgStore.savedUsageNotice(for: reserve) == "Keychain access needed")
        precondition(bgStore.loginStatusIsError && bgStore.activeAccountID != nil)
        await bgStore.refreshUsage(accountID: reserve.id)
        await bgStore.refreshActiveAccount()
        precondition(savedBackground.last == false && syncBackground.last == false)
        precondition(bgStore.savedUsageNotice(for: reserve) == nil)
        precondition(bgStore.savedUsageErrors[reserve.id] == nil && bgStore.loginStatusMessage == nil)
        precondition(!FileManager.default.fileExists(atPath: bgRoot.appendingPathComponent("auth-home/auth.json").path), "Background collection must not replace active credentials")
        print("Status and automatic refresh checks passed")
    }
}
