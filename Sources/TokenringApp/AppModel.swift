import AppKit
import Foundation
import Observation
import TokenringCore

/// One limit window, prepared for display.
struct WindowDisplay: Equatable {
    /// 0–100. Zero when the window has reset since it was recorded.
    let percent: Double
    let resetsAt: Date?
    /// The recorded window ended, so usage has started again from zero.
    let wasReset: Bool

    init(_ window: LimitWindow, now: Date) {
        if window.isExpired(now: now) {
            percent = 0
            resetsAt = nil
            wasReset = true
        } else {
            percent = min(100, max(0, window.usedPercent))
            resetsAt = window.resetsAt
            wasReset = false
        }
    }
}

/// Everything one provider card shows.
struct ProviderCardModel {
    let provider: Provider
    let plan: String?
    let session: WindowDisplay?
    let weekly: WindowDisplay?
    /// Showing last-known numbers that may be out of date.
    let isStale: Bool
    let status: String
    let statusIsWarning: Bool
    /// Command to suggest (with a copy button), e.g. `claude`.
    let refreshCommand: String?
    /// Also tell the user to type `/login` inside `claude`.
    var needsLogin = false
    let usage: ProviderUsage?
}

/// App state: owns the usage engine, the file watcher and the Claude limits poller.
@MainActor
@Observable
final class AppModel {
    let settings: AppSettings

    private(set) var snapshot: EngineSnapshot?
    private(set) var claudeLimits: LimitSnapshot?
    private(set) var claudeLimitsIssue: ClaudeLimitsError?
    private(set) var claudeLimitsCheckedAt: Date?

    // Popover UI state.
    var showingSettings = false
    private(set) var copiedCommand: String?
    /// The footer/header control under the pointer, for hover effects.
    private(set) var hoveredControl: String?

    enum RefreshFeedback: Equatable { case idle, syncing, done }
    /// Drives the Refresh button: spinning while syncing, a checkmark when done.
    private(set) var refreshFeedback: RefreshFeedback = .idle

    var isLoading: Bool { snapshot == nil }

    @ObservationIgnored private let locations: DataLocations
    @ObservationIgnored private let engine: UsageEngine
    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var limitsFailures = 0
    @ObservationIgnored private var limitsWakeUp: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var sleepGeneration = 0

    private static let claudeLimitsKey = "lastClaudeLimits"

    init(locations: DataLocations = .standard()) {
        self.locations = locations
        let settings = AppSettings(locations: locations)
        self.settings = settings
        self.engine = UsageEngine(locations: locations, providers: Set(settings.enabledProviders))
        if let data = UserDefaults.standard.data(forKey: Self.claudeLimitsKey) {
            claudeLimits = try? JSONDecoder().decode(LimitSnapshot.self, from: data)
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard loops.isEmpty else { return }

        let watcher = DirectoryWatcher(urls: [locations.claudeProjects, locations.codexSessions]) { [weak self] in
            Task { @MainActor in await self?.refresh() }
        }
        watcher.start()
        self.watcher = watcher

        // Safety net for missed file events, a folder created after launch, and countdowns.
        loops.append(Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        })
        loops.append(Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.pollClaudeLimits() else { return }
                await self?.sleepOrWake(for: delay)
            }
        })

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.watcher?.start()
                Task { await self?.refresh() }
                self?.checkClaudeLimitsSoon()
            }
        }
    }

    /// Reads new log lines. Calls that arrive mid-refresh are merged into one follow-up refresh.
    func refresh() async {
        if isRefreshing {
            refreshQueued = true
            return
        }
        isRefreshing = true
        repeat {
            refreshQueued = false
            snapshot = await engine.refresh()
        } while refreshQueued
        isRefreshing = false
    }

    /// Refresh triggered by opening the popover.
    func refreshNow() {
        Task { await refresh() }
        if let checked = claudeLimitsCheckedAt, Date().timeIntervalSince(checked) < 60 { return }
        checkClaudeLimitsSoon()
    }

    /// Refresh from the Refresh button: re-reads the logs and re-checks Claude limits,
    /// with visible feedback (the spin lasts at least 0.7 s so it never just flickers).
    func refreshFromButton() {
        guard refreshFeedback != .syncing else { return }
        refreshFeedback = .syncing
        let started = Date()
        Task {
            await refresh()
            if settings.showClaude && settings.useClaudeEndpoint {
                _ = await pollClaudeLimits()
            }
            let elapsed = Date().timeIntervalSince(started)
            if elapsed < 0.7 { try? await Task.sleep(for: .seconds(0.7 - elapsed)) }
            refreshFeedback = .done
            try? await Task.sleep(for: .seconds(1.4))
            if refreshFeedback == .done { refreshFeedback = .idle }
        }
    }

    func setHovered(_ control: String, _ hovering: Bool) {
        if hovering {
            hoveredControl = control
        } else if hoveredControl == control {
            hoveredControl = nil
        }
    }

    // MARK: - UI actions

    func copyToPasteboard(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copiedCommand = command
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if self?.copiedCommand == command { self?.copiedCommand = nil }
        }
    }

    // MARK: - Settings

    func setVisible(_ provider: Provider, _ visible: Bool) {
        guard settings.setEnabled(provider, visible) else { return }
        let enabled = Set(settings.enabledProviders)
        Task {
            await engine.setProviders(enabled)
            await refresh()
        }
        if provider == .claude && visible { checkClaudeLimitsSoon() }
    }

    func setUseClaudeEndpoint(_ enabled: Bool) {
        settings.useClaudeEndpoint = enabled
        if enabled {
            checkClaudeLimitsSoon()
        } else {
            claudeLimitsIssue = nil
        }
    }

    // MARK: - Claude limits

    private func checkClaudeLimitsSoon() {
        limitsWakeUp?.resume()
        limitsWakeUp = nil
    }

    /// Sleeps for `delay`, or until `checkClaudeLimitsSoon()` is called.
    private func sleepOrWake(for delay: Duration) async {
        sleepGeneration += 1
        let generation = sleepGeneration
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            limitsWakeUp = continuation
            Task { [weak self] in
                try? await Task.sleep(for: delay)
                // A timer from an earlier sleep must not cut a later sleep short.
                guard let self, self.sleepGeneration == generation else { return }
                self.checkClaudeLimitsSoon()
            }
        }
    }

    /// Fetches Claude limits once and returns how long to wait before the next try.
    func pollClaudeLimits() async -> Duration {
        guard settings.showClaude, settings.useClaudeEndpoint else { return .seconds(300) }
        let client = ClaudeLimitsClient()
        defer { claudeLimitsCheckedAt = Date() }
        do {
            let limits = try await Task.detached(priority: .utility) { try await client.fetch() }.value
            claudeLimits = limits
            claudeLimitsIssue = nil
            limitsFailures = 0
            if let data = try? JSONEncoder().encode(limits) {
                UserDefaults.standard.set(data, forKey: Self.claudeLimitsKey)
            }
            return .seconds(180)
        } catch let error as ClaudeLimitsError {
            claudeLimitsIssue = error
            switch error {
            case .credentialExpired, .credentialNotFound, .credentialMalformed, .signedOut:
                // No network involved: re-reading the Keychain is cheap.
                return .seconds(120)
            case .unauthorized:
                return .seconds(600)
            case .rateLimited:
                return .seconds(900)
            case .http, .network, .unexpectedResponse:
                limitsFailures += 1
                return .seconds(min(900, 60 * (1 << min(limitsFailures, 4))))
            }
        } catch {
            claudeLimitsIssue = .network(error.localizedDescription)
            limitsFailures += 1
            return .seconds(min(900, 60 * (1 << min(limitsFailures, 4))))
        }
    }

    // MARK: - View data

    func card(for provider: Provider, now: Date) -> ProviderCardModel {
        let usage = snapshot?.usage[provider]
        switch provider {
        case .codex:
            guard let limits = snapshot?.codexLimits else {
                return ProviderCardModel(
                    provider: .codex, plan: nil, session: nil, weekly: nil, isStale: false,
                    status: isLoading ? "Reading Codex logs…" : "Limits appear after your next Codex request",
                    statusIsWarning: false, refreshCommand: nil, usage: usage
                )
            }
            let age = now.timeIntervalSince(limits.capturedAt)
            return ProviderCardModel(
                provider: .codex,
                plan: limits.plan,
                session: limits.session.map { WindowDisplay($0, now: now) },
                weekly: limits.weekly.map { WindowDisplay($0, now: now) },
                isStale: false,
                status: "From your last Codex request, \(Self.ago(age))",
                statusIsWarning: false,
                refreshCommand: nil,
                usage: usage
            )

        case .claude:
            let session = claudeLimits?.session.map { WindowDisplay($0, now: now) }
            let weekly = claudeLimits?.weekly.map { WindowDisplay($0, now: now) }
            let plan = claudeLimits?.plan

            guard settings.useClaudeEndpoint else {
                return ProviderCardModel(
                    provider: .claude, plan: plan, session: nil, weekly: nil, isStale: false,
                    status: "Limits are off. Turn them on in Settings.",
                    statusIsWarning: false, refreshCommand: nil, usage: usage
                )
            }
            if let issue = claudeLimitsIssue {
                let updated = claudeLimits.map { " Showing numbers from \(Self.ago(now.timeIntervalSince($0.capturedAt)))." } ?? ""
                let status: String
                if issue.needsLogin {
                    status = "Limits need Claude Code signed in on this Mac."
                } else if issue.needsTerminalRefresh {
                    status = "Claude Code's saved login has expired."
                } else {
                    status = issue.description
                }
                return ProviderCardModel(
                    provider: .claude, plan: plan, session: session, weekly: weekly,
                    isStale: claudeLimits != nil,
                    status: status + updated,
                    statusIsWarning: true,
                    refreshCommand: (issue.needsTerminalRefresh || issue.needsLogin) ? ClaudeLimitsError.refreshCommand : nil,
                    needsLogin: issue.needsLogin,
                    usage: usage
                )
            }
            guard let limits = claudeLimits else {
                return ProviderCardModel(
                    provider: .claude, plan: nil, session: nil, weekly: nil, isStale: false,
                    status: "Checking limits…", statusIsWarning: false, refreshCommand: nil, usage: usage
                )
            }
            return ProviderCardModel(
                provider: .claude, plan: plan, session: session, weekly: weekly, isStale: false,
                status: "Updated \(Self.ago(now.timeIntervalSince(limits.capturedAt)))",
                statusIsWarning: false, refreshCommand: nil, usage: usage
            )
        }
    }

    /// The 5-hour percentage per enabled tool, for the menu bar item.
    func menuBarItems(now: Date) -> [(provider: Provider, percent: Double?)] {
        settings.enabledProviders.map { provider in
            let card = card(for: provider, now: now)
            return (provider, card.isStale ? nil : card.session?.percent)
        }
    }

    static func ago(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "just now" : "\(TokenFormat.duration(seconds)) ago"
    }
}
