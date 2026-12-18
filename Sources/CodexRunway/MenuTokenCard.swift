import SwiftUI

struct MenuTokenCard: View {
    let profiles: [AccountProfile]
    private let blue = Color(red: 0.18, green: 0.40, blue: 0.79)

    var body: some View {
        TimelineView(.periodic(from: ProfileCalendar.calendar.startOfDay(for: .now), by: 86_400)) { context in
            let usage = MenuTokenUsage(profiles: profiles, now: context.date)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Last 7 days")
                            .font(.system(size: 12, weight: .semibold))
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(ProfileFormat.tokens(usage.weekly))
                                .font(.system(size: 30, weight: .semibold, design: .rounded))
                                .foregroundStyle(blue)
                            Text("tokens").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .help(range(usage.weekStart, usage.cutoff))
                    row("Monthly", usage.monthly)
                        .help(range(usage.monthStart, usage.cutoff))
                    row("Lifetime", usage.lifetime)
                        .help("Latest lifetime token total from saved History profiles")
                }
                .frame(width: 158, alignment: .leading)
                Spacer(minLength: 0)
                heatmap(usage)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func range(_ start: Date, _ end: Date) -> String {
        "\(ProfileFormat.day(start)) – \(ProfileFormat.day(end)) UTC"
    }

    private func row(_ title: String, _ tokens: Int64?) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(ProfileFormat.tokens(tokens)).fontWeight(.semibold)
        }
        .font(.system(size: 12))
    }

    private func heatmap(_ usage: MenuTokenUsage) -> some View {
        let peak = max(1, usage.days.compactMap(\.tokens).max() ?? 0)
        return HStack(alignment: .top, spacing: 3) {
            ForEach(0..<13, id: \.self) { week in
                VStack(spacing: 3) {
                    ForEach(usage.days[(week * 7)..<min(week * 7 + 7, usage.days.count)], id: \.date) { day in
                        cell(day, peak: peak, cutoff: usage.cutoff)
                    }
                }
            }
        }
    }

    private func cell(_ day: MenuTokenUsage.Day, peak: Int64, cutoff: Date) -> some View {
        let pending = day.date > cutoff
        let ratio = Double(day.tokens ?? 0) / Double(peak)
        let opacity = [0.0, 0.22, 0.43, 0.67, 1.0][Int(ceil(ratio * 4))]
        let shape = RoundedRectangle(cornerRadius: 2.5, style: .continuous)
        let value = day.tokens.map { "\(ProfileFormat.tokens($0)) tokens" } ?? "No data"
        let label = "\(ProfileFormat.day(day.date)) · \(pending ? "Report pending" : value)"
        return shape.fill(opacity == 0 ? Color(white: 0.94) : blue.opacity(opacity))
            .frame(width: 9, height: 9)
            .overlay {
                if pending {
                    Path { path in
                        for x in stride(from: -8.0, through: 8.0, by: 4.0) {
                            path.move(to: CGPoint(x: x, y: 9))
                            path.addLine(to: CGPoint(x: x + 9, y: 0))
                        }
                    }
                    .stroke(.secondary.opacity(0.65), lineWidth: 1)
                    .clipShape(shape)
                } else if day.date == cutoff {
                    shape.inset(by: -1).stroke(blue, lineWidth: 1)
                }
            }
            .help(label)
            .accessibilityLabel(label)
    }
}
