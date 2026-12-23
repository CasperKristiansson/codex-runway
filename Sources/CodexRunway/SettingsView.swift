import SwiftUI

@MainActor
final class SettingsNavigationState: ObservableObject {
    @Published var tab = 3 {
        didSet {
            if tab == 2 { selectedAccountID = nil }
        }
    }
    @Published var selectedAccountID: UUID?

    func resetAccountFilter() { selectedAccountID = nil }

}

struct SettingsView: View {
    @EnvironmentObject private var store: RunwayStore
    @EnvironmentObject private var backupManager: RunwayBackupManager
    @ObservedObject var navigation: SettingsNavigationState

    var body: some View {
        VStack(spacing: 0) {
            Picker("Panel", selection: $navigation.tab) {
                Text("Overview").tag(3)
                Text("Settings").tag(0)
                Text("History").tag(1)
                Text("Analytics").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 460)
            .padding(.top, 20)
            .padding(.bottom, 16)
            Divider()
            if navigation.tab == 3 { OverviewView() }
            else if navigation.tab == 0 { accountSettings }
            else if navigation.tab == 1 { ProfileView() }
            else { AnalyticsView(selection: $navigation.selectedAccountID) }
        }
        .frame(width: 840, height: 620)
        .background(Color.white)
        .preferredColorScheme(.light)
    }

    private var loginBlocked: Bool { store.loginActionsDisabled || store.loginRecoveryPending }

    private var accountSettings: some View {
        let linkedIDs = Set(store.accounts.compactMap { store.savedLogin(for: $0)?.id })
        let unlinked = store.savedLogins.filter { !linkedIDs.contains($0.id) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Text("Accounts").font(.system(size: 24, weight: .medium))
                    Spacer()
                    if store.isManagingLogin { ProgressView().controlSize(.small) }
                    if store.loginCanCancel {
                        Button("Cancel") { store.cancelLoginOperation() }
                    }
                    if store.loginRecoveryPending {
                        Button(store.loginCheckDeferred ? "Reload Logins" : "Recover Switch") { Task { await store.recoverLogin() } }
                            .disabled(store.loginActionsDisabled)
                    }
                    Button("Add Account…") { Task { await store.addLogin() } }
                        .buttonStyle(.borderedProminent).disabled(loginBlocked)
                    Menu {
                        Button("Save Current Login") { Task { await store.saveCurrentLogin() } }
                            .disabled(loginBlocked)
                        Button("Reload Saved Logins") { store.reloadSavedLogins() }
                            .disabled(store.loginActionsDisabled)
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Login options").help("Save or reload logins")
                }
                if let message = store.loginStatusMessage {
                    Text(message).font(.callout)
                        .foregroundStyle(store.loginStatusIsError ? Color.red : Color.secondary)
                }
                if let current = store.accounts.first(where: { $0.id == store.activeAccountID }),
                   WeeklyReserve.key(current) != nil {
                    WeeklyReserveCard(account: current)
                }
                if store.accounts.isEmpty && unlinked.isEmpty {
                    Button("Save Current Login") { Task { await store.saveCurrentLogin() } }.disabled(loginBlocked)
                } else {
                    VStack(spacing: 0) {
                        ForEach(store.accounts) { account in
                            if account.id != store.accounts.first?.id { Divider() }
                            AccountSettingsRow(account: account, login: store.savedLogin(for: account))
                        }
                        ForEach(unlinked) { login in
                            if !store.accounts.isEmpty || login.id != unlinked.first?.id { Divider() }
                            AccountSettingsRow(account: nil, login: login)
                        }
                    }
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.13)).allowsHitTesting(false) }
                }
                backupSettings.padding(.top, 6)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
        }.tint(.indigo)
    }

    private var backupSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Backups").font(.title3.weight(.semibold))
                if let last = backupManager.lastCompletedAt {
                    Text("Last backup \(last.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if backupManager.isWorking { ProgressView().controlSize(.small) }
                if backupManager.destinationPath != nil {
                    Button("Back Up Now") { Task { await backupManager.backUpNow() } }
                        .disabled(backupManager.isWorking)
                }
                Button(backupManager.destinationPath == nil ? "Choose Folder…" : "Change Folder…") { chooseBackupFolder() }
                    .disabled(backupManager.isWorking)
            }
            if let path = backupManager.destinationPath {
                HStack(spacing: 14) {
                    Label(path, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled).help(path).foregroundStyle(.secondary)
                    Spacer()
                    Toggle("Daily", isOn: Binding(get: { backupManager.isEnabled }, set: backupManager.setEnabled))
                        .toggleStyle(.switch).controlSize(.small).fixedSize()
                    Stepper("Keep \(backupManager.keepDailyDays) days", value: Binding(
                        get: { backupManager.keepDailyDays }, set: backupManager.setKeepDailyDays
                    ), in: 1...365).fixedSize()
                }
                .padding(12).background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
            }
            if let message = backupManager.statusMessage { Text(message).font(.caption).foregroundStyle(.red) }
        }
    }

    private func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use for Backups"
        if panel.runModal() == .OK, let url = panel.url {
            backupManager.chooseDestination(url)
        }
    }
}

private struct AccountSettingsRow: View {
    @EnvironmentObject private var store: RunwayStore
    let account: CodexAccount?
    let login: SavedLoginProfile?
    @State private var expanded = false
    @State private var confirmingForget = false

    private var current: Bool { account != nil && account?.id == store.activeAccountID }
    private var email: String { account?.displayEmail ?? login?.email ?? "" }
    private var blocked: Bool { store.loginActionsDisabled || store.loginRecoveryPending }
    private var expired: Bool { login.map { store.savedLoginsNeedingSignIn.contains($0.id) } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if account != nil {
                    Button { expanded.toggle() } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold)).frame(width: 20, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Credits and reset history")
                    .accessibilityLabel("\(expanded ? "Hide" : "Show") details for \(email)")
                }
                HStack(spacing: 8) {
                    Text(email).font(.body.weight(.semibold)).lineLimit(1)
                        .truncationMode(.middle).textSelection(.enabled).help(email)
                    if let account {
                        Text(account.planName).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if expired {
                        Text("Sign-in required").font(.caption.weight(.medium))
                            .foregroundStyle(Color(red: 0.65, green: 0.31, blue: 0.02)).fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let account {
                    Toggle("Overview", isOn: Binding(get: { account.isEnabled },
                        set: { store.setAccountEnabled(id: account.id, enabled: $0) }))
                        .toggleStyle(.switch).controlSize(.small).fixedSize()
                        .accessibilityLabel("Show \(email) in Overview")
                        .help("Include in Overview and the capacity forecast")
                }
                HStack(spacing: 8) {
                    if let account {
                        refreshButton(for: account)
                    }
                    loginActions
                    options
                }
                .fixedSize()
            }
            if let account {
                if !expired, let error = store.savedUsageErrors[account.id] ?? (current ? store.refreshError : nil) {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                if expanded {
                    AccountBenefitsView(account: account)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .alert("Forget \(email)?", isPresented: $confirmingForget) {
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) {
                if let login { store.forgetLogin(id: login.id) }
            }
        } message: { Text("Removes the saved login from Keychain. Account history stays on this Mac.") }
    }

    @ViewBuilder private func refreshButton(for account: CodexAccount) -> some View {
        Group {
            if current {
                Button { Task { await store.refreshActiveAccount() } } label: {
                    Group {
                        if store.isRefreshing { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "arrow.clockwise").font(.system(size: 10)) }
                    }
                    .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(blocked)
                .accessibilityLabel("Refresh \(email)").help("Refresh usage and balances")
            } else {
                SavedUsageRefreshButton(account: account, iconOnly: true)
            }
        }
        .frame(width: 24, height: 24)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private var loginActions: some View {
        if let login {
            if expired {
                Button { Task { await store.reconnectLogin(login) } } label: { actionLabel("Reconnect") }
                    .buttonStyle(.borderedProminent).disabled(blocked)
            } else if current {
                Text("Current").font(.callout.weight(.medium)).foregroundStyle(.indigo)
                    .frame(width: 90, height: 24)
                    .background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            } else {
                Button { Task { await store.switchLogin(id: login.id) } } label: { actionLabel("Switch") }
                    .help("Switch to \(email) and reopen Codex").disabled(blocked)
            }
        } else if current {
            Button { Task { await store.saveCurrentLogin() } } label: { actionLabel("Save Login") }
                .disabled(blocked)
        } else if let account, !account.email.isEmpty {
            Button { Task { await store.addLogin(for: account) } } label: { actionLabel("Connect") }
                .disabled(blocked)
        }
    }

    private func actionLabel(_ title: String) -> some View {
        Text(title).frame(width: 66)
    }

    private var options: some View {
        Menu {
            if let login, !expired {
                Button(current ? "Reconnect" : "Reconnect…") { Task { await store.reconnectLogin(login) } }.disabled(blocked)
            }
            if let account {
                if WeeklyReserve.key(account) != nil {
                    Toggle("5% weekly reserve", isOn: Binding(get: { store.reserve.enabled(account) },
                        set: { store.setReserve($0, for: account) }))
                        .disabled(store.isManagingLogin || store.checkingReserve)
                    Divider()
                }
                Button("Move Up") { store.moveAccount(id: account.id, by: -1) }
                    .disabled(store.accounts.first?.id == account.id)
                Button("Move Down") { store.moveAccount(id: account.id, by: 1) }
                    .disabled(store.accounts.last?.id == account.id)
            }
            if login != nil {
                Divider()
                Button("Forget Login…", role: .destructive) { confirmingForget = true }.disabled(blocked)
            }
        } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .frame(width: 24, height: 24)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel("Options for \(email)").help("Account options")
    }
}
