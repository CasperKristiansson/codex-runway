import AppKit
import SwiftUI

private enum ReserveStyle {
    static let violet = Color(red: 0.34, green: 0.31, blue: 0.84)
    static let amber = Color(red: 0.65, green: 0.32, blue: 0.04)
    static let ink = Color(red: 0.11, green: 0.13, blue: 0.21)
    static let muted = Color(red: 0.36, green: 0.39, blue: 0.48)
}

extension WeeklyReserve.Notice {
    var balance: String {
        reading.remaining.formatted(.number.precision(.fractionLength(0...2))) + "% left"
    }

    var explanation: String {
        switch outcome {
        case .quit: "ChatGPT closed. You can reopen it for chat. Runway won’t quit it again this week."
        case .alreadyClosed: "ChatGPT was already closed. You can reopen it for chat."
        case .requested, .unconfirmed: "Runway couldn’t confirm that ChatGPT closed. Check for running agents before switching."
        }
    }
}

struct WeeklyReserveCard: View {
    @EnvironmentObject private var store: RunwayStore
    let account: CodexAccount

    var body: some View {
        let enabled = store.reserve.enabled(account)
        let notice = enabled ? store.reserve.notice(account) : nil
        let color = notice != nil ? ReserveStyle.amber : enabled ? ReserveStyle.violet : ReserveStyle.muted
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: notice != nil ? "exclamationmark.shield.fill" : enabled ? "checkmark.shield.fill" : "shield")
                .font(.system(size: 20, weight: .medium))
                .frame(width: 40, height: 40)
                .foregroundStyle(color)
                .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Weekly reserve").font(.system(size: 15, weight: .semibold)).foregroundStyle(ReserveStyle.ink)
                    Text(notice == nil ? "5%" : "Limit reached")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(color.opacity(0.10), in: Capsule())
                    Text(account.displayEmail).font(.system(size: 12)).foregroundStyle(ReserveStyle.muted)
                        .lineLimit(1).truncationMode(.middle).help(account.displayEmail)
                }
                Text(notice?.explanation ?? "Runway quits ChatGPT once at 5% or less. You can reopen it for chat.")
                    .font(.system(size: 13)).foregroundStyle(ReserveStyle.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let notice {
                    Text("\(notice.balance) when triggered  ·  Resets \(notice.reading.reset.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(color)
                } else if enabled {
                    let recent = store.reserveReading
                    let verified = recent?.key == WeeklyReserve.key(account) && !store.loginRecoveryPending
                    Text(verified ? "Checks every 15 minutes, then every \(WeeklyReserve.frequentCheckMinutes) minutes at \(WeeklyReserve.frequentCheckThreshold)% or less." : "Waiting for a verified weekly reading.")
                        .font(.system(size: 12)).foregroundStyle(ReserveStyle.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("Weekly reserve for \(account.displayEmail)", isOn: Binding(
                get: { store.reserve.enabled(account) },
                set: { store.setReserve($0, for: account) }
            ))
            .toggleStyle(.switch).labelsHidden().tint(ReserveStyle.violet)
            .disabled(store.isManagingLogin || store.checkingReserve)
            .padding(.top, 1)
        }
        .padding(17)
        .background(.white, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(color.opacity(enabled ? 0.30 : 0.17)) }
    }
}

struct WeeklyReserveAlert: View {
    let email: String
    let notice: WeeklyReserve.Notice
    let dismiss: () -> Void
    let accounts: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 23)).foregroundStyle(ReserveStyle.amber)
                    .frame(width: 46, height: 46)
                    .background(ReserveStyle.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Weekly reserve reached").font(.system(size: 19, weight: .semibold))
                    Text(email).font(.system(size: 13)).foregroundStyle(ReserveStyle.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            HStack {
                Text(notice.balance).fontWeight(.semibold)
                Spacer()
                Text("Resets \(notice.reading.reset.formatted(date: .abbreviated, time: .shortened))")
            }
            .font(.system(size: 12)).foregroundStyle(ReserveStyle.amber)
            .padding(12).background(ReserveStyle.amber.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
            Text(notice.explanation + " Switch accounts to keep coding.")
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer()
                Button("Dismiss", action: dismiss).keyboardShortcut(.cancelAction)
                Button(action: accounts) {
                    Text("Open Accounts").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 15).frame(height: 32)
                        .background(ReserveStyle.violet, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .foregroundStyle(ReserveStyle.ink).tint(ReserveStyle.violet)
        .padding(24).frame(width: 434).background(.white).preferredColorScheme(.light)
    }
}
