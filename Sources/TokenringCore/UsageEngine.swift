import Foundation

/// Usage figures for one provider, ready for display.
public struct ProviderUsage: Sendable, Equatable {
    public let today: UsageSummary
    /// Token totals per hour for the last 24 hours, oldest first.
    public let last24Hours: [Int]
    public let filesWatched: Int

    public init(today: UsageSummary, last24Hours: [Int], filesWatched: Int) {
        self.today = today
        self.last24Hours = last24Hours
        self.filesWatched = filesWatched
    }
}

/// Everything the UI needs after one refresh.
public struct EngineSnapshot: Sendable, Equatable {
    public let generatedAt: Date
    public let usage: [Provider: ProviderUsage]
    /// Latest Codex limits from the logs, if any were ever recorded.
    public let codexLimits: LimitSnapshot?
    /// How long the refresh took.
    public let duration: TimeInterval

    public init(generatedAt: Date, usage: [Provider: ProviderUsage], codexLimits: LimitSnapshot?, duration: TimeInterval) {
        self.generatedAt = generatedAt
        self.usage = usage
        self.codexLimits = codexLimits
        self.duration = duration
    }
}

/// Keeps the usage ledger in sync with the log folders, reading only what's new.
///
/// Call `refresh()` whenever something may have changed: on a file system
/// event, a timer or wake from sleep. Each call checks every log file's size
/// and identity (inode) and reads only the bytes appended since last time. A
/// file that shrank or was replaced is read again from the start.
public actor UsageEngine {
    private struct FileState {
        var inode: UInt64?
        var offset: UInt64
    }

    private struct CodexFileState {
        var inode: UInt64?
        var offset: UInt64
        var parser: CodexSessionParser
    }

    public let locations: DataLocations
    public private(set) var providers: Set<Provider>

    private var ledger = UsageLedger()
    private var claudeFiles: [String: FileState] = [:]
    private var codexFiles: [String: CodexFileState] = [:]
    private var codexLimits: [String: LimitSnapshot] = [:]

    public init(locations: DataLocations = .standard(), providers: Set<Provider> = Set(Provider.allCases)) {
        self.locations = locations
        self.providers = providers
    }

    /// Changes which providers are tracked. Data for a provider that is
    /// switched off is dropped, so a hidden tool costs nothing.
    public func setProviders(_ newValue: Set<Provider>) {
        for removed in providers.subtracting(newValue) {
            switch removed {
            case .claude: claudeFiles.removeAll()
            case .codex:
                for path in codexFiles.keys { ledger.replaceEvents(fromSource: path, with: []) }
                codexFiles.removeAll()
                codexLimits.removeAll()
            }
        }
        if !newValue.contains(.claude) {
            ledger.removeEvents(of: .claude)
        }
        providers = newValue
    }

    @discardableResult
    public func refresh(now: Date = Date()) -> EngineSnapshot {
        let started = Date()
        if providers.contains(.claude) { refreshClaude() }
        if providers.contains(.codex) { refreshCodex() }

        let today = DateInterval.lastDays(1, now: now)
        var usage: [Provider: ProviderUsage] = [:]
        for provider in providers {
            usage[provider] = ProviderUsage(
                today: ledger.summary(for: provider, in: today),
                last24Hours: ledger.hourlyTotals(for: provider, now: now),
                filesWatched: provider == .claude ? claudeFiles.count : codexFiles.count
            )
        }
        return EngineSnapshot(
            generatedAt: now,
            usage: usage,
            codexLimits: providers.contains(.codex) ? primaryCodexLimits : nil,
            duration: Date().timeIntervalSince(started)
        )
    }

    /// Totals for any period, for example the probe's `--days 7`.
    public func summary(for provider: Provider, in interval: DateInterval) -> UsageSummary {
        ledger.summary(for: provider, in: interval)
    }

    public var uniqueResponses: Int { ledger.events.count }

    public var primaryCodexLimits: LimitSnapshot? {
        codexLimits["codex"] ?? codexLimits.values.max { $0.capturedAt < $1.capturedAt }
    }

    // MARK: - Claude

    private func refreshClaude() {
        let files = JSONLines.files(under: locations.claudeProjects)
        let present = Set(files.map(\.path))
        claudeFiles = claudeFiles.filter { present.contains($0.key) }

        for file in files {
            let path = file.path
            let (inode, size) = Self.identity(of: file)
            var state = claudeFiles[path] ?? FileState(inode: inode, offset: 0)
            if state.inode != inode || size < state.offset {
                state = FileState(inode: inode, offset: 0)
            }
            guard size > state.offset else {
                claudeFiles[path] = state
                continue
            }
            // Claude logs are append-only and event ids are global, so
            // re-reading a replaced file adds nothing twice.
            if let result = try? ClaudeLogParser.parse(file: file, from: state.offset) {
                ledger.add(result.events)
                state.offset = result.nextOffset
            }
            claudeFiles[path] = state
        }
    }

    // MARK: - Codex

    private func refreshCodex() {
        let files = JSONLines.files(under: locations.codexSessions)
        let present = Set(files.map(\.path))
        for removed in codexFiles.keys where !present.contains(removed) {
            ledger.replaceEvents(fromSource: removed, with: [])
            codexFiles.removeValue(forKey: removed)
        }

        for file in files {
            let path = file.path
            let (inode, size) = Self.identity(of: file)
            let fileID = file.deletingPathExtension().lastPathComponent
            var state = codexFiles[path] ?? CodexFileState(inode: inode, offset: 0, parser: CodexSessionParser(fileID: fileID))
            if state.inode != inode || size < state.offset {
                state = CodexFileState(inode: inode, offset: 0, parser: CodexSessionParser(fileID: fileID))
            }
            guard size > state.offset else {
                codexFiles[path] = state
                continue
            }
            var parser = state.parser
            if let next = try? JSONLines.forEachLine(in: file, from: state.offset, { parser.consume(line: $0) }) {
                state.offset = next
                state.parser = parser
                ledger.replaceEvents(fromSource: path, with: parser.events)
                for (id, snapshot) in parser.limits {
                    if let existing = codexLimits[id], existing.capturedAt >= snapshot.capturedAt { continue }
                    codexLimits[id] = snapshot
                }
            }
            codexFiles[path] = state
        }
    }

    // MARK: - Helpers

    private static func identity(of url: URL) -> (inode: UInt64?, size: UInt64) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return (nil, 0) }
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        return (inode, size)
    }
}
