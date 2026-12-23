import AppKit
import SwiftUI

@main
@MainActor
final class CodexRunwayApp: NSObject, NSApplicationDelegate {
    private let store = RunwayStore()
    private let backupManager = RunwayBackupManager()
    private var hubController: RunwayHubController?
    private var hubSocket: RunwayHubSocket?
    private var menuController: StatusPanelController?
    private var reservePanel: NSPanel?

    private func showReserveNotice(_ account: CodexAccount, notice: WeeklyReserve.Notice) {
        reservePanel?.close()
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable],
                            backing: .buffered, defer: false)
        panel.title = "Codex Runway"
        panel.titlebarAppearsTransparent = true
        panel.appearance = NSAppearance(named: .aqua)
        panel.backgroundColor = .white
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        let view = WeeklyReserveAlert(email: account.displayEmail, notice: notice, dismiss: { [weak panel] in
            panel?.close()
        }, accounts: { [weak self, weak panel] in
            panel?.close()
            self?.menuController?.showSettings(accounts: true)
        })
        let host = NSHostingView(rootView: view)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        panel.center()
        reservePanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    static func main() {
        let app = NSApplication.shared
        let delegate = CodexRunwayApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Acquire the native writer lease before initializing hub receipts or
        // starting timers. A second copy of this app must not become a writer.
        do { hubSocket = try RunwayHubSocket { [weak self] data in await self?.hubReply(data) ?? Data() } }
        catch HubError.busy { NSApp.terminate(nil); return }
        catch { NSLog("Codex Runway: local hub bridge unavailable.") }
        menuController = StatusPanelController(store: store, backupManager: backupManager)
        store.onReserveReached = { [weak self] account, notice in
            self?.showReserveNotice(account, notice: notice)
        }
        store.loadSavedLoginsAtLaunch()
        hubController = RunwayHubController(store: store, backups: backupManager, openNative: { [weak self] in self?.menuController?.showSettings() })
        hubSocket?.start()
        store.startAutomaticRefresh()
        backupManager.start()
    }

    private func hubReply(_ data: Data) -> Data { hubController?.reply(data) ?? Data() }

    func applicationWillTerminate(_ notification: Notification) {
        hubSocket?.stop()
        store.stopAutomaticRefresh()
        backupManager.stop()
    }
}

struct MenuBarView: View {
    @EnvironmentObject private var store: RunwayStore
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            dashboard
                .padding(.horizontal, 12)
                .padding(.bottom, 11)
        }
        .frame(width: 420)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .tint(.indigo)
        .preferredColorScheme(.light)
    }

    private var dashboard: some View {
        let accounts = store.dashboardAccounts
        return VStack(alignment: .leading, spacing: 6) {
            if !accounts.isEmpty {
                CapacityGraphView()
                accountList(accounts)
            } else if store.accounts.isEmpty {
                Text("Your signed-in Codex account will appear after refresh. Other accounts are added when you sign in to them.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text("All accounts are inactive. Activate an account in Settings to show it here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let message = store.loginStatusMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(store.loginStatusIsError ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error = store.refreshError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if store.loginCanCancel {
                    Button("Cancel") { store.cancelLoginOperation() }
                        .controlSize(.small)
                }
                if store.loginRecoveryPending {
                    Button(store.loginCheckDeferred ? "Reload Logins" : "Recover Switch") { Task { await store.recoverLogin() } }
                        .disabled(store.loginActionsDisabled)
                        .controlSize(.small)
                }
                Label("Auto-refresh · 15 min", systemImage: "clock.arrow.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Current account refreshes every 15 minutes. Other accounts show their last saved status.")
                Spacer()
                Button(action: openSettings) {
                    Label("Settings", systemImage: "gearshape")
                }
                .buttonStyle(FooterButtonStyle(prominent: false))
                Button {
                    Task { await store.refreshActiveAccount() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .opacity(store.isRefreshing ? 0 : 1)
                        .overlay {
                            if store.isRefreshing {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                }
                .buttonStyle(FooterButtonStyle(prominent: true))
                .disabled(store.isRefreshing || store.isManagingLogin || store.loginRecoveryPending || store.refreshingSavedAccountID != nil)
                .keyboardShortcut(.return, modifiers: [])
            }
            .padding(.top, 3)
        }
    }

    private func accountList(_ accounts: [CodexAccount]) -> some View {
        let current = accounts.first { $0.id == store.activeAccountID }
        let saved = accounts.filter { $0.id != store.activeAccountID }
        let visibleCount = current == nil ? 3 : 2
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return VStack(spacing: 0) {
            if let current {
                AccountCard(account: current, isActive: true)
                if !saved.isEmpty { Divider() }
            }
            // Only saved rows scroll, keeping the current account pinned.
            if saved.count > visibleCount {
                savedRows(Array(saved.prefix(visibleCount)))
                    .hidden()
                    .overlay {
                        ScrollView {
                            savedRows(saved)
                                .background(RunwayScrollerInstaller())
                        }
                        .id(store.activeAccountID)
                    }
            } else if !saved.isEmpty {
                savedRows(saved)
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.black.opacity(0.10)).allowsHitTesting(false)
        }
    }

    private func savedRows(_ accounts: [CodexAccount]) -> some View {
        VStack(spacing: 0) {
            ForEach(accounts) { account in
                if account.id != accounts.first?.id { Divider().padding(.horizontal, 12) }
                AccountCard(account: account, isActive: false)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        let count = store.dashboardAccounts.count
        let profiles = store.historyAccounts().compactMap(\.profile)
        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(nsImage: RunwayBrand.accountMark)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 20, height: 20)
                    .padding(2)
                    .background(.white, in: RoundedRectangle(cornerRadius: 7))
                Text("Codex Runway").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("\(count) \(count == 1 ? "account" : "accounts")")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.78))
            }
            if !profiles.isEmpty {
                MenuTokenCard(profiles: profiles)
                    .padding(.top, 5)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 13)
        .padding(.bottom, 14)
        .foregroundStyle(.white)
        .background(LinearGradient(
            colors: [Color(red: 0.11, green: 0.13, blue: 0.33), Color(red: 0.23, green: 0.22, blue: 0.55)],
            startPoint: .leading, endPoint: .trailing
        ))
    }
}

private struct FooterButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .fixedSize()
            .frame(minHeight: 18)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .foregroundStyle(prominent ? Color.white : Color.primary.opacity(0.8))
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(prominent ? Color.indigo : Color.white.opacity(0.65))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(prominent ? Color.indigo.opacity(0.3) : Color.black.opacity(0.10), lineWidth: 1)
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
            .modifier(ButtonHoverFeedback(tint: prominent ? .white : .indigo))
    }
}

private struct AccountCard: View {
    @EnvironmentObject private var store: RunwayStore
    let account: CodexAccount
    let isActive: Bool

    private let indigo = Color(red: 0.35, green: 0.32, blue: 0.87)
    private let secondary = Color(red: 0.39, green: 0.41, blue: 0.47)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            card(snapshot: account.latestSnapshot, now: context.date)
        }
    }

    private func card(snapshot: UsageSnapshot?, now: Date) -> some View {
        let remaining = snapshot?.remainingPercent(at: now)
        return HStack(spacing: 12) {
            balanceRing(remaining)
            VStack(spacing: 2) {
                HStack(spacing: 5) {
                    Text(account.displayEmail)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .truncationMode(.middle)
                        .help(account.displayEmail)
                    Spacer(minLength: 0)
                    if isActive {
                        Text("Current")
                            .foregroundStyle(indigo)
                            .fontWeight(.medium)
                            .fixedSize()
                    } else {
                        if let notice = store.savedUsageNotice(for: account) {
                            Text(notice)
                                .fontWeight(.medium)
                                .foregroundStyle(Color(red: 0.62, green: 0.30, blue: 0.02))
                                .fixedSize()
                                .help(store.savedUsageErrors[account.id] ?? notice)
                        }
                        SavedUsageRefreshButton(account: account, iconOnly: true)
                            .frame(height: 16)
                    }
                }
                HStack(spacing: 4) {
                    Text(account.planName).help(account.planName)
                    Spacer(minLength: 0)
                    Text(popupBenefits(now: now))
                        .layoutPriority(1)
                        .help(benefitsHelp(now: now))
                }
                HStack(spacing: 4) {
                    reset(snapshot, now: now)
                    Spacer(minLength: 0)
                    updated(snapshot, now: now)
                }
            }
        }
        .lineLimit(1)
        .font(.system(size: 11))
        .foregroundStyle(secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isActive ? indigo.opacity(0.04) : .white)
    }

    private func accentColor(_ remaining: Double) -> Color {
        if isActive { return indigo }
        return remaining < 15 ? Color(red: 0.79, green: 0.42, blue: 0.10)
                              : Color(red: 0.26, green: 0.46, blue: 0.66)
    }

    private func balanceRing(_ remaining: Double?) -> some View {
        let percent = remaining.map { $0.formatted(.number.precision(.fractionLength(0))) + "%" }
        let label = percent.map { "\($0) left" } ?? "No usage reading"
        return ZStack {
            Circle().stroke(Color(white: 0.925), lineWidth: 4)
            if let remaining, remaining > 0 {
                Circle()
                    .trim(from: 0, to: remaining / 100)
                    .stroke(accentColor(remaining), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Text(percent ?? "—")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.primary)
        }
        .frame(width: 42, height: 42)
        .padding(2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .help(label)
    }

    @ViewBuilder
    private func reset(_ snapshot: UsageSnapshot?, now: Date) -> some View {
        if let snapshot, let next = snapshot.nextReset(at: now) {
            let time = StatusDates.elapsed(since: now, now: next)
            let countdown = next.timeIntervalSince(now) < 60 ? "<1min" : time
            Text("Resets in \(countdown)")
                .fixedSize()
                .help("Next reset: \(StatusDates.reset(next, now: now))")
        } else {
            Text(snapshot == nil ? "Reset unknown" : "Reset assumed").fixedSize()
        }
    }

    private func updated(_ snapshot: UsageSnapshot?, now: Date) -> some View {
        let date = snapshot?.capturedAt
        let age = date.map { captured in
            let minutes = Int(now.timeIntervalSince(captured) / 60)
            switch minutes {
            case ..<1: return "Just now"
            case ..<60: return "\(minutes)m ago"
            case ..<1440: return "\(minutes / 60)h ago"
            default: return "\(minutes / 1440)d ago"
            }
        } ?? "Never"
        let timestamp = date?.formatted(date: .abbreviated, time: .standard) ?? "Never"
        return HStack(spacing: 3) {
            Image(systemName: "clock").font(.system(size: 10))
            Text(age)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Last updated: \(timestamp)")
        .help("Last updated: \(timestamp)")
    }

    private func benefitsHelp(now: Date) -> String {
        account.creditBalance.map { "Credits: \($0.displayBalance) · Updated \(StatusDates.elapsed(since: $0.fetchedAt, now: now)). Full reset details are in Settings." }
            ?? "Refresh usage to load this account’s credit balance."
    }

    private func popupBenefits(now: Date) -> String {
        let credits: String
        if account.creditBalance?.unlimited == true {
            credits = "Unlimited credits"
        } else if let raw = account.creditBalance?.balance, let value = Double(raw), value.isFinite {
            credits = "\(value.formatted(.number.precision(.fractionLength(0)))) credits"
        } else {
            credits = "Credits unavailable"
        }
        let count = account.bankedResetDetails?.remainingCount(at: now) ?? account.latestSnapshot?.bankedResetCount
        return [credits, count.map { "\($0) banked" }].compactMap { $0 }.joined(separator: " · ")
    }
}

struct SavedUsageRefreshButton: View {
    @EnvironmentObject private var store: RunwayStore
    let account: CodexAccount
    var iconOnly = false

    var body: some View {
        Button { Task { await store.refreshUsage(accountID: account.id) } } label: {
            HStack(spacing: 3) {
                if store.refreshingSavedAccountID == account.id {
                    ProgressView().controlSize(.mini).frame(width: 10, height: 10)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                if !iconOnly { Text("Refresh") }
            }
            .frame(minWidth: iconOnly ? 22 : nil, minHeight: iconOnly ? 22 : nil)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(!store.canRefreshUsage(for: account))
        .help(store.savedUsageErrors[account.id] ?? (store.savedLogin(for: account) == nil
            ? "Save this account’s login in Settings to refresh its usage."
            : "Refresh usage for \(account.displayEmail) without switching Codex."))
        .accessibilityLabel("Refresh usage for \(account.displayEmail)")
        .accessibilityValue(store.savedUsageNotice(for: account) ?? "")
        .modifier(ButtonHoverFeedback(tint: .indigo, cornerRadius: 4))
    }
}
