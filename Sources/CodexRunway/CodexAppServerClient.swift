import Foundation
import OSLog
import Darwin
import AppKit

struct RateLimitsReadResponse: Decodable {
    let accountId: String?
    let rateLimits: RateLimitSnapshot
    let rateLimitResetCredits: ResetCredits?
    var rateLimitsByLimitId: [String: RateLimitSnapshot]? = nil
}

struct ActiveCodexAccount {
    let identity: AccountReadResponse
    let rateLimits: RateLimitsReadResponse
    var benefits = AccountBenefitsUpdate()
}

struct AccountBenefitsUpdate: Sendable {
    var balance: CreditBalanceSnapshot?
    var resets: BankedResetSnapshot?
    var failed = false
}

/// Supplementary first-party reads. Failures never discard quota or cached balances.
enum AccountBenefitsClient {
    private struct Auth: Decodable {
        struct Tokens: Decodable { let access_token: String; let account_id: String }
        let tokens: Tokens
    }
    private struct Usage: Decodable {
        struct Credits: Decodable { let balance: String?; let unlimited: Bool }
        let credits: Credits?
    }
    private struct Resets: Decodable {
        struct Credit: Decodable {
            let status: String
            let granted_at: String?
            let expires_at: String?
            let is_supported_by_plan: Bool?
        }
        let available_count: Int
        let credits: [Credit]
    }
    static func parseDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
    static func balance(from data: Data, now: Date) throws -> CreditBalanceSnapshot {
        guard let credits = try JSONDecoder().decode(Usage.self, from: data).credits,
              credits.unlimited || credits.balance.flatMap(Double.init).map({ $0.isFinite }) == true else {
            throw CodexAppServerError.invalidResponse
        }
        return CreditBalanceSnapshot(balance: credits.balance, unlimited: credits.unlimited, fetchedAt: now)
    }
    static func resets(from data: Data, now: Date) throws -> BankedResetSnapshot {
        let response = try JSONDecoder().decode(Resets.self, from: data)
        guard response.available_count >= 0, response.credits.count <= 512 else { throw CodexAppServerError.invalidResponse }
        let resets = try response.credits.map { credit in
            let granted = parseDate(credit.granted_at), expiry = parseDate(credit.expires_at)
            guard (credit.granted_at == nil || granted != nil), (credit.expires_at == nil || expiry != nil) else {
                throw CodexAppServerError.invalidResponse
            }
            return BankedResetDetail(status: credit.status, grantedAt: granted, expiresAt: expiry, supportedByPlan: credit.is_supported_by_plan)
        }
        return BankedResetSnapshot(availableCount: response.available_count, resets: resets, fetchedAt: now)
    }
    static func fetch(home: URL, accountID: String, session: URLSession? = nil) async -> AccountBenefitsUpdate {
        let file = home.appendingPathComponent("auth.json")
        guard let data = try? Data(contentsOf: file), let auth = try? JSONDecoder().decode(Auth.self, from: data),
              auth.tokens.account_id == accountID else { return AccountBenefitsUpdate(failed: true) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        let client = session ?? URLSession(configuration: configuration)
        defer { if session == nil { client.invalidateAndCancel() } }
        func get(_ path: String) async -> Data? {
            var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/\(path)")!)
            request.setValue("Bearer \(auth.tokens.access_token)", forHTTPHeaderField: "Authorization")
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
            request.setValue("CodexRunway/1.0", forHTTPHeaderField: "User-Agent")
            guard let (body, response) = try? await client.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200, body.count <= 1_048_576 else { return nil }
            return body
        }
        async let usage = get("usage")
        async let resetCredits = get("rate-limit-reset-credits")
        let (usageData, resetData) = await (usage, resetCredits)
        guard let after = try? Data(contentsOf: file), let current = try? JSONDecoder().decode(Auth.self, from: after),
              current.tokens.account_id == accountID else { return AccountBenefitsUpdate(failed: true) }
        let now = Date.now
        let balance = usageData.flatMap { try? balance(from: $0, now: now) }
        let resets = resetData.flatMap { try? resets(from: $0, now: now) }
        return AccountBenefitsUpdate(balance: balance, resets: resets, failed: balance == nil || resets == nil)
    }
}

struct ActiveAccountProfile {
    let identity: AccountReadResponse
    let usage: ProfileUsageResponse
}

private struct AnalyticsThreadListResponse: Decodable {
    let data: [AnalyticsThreadSummary]
    let nextCursor: String?
}

struct AccountReadResponse: Decodable, Equatable {
    let account: ChatGPTAccount?
}

struct ChatGPTAccount: Decodable, Equatable {
    let type: String
    let email: String?
    let planType: String?
}

struct RateLimitSnapshot: Decodable {
    let primary: LimitWindow?
    let planType: String?
    var secondary: LimitWindow? = nil
    var limitId: String? = nil
}

struct LimitWindow: Decodable {
    let usedPercent: Double
    let resetsAt: TimeInterval?
    var windowDurationMins: Int? = nil
}

struct ResetCredits: Decodable {
    let availableCount: Int
}

extension Logger {
    static let runwayRefresh = Logger(subsystem: "com.casperkristiansson.codex-runway", category: "Refresh")
}

enum CodexAppServerError: LocalizedError {
    case executableNotFound
    case invalidResponse
    case quotaWindowUnavailable
    case noActiveAccount
    case authenticationExpired
    case unauthorized
    case workspaceRoutingUnavailable
    case server(String)

    var errorDescription: String? {
        switch self {
        case .executableNotFound:
            return "Codex CLI was not found. Set its path in Settings."
        case .invalidResponse:
            return "Codex returned an invalid usage response."
        case .quotaWindowUnavailable:
            return "Codex did not report an allowance window with a refill time. Saved usage has been retained."
        case .noActiveAccount:
            return "Codex has no active account. Finish signing in, then refresh."
        case .authenticationExpired:
            return "This Codex login has expired or was revoked. Sign in again."
        case .unauthorized:
            return "Codex rejected the request (401). Try refreshing again. If this continues, sign in again."
        case .workspaceRoutingUnavailable:
            return "Codex could not connect to this workspace. Saved readings are unchanged. Try refreshing again shortly."
        case .server(let message):
            return message
        }
    }
}

/// Uses Codex's documented local App Server protocol. It only asks for the currently signed-in
/// account's rate-limit and profile summaries; it never reads browser cookies or authentication files.
actor CodexAppServerClient {
    private var process: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private var outputReader: Task<Void, Never>?
    private var outputContinuation: AsyncStream<Data>.Continuation?
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var nextID = 1
    private var loginNotifications: [Data] = []
    private var loginWaiter: CheckedContinuation<Data, Error>?

    func signIn(home: URL, configuration: CodexLoginConfiguration, executablePath: String? = nil,
                openBrowser: @escaping @MainActor @Sendable (URL) throws -> Void = { url in
                    guard NSWorkspace.shared.open(url) else { throw LoginSwitchError.signInFailed }
                }) async throws {
        try configuration.validate()
        try start(executablePath: executablePath, home: home, configuration: configuration)
        defer { stop() }
        _ = try await request(method: "initialize", params: ["clientInfo": ["name": "codex-runway", "version": "0.1.0"]])
        notify(method: "initialized")
        let start = try await request(method: "account/login/start", params: ["type": "chatgpt", "useHostedLoginSuccessPage": true, "appBrand": "codex"])
        guard let object = try JSONSerialization.jsonObject(with: start) as? [String: Any],
              let loginID = object["loginId"] as? String,
              let authURL = object["authUrl"] as? String, let url = URL(string: authURL),
              url.scheme == "https", url.host == "auth.openai.com", url.user == nil, url.password == nil else {
            throw LoginSwitchError.signInFailed
        }
        try Task.checkCancellation()
        try await openBrowser(url)
        let completion = try await waitForLogin()
        guard let result = try JSONSerialization.jsonObject(with: completion) as? [String: Any],
              result["loginId"] as? String == loginID, result["success"] as? Bool == true else {
            throw LoginSwitchError.signInFailed
        }
        let identity = try JSONDecoder().decode(AccountReadResponse.self,
            from: await request(method: "account/read", params: ["refreshToken": false]))
        guard let data = try CodexAuthFile(home: home).read(),
              let cache = try? CodexLoginCache(data), identity.account?.type == "chatgpt",
              identity.account?.email?.lowercased() == cache.email else { throw LoginSwitchError.signInFailed }
        try configuration.validate(cache)
    }

    private func waitForLogin() async throws -> Data {
        try Task.checkCancellation()
        if !loginNotifications.isEmpty { return loginNotifications.removeFirst() }
        let timeout = Task {
            try await Task.sleep(for: .seconds(600))
            failLogin(with: LoginSwitchError.signInFailed)
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { loginWaiter = $0 }
        } onCancel: { Task { await self.failLogin(with: CancellationError()) } }
    }

    private func failLogin(with error: Error) {
        loginWaiter?.resume(throwing: error)
        loginWaiter = nil
    }

    /// Local effective configuration only; no authentication or quota refresh.
    func readLoginConfiguration(executablePath: String? = nil) async throws -> CodexLoginConfiguration {
        let environment = ProcessInfo.processInfo.environment
        guard ["OPENAI_API_KEY", "CODEX_ACCESS_TOKEN"].allSatisfy({ environment[$0]?.isEmpty != false }) else {
            throw LoginSwitchError.unsupportedStorage
        }
        try start(executablePath: executablePath)
        defer { stop() }
        _ = try await request(method: "initialize", params: ["clientInfo": ["name": "codex-runway", "version": "0.1.0"]])
        notify(method: "initialized")
        let data = try await request(method: "config/read", params: ["includeLayers": false])
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let config = root["config"] as? [String: Any],
              let storage = config["cli_auth_credentials_store"] as? String else {
            throw LoginSwitchError.unsupportedStorage
        }
        return CodexLoginConfiguration(storage: storage,
            forcedLoginMethod: config["forced_login_method"] as? String,
            forcedWorkspaceID: config["forced_chatgpt_workspace_id"] as? String)
    }

    /// Verifies the selected login with an authenticated quota request,
    /// allowing Codex to refresh its tokens. Does not fetch profile history.
    func verifyLogin(executablePath: String? = nil) async throws -> AccountReadResponse {
        try start(executablePath: executablePath)
        defer { stop() }
        _ = try await request(method: "initialize", params: ["clientInfo": ["name": "codex-runway", "version": "0.1.0"]])
        notify(method: "initialized")
        let identity = try JSONDecoder().decode(AccountReadResponse.self,
            from: await request(method: "account/read", params: ["refreshToken": true]))
        // account/read can return cached identity even for a revoked session.
        // A successful quota request verifies that the credentials are accepted.
        _ = try await request(method: "account/rateLimits/read", params: nil)
        let after = try JSONDecoder().decode(AccountReadResponse.self,
            from: await request(method: "account/read", params: ["refreshToken": false]))
        guard identity == after, identity.account?.type == "chatgpt" else {
            throw LoginSwitchError.verificationFailed
        }
        return identity
    }

    /// Restart only the read-only App Server session. Keep the same home, identity
    /// and single saved-login renewal budget across all discovery attempts.
    private func readUsage<T: Sendable>(
        method: String, executablePath: String?, home: URL?, configuration: CodexLoginConfiguration?,
        decode: @Sendable (AccountReadResponse, Data) async throws -> T
    ) async throws -> T {
        let profile = method == "account/usage/read"
        var expected: AccountReadResponse?
        var renewed = false
        var waitedForSignIn = false
        var delays = [Duration.seconds(2), .seconds(6)].makeIterator()

        func identity(refresh: Bool = false) async throws -> AccountReadResponse {
            try JSONDecoder().decode(AccountReadResponse.self,
                from: await request(method: "account/read", params: ["refreshToken": refresh]))
        }
        func read() async throws -> Data {
            try await request(method: method, params: profile ? [:] : nil)
        }

        while true {
            try Task.checkCancellation()
            do {
                try start(executablePath: executablePath, home: home, configuration: configuration)
                defer { stop() }
                var params: [String: Any] = ["clientInfo": ["name": "codex-runway", "version": "0.1.0"]]
                if profile { params["capabilities"] = ["experimentalApi": true] }
                _ = try await request(method: "initialize", params: params)
                notify(method: "initialized")

                let before = try await identity()
                if let expected, expected != before { throw CodexAppServerError.invalidResponse }
                // Desktop can briefly report no account between logout and login.
                // Never send a quota request in that gap or retry a rejected session here.
                if home == nil, !profile, before.account == nil {
                    throw CodexAppServerError.noActiveAccount
                }
                expected = before
                let data: Data
                do {
                    data = try await read()
                } catch CodexAppServerError.unauthorized where home != nil && !renewed {
                    renewed = true
                    guard before.account?.type == "chatgpt", before.account?.email?.isEmpty == false,
                          try await identity(refresh: true) == before else {
                        throw CodexAppServerError.invalidResponse
                    }
                    data = try await read()
                }
                let result = try await decode(before, data)
                guard try await identity() == before else {
                    throw CodexAppServerError.server("Account changed during usage refresh. Try again.")
                }
                return result
            } catch CodexAppServerError.noActiveAccount where LoginKeychain.background && !waitedForSignIn {
                waitedForSignIn = true
                Logger.runwayRefresh.notice("No active account during background refresh, retrying once")
                try await Task.sleep(for: .seconds(10))
            } catch CodexAppServerError.workspaceRoutingUnavailable {
                guard let delay = delays.next() else { throw CodexAppServerError.workspaceRoutingUnavailable }
                try await Task.sleep(for: delay)
            }
        }
    }

    func readActiveProfile(executablePath: String? = nil, home: URL? = nil,
                           configuration: CodexLoginConfiguration? = nil) async throws -> ActiveAccountProfile {
        try await readUsage(method: "account/usage/read", executablePath: executablePath,
                            home: home, configuration: configuration) { identity, data in
            guard identity.account?.email?.isEmpty == false else { throw CodexAppServerError.invalidResponse }
            let usage = try JSONDecoder().decode(ProfileUsageResponse.self, from: data)
            return ActiveAccountProfile(identity: identity, usage: usage)
        }
    }

    /// Short check near the weekly reserve. No benefits, history or saved login work.
    func readReserveUsage() async throws -> ActiveCodexAccount {
        try await readUsage(method: "account/rateLimits/read", executablePath: nil, home: nil, configuration: nil) { identity, data in
            ActiveCodexAccount(identity: identity, rateLimits: try JSONDecoder().decode(RateLimitsReadResponse.self, from: data))
        }
    }

    func readActiveAccount(executablePath: String? = nil, home: URL? = nil,
                           configuration: CodexLoginConfiguration? = nil) async throws -> ActiveCodexAccount {
        try await readUsage(method: "account/rateLimits/read", executablePath: executablePath,
                            home: home, configuration: configuration) { identity, data in
            let limits = try JSONDecoder().decode(RateLimitsReadResponse.self, from: data)
            let benefits: AccountBenefitsUpdate
            if let accountID = limits.accountId {
                benefits = await AccountBenefitsClient.fetch(home: home ?? CodexAuthFile.defaultHome, accountID: accountID)
            } else { benefits = AccountBenefitsUpdate(failed: true) }
            return ActiveCodexAccount(identity: identity, rateLimits: limits, benefits: benefits)
        }
    }

    /// Reads task metadata from the local App Server. The Analytics backend
    /// decides which of these task IDs have usage for the active account.
    func readAnalyticsThreads(since: Date, limit: Int = 600, executablePath: String? = nil) async throws -> [AnalyticsThreadSummary] {
        try start(executablePath: executablePath)
        defer { stop() }
        _ = try await request(method: "initialize", params: [
            "clientInfo": ["name": "codex-runway", "version": "0.1.0"]
        ])
        notify(method: "initialized")
        var result: [AnalyticsThreadSummary] = []
        for archived in [false, true] {
            var cursor: String?
            repeat {
                var params: [String: Any] = [
                    "limit": 100, "sortKey": "updated_at", "sortDirection": "desc",
                    "sourceKinds": [], "modelProviders": [], "archived": archived,
                    "useStateDbOnly": true
                ]
                if let cursor { params["cursor"] = cursor }
                let response = try JSONDecoder().decode(AnalyticsThreadListResponse.self,
                    from: await request(method: "thread/list", params: params))
                let recent = response.data.filter { ($0.activityTimestamp ?? 0) >= since.timeIntervalSince1970 }
                result.append(contentsOf: recent)
                cursor = recent.count == response.data.count ? response.nextCursor : nil
            } while cursor != nil && result.count < limit
            if result.count >= limit { break }
        }
        return Array(result.prefix(limit))
    }

    private func start(executablePath: String?, home: URL? = nil, configuration: CodexLoginConfiguration? = nil) throws {
        guard process == nil else { throw LoginSwitchError.refreshRunning }
        let executable = executablePath ?? Self.defaultExecutablePath()
        guard let executable, FileManager.default.isExecutableFile(atPath: executable) else {
            throw CodexAppServerError.executableNotFound
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server", "--stdio"]
        if let home {
            var environment = ProcessInfo.processInfo.environment
            environment["CODEX_HOME"] = home.path
            process.environment = environment
            var overrides = ["-c", "cli_auth_credentials_store=\"file\""]
            if let workspace = configuration?.forcedWorkspaceID {
                let encoded = String(decoding: try JSONEncoder().encode(workspace), as: UTF8.self)
                overrides += ["-c", "forced_chatgpt_workspace_id=\(encoded)"]
            }
            process.arguments = overrides + ["app-server", "--stdio"]
        }
        buffer.removeAll()
        loginNotifications.removeAll()
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        // A response can span several pipe reads. Independent Tasks per read
        // can reach the actor out of order and corrupt the JSON. Feed one FIFO
        // stream into one reader instead.
        let (chunks, continuation) = AsyncStream<Data>.makeStream()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { continuation.finish() }
            else { continuation.yield(data) }
        }
        process.terminationHandler = { [weak self] child in
            let pid = child.processIdentifier
            Task { await self?.handleTermination(pid: pid) }
        }

        try process.run()
        self.process = process
        stdin = input.fileHandleForWriting
        outputContinuation = continuation
        let pid = process.processIdentifier
        outputReader = Task { [weak self] in
            for await chunk in chunks {
                guard !Task.isCancelled else { break }
                await self?.receive(chunk, pid: pid)
            }
        }
    }

    private func stop() {
        failLogin(with: CancellationError())
        for continuation in pending.values {
            continuation.resume(throwing: CancellationError())
        }
        pending.removeAll()
        process?.standardOutput.map { ($0 as? Pipe)?.fileHandleForReading.readabilityHandler = nil }
        process?.terminationHandler = nil
        outputContinuation?.finish()
        outputContinuation = nil
        outputReader?.cancel()
        outputReader = nil
        try? stdin?.close()
        if let process {
            let pid = process.processIdentifier
            func exited() -> Bool {
                var status: Int32 = 0
                let result = waitpid(pid, &status, WNOHANG)
                // Foundation may already have reaped the child. Never signal
                // an ECHILD PID, which could have been reused by another process.
                return result == pid || (result == -1 && errno == ECHILD)
            }
            if !exited() {
                kill(pid, SIGTERM)
                var didExit = false
                for _ in 0..<50 {
                    if exited() { didExit = true; break }
                    usleep(10_000)
                }
                if !didExit {
                    kill(pid, SIGKILL)
                    for _ in 0..<100 {
                        if exited() { break }
                        usleep(10_000)
                    }
                }
            }
            // NSConcreteTask.waitUntilExit can hang after its exit event races
            // with shutdown. Only our direct child is checked/signalled above.
        }
        process = nil
        stdin = nil
    }

    private func request(method: String, params: Any?) async throws -> Data {
        let id = nextID
        nextID += 1
        var object: [String: Any] = ["id": id, "method": method]
        if let params { object["params"] = params }
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let stdin else { throw CodexAppServerError.server("Codex App Server did not start.") }

        // A stalled server must not block every future automatic refresh.
        let timeout = Task {
            try await Task.sleep(for: .seconds(30))
            pending.removeValue(forKey: id)?.resume(
                throwing: CodexAppServerError.server("Codex did not respond to \(method) within 30 seconds. Try again.")
            )
        }
        defer { timeout.cancel() }
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                stdin.write(data)
                stdin.write(Data([0x0A]))
            }
        } onCancel: { Task { await self.cancelRequest(id: id) } }
    }

    private func cancelRequest(id: Int) { pending.removeValue(forKey: id)?.resume(throwing: CancellationError()) }

    private func notify(method: String) {
        guard let stdin, let data = try? JSONSerialization.data(withJSONObject: ["method": method]) else { return }
        stdin.write(data)
        stdin.write(Data([0x0A]))
    }

    private func receive(_ data: Data, pid: Int32) {
        guard process?.processIdentifier == pid else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.prefix(upTo: newline)
            buffer.removeSubrange(...newline)
            handleLine(Data(line))
        }
    }

    private func handleLine(_ line: Data) {
        if let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
           message["method"] as? String == "account/login/completed", let params = message["params"],
           let data = try? JSONSerialization.data(withJSONObject: params) {
            if let waiter = loginWaiter {
                loginWaiter = nil
                waiter.resume(returning: data)
            } else if loginNotifications.count < 8 { loginNotifications.append(data) }
            return
        }
        guard
            let value = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let id = value["id"] as? Int,
            let continuation = pending.removeValue(forKey: id)
        else { return }

        if let error = value["error"] as? [String: Any], let message = error["message"] as? String {
            let details = error["data"] as? [String: Any]
            // Codex can report the same permanent failure as either a backend
            // code or a human-readable CLI message without an HTTP status.
            let authenticationCodes = ["token_revoked", "refresh_token_reused", "refresh_token_expired", "refresh_token_invalidated"]
            let permanentMessages = ["refresh token was revoked", "refresh token has been revoked",
                                     "refresh token has expired", "refresh token expired",
                                     "refresh token was already used", "refresh token has already been used"]
            let normalized = message.lowercased()
            let code = (details?["code"] as? String)?.lowercased()
            if authenticationCodes.contains(where: { normalized.contains($0) || code == $0 })
                || permanentMessages.contains(where: normalized.contains) {
                continuation.resume(throwing: CodexAppServerError.authenticationExpired)
            } else if normalized.contains("401 unauthorized") || error["code"] as? Int == 401 || details?["status"] as? Int == 401 {
                continuation.resume(throwing: CodexAppServerError.unauthorized)
            } else if normalized.contains("workspace routing discovery failed")
                        || normalized.contains("workspace routing discovery timed out") {
                continuation.resume(throwing: CodexAppServerError.workspaceRoutingUnavailable)
            } else {
                continuation.resume(throwing: CodexAppServerError.server(message))
            }
            return
        }
        guard let result = value["result"], JSONSerialization.isValidJSONObject(result), let data = try? JSONSerialization.data(withJSONObject: result) else {
            continuation.resume(throwing: CodexAppServerError.invalidResponse)
            return
        }
        continuation.resume(returning: data)
    }

    private func handleTermination(pid: Int32) {
        guard process?.processIdentifier == pid else { return }
        failPending(with: CodexAppServerError.server("Codex App Server stopped unexpectedly."))
        failLogin(with: LoginSwitchError.signInFailed)
    }

    private func failPending(with error: Error) {
        let continuations = pending.values
        pending.removeAll()
        for continuation in continuations { continuation.resume(throwing: error) }
    }

    private static func defaultExecutablePath() -> String? {
        let candidates = ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", "/usr/bin/codex"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
