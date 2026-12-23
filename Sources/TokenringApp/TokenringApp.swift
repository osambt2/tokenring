import AppKit
import SwiftUI
import TokenringCore

@main
struct TokenringApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The menu bar item and its panel are managed in AppKit by StatusItemController.
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar only: no Dock icon, even when run outside the .app bundle.
        NSApp.setActivationPolicy(.accessory)

        let model = AppModel()
        self.model = model
        if let folder = SnapshotMode.outputFolder {
            SnapshotMode.run(model: model, into: folder)
            return
        }
        model.start()
        statusItem = StatusItemController(model: model)
    }
}
