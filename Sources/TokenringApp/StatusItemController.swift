import AppKit
import Observation
import SwiftUI
import TokenringCore

/// Owns the menu bar item and the popover panel.
///
/// This replaces SwiftUI's `MenuBarExtra`, which didn't shrink its window when
/// content got smaller (turning a tool off left the card stranded at the
/// bottom of a tall window), drew square corners, and could loop on label
/// updates. Here the panel:
/// - has rounded glass corners (`NSGlassEffectView` on macOS 26+, a vibrancy view on 14–15);
/// - sits just under the menu bar item and keeps its top edge there while it resizes;
/// - resizes to fit its content whenever the SwiftUI layout changes;
/// - closes on Esc, on a click outside, or when the item is clicked again.
@MainActor
final class StatusItemController: NSObject, NSWindowDelegate {
    private static let cornerRadius: CGFloat = 20
    private static let gapBelowMenuBar: CGFloat = 6

    private let model: AppModel
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var panel: PopoverPanel?
    private var hostingView: FittingHostingView<PopoverView>?
    private var outsideClickMonitor: Any?
    private var lastClosed = Date.distantPast
    private var resizeScheduled = false

    init(model: AppModel) {
        self.model = model
        super.init()
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
        }
        trackMenuBarImage()
    }

    // MARK: - Menu bar item

    /// Redraws the menu bar image whenever anything it depends on changes.
    private func trackMenuBarImage() {
        withObservationTracking {
            updateMenuBarImage()
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackMenuBarImage() }
        }
    }

    private func updateMenuBarImage() {
        let items = model.menuBarItems(now: Date())
        let image = MenuBarRenderer.image(items: items, style: model.settings.menuBarStyle)
        guard let button = statusItem.button else { return }
        if button.image !== image { button.image = image }
        button.setAccessibilityLabel(
            "Tokenring: " + items.map { "\($0.provider.displayName) \($0.percent.map(formatPercent) ?? "unknown")" }
                .joined(separator: ", ")
        )
    }

    // MARK: - Panel

    @objc private func togglePanel(_ sender: Any?) {
        if panel?.isVisible == true {
            closePanel()
        } else if Date().timeIntervalSince(lastClosed) > 0.25 {
            // A click on the item first takes focus from the panel, which closes it;
            // without this check the same click would immediately reopen it.
            openPanel()
        }
    }

    private func openPanel() {
        let panel = self.panel ?? makePanel()
        model.refreshNow()
        positionPanel(panel, animate: false)

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            panel.animator().alphaValue = 1
        }
        statusItem.button?.highlight(true)

        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.closePanel() }
        }
    }

    func closePanel() {
        guard let panel, panel.isVisible else { return }
        lastClosed = Date()
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        statusItem.button?.highlight(false)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                panel.orderOut(nil)
                panel.alphaValue = 1
                self.model.showingSettings = false
            }
        })
    }

    private func makePanel() -> PopoverPanel {
        let hosting = FittingHostingView(rootView: PopoverView(model: model))
        hosting.onIntrinsicSizeChange = { [weak self] in self?.scheduleResize() }
        self.hostingView = hosting

        let background = Self.makeRoundedBackground(containing: hosting, cornerRadius: Self.cornerRadius)
        let panel = PopoverPanel(contentView: background)
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.closePanel() }
        self.panel = panel
        return panel
    }

    /// Keeps the panel's top edge just under the menu bar item while its height follows the content.
    private func positionPanel(_ panel: NSPanel, animate: Bool) {
        guard let hosting = hostingView,
              let button = statusItem.button,
              let buttonWindow = button.window
        else { return }

        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? .zero

        var x = buttonFrame.midX - size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        let top = min(buttonFrame.minY, visible.maxY) - Self.gapBelowMenuBar
        let frame = NSRect(x: x.rounded(), y: (top - size.height).rounded(), width: size.width, height: size.height)

        if panel.frame != frame {
            panel.setFrame(frame, display: true, animate: animate && panel.isVisible)
        }
    }

    private func scheduleResize() {
        guard !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeScheduled = false
            if let panel = self.panel { self.positionPanel(panel, animate: true) }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        closePanel()
    }

    // MARK: - Background

    private static func makeRoundedBackground(containing content: NSView, cornerRadius: CGFloat) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            return glass
        }
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = roundedMask(cornerRadius: cornerRadius)
        content.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return effect
    }

    /// A stretchable rounded-rectangle mask for the vibrancy view.
    private static func roundedMask(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        return image
    }
}

/// Borderless, non-activating panel: it takes keyboard focus for Esc and the
/// controls without pulling the user out of the app they're in.
final class PopoverPanel: NSPanel {
    var onEscape: (() -> Void)?

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 368, height: 400),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        self.contentView = contentView
        isFloatingPanel = true
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

/// Reports when the SwiftUI content's natural size changes, so the panel can follow it.
final class FittingHostingView<Content: View>: NSHostingView<Content> {
    var onIntrinsicSizeChange: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onIntrinsicSizeChange?()
    }
}
