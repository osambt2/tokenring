import Foundation
import Observation
import TokenringCore

/// User preferences, saved in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    enum MenuBarStyle: String, CaseIterable, Identifiable {
        case ringAndPercent
        case ring
        case percent

        var id: String { rawValue }

        var title: String {
            switch self {
            case .ringAndPercent: "Ring + %"
            case .ring: "Ring"
            case .percent: "%"
            }
        }
    }

    private enum Key {
        static let showClaude = "showClaude"
        static let showCodex = "showCodex"
        static let useClaudeEndpoint = "useClaudeEndpoint"
        static let menuBarStyle = "menuBarStyle"
    }

    @ObservationIgnored private let defaults: UserDefaults

    let claudeInstalled: Bool
    let codexInstalled: Bool

    var showClaude: Bool { didSet { defaults.set(showClaude, forKey: Key.showClaude) } }
    var showCodex: Bool { didSet { defaults.set(showCodex, forKey: Key.showCodex) } }
    var useClaudeEndpoint: Bool { didSet { defaults.set(useClaudeEndpoint, forKey: Key.useClaudeEndpoint) } }
    var menuBarStyle: MenuBarStyle { didSet { defaults.set(menuBarStyle.rawValue, forKey: Key.menuBarStyle) } }

    init(defaults: UserDefaults = .standard, locations: DataLocations = .standard()) {
        self.defaults = defaults
        claudeInstalled = locations.isPresent(.claude)
        codexInstalled = locations.isPresent(.codex)

        // First launch: turn on whichever tools are installed (Claude if neither is).
        if defaults.object(forKey: Key.showClaude) == nil && defaults.object(forKey: Key.showCodex) == nil {
            let neither = !claudeInstalled && !codexInstalled
            defaults.set(claudeInstalled || neither, forKey: Key.showClaude)
            defaults.set(codexInstalled, forKey: Key.showCodex)
        }
        showClaude = defaults.bool(forKey: Key.showClaude)
        showCodex = defaults.bool(forKey: Key.showCodex)
        // Off until the user turns it on: it reads Claude Code's saved login and calls an unofficial endpoint.
        useClaudeEndpoint = defaults.object(forKey: Key.useClaudeEndpoint) as? Bool ?? false
        menuBarStyle = defaults.string(forKey: Key.menuBarStyle).flatMap(MenuBarStyle.init(rawValue:)) ?? .ringAndPercent
    }

    /// Enabled tools in display order (Claude first).
    var enabledProviders: [Provider] {
        Provider.allCases.filter(isEnabled)
    }

    func isEnabled(_ provider: Provider) -> Bool {
        provider == .claude ? showClaude : showCodex
    }

    func isInstalled(_ provider: Provider) -> Bool {
        provider == .claude ? claudeInstalled : codexInstalled
    }

    /// Sets visibility, but never lets the last enabled tool be turned off:
    /// with nothing enabled the menu bar item would be empty and unclickable.
    @discardableResult
    func setEnabled(_ provider: Provider, _ enabled: Bool) -> Bool {
        if !enabled && enabledProviders == [provider] { return false }
        switch provider {
        case .claude: showClaude = enabled
        case .codex: showCodex = enabled
        }
        return true
    }
}
