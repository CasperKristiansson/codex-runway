import SwiftUI

struct OverviewView: View {
    @EnvironmentObject private var store: RunwayStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Overview").font(.system(size: 24, weight: .medium))
                    Spacer()
                    Button(store.isRefreshing ? "Refreshing…" : "Refresh usage") {
                        Task { await store.refreshActiveAccount() }
                    }.disabled(store.loginActionsDisabled || store.loginRecoveryPending)
                }
                if let error = store.refreshError { Text(error).font(.caption).foregroundStyle(.red) }
                if store.activeAccountID == nil {
                    Text("Current sign-in is unknown until Runway refreshes or verifies it.").font(.caption).foregroundStyle(.secondary)
                }
                CapacityGraphView(expanded: true)
                if store.dashboardAccounts.isEmpty {
                    Text(store.accounts.isEmpty ? "Refresh to discover your signed-in account." : "Activate accounts in Settings to show them here.")
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 244), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(store.dashboardAccounts) { account in
                        OverviewAccountCard(account: account, isActive: account.id == store.activeAccountID)
                    }
                }
                if let message = store.loginStatusMessage {
                    Text(message).font(.caption).foregroundStyle(store.loginStatusIsError ? Color.red : .secondary)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }.background(.white)
    }
}

private struct OverviewAccountCard: View {
    let account: CodexAccount
    let isActive: Bool
    private let warning = Color(red: 0.65, green: 0.31, blue: 0.02)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let snapshot = account.latestSnapshot
            let resets = account.bankedResetDetails
            let count = resets?.remainingCount(at: now) ?? snapshot?.bankedResetCount
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(account.name).font(.body.weight(.semibold))
                        .lineLimit(1).help(account.name)
                    Text(account.planName).foregroundStyle(.secondary)
                        .lineLimit(1).help(account.planName)
                    Spacer(minLength: 0)
                    if isActive {
                        Text("Current").fontWeight(.medium).foregroundStyle(.indigo)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.indigo.opacity(0.10), in: Capsule())
                            .fixedSize()
                    } else {
                        SavedUsageRefreshButton(account: account, iconOnly: true)
                    }
                }.frame(height: 22)
                Text(account.displayEmail).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(account.displayEmail)
                if let snapshot {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(snapshot.remainingPercent(at: now), specifier: "%.0f")% left")
                            .font(.system(size: 16, weight: .semibold)).monospacedDigit()
                        Spacer()
                        let age = StatusDates.elapsed(since: snapshot.capturedAt, now: now)
                        Text(now.timeIntervalSince(snapshot.capturedAt) < 60 ? "Updated just now" : "Updated \(age) ago")
                            .foregroundStyle(.secondary)
                            .help("Last updated \(snapshot.capturedAt.formatted())")
                            .accessibilityLabel("Last updated \(snapshot.capturedAt.formatted())")
                    }
                    GeometryReader { frame in
                        Capsule().fill(.primary.opacity(0.08))
                            .overlay(alignment: .leading) {
                                Capsule().fill(Color.indigo.opacity(isActive ? 0.95 : 0.58))
                                    .frame(width: frame.size.width * snapshot.remainingPercent(at: now) / 100)
                            }
                    }
                    .frame(height: 5)
                    .padding(.vertical, 3)
                    .accessibilityHidden(true)
                    if let refill = snapshot.nextReset(at: now) {
                        detail("Refills") { Text(refill.formatted(.dateTime.day().month().hour().minute())) }
                            .help(StatusDates.reset(refill, now: now))
                    } else {
                        Text("Reset assumed · Next refill unknown").foregroundStyle(warning)
                    }
                } else {
                    Text("Not refreshed")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(.secondary)
                    Color.clear.frame(height: 11)
                    detail("Refills") { Text("Unknown") }
                }
                detail("Credits") { Text(account.creditBalance?.displayBalance ?? "Unavailable") }
                    .help(account.creditBalance.map { "Credits updated \($0.fetchedAt.formatted())" } ?? "Credits unavailable")
                detail("Banked resets") {
                    HStack(spacing: 4) {
                        Text(count.map(String.init) ?? "Unavailable")
                        if let expiry = resets?.earliestExpiry(at: now) {
                            Text("· Expires \(expiry.formatted(.dateTime.day().month()))")
                                .foregroundStyle(expiry.timeIntervalSince(now) <= 7 * 86_400 ? warning : .secondary)
                                .help("Earliest expiry \(expiry.formatted())")
                        }
                    }
                }
                .help(resets.map { "Resets updated \($0.fetchedAt.formatted())" } ?? "Reset details unavailable")
                if account.benefitsRefreshFailed == true {
                    Text("Credit or reset details may be outdated.").foregroundStyle(warning)
                }
            }
            .font(.caption)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(isActive ? Color.indigo.opacity(0.04) : .white, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isActive ? Color.indigo.opacity(0.55) : Color.primary.opacity(0.13))
                    .allowsHitTesting(false)
            }
        }
    }

    private func detail(_ label: String, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            value().monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

struct AccountBenefitsView: View {
    let account: CodexAccount

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let details = account.bankedResetDetails
            let count = details?.remainingCount(at: now) ?? account.latestSnapshot?.bankedResetCount
            let expiry = details?.earliestExpiry(at: now)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 18) {
                    LabeledContent("Credits", value: account.creditBalance?.displayBalance ?? "Unavailable")
                        .help(account.creditBalance.map { "Updated \($0.fetchedAt.formatted())" } ?? "Credits unavailable")
                    LabeledContent("Banked resets", value: count.map(String.init) ?? "Unavailable")
                        .help(details.map { "Updated \($0.fetchedAt.formatted())" } ?? "Details unavailable")
                    if let expiry {
                        Text("Earliest expiry \(expiry.formatted(date: .abbreviated, time: .shortened))")
                            .foregroundStyle(expiry.timeIntervalSince(now) <= 7 * 86_400 ? Color.orange : .secondary)
                    }
                }
                if let details, !details.resets.isEmpty {
                    DisclosureGroup("Reset details") {
                        ForEach(Array(details.resets.enumerated()), id: \.offset) { index, reset in
                            let status = reset.status == "available" && reset.expiresAt.map({ $0 <= now }) == true ? "Expired" : reset.status.capitalized
                            HStack(spacing: 16) {
                                Text("Reset \(index + 1) · \(status)\(reset.supportedByPlan == false ? " · Unsupported" : "")")
                                    .fontWeight(.medium)
                                Text("Granted \(reset.grantedAt?.formatted() ?? "—")")
                                Text("Expires \(reset.expiresAt?.formatted() ?? "—")")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                        }
                    }
                }
                if account.benefitsRefreshFailed == true {
                    Text("Credit or reset details could not refresh. Showing last saved values.").foregroundStyle(.orange)
                }
            }.font(.caption)
        }
    }
}
