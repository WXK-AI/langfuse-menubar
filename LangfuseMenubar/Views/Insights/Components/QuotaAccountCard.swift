import SwiftUI

/// One account's provider-reported quota windows, rendered independently of
/// activity. Windows come from the backend (5-hour, 7-day, monthly, wallet —
/// whatever the provider reports); nothing is hardcoded per provider and no
/// percentages are combined across accounts.
struct QuotaAccountCard: View {
    @ObservedObject var viewModel: InsightsViewModel
    let account: InsightsPreviewQuotaAccount

    var body: some View {
        InsightsPanel {
            VStack(alignment: .leading, spacing: 10) {
                header
                Divider()
                if account.windows.isEmpty {
                    emptyWindows
                } else {
                    ForEach(account.windows) { window in
                        QuotaWindowRow(window: window, now: viewModel.now)
                    }
                }
                footer
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                TruncatedLabel(text: account.displayName, font: .callout)
                    .fontWeight(.semibold)
                HStack(spacing: 6) {
                    Text(account.providerId)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let plan = account.planName {
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Text(plan)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 8)
            QuotaStateTag(
                state: viewModel.effectiveQuotaState(account),
                unconfirmedReset: viewModel.hasUnconfirmedReset(account)
            )
        }
    }

    private var emptyWindows: some View {
        InsightsEmptyState(
            systemImage: "gauge.with.dots.needle.0percent",
            title: emptyTitle,
            message: emptyMessage
        )
    }

    private var emptyTitle: String {
        switch viewModel.effectiveQuotaState(account) {
        case .authRequired: return "Sign in required"
        case .disconnected: return "Disconnected"
        case .rateLimited: return "Rate limited"
        default: return "No quota windows reported"
        }
    }

    private var emptyMessage: String {
        switch viewModel.effectiveQuotaState(account) {
        case .authRequired:
            return "This account needs authentication before its limits can be observed. Token usage is never used as a substitute."
        case .disconnected:
            return "Connect the source to observe this account's limits."
        case .rateLimited:
            return "The provider is limiting updates; the next refresh runs when allowed."
        default:
            return "The source did not return any limit windows for this account."
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: originIcon)
                    .font(.caption2)
                    .accessibilityHidden(true)
                Text(originText)
                    .font(.caption2)
            }
            .foregroundStyle(.tertiary)

            if let freshness = InsightsFormatting.freshnessText(observedAt: account.observedAt, now: viewModel.now) {
                Text(freshness)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                Text("No observation recorded")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var originIcon: String {
        switch account.origin {
        case .push: return "bolt.fill"
        case .poll: return "arrow.triangle.2.circlepath"
        case .session: return "clock.arrow.circlepath"
        case .manual: return "hand.raised"
        }
    }

    private var originText: String {
        switch account.origin {
        case .push: return "Live push update"
        case .poll: return "Polled update"
        case .session: return "Last observed during a session"
        case .manual: return "Manual value"
        }
    }
}

/// One provider-returned window: label, duration, used/remaining percentage,
/// and reset timing. The bar clamps at 100%; the reported text never does.
struct QuotaWindowRow: View {
    let window: InsightsPreviewQuotaWindow
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                if let duration = window.durationMinutes {
                    Text("· \(durationText(duration))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                percentageText
            }

            bar

            HStack {
                if let reset = InsightsFormatting.resetText(resetAt: window.resetAt, now: now) {
                    Text(reset)
                        .font(.caption2)
                        .foregroundStyle(resetIsOverdue ? .orange : .secondary)
                } else {
                    Text("Reset time not reported")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private var percentageText: some View {
        if let used = window.usedPercent {
            let remaining = InsightsFormatting.remainingPercent(usedPercent: used)
            Text("\(InsightsFormatting.percentString(used)) used")
                .font(InsightsTheme.monoCaption)
                .foregroundStyle(used > 100 ? .red : .primary)
            + Text(remaining.map { " · \(InsightsFormatting.percentString($0)) left" } ?? "")
                .font(InsightsTheme.monoCaption)
                .foregroundStyle(.secondary)
        } else {
            Text("Not reported")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private var bar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(InsightsTheme.quotaBarColor(usedPercent: window.usedPercent))
                    .frame(width: proxy.size.width * InsightsFormatting.clampedBarFraction(usedPercent: window.usedPercent))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private var resetIsOverdue: Bool {
        guard let resetAt = window.resetAt else { return false }
        return resetAt <= now
    }

    private func durationText(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        if minutes < 1440 {
            let hours = minutes / 60
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
        let days = minutes / 1440
        return days == 1 ? "1 day" : "\(days) days"
    }

    private var accessibilityText: String {
        var parts = [window.label]
        if let used = window.usedPercent {
            parts.append("\(InsightsFormatting.percentString(used)) used")
            if let remaining = InsightsFormatting.remainingPercent(usedPercent: used) {
                parts.append("\(InsightsFormatting.percentString(remaining)) remaining")
            }
            if used > 100 {
                parts.append("over the reported limit")
            }
        } else {
            parts.append("usage not reported")
        }
        if let reset = InsightsFormatting.resetText(resetAt: window.resetAt, now: now) {
            parts.append(reset)
        }
        return parts.joined(separator: ", ")
    }
}
