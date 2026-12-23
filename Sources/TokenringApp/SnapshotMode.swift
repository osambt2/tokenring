import AppKit
import SwiftUI
import TokenringCore

/// Developer aid: `Tokenring --snapshot <folder>` renders the popover and the
/// menu bar item with live data to PNG files, then quits. It's used to check
/// layout without clicking through the UI. Offscreen rendering can't show real
/// glass, so cards appear over a stand-in backdrop.
@MainActor
enum SnapshotMode {
    static var outputFolder: URL? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--snapshot"), args.indices.contains(index + 1) else { return nil }
        return URL(fileURLWithPath: args[index + 1], isDirectory: true)
    }

    static func run(model: AppModel, into folder: URL) {
        Task { @MainActor in
            await model.refresh()
            _ = await model.pollClaudeLimits()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            for scheme in [ColorScheme.dark, .light] {
                let name = scheme == .dark ? "dark" : "light"
                let popover = PopoverView(model: model)
                    .background(
                        LinearGradient(
                            colors: scheme == .dark
                                ? [Color(red: 0.13, green: 0.12, blue: 0.20), Color(red: 0.08, green: 0.16, blue: 0.20)]
                                : [Color(red: 0.93, green: 0.92, blue: 0.97), Color(red: 0.88, green: 0.94, blue: 0.95)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .environment(\.colorScheme, scheme)
                write(popover, to: folder.appendingPathComponent("popover-\(name).png"))

                model.showingSettings = true
                write(popover, to: folder.appendingPathComponent("settings-\(name).png"))
                model.showingSettings = false
            }

            let label = MenuBarRenderer.image(items: model.menuBarItems(now: Date()), style: model.settings.menuBarStyle)
            for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                write(nsImage: label, appearance: NSAppearance(named: appearance)!,
                      to: folder.appendingPathComponent("menubar-\(name).png"))
            }
            print("Snapshots written to \(folder.path)")
            exit(0)
        }
    }

    private static func write(_ view: some View, to url: URL) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: url)
    }

    private static func write(nsImage: NSImage, appearance: NSAppearance, to url: URL) {
        let scale: CGFloat = 4
        let size = NSSize(width: nsImage.size.width + 16, height: 26)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        appearance.performAsCurrentDrawingAppearance {
            (appearance.name == .darkAqua ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
            NSRect(origin: .zero, size: size).fill()
            nsImage.draw(in: NSRect(x: 8, y: (size.height - nsImage.size.height) / 2,
                                    width: nsImage.size.width, height: nsImage.size.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
