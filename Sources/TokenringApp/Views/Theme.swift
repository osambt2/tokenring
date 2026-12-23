import AppKit
import SwiftUI
import TokenringCore

enum Theme {
    static let warningThreshold = 80.0
    static let criticalThreshold = 95.0

    static let amber = Color(red: 0.96, green: 0.66, blue: 0.20)
    static let red = Color(red: 0.94, green: 0.33, blue: 0.31)

    static let cardRadius: CGFloat = 18
}

extension Provider {
    /// Brand-neutral accent per tool: warm coral for Claude, teal for Codex.
    var tint: Color {
        switch self {
        case .claude: Color(red: 0.86, green: 0.49, blue: 0.35)
        case .codex: Color(red: 0.18, green: 0.73, blue: 0.60)
        }
    }

    var nsTint: NSColor {
        switch self {
        case .claude: NSColor(red: 0.86, green: 0.49, blue: 0.35, alpha: 1)
        case .codex: NSColor(red: 0.18, green: 0.73, blue: 0.60, alpha: 1)
        }
    }

    var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// The ring colour for a percentage: the tool's own tint, amber from 80%, red from 95%.
func levelColor(_ percent: Double?, base: Color) -> Color {
    guard let percent else { return base }
    if percent >= Theme.criticalThreshold { return Theme.red }
    if percent >= Theme.warningThreshold { return Theme.amber }
    return base
}

func levelNSColor(_ percent: Double?, base: NSColor) -> NSColor {
    guard let percent else { return base }
    if percent >= Theme.criticalThreshold { return NSColor(red: 0.94, green: 0.33, blue: 0.31, alpha: 1) }
    if percent >= Theme.warningThreshold { return NSColor(red: 0.96, green: 0.66, blue: 0.20, alpha: 1) }
    return base
}

func formatPercent(_ value: Double) -> String {
    value < 10 && value > 0 && value.rounded() != value
        ? value.formatted(.number.precision(.fractionLength(1))) + "%"
        : "\(Int(value.rounded()))%"
}

/// Header/footer buttons: a capsule that lights up on hover, tints when active,
/// and springs when pressed.
struct ChipButtonStyle: ButtonStyle {
    var isHovered: Bool
    var isActive = false
    var tint: Color = .primary
    var iconOnly = false

    func makeBody(configuration: Configuration) -> some View {
        let lit = isHovered || isActive
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, iconOnly ? 6 : 10)
            .padding(.vertical, iconOnly ? 6 : 5)
            .background(
                Capsule(style: .continuous)
                    .fill(isActive ? tint.opacity(0.18) : Color.primary.opacity(isHovered ? 0.09 : 0))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.primary.opacity(lit ? 0.08 : 0), lineWidth: 0.5)
            )
            .foregroundStyle(lit ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
            .scaleEffect(configuration.isPressed ? 0.92 : (isHovered ? 1.03 : 1))
            .contentShape(Capsule(style: .continuous))
            .animation(.spring(duration: 0.28, bounce: 0.45), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.16), value: isHovered)
            .animation(.easeOut(duration: 0.2), value: isActive)
    }
}

/// A card inside the popover. The popover itself is the glass layer, so cards
/// are a quiet tinted surface rather than glass on glass.
struct CardSurface: ViewModifier {
    var padding: CGFloat = 14

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        content
            .padding(padding)
            .background(Color.primary.opacity(0.055), in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
    }
}

extension View {
    func card(padding: CGFloat = 14) -> some View {
        modifier(CardSurface(padding: padding))
    }
}
