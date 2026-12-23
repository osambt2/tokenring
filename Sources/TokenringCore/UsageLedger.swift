import Foundation

/// Token totals over some period.
public struct UsageSummary: Sendable, Equatable {
    public var usage: TokenUsage = .zero
    public var responses: Int = 0
    public var byModel: [String: TokenUsage] = [:]
    public var byProject: [String: TokenUsage] = [:]

    public init() {}
}

/// De-duplicated store of usage events, with period queries.
public struct UsageLedger: Sendable {
    public private(set) var events: [String: UsageEvent] = [:]
    /// Lines that repeated an event already in the ledger.
    public private(set) var duplicatesSkipped = 0
    private var idsBySource: [String: Set<String>] = [:]

    public init() {}

    /// Adds events. When an id repeats, the copy with the most tokens is kept,
    /// because a partial streaming line can carry a lower output count than the final one.
    public mutating func add<S: Sequence>(_ newEvents: S) where S.Element == UsageEvent {
        for event in newEvents {
            if let existing = events[event.id] {
                duplicatesSkipped += 1
                if event.usage.total > existing.usage.total { events[event.id] = event }
            } else {
                events[event.id] = event
            }
        }
    }

    /// Replaces every event previously added from `source` with `newEvents`.
    ///
    /// Codex files are re-derived as a whole: the parser may switch from
    /// running-total deltas to per-response records partway through a file,
    /// so the old events of that file are removed before the new ones are added.
    public mutating func replaceEvents(fromSource source: String, with newEvents: [UsageEvent]) {
        for id in idsBySource[source] ?? [] {
            events.removeValue(forKey: id)
        }
        var ids = Set<String>()
        for event in newEvents {
            ids.insert(event.id)
            if let existing = events[event.id], existing.usage.total >= event.usage.total { continue }
            events[event.id] = event
        }
        idsBySource[source] = ids
    }

    /// Removes every event of `provider`, keeping the rest (and their source bookkeeping).
    public mutating func removeEvents(of provider: Provider) {
        let removed = Set(events.values.lazy.filter { $0.provider == provider }.map(\.id))
        guard !removed.isEmpty else { return }
        events = events.filter { !removed.contains($0.key) }
        idsBySource = idsBySource.compactMapValues { ids in
            let kept = ids.subtracting(removed)
            return kept.isEmpty ? nil : kept
        }
    }

    /// Token totals per clock hour for the last `hours` hours, oldest first.
    /// The last bucket is the current, still-running hour.
    public func hourlyTotals(for provider: Provider, hours: Int = 24, now: Date = Date(), calendar: Calendar = .current) -> [Int] {
        let count = max(1, hours)
        let currentHour = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        let start = currentHour.addingTimeInterval(-Double(count - 1) * 3_600)
        var buckets = Array(repeating: 0, count: count)
        for event in events.values where event.provider == provider && event.timestamp >= start && event.timestamp <= now {
            let index = Int(event.timestamp.timeIntervalSince(start) / 3_600)
            if buckets.indices.contains(index) { buckets[index] += event.usage.total }
        }
        return buckets
    }

    public func summary(for provider: Provider, in interval: DateInterval) -> UsageSummary {
        var summary = UsageSummary()
        for event in events.values where event.provider == provider && interval.contains(event.timestamp) {
            summary.usage += event.usage
            summary.responses += 1
            summary.byModel[event.model ?? "unknown", default: .zero] += event.usage
            summary.byProject[Self.projectName(event.project), default: .zero] += event.usage
        }
        return summary
    }

    /// Short display name for a project path.
    public static func projectName(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return "unknown" }
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? path : name
    }
}

public extension DateInterval {
    /// From local midnight `days - 1` days ago until now. `days: 1` means today.
    static func lastDays(_ days: Int, now: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let startOfToday = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(max(1, days) - 1), to: startOfToday) ?? startOfToday
        return DateInterval(start: start, end: max(now, start))
    }
}
