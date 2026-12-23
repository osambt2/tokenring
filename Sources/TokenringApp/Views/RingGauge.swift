import SwiftUI
import TokenringCore

/// Two concentric rings: the 5-hour window outside, the weekly window inside.
struct RingGauge: View {
    let tint: Color
    let session: Double?
    let weekly: Double?
    var isStale = false
    var size: CGFloat = 96

    private var outerWidth: CGFloat { size * 0.105 }
    private var innerWidth: CGFloat { size * 0.075 }
    private var gap: CGFloat { size * 0.045 }

    var body: some View {
        ZStack {
            ring(value: session, width: outerWidth, color: levelColor(session, base: tint))
            ring(value: weekly, width: innerWidth, color: levelColor(weekly, base: tint).opacity(0.75))
                .padding(outerWidth + gap)

            VStack(spacing: 0) {
                Text(session.map(formatPercent) ?? "–")
                    .font(.system(size: size * 0.2, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: session ?? 0))
                Text("5h")
                    .font(.system(size: size * 0.1, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .saturation(isStale ? 0 : 1)
        .opacity(isStale ? 0.55 : 1)
        .animation(.spring(duration: 0.8, bounce: 0.15), value: session)
        .animation(.spring(duration: 0.8, bounce: 0.15), value: weekly)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private func ring(value: Double?, width: CGFloat, color: Color) -> some View {
        let fraction = CGFloat(min(100, max(0, value ?? 0)) / 100)
        return ZStack {
            Circle()
                .stroke(color.opacity(0.16), lineWidth: width)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(
                    AngularGradient(
                        colors: [color.opacity(0.55), color],
                        center: .center,
                        startAngle: .degrees(0),
                        endAngle: .degrees(360 * Double(max(fraction, 0.01)))
                    ),
                    style: StrokeStyle(lineWidth: width, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(fraction > 0 ? 0.35 : 0), radius: width * 0.6)
        }
        .padding(width / 2)
    }

    private var accessibilityText: String {
        let s = session.map { "5-hour window \(formatPercent($0)) used" } ?? "5-hour window unknown"
        let w = weekly.map { "weekly window \(formatPercent($0)) used" } ?? "weekly window unknown"
        return "\(s), \(w)\(isStale ? ", out of date" : "")"
    }
}

/// 24 hourly bars of token use.
struct Sparkline: View {
    let values: [Int]
    let tint: Color

    var body: some View {
        let peak = max(1, values.max() ?? 1)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                let fraction = CGFloat(value) / CGFloat(peak)
                Capsule(style: .continuous)
                    .fill(
                        value == 0
                            ? AnyShapeStyle(Color.secondary.opacity(0.18))
                            : AnyShapeStyle(LinearGradient(colors: [tint.opacity(0.55), tint], startPoint: .bottom, endPoint: .top))
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: value == 0 ? 2 : max(3, fraction * 34))
                    .opacity(index == values.count - 1 ? 1 : 0.9)
            }
        }
        .frame(height: 34, alignment: .bottom)
        .animation(.easeOut(duration: 0.5), value: values)
        .accessibilityLabel("Token use per hour over the last 24 hours")
    }
}
