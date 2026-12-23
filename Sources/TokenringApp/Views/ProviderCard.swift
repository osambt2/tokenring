import AppKit
import SwiftUI
import TokenringCore

struct ProviderCard: View {
    let card: ProviderCardModel
    let now: Date
    let model: AppModel

    private var tint: Color { card.provider.tint }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                RingGauge(
                    tint: tint,
                    session: card.session?.percent,
                    weekly: card.weekly?.percent,
                    isStale: card.isStale
                )

                VStack(alignment: .leading, spacing: 8) {
                    titleRow
                    WindowRow(label: "5-hour", window: card.session, tint: tint, isStale: card.isStale, now: now)
                    WindowRow(label: "Weekly", window: card.weekly, tint: tint.opacity(0.75), isStale: card.isStale, now: now)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            statusRow

            if let command = card.refreshCommand {
                RefreshHint(command: command, needsLogin: card.needsLogin, copied: model.copiedCommand == command) {
                    model.copyToPasteboard(command)
                }
            }

            Divider().opacity(0.5)

            TodayStrip(usage: card.usage, tint: tint)
        }
        .card()
    }

    private var titleRow: some View {
        HStack(spacing: 6) {
            Image(systemName: card.provider.symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(tint)
            Text(card.provider.displayName)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
            if let plan = card.plan {
                Text(plan.capitalized)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(tint.opacity(0.18), in: Capsule())
                    .foregroundStyle(tint)
            }
        }
    }

    private var statusRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: card.statusIsWarning ? "exclamationmark.triangle.fill" : "clock")
                .font(.system(size: 10))
                .foregroundStyle(card.statusIsWarning ? AnyShapeStyle(Theme.amber) : AnyShapeStyle(.tertiary))
            Text(card.status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WindowRow: View {
    let label: String
    let window: WindowDisplay?
    let tint: Color
    let isStale: Bool
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Circle()
                    .fill(levelColor(window?.percent, base: tint))
                    .frame(width: 6, height: 6)
                    .saturation(isStale ? 0 : 1)
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                Spacer(minLength: 4)
                Text(window.map { formatPercent($0.percent) } ?? "–")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: window?.percent ?? 0))
            }
            Text(detail)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
        }
    }

    private var detail: String {
        guard let window else { return "Not available yet" }
        if window.wasReset { return "Reset since it was last seen" }
        guard let resetsAt = window.resetsAt else { return "Reset time unknown" }
        let remaining = resetsAt.timeIntervalSince(now)
        if remaining <= 0 { return "Resetting now" }
        if remaining < 24 * 3_600 { return "Resets in \(TokenFormat.duration(remaining))" }
        return "Resets \(resetsAt.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"
    }
}

private struct RefreshHint: View {
    let command: String
    let needsLogin: Bool
    let copied: Bool
    let copy: () -> Void

    private func code(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            if needsLogin {
                Text("Run")
                code(command)
                Text("in Terminal, then")
                code(ClaudeLimitsError.loginCommand)
            } else {
                Text("Run")
                code(command)
                Text("once in Terminal to refresh it")
            }
            Spacer(minLength: 0)
            Button(action: copy) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .help("Copy command")
            .accessibilityLabel("Copy command")
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct TodayStrip: View {
    let usage: ProviderUsage?
    let tint: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Today")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(usage.map { TokenFormat.compact($0.today.usage.total) } ?? "–")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    + Text(" tokens")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 3) {
                Sparkline(values: usage?.last24Hours ?? Array(repeating: 0, count: 24), tint: tint)
                    .frame(width: 132)
                Text("Last 24 hours")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var subtitle: String {
        guard let today = usage?.today, today.responses > 0 else { return "No activity yet today" }
        let responses = "\(today.responses) response\(today.responses == 1 ? "" : "s")"
        if let top = today.byModel.max(by: { $0.value.total < $1.value.total })?.key {
            return "\(responses) · \(Self.shortModel(top))"
        }
        return responses
    }

    /// "claude-opus-5-5" → "opus-5.5"
    static func shortModel(_ model: String) -> String {
        var name = model.hasPrefix("claude-") ? String(model.dropFirst("claude-".count)) : model
        if let match = name.firstMatch(of: /-(\d+)-(\d+)$/) {
            name.replaceSubrange(match.range, with: "-\(match.1).\(match.2)")
        }
        return name
    }
}
