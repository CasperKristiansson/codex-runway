import Foundation
import SwiftUI
import AppKit
import OSLog

// Keep raw server messages out of the system log and the compact menu row.
private struct UsageFailure {
    enum Reason: String {
        case reconnect, keychain, unauthorized, workspace, missingWindow, noActiveAccount, other
        var title: String {
            switch self {
            case .reconnect: "Reconnect in Settings"
            case .keychain: "Keychain access needed"
            case .workspace: "Workspace unavailable"
            case .missingWindow: "Usage unavailable"
            case .noActiveAccount: "Finish signing in"
            case .unauthorized, .other: "Refresh failed"
            }
        }
    }

    let message: String
    let reason: Reason

    init(_ message: String) {
        self.message = message
        reason = .other
    }

    init(_ error: Error) {
        message = error.localizedDescription
        reason = switch error {
        case LoginSwitchError.savedSessionExpired, CodexAppServerError.authenticationExpired: .reconnect
        case LoginSwitchError.keychain: .keychain
        case CodexAppServerError.unauthorized: .unauthorized
        case CodexAppServerError.workspaceRoutingUnavailable: .workspace
        case CodexAppServerError.quotaWindowUnavailable: .missingWindow
        case CodexAppServerError.noActiveAccount: .noActiveAccount
        default: .other
        }
    }

    func log(saved: Bool) {
        let trigger = LoginKeychain.background ? "background" : "manual"
        let source = saved ? "saved" : "active"
        Logger.runwayRefresh.error("\(trigger, privacy: .public) \(source, privacy: .public) usage refresh failed (\(reason.rawValue, privacy: .public))")
    }
}

@MainActor
final class RunwayStore: ObservableObject {
    @Published private(set) var accounts: [CodexAccount] = []
    @Published private(set) var activeAccountID: UUID?
    @Published private(set) var analyticsByAccount: [UUID: AnalyticsArchive] = [:]
    @Published private(set) var isRefreshingAnalytics = false
    @Published var analyticsRefreshError: String?
    @Published var isRefreshing = false
    @Published var refreshError: String?
    @Published var profileRefreshError: String?
    @Published private(set) var isRefreshingProfile = false

    @Published private(set) var savedLogins: [SavedLoginProfile] = []
    @Published private(set) var savedLoginsNeedingSignIn: Set<String> = []
    @Published private(set) var isManagingLogin = false
    @Published private(set) var refreshingSavedAccountID: UUID?
    @Published private var savedUsageFailures: [UUID: UsageFailure] = [:]
    var savedUsageErrors: [UUID: String] { savedUsageFailures.mapValues(\.message) }

    func savedUsageNotice(for account: CodexAccount) -> String? {
        guard refreshingSavedAccountID != account.id, let login = savedLogin(for: account) else { return nil }
        if savedLoginsNeedingSignIn.contains(login.id) { return UsageFailure.Reason.reconnect.title }
        return savedUsageFailures[account.id]?.reason.title
    }
    @Published private(set) var loginStatusMessage: String?
    @Published private(set) var loginStatusIsError = false
    private(set) var loginActionHelp: String?
    @Published private(set) var loginRecoveryPending = false
    @Published private(set) var loginCheckDeferred = false
    private var savedLoginSyncWarning: String?
    @Published private(set) var loginCanCancel = false
    private var loginTask: Task<Void, Never>?
    private let closeDesktop: @MainActor () async throws -> Bool
    private let openDesktop: @MainActor () async throws -> Void
    private let desktopIsOpen: @MainActor () -> Bool
    private let synchronizeSavedLogin: @MainActor () throws -> Void
    private let signIn: @MainActor (CodexLoginConfiguration) async throws -> Data
    private let loginSwitcher: CodexLoginSwitcher
    private let readLoginConfiguration: @MainActor () async throws -> CodexLoginConfiguration
    private let readSavedUsage: @MainActor (String, CodexLoginConfiguration) async throws -> ActiveCodexAccount
    private let isCurrentAccount: @MainActor (CodexAccount) throws -> Bool
    private let readSavedProfile: @MainActor (String, CodexLoginConfiguration) async throws -> ActiveAccountProfile
    private let readSavedAnalytics: @MainActor (String, CodexLoginConfiguration, Bool, [AnalyticsThreadSummary], Date) async throws -> AnalyticsUpdate
    private let readAnalyticsThreads: @MainActor (Date) async throws -> [AnalyticsThreadSummary]
    private let verifyLogin: @MainActor () async throws -> AccountReadResponse

    let displayPreferences: RunwayDisplayPreferences
    private let defaultsKey = "codex-runway.accounts.v1"
    var dashboardAccounts: [CodexAccount] { accounts.filter(\.isEnabled) }

    /// Historical coverage is independent of dashboard eligibility and saved
    /// credentials. Deactivation and forgetting a login retain these records.
    func historyAccounts(accountID: UUID? = nil) -> [CodexAccount] {
        guard let accountID else { return accounts }
        return accounts.filter { $0.id == accountID }
    }
    private var refreshTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private let defaults: UserDefaults
    private let forecastJournal: ForecastJournal
    private var backgroundRefreshing = false
    private let analyticsArchiveStore: AnalyticsArchiveStore
    private let analyticsClient: AnalyticsClient
    private let analyticsEnabled: Bool
    private(set) var forecastRecordingError: String?
    private let readReserveUsage: @MainActor () async throws -> ActiveCodexAccount
    private let readAccount: @MainActor () async throws -> ActiveCodexAccount
    private let readProfile: @MainActor () async throws -> ActiveAccountProfile
    private let now: () -> Date

    init(defaults: UserDefaults = .standard,
         forecastJournal: ForecastJournal = ForecastJournal(),
         analyticsArchiveStore: AnalyticsArchiveStore = AnalyticsArchiveStore(),
         analyticsClient: AnalyticsClient = AnalyticsClient(),
         analyticsEnabled: Bool = true,
         loginSwitcher: CodexLoginSwitcher = CodexLoginSwitcher(),
         readLoginConfiguration: @escaping @MainActor () async throws -> CodexLoginConfiguration = {
             try await CodexAppServerClient().readLoginConfiguration()
         },
         verifyLogin: @escaping @MainActor () async throws -> AccountReadResponse = {
             try await CodexAppServerClient().verifyLogin()
         },
         readSavedUsage: (@MainActor (String, CodexLoginConfiguration) async throws -> ActiveCodexAccount)? = nil,
         isCurrentAccount: (@MainActor (CodexAccount) throws -> Bool)? = nil,
         readSavedProfile: (@MainActor (String, CodexLoginConfiguration) async throws -> ActiveAccountProfile)? = nil,
         readSavedAnalytics: (@MainActor (String, CodexLoginConfiguration, Bool, [AnalyticsThreadSummary], Date) async throws -> AnalyticsUpdate)? = nil,
         readAnalyticsThreads: @escaping @MainActor (Date) async throws -> [AnalyticsThreadSummary] = {
             try await CodexAppServerClient().readAnalyticsThreads(since: $0)
         },
         synchronizeSavedLogin: (@MainActor () throws -> Void)? = nil,
         closeDesktop: @escaping @MainActor () async throws -> Bool = { try await CodexDesktopLifecycle().close() },
         openDesktop: @escaping @MainActor () async throws -> Void = { try await CodexDesktopLifecycle().open() },
         desktopIsOpen: @escaping @MainActor () -> Bool = { NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.openai.codex" } },
         signIn: @escaping @MainActor (CodexLoginConfiguration) async throws -> Data = { try await CodexAccountOnboarding().add(configuration: $0) },
         readReserveUsage: @escaping @MainActor () async throws -> ActiveCodexAccount = { try await CodexAppServerClient().readReserveUsage() },
         now: @escaping () -> Date = { .now },
         readProfile: @escaping @MainActor () async throws -> ActiveAccountProfile = {
             try await CodexAppServerClient().readActiveProfile()
         }, readAccount: @escaping @MainActor () async throws -> ActiveCodexAccount = {
        try await CodexAppServerClient().readActiveAccount()
    }) {
        self.defaults = defaults
        self.displayPreferences = RunwayDisplayPreferences(defaults: defaults)
        self.loginSwitcher = loginSwitcher
        self.readLoginConfiguration = readLoginConfiguration
        self.verifyLogin = verifyLogin
        self.readSavedUsage = readSavedUsage ?? { try await loginSwitcher.readSavedUsage(id: $0, configuration: $1) }
        self.isCurrentAccount = isCurrentAccount ?? { try loginSwitcher.isCurrentAccount(email: $0.email, accountID: $0.externalAccountID) }
        self.readSavedProfile = readSavedProfile ?? { try await loginSwitcher.readSavedProfile(id: $0, configuration: $1) }
        self.readAnalyticsThreads = readAnalyticsThreads
        self.readSavedAnalytics = readSavedAnalytics ?? { id, configuration, initial, threads, now in
            try await loginSwitcher.withSavedLogin(id: id, configuration: configuration) { home, configuration, profile in
                // Let Codex validate and refresh this saved session before using
                // its access token with the first-party Analytics endpoints.
                let response = try await CodexAppServerClient().readActiveAccount(home: home, configuration: configuration)
                guard response.identity.account?.type == "chatgpt",
                      response.identity.account?.email?.lowercased() == profile.email,
                      response.rateLimits.accountId == nil || response.rateLimits.accountId == profile.accountID else {
                    throw CodexAppServerError.invalidResponse
                }
                return try await analyticsClient.fetch(accountID: profile.accountID, initial: initial,
                    threads: threads, now: now, authFile: home.appendingPathComponent("auth.json"))
            }
        }
        self.closeDesktop = closeDesktop
        self.openDesktop = openDesktop
        self.desktopIsOpen = desktopIsOpen
        self.signIn = signIn
        self.synchronizeSavedLogin = synchronizeSavedLogin ?? { try loginSwitcher.syncCurrentIfSaved() }
        self.forecastJournal = forecastJournal
        self.analyticsArchiveStore = analyticsArchiveStore
        self.analyticsClient = analyticsClient
        self.analyticsEnabled = analyticsEnabled
        self.readReserveUsage = readReserveUsage
        self.readAccount = readAccount
        self.readProfile = readProfile
        self.now = now
        load()
        for account in accounts {
            if let archive = try? analyticsArchiveStore.load(accountID: account.id),
               archive.accountID == account.externalAccountID {
                analyticsByAccount[account.id] = archive
            }
        }
    }

    var reserve: WeeklyReserve { WeeklyReserve(defaults: defaults) }
    var onReserveReached: ((CodexAccount, WeeklyReserve.Notice) -> Void)?
    @Published private(set) var checkingReserve = false
    @Published private(set) var reserveReading: (key: String, reading: WeeklyReserve.Reading)?
    private var reserveTimer: Timer?

    func setReserve(_ enabled: Bool, for account: CodexAccount) {
        guard !isManagingLogin, !checkingReserve else { return }
        reserve.setEnabled(enabled, for: account)
        objectWillChange.send()
        if enabled, account.id == activeAccountID {
            Task { [weak self] in await self?.checkReserve(force: true) }
        }
    }

    /// The dashboard keeps its original cadence. Near the threshold, check only
    /// the current account and only when no other operation owns its login.
    func checkReserve(force: Bool = false) async {
        guard !loginActionsDisabled, !loginRecoveryPending, !backgroundRefreshing,
              let account = accounts.first(where: { $0.id == activeAccountID }),
              let key = WeeklyReserve.key(account), reserve.enabled(account),
              reserve.notice(account).map({ $0.reading.reset <= now() }) ?? true else { return }
        if !force {
            guard let recent = reserveReading, recent.key == key,
                  recent.reading.remaining <= Double(WeeklyReserve.frequentCheckThreshold),
                  now().timeIntervalSince(recent.reading.checked) >= WeeklyReserve.frequentCheckInterval else { return }
        }
        guard (try? isCurrentAccount(account)) == true else { return }
        checkingReserve = true
        defer { checkingReserve = false }
        let started = now()
        do {
            let response = try await LoginKeychain.$background.withValue(true) { try await readReserveUsage() }
            if await evaluateReserve(response, for: account, started: started),
               let index = accounts.firstIndex(where: { $0.id == account.id }),
               response.rateLimits.rateLimits.primary?.windowDurationMins == 10080 {
                // Keep the dashboard consistent with a weekly primary that just
                // triggered. This lightweight read did not refresh benefits.
                var update = response
                update.benefits.failed = accounts[index].benefitsRefreshFailed ?? false
                _ = appendUsage(update, index: index)
            }
        } catch {
            Logger.runwayRefresh.notice("Weekly reserve check unavailable")
        }
    }

    @discardableResult
    private func evaluateReserve(_ response: ActiveCodexAccount, for account: CodexAccount, started: Date) async -> Bool {
        guard !Task.isCancelled, !loginRecoveryPending, activeAccountID == account.id,
              let key = WeeklyReserve.key(account),
              accounts.contains(where: { $0.id == account.id && WeeklyReserve.key($0) == key }),
              let reading = reserve.reading(response, for: account, started: started, now: now()),
              (try? isCurrentAccount(account)) == true else { return false }
        if reserveReading?.key != key {
            Logger.runwayRefresh.notice("Weekly reserve verified for active account")
        }
        reserveReading = (key, reading)
        // A dashboard refresh counts too. Schedule from the completed read so
        // request latency doesn't make the next five-minute tick arrive early.
        reserveTimer?.fireDate = reading.checked.addingTimeInterval(WeeklyReserve.frequentCheckInterval)
        guard var notice = reserve.claim(reading, for: account) else { return false }
        do {
            notice.outcome = try await closeDesktop() ? .quit : .alreadyClosed
        } catch {
            // A declined or timed-out normal quit is never escalated or repeated.
            notice.outcome = .unconfirmed
        }
        reserve.record(notice, for: account)
        objectWillChange.send()
        onReserveReached?(account, notice)
        return true
    }

    var loginActionsDisabled: Bool {
        checkingReserve || isManagingLogin || isRefreshing || isRefreshingProfile || isRefreshingAnalytics || refreshingSavedAccountID != nil
    }

    func loadSavedLoginsAtLaunch() {
        LoginKeychain.$background.withValue(true) { reloadSavedLogins() }
    }

    func reloadSavedLogins() {
        do {
            let profiles = try loginSwitcher.profiles()
            loginRecoveryPending = try loginSwitcher.hasPendingRecovery()
            savedLogins = profiles
            if loginCheckDeferred { loginStatusMessage = nil; loginStatusIsError = false }
            loginCheckDeferred = false
            if loginRecoveryPending { setLoginMessage("An interrupted switch needs recovery. Select Recover Switch before switching or refreshing.", isError: true) }
        } catch LoginSwitchError.keychain {
            // Until the recovery journal can be checked, keep the same safety
            // interlock as a pending switch, but never close Codex to retry.
            loginRecoveryPending = true
            loginCheckDeferred = true
            setLoginMessage("Keychain unavailable. Reload saved logins to retry.", isError: true)
        } catch {
            loginCheckDeferred = false
            loginRecoveryPending = true
            setLoginMessage(error.localizedDescription, isError: true)
        }
    }

    func saveCurrentLogin() async {
        await performLoginOperation {
            self.setLoginMessage("Saving current login…")
            let configuration = try await self.readLoginConfiguration()
            let profile = try self.loginSwitcher.saveCurrent(configuration: configuration)
            self.clearSavedLoginFailure(profile)
            self.reloadSavedLogins()
            self.setLoginMessage("Saved login for \(profile.email).")
        }
    }

    func addLogin(for account: CodexAccount? = nil) async {
        await connectLogin(account: account, replacing: nil)
    }

    func reconnectLogin(_ login: SavedLoginProfile) async {
        await connectLogin(account: accounts.first { savedLogin(for: $0)?.id == login.id }, replacing: login)
    }

    private func connectLogin(account: CodexAccount?, replacing login: SavedLoginProfile?) async {
        var refreshID: UUID?
        await performLoginOperation {
            guard !self.loginRecoveryPending else { throw LoginSwitchError.recoveryRequired }
            if let login, !self.savedLogins.contains(login) { throw LoginSwitchError.reconnectChanged }
            let configuration = try await self.readLoginConfiguration()
            try configuration.validate()
            let profile: SavedLoginProfile
            if let login, try self.loginSwitcher.isCurrent(login) {
                // Never replace a live Codex session with an isolated browser login.
                self.setLoginMessage("Checking the current Codex login…")
                let started = self.now()
                let usage: ActiveCodexAccount
                do { usage = try await self.readAccount() }
                catch CodexAppServerError.authenticationExpired {
                    self.savedLoginsNeedingSignIn.insert(login.id)
                    throw LoginSwitchError.reconnectCurrent
                }
                catch CodexAppServerError.unauthorized { throw LoginSwitchError.reconnectCurrent }
                guard self.matches(usage, login: login) else { throw LoginSwitchError.reconnectMismatch }
                try Task.checkCancellation()
                profile = try self.loginSwitcher.saveCurrent(configuration: configuration, replacing: login)
                self.selectLoginProfile(profile)
                if let current = self.accounts.first(where: { $0.id == self.activeAccountID }) {
                    await self.evaluateReserve(usage, for: current, started: started)
                }
                self.refreshError = nil
                if let index = self.accounts.firstIndex(where: { $0.id == self.activeAccountID }),
                   !self.appendUsage(usage, index: index) {
                    self.refreshError = CodexAppServerError.quotaWindowUnavailable.localizedDescription
                }
            } else {
                self.loginCanCancel = true
                let email = login?.email ?? account?.email
                self.setLoginMessage(email.map { "Sign in as \($0) in your browser." } ?? "Complete sign-in in your browser.")
                let data = try await self.signIn(configuration)
                try Task.checkCancellation()
                self.loginCanCancel = false
                if let account, login == nil {
                    let candidate = try CodexLoginCache(data).profile(home: self.loginSwitcher.authFile.home)
                    guard self.matches(account, login: candidate) else { throw LoginSwitchError.reconnectMismatch }
                    guard !self.savedLogins.contains(where: { $0.id == candidate.id }) else {
                        throw LoginSwitchError.reconnectChanged
                    }
                }
                profile = try self.loginSwitcher.importLogin(data, configuration: configuration, replacing: login)
                refreshID = account?.id
            }
            self.clearSavedLoginFailure(profile)
            self.reloadSavedLogins()
            guard !self.loginRecoveryPending else { return }
            self.setLoginMessage(login == nil ? "Added \(profile.email)." : "Reconnected \(profile.email).")
        }
        if let refreshID { await refreshUsage(accountID: refreshID) }
    }

    func switchLogin(id: String, openCodex: Bool = true) async {
        await performLoginOperation {
            self.setLoginMessage("Checking saved login…")
            let configuration = try await self.readLoginConfiguration()
            if try self.loginSwitcher.preflight(id: id, configuration: configuration) {
                try self.loginSwitcher.syncCurrentIfSaved()
                self.reloadSavedLogins()
                if let profile = self.savedLogins.first(where: { $0.id == id }) { self.selectLoginProfile(profile) }
                self.setLoginMessage("This account is already selected.")
                if openCodex, !self.desktopIsOpen() {
                    try self.loginSwitcher.requireClosed()
                    do { try await self.openDesktop() }
                    catch { self.setLoginMessage("This account is already selected. Open Codex manually; Runway could not launch it.", isError: true) }
                }
                return
            }
            let started = self.now()
            self.setLoginMessage("Checking saved session…")
            let usage = try await self.checkSavedSession(id) {
                try await self.readSavedUsage(id, configuration)
            }
            try Task.checkCancellation()
            var reached = false
            try await self.withDesktopClosed(reopen: openCodex, suppressLaunch: { reached }) {
                let profile = try await self.loginSwitcher.activate(id: id, configuration: configuration,
                    verify: self.verifyLogin, progress: { self.setLoginMessage($0) })
                if self.matches(usage, login: profile) {
                    let index = self.resolveOrCreateAccount(for: usage)
                    self.activeAccountID = self.accounts[index].id
                    reached = await self.evaluateReserve(usage, for: self.accounts[index], started: started)
                    self.refreshError = nil
                    guard let currentIndex = self.accounts.firstIndex(where: { $0.id == self.activeAccountID }) else { return }
                    if !self.appendUsage(usage, index: currentIndex) {
                        self.savedUsageFailures[self.accounts[currentIndex].id] = UsageFailure(CodexAppServerError.quotaWindowUnavailable)
                    }
                } else {
                    self.selectLoginProfile(profile)
                }
                self.setLoginMessage("Selected \(profile.email).")
            }
        }
    }

    func recoverLogin() async {
        if loginCheckDeferred {
            if !loginActionsDisabled { reloadSavedLogins() }
            return
        }
        await performLoginOperation {
            self.setLoginMessage("Checking interrupted switch…")
            let configuration = try await self.readLoginConfiguration()
            try await self.withDesktopClosed(reopen: true) {
                self.setLoginMessage("Recovering interrupted switch…")
                let profile = try await self.loginSwitcher.recover(configuration: configuration, verify: self.verifyLogin)
                if let profile { self.selectLoginProfile(profile) }
                self.setLoginMessage(profile.map { "Interrupted switch resolved. Selected \($0.email)." } ?? "Interrupted switch resolved.")
            }
        }
    }

    private func selectLoginProfile(_ profile: SavedLoginProfile) {
        activeAccountID = accounts.first { matches($0, login: profile) }?.id
    }

    /// A declined/cancelled quit never enters the credential transaction. Once
    /// replacement starts, finish verification or rollback before allowing cancellation.
    private func withDesktopClosed(reopen: Bool, suppressLaunch: () -> Bool = { false }, action: () async throws -> Void) async throws {
        loginCanCancel = true
        setLoginMessage("Closing Codex…")
        let wasOpen = try await closeDesktop()
        loginCanCancel = false
        do {
            try Task.checkCancellation()
            try loginSwitcher.requireClosed()
            try await action()
        } catch {
            reloadSavedLogins()
            if wasOpen, !loginRecoveryPending {
                // An unchanged/rolled-back login can reopen. Never launch an unresolved transaction.
                do { try loginSwitcher.requireClosed(); try await openDesktop() }
                catch { setLoginMessage("Codex could not be reopened. Open it manually.", isError: true) }
            }
            throw error
        }
        reloadSavedLogins()
        if reopen && !suppressLaunch() {
            guard !loginRecoveryPending else { throw LoginSwitchError.recoveryRequired }
            try loginSwitcher.requireClosed()
            let completedMessage = loginStatusMessage ?? "Account selected."
            setLoginMessage("Opening Codex…")
            do {
                try await openDesktop()
                setLoginMessage(completedMessage + " Codex opened.")
            } catch {
                setLoginMessage(completedMessage + " Open Codex manually; Runway could not launch it.", isError: true)
            }
        }
    }

    func cancelLoginOperation() {
        guard loginCanCancel else { return }
        loginTask?.cancel()
    }

    func forgetLogin(id: String) {
        guard !loginActionsDisabled, !loginRecoveryPending else { return }
        do {
            try loginSwitcher.forget(id: id)
            savedLoginsNeedingSignIn.remove(id)
            reloadSavedLogins()
            setLoginMessage("Saved login removed.")
        } catch { setLoginMessage(error.localizedDescription, isError: true) }
    }

    private func performLoginOperation(_ action: @escaping @MainActor () async throws -> Void) async {
        guard !loginActionsDisabled else {
            setLoginMessage(LoginSwitchError.refreshRunning.localizedDescription, isError: true)
            return
        }
        isManagingLogin = true
        loginStatusMessage = nil
        loginStatusIsError = false
        loginActionHelp = nil
        defer { isManagingLogin = false; loginCanCancel = false; loginTask = nil }
        let task = Task { @MainActor in
            do { try await action() }
            catch is CancellationError { self.setLoginMessage("Cancelled.") }
            catch {
                var actionHelp: String?
                if let failure = error as? LoginSwitchError {
                    switch failure {
                    case .recoveryRequired, .credentialsChanged, .currentVerificationFailed: self.activeAccountID = nil
                    case .savedSessionExpired: actionHelp = failure.localizedDescription
                    default: break
                    }
                }
                self.setLoginMessage(error.localizedDescription, isError: true, actionHelp: actionHelp)
            }
            // Keep refreshes blocked if a journal remains or Keychain is unavailable.
            do { self.loginRecoveryPending = try self.loginSwitcher.hasPendingRecovery() }
            catch { self.loginRecoveryPending = true }
        }
        loginTask = task
        await task.value
    }

    private func setLoginMessage(_ message: String, isError: Bool = false, actionHelp: String? = nil) {
        loginActionHelp = actionHelp
        loginStatusMessage = message
        loginStatusIsError = isError
    }

    private func checkSavedSession<T>(_ id: String, read: () async throws -> T) async throws -> T {
        do {
            let result = try await read()
            if savedLoginsNeedingSignIn.contains(id), let login = savedLogins.first(where: { $0.id == id }) {
                clearSavedLoginFailure(login)
            }
            return result
        } catch CodexAppServerError.authenticationExpired {
            savedLoginsNeedingSignIn.insert(id)
            throw LoginSwitchError.savedSessionExpired
        }
    }

    private func clearSavedLoginFailure(_ login: SavedLoginProfile) {
        savedLoginsNeedingSignIn.remove(login.id)
        for account in accounts where matches(account, login: login) {
            if savedUsageFailures[account.id]?.reason == .reconnect {
                savedUsageFailures[account.id] = nil
            }
        }
    }

    func startAutomaticRefresh(interval: TimeInterval = 15 * 60) {
        guard refreshTimer == nil else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refreshBackgroundAccounts() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
        let reserveTimer = Timer(timeInterval: WeeklyReserve.frequentCheckInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.checkReserve() }
        }
        RunLoop.main.add(reserveTimer, forMode: .common)
        self.reserveTimer = reserveTimer
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refreshBackgroundAccounts() }
        }
        Task { [weak self] in
            guard let self else { return }
            let hasSavedAccounts = !self.accounts.isEmpty
            let succeeded = await self.refreshBackgroundAccounts(presentFailure: !hasSavedAccounts)
            if !succeeded {
                try? await Task.sleep(for: .seconds(10))
                _ = await self.refreshBackgroundAccounts(presentFailure: !hasSavedAccounts)
            }
        }
    }

    @discardableResult
    private func refreshBackgroundAccounts(presentFailure: Bool = true) async -> Bool {
        await LoginKeychain.$background.withValue(true) {
            await collectBackgroundAccounts(presentFailure: presentFailure)
        }
    }

    private func collectBackgroundAccounts(presentFailure: Bool) async -> Bool {
        guard !backgroundRefreshing, !loginActionsDisabled else { return false }
        if loginCheckDeferred { reloadSavedLogins() }
        guard !loginRecoveryPending else { return false }
        backgroundRefreshing = true
        defer { backgroundRefreshing = false }
        let succeeded = await refreshActiveAccount(presentFailure: presentFailure, collectAnalytics: false)
        // Reuse the same cadence and isolated saved-session path. Disabled
        // accounts are never polled, and Codex's selected login is untouched.
        for account in dashboardAccounts where account.id != activeAccountID {
            guard refreshTimer != nil, !Task.isCancelled else { break }
            guard let candidate = accounts.first(where: { $0.id == account.id }), candidate.isEnabled else { continue }
            // A confirmed revocation cannot be fixed by the timer. Manual
            // refresh and a new sign-in can still clear this state.
            if let login = savedLogin(for: candidate), savedLoginsNeedingSignIn.contains(login.id) { continue }
            if now().timeIntervalSince(candidate.latestSnapshot?.capturedAt ?? .distantPast) >= 15 * 60,
               canRefreshUsage(for: candidate) { await refreshUsage(accountID: candidate.id) }
        }
        if succeeded, analyticsEnabled, let id = activeAccountID,
           let externalID = accounts.first(where: { $0.id == id })?.externalAccountID {
            await refreshAnalytics(accountID: id, externalAccountID: externalID)
        }
        return succeeded
    }

    func stopAutomaticRefresh() {
        reserveTimer?.invalidate()
        reserveTimer = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    func addAccount() {
        let account = CodexAccount(name: "Account \(accounts.count + 1)", planName: "Custom")
        accounts.append(account)
        save()
    }

    func setAccountEnabled(id: UUID, enabled: Bool) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].isEnabled = enabled
        save()
    }

    func removeAccount(id: UUID) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        removeAccounts(at: IndexSet(integer: index))
    }

    func removeAccounts(at offsets: IndexSet) {
        let removed = offsets.compactMap { accounts.indices.contains($0) ? accounts[$0].id : nil }
        accounts.remove(atOffsets: offsets)
        if let activeAccountID, removed.contains(activeAccountID) { self.activeAccountID = nil }
        for id in removed {
            analyticsByAccount.removeValue(forKey: id)
            do { try analyticsArchiveStore.remove(accountID: id) }
            catch { NSLog("Codex Runway analytics removal failed: %@", error.localizedDescription) }
        }
        save()
    }

    func update(_ account: CodexAccount) {
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        // Settings may hold an older copy while a background refresh completes.
        accounts[index].name = account.name
        accounts[index].email = account.email
        accounts[index].planName = account.planName
        save()
    }

    @discardableResult
    func moveAccount(id: UUID, by offset: Int) -> Bool {
        guard offset == -1 || offset == 1,
              let index = accounts.firstIndex(where: { $0.id == id }),
              accounts.indices.contains(index + offset) else { return false }
        return moveAccount(id: id, to: accounts[index + offset].id)
    }

    @discardableResult
    func moveAccount(id: UUID, to targetID: UUID) -> Bool {
        guard id != targetID,
              let source = accounts.firstIndex(where: { $0.id == id }),
              let destination = accounts.firstIndex(where: { $0.id == targetID }) else { return false }
        let account = accounts.remove(at: source)
        accounts.insert(account, at: destination)
        save()
        return true
    }

    /// Refreshes whichever account is currently signed in to Codex. Accounts are
    /// discovered by stable account ID and email, never by their plan tier.
    @discardableResult
    func refreshActiveAccount(forceProfile: Bool = false, presentFailure: Bool = true, collectAnalytics: Bool = true) async -> Bool {
        guard !loginActionsDisabled, !loginRecoveryPending else { return false }
        isRefreshing = true
        refreshError = nil
        defer { isRefreshing = false }

        do {
            let started = now()
            let response = try await readAccount()
            guard response.identity.account?.type == "chatgpt", normalizedEmail(response.identity.account?.email) != nil else {
                throw CodexAppServerError.invalidResponse
            }
            let index = resolveOrCreateAccount(for: response)
            let account = accounts[index]
            let accountID = account.id
            activeAccountID = accountID
            await evaluateReserve(response, for: account, started: started)
            guard let currentIndex = accounts.firstIndex(where: { $0.id == accountID }) else { return false }
            let refreshed = appendUsage(response, index: currentIndex)
            if !refreshed && presentFailure { refreshError = CodexAppServerError.quotaWindowUnavailable.localizedDescription }
            if let login = savedLogin(for: account), savedLoginsNeedingSignIn.contains(login.id) {
                clearSavedLoginFailure(login)
            }
            await refreshProfileIfNeeded(accountID: accountID, force: forceProfile)
            if collectAnalytics, analyticsEnabled,
               let externalAccountID = accounts.first(where: { $0.id == accountID })?.externalAccountID {
                Task {
                    await LoginKeychain.$background.withValue(true) {
                        await self.refreshAnalytics(accountID: accountID, externalAccountID: externalAccountID)
                    }
                }
            }
            do {
                try synchronizeSavedLogin()
                if let savedLoginSyncWarning, loginStatusMessage == savedLoginSyncWarning {
                    loginStatusMessage = nil
                    loginStatusIsError = false
                }
                savedLoginSyncWarning = nil
            } catch {
                let warning = "Usage refreshed, but the saved login could not be updated. \(error.localizedDescription)"
                savedLoginSyncWarning = warning
                setLoginMessage(warning, isError: true)
            }
            return refreshed
        } catch {
            UsageFailure(error).log(saved: false)
            if case CodexAppServerError.authenticationExpired = error,
               let current = savedLogins.first(where: { (try? loginSwitcher.isCurrent($0)) == true }) {
                savedLoginsNeedingSignIn.insert(current.id)
            }
            activeAccountID = nil
            if presentFailure { refreshError = error.localizedDescription }
            return false
        }
    }

    func savedLogin(for account: CodexAccount) -> SavedLoginProfile? {
        let matches = savedLogins.filter { matches(account, login: $0) }
        return matches.count == 1 ? matches.first : nil
    }

    private func matches(_ account: CodexAccount, login: SavedLoginProfile) -> Bool {
        normalizedEmail(account.email) == login.email
            && (account.externalAccountID == nil || account.externalAccountID == login.accountID)
    }

    private func matches(_ response: ActiveCodexAccount, login: SavedLoginProfile) -> Bool {
        response.identity.account?.type == "chatgpt"
            && normalizedEmail(response.identity.account?.email) == login.email
            && (response.rateLimits.accountId == nil || response.rateLimits.accountId == login.accountID)
    }

    func canRefreshUsage(for account: CodexAccount) -> Bool {
        !loginActionsDisabled && !loginRecoveryPending && savedLogin(for: account) != nil
    }

    /// Manual refresh of an inactive identity updates its history without marking
    /// that identity active, requesting insights, or touching the desktop login.
    func refreshUsage(accountID: UUID) async {
        guard !loginActionsDisabled, !loginRecoveryPending,
              let account = accounts.first(where: { $0.id == accountID }) else { return }
        savedUsageFailures[accountID] = nil
        guard let login = savedLogin(for: account) else {
            savedUsageFailures[accountID] = UsageFailure("Save this account’s login in Settings to refresh its usage.")
            return
        }
        do {
            if try loginSwitcher.isCurrent(login) {
                let succeeded = await refreshActiveAccount()
                if !succeeded { savedUsageFailures[accountID] = UsageFailure(refreshError ?? "Usage could not be refreshed.") }
                return
            }
            refreshingSavedAccountID = accountID
            defer { refreshingSavedAccountID = nil }
            let configuration = try await readLoginConfiguration()
            let response = try await checkSavedSession(login.id) { try await readSavedUsage(login.id, configuration) }
            guard matches(response, login: login),
                  let index = accounts.firstIndex(where: { $0.id == accountID }),
                  matches(accounts[index], login: login) else {
                throw CodexAppServerError.invalidResponse
            }
            guard appendUsage(response, index: index) else { throw CodexAppServerError.quotaWindowUnavailable }
            reloadSavedLogins()
        } catch LoginSwitchError.alreadyCurrentLogin {
            // The identity became active between preflight and isolated setup.
            refreshingSavedAccountID = nil
            let succeeded = await refreshActiveAccount()
            if !succeeded { savedUsageFailures[accountID] = UsageFailure(refreshError ?? "Usage could not be refreshed.") }
        } catch {
            let failure = UsageFailure(error)
            failure.log(saved: true)
            savedUsageFailures[accountID] = failure
        }
    }

    private func appendUsage(_ response: ActiveCodexAccount, index: Int) -> Bool {
        let planName = Self.displayPlanName(
            response.identity.account?.planType ?? response.rateLimits.rateLimits.planType
        )
        if let backendID = response.rateLimits.accountId, !backendID.isEmpty {
            for otherIndex in accounts.indices where otherIndex != index && accounts[otherIndex].externalAccountID == backendID {
                accounts[otherIndex].externalAccountID = nil
            }
            accounts[index].externalAccountID = backendID
        }
        if let email = response.identity.account?.email, !email.isEmpty {
            accounts[index].email = email
        }
        accounts[index].planName = planName
        if let balance = response.benefits.balance { accounts[index].creditBalance = balance }
        if let resets = response.benefits.resets { accounts[index].bankedResetDetails = resets }
        accounts[index].benefitsRefreshFailed = response.benefits.failed
        guard let primary = response.rateLimits.rateLimits.primary, let reset = primary.resetsAt else {
            save()
            return false
        }
        savedUsageFailures[accounts[index].id] = nil
        var snapshot = UsageSnapshot(
            capturedAt: now(),
            usedPercent: primary.usedPercent,
            resetAt: Date(timeIntervalSince1970: reset),
            bankedResetCount: response.rateLimits.rateLimitResetCredits?.availableCount ?? 0
        )
        snapshot.capacityUnits = accounts[index].capacityUnits
        snapshot.windowDurationMins = primary.windowDurationMins
        snapshot.secondaryUsedPercent = response.rateLimits.rateLimits.secondary?.usedPercent
        snapshot.secondaryResetAt = response.rateLimits.rateLimits.secondary?.resetsAt.map { Date(timeIntervalSince1970: $0) }
        accounts[index].snapshots.append(snapshot)
        for accountIndex in accounts.indices {
            accounts[accountIndex].snapshots = CapacityForecast.retainedSnapshots(accounts[accountIndex].snapshots, now: snapshot.capturedAt)
            let cutoff = ProfileCalendar.key(HistoryRetention.cutoff(now: now()))
            accounts[accountIndex].profile?.dailyUsageBuckets.removeAll { $0.startDate < cutoff }
        }
        save()
        do {
            try forecastJournal.record(accounts: accounts, now: snapshot.capturedAt, analytics: analyticsByAccount)
            forecastRecordingError = nil
        } catch {
            // A diagnostic write failure must not discard a successful quota
            // refresh or change the displayed forecast.
            forecastRecordingError = error.localizedDescription
            NSLog("Codex Runway forecast recording failed: %@", error.localizedDescription)
        }
        return true
    }

    /// A nil selection means every enabled account, matching both account pickers.
    func refreshAnalytics(accountID: UUID? = nil) async {
        guard !loginActionsDisabled, !loginRecoveryPending else { return }
        isRefreshingAnalytics = true
        analyticsRefreshError = nil
        defer { isRefreshingAnalytics = false }
        reloadSavedLogins()
        guard !loginRecoveryPending else { analyticsRefreshError = LoginSwitchError.recoveryRequired.localizedDescription; return }
        let targets = refreshTargets(accountID: accountID)
        guard !targets.isEmpty else { analyticsRefreshError = "No accounts selected for sync."; return }
        var errors: [String] = []
        for account in targets {
            do {
                try Task.checkCancellation()
                let warnings = try await collectAnalytics(account: account, forceChats: true, useSavedLogin: true)
                errors.append(contentsOf: warnings.map { "\(account.displayEmail): \($0)" })
            } catch {
                errors.append("\(account.displayEmail): \(error.localizedDescription)")
                if error is CancellationError { break }
            }
        }
        analyticsRefreshError = errors.isEmpty ? nil : errors.joined(separator: " · ")
        reloadSavedLogins()
    }

    private func refreshAnalytics(accountID: UUID, externalAccountID: String, forceChats: Bool = false) async {
        guard !loginActionsDisabled, !loginRecoveryPending,
              let account = accounts.first(where: { $0.id == accountID && $0.externalAccountID == externalAccountID }) else { return }
        isRefreshingAnalytics = true
        analyticsRefreshError = nil
        defer { isRefreshingAnalytics = false }
        do {
            let warnings = try await collectAnalytics(account: account, forceChats: forceChats, useSavedLogin: false)
            analyticsRefreshError = warnings.isEmpty ? nil : warnings.joined(separator: " · ")
        } catch { analyticsRefreshError = error.localizedDescription }
    }

    private func collectAnalytics(account: CodexAccount, forceChats: Bool, useSavedLogin: Bool) async throws -> [String] {
        let current = try isCurrentAccount(account)
        let login = current ? nil : savedLogin(for: account)
        guard current || useSavedLogin else { throw AnalyticsClientError.accountChanged }
        guard current || login != nil else { throw CodexAppServerError.server("Save this account’s login in Settings before syncing.") }
        guard let externalAccountID = account.externalAccountID ?? login?.accountID else { throw AnalyticsClientError.noChatGPTSession }
        let now = self.now()
        var archive = analyticsByAccount[account.id] ?? AnalyticsArchive(accountID: externalAccountID)
        guard archive.accountID == externalAccountID else { throw AnalyticsClientError.accountChanged }
        let backfill = archive.lastBackfillAt.map { now.timeIntervalSince($0) >= 7 * 86_400 } ?? true
        let fetchChats = forceChats || (archive.chatsFetchedAt.map { now.timeIntervalSince($0) >= 15 * 60 } ?? true)
        var threadError: String?
        var threads: [AnalyticsThreadSummary] = []
        if fetchChats {
            do {
                // Task metadata stays in the real local home. The backend
                // filters usage for the account whose credentials are supplied.
                threads = try await readAnalyticsThreads((backfill || archive.chatsFetchedAt == nil)
                    ? HistoryRetention.cutoff(now: now) : now.addingTimeInterval(-30 * 86_400))
            } catch { threadError = "Top chats: \(error.localizedDescription)" }
        }
        var update: AnalyticsUpdate
        if current {
            update = try await analyticsClient.fetch(accountID: externalAccountID, initial: backfill, threads: threads, now: now)
            do { try synchronizeSavedLogin() }
            catch { update.errors.append("Saved login: \(error.localizedDescription)") }
        } else if let login {
            let configuration = try await readLoginConfiguration()
            update = try await checkSavedSession(login.id) {
                try await readSavedAnalytics(login.id, configuration, backfill, threads, now)
            }
        } else { throw LoginSwitchError.missingSavedLogin }
        if let threadError { update.errors.append(threadError) }
        guard let index = accounts.firstIndex(where: {
            $0.id == account.id && normalizedEmail($0.email) == normalizedEmail(account.email)
                && ($0.externalAccountID == nil || $0.externalAccountID == externalAccountID)
        }) else { throw AnalyticsClientError.accountChanged }
        archive.apply(update, now: now, wasBackfill: backfill)
        try analyticsArchiveStore.save(archive, accountID: account.id)
        analyticsByAccount[account.id] = archive
        accounts[index].externalAccountID = externalAccountID
        save()
        return update.errors
    }

    func refreshProfile(accountID: UUID? = nil) async {
        guard !loginActionsDisabled, !loginRecoveryPending else { return }
        isRefreshingProfile = true
        profileRefreshError = nil
        defer { isRefreshingProfile = false }
        reloadSavedLogins()
        guard !loginRecoveryPending else { profileRefreshError = LoginSwitchError.recoveryRequired.localizedDescription; return }
        let targets = refreshTargets(accountID: accountID)
        guard !targets.isEmpty else { profileRefreshError = "No accounts selected for refresh."; return }
        var errors: [String] = []
        for account in targets {
            do {
                try Task.checkCancellation()
                let response: ActiveAccountProfile
                if try isCurrentAccount(account) {
                    response = try await readProfile()
                    guard try isCurrentAccount(account) else { throw AnalyticsClientError.accountChanged }
                    do { try synchronizeSavedLogin() }
                    catch { errors.append("\(account.displayEmail): Saved login: \(error.localizedDescription)") }
                } else {
                    guard let login = savedLogin(for: account) else { throw CodexAppServerError.server("Save this account’s login in Settings before refreshing.") }
                    let configuration = try await readLoginConfiguration()
                    response = try await checkSavedSession(login.id) { try await readSavedProfile(login.id, configuration) }
                }
                guard response.identity.account?.type == "chatgpt",
                      normalizedEmail(response.identity.account?.email) == normalizedEmail(account.email),
                      let index = accounts.firstIndex(where: {
                          $0.id == account.id && normalizedEmail($0.email) == normalizedEmail(account.email)
                              && $0.externalAccountID == account.externalAccountID
                      }) else { throw CodexAppServerError.invalidResponse }
                accounts[index].profile = AccountProfile.merging(response.usage, into: accounts[index].profile, now: now())
                save()
            } catch {
                errors.append("\(account.displayEmail): \(error.localizedDescription)")
                if error is CancellationError { break }
            }
        }
        profileRefreshError = errors.isEmpty ? nil : errors.joined(separator: " · ")
        reloadSavedLogins()
    }

    private func refreshTargets(accountID: UUID?) -> [CodexAccount] {
        if let accountID { return accounts.filter { $0.id == accountID } }
        return dashboardAccounts
    }

    private func refreshProfileIfNeeded(accountID: UUID, force: Bool) async {
        guard !isManagingLogin, !loginRecoveryPending, refreshingSavedAccountID == nil, let account = accounts.first(where: { $0.id == accountID }),
              force || AccountProfile.needsRefresh(account.profile, now: now()) else { return }
        isRefreshingProfile = true
        profileRefreshError = nil
        defer { isRefreshingProfile = false }
        do {
            let response = try await readProfile()
            guard normalizedEmail(response.identity.account?.email) == normalizedEmail(account.email),
                  let index = accounts.firstIndex(where: { $0.id == accountID }) else {
                throw CodexAppServerError.server("Account changed during profile refresh. Try again.")
            }
            accounts[index].profile = AccountProfile.merging(response.usage, into: accounts[index].profile, now: now())
            save()
        } catch {
            // A failed profile request must not erase quota data, its current
            // identity, or the last successful profile/freshness timestamp.
            profileRefreshError = error.localizedDescription
        }
    }

    private func resolveOrCreateAccount(for response: ActiveCodexAccount) -> Int {
        let email = normalizedEmail(response.identity.account?.email)
        let backendID = response.rateLimits.accountId?.trimmingCharacters(in: .whitespacesAndNewlines)

        // Email is the user-recognisable identity. If legacy data contains a
        // stale ID on a different row, prefer the email row and repair that ID
        // during the refresh rather than overwriting either account's data.
        if let email,
           let emailIndex = accounts.firstIndex(where: { normalizedEmail($0.email) == email }) {
            return emailIndex
        }

        if let backendID, !backendID.isEmpty,
           let idIndex = accounts.firstIndex(where: { $0.externalAccountID == backendID }) {
            return idIndex
        }

        let discovered = CodexAccount(
            name: suggestedName(for: email),
            email: email ?? "",
            planName: Self.displayPlanName(
                response.identity.account?.planType ?? response.rateLimits.rateLimits.planType
            ),
            externalAccountID: (backendID?.isEmpty == false) ? backendID : nil
        )
        accounts.append(discovered)
        return accounts.index(before: accounts.endIndex)
    }

    private func normalizedEmail(_ value: String?) -> String? {
        guard let value else { return nil }
        let email = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return email.isEmpty ? nil : email
    }

    private func suggestedName(for email: String?) -> String {
        guard let email, let localPart = email.split(separator: "@", maxSplits: 1).first, !localPart.isEmpty else {
            return "Account \(accounts.count + 1)"
        }
        let base = String(localPart)
        let usedNames = Set(accounts.map { $0.name.lowercased() })
        guard usedNames.contains(base.lowercased()) else { return base }
        var suffix = 2
        while usedNames.contains("\(base) \(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(base) \(suffix)"
    }

    private static func displayPlanName(_ backendPlanType: String?) -> String {
        switch backendPlanType?.lowercased() {
        case "promax":
            return "Pro Max 50×"
        case "pro":
            return "Pro 20×"
        case "prolite":
            return "Pro 5×"
        case let planType? where !planType.isEmpty:
            return "ChatGPT \(planType)"
        default:
            return "Unknown plan"
        }
    }

    private func load() {
        if
            let data = defaults.data(forKey: defaultsKey),
            let decoded = try? JSONDecoder().decode([CodexAccount].self, from: data)
        {
            accounts = decoded.map { saved in
                var account = saved
                let plan = account.planName.lowercased().replacingOccurrences(of: "×", with: "x")
                if !plan.contains("50x"),
                   plan.contains("25x") || plan.contains("promax") || plan.contains("pro max") {
                    account.planName = "Pro Max 50×"
                    // Older snapshots without an explicit weight used the
                    // former 25x capacity. Preserve that history on migration.
                    for index in account.snapshots.indices where account.snapshots[index].capacityUnits == nil {
                        account.snapshots[index].capacityUnits = 5
                    }
                }
                return account
            }
            if accounts != decoded { save() }
        } else {
            // New installs start empty. Refreshing any signed-in account adds a
            // row; the app has no opinion about how many accounts exist or tiers.
            accounts = []
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(accounts) { defaults.set(data, forKey: defaultsKey) }
    }
}
