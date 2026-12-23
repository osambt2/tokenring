import AppKit
import SwiftUI
import TokenringCore

/// Draws the whole menu bar item (rings and percentages) as one cached image.
/// `StatusItemController` sets it on the status item button and redraws it
/// only when what it shows changes.
@MainActor
enum MenuBarRenderer {
    private static var cache: [String: NSImage] = [:]

    private static let ringSize: CGFloat = 15
    private static let ringTextGap: CGFloat = 3
    private static let itemGap: CGFloat = 8
    private static let height: CGFloat = 18
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)

    static func image(items: [(provider: Provider, percent: Double?)], style: AppSettings.MenuBarStyle) -> NSImage {
        let key = style.rawValue + "|" + items.map { item in
            "\(item.provider.rawValue):\(item.percent.map { String(Int($0.rounded())) } ?? "-")"
        }.joined(separator: ",")
        if let cached = cache[key] { return cached }

        let showRing = style != .percent
        let showText = style != .ring
        let texts = items.map { item in item.percent.map(formatPercent) ?? "–" }
        let textWidths = texts.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }

        var width: CGFloat = 0
        for index in items.indices {
            if index > 0 { width += itemGap }
            if showRing { width += ringSize }
            if showRing && showText { width += ringTextGap }
            if showText { width += textWidths[index] }
        }
        width = max(width, ringSize)

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            var x: CGFloat = 0
            for (index, item) in items.enumerated() {
                if index > 0 { x += itemGap }
                if showRing {
                    drawRing(in: NSRect(x: x, y: (rect.height - ringSize) / 2, width: ringSize, height: ringSize),
                             percent: item.percent, tint: item.provider.nsTint)
                    x += ringSize
                }
                if showRing && showText { x += ringTextGap }
                if showText {
                    let text = texts[index] as NSString
                    let size = text.size(withAttributes: [.font: font])
                    // labelColor is resolved when the status item draws, so it follows a light or dark menu bar.
                    text.draw(at: NSPoint(x: x, y: (rect.height - size.height) / 2),
                              withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
                    x += textWidths[index]
                }
            }
            return true
        }
        image.isTemplate = false
        if cache.count > 200 { cache.removeAll() }
        cache[key] = image
        return image
    }

    private static func drawRing(in rect: NSRect, percent: Double?, tint: NSColor) {
        let lineWidth: CGFloat = 2.3
        let inset = rect.insetBy(dx: lineWidth / 2 + 0.25, dy: lineWidth / 2 + 0.25)
        let center = NSPoint(x: inset.midX, y: inset.midY)
        let radius = inset.width / 2

        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        track.lineWidth = lineWidth
        if percent == nil { track.setLineDash([1.6, 1.6], count: 2, phase: 0) }
        NSColor.labelColor.withAlphaComponent(0.25).setStroke()
        track.stroke()

        guard let percent, percent >= 0.5 else { return }
        let fraction = CGFloat(min(100, percent)) / 100
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * fraction, clockwise: true)
        arc.lineWidth = lineWidth
        arc.lineCapStyle = .round
        levelNSColor(percent, base: tint).setStroke()
        arc.stroke()
    }
}
