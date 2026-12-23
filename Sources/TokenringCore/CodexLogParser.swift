import Foundation

/// Parses one Codex session log (`~/.codex/sessions/YYYY/MM/DD/*.jsonl`).
///
/// It is a stateful parser because the model and working directory come from
/// earlier lines (`session_meta`, `turn_context`) than the usage lines.
///
/// Token usage comes from two kinds of line:
/// - `token_usage_record` (newer Codex): one per model response, keyed by
///   `response_id`. This is the preferred source.
/// - `event_msg/token_count` (all versions): running session totals. If a file
///   has no usage records, usage is the change in these totals between lines.
///   A repeated total adds nothing.
///
/// `token_count` events also carry `rate_limits`, which are the real 5-hour and
/// weekly plan percentages.
public struct CodexSessionParser {
    private static let interestingMarkers: [[UInt8]] = [
        Array(#""token_count""#.utf8),
        Array(#""token_usage_record""#.utf8),
        Array(#""turn_context""#.utf8),
        Array(#""session_meta""#.utf8),
    ]

    public let fileID: String
    public private(set) var sessionID: String?
    public private(set) var cwd: String?
    public private(set) var model: String?
    /// Latest limits snapshot per `limit_id` (usually just "codex").
    public private(set) var limits: [String: LimitSnapshot] = [:]

    private var lastTotal: TokenUsage?
    private var recordEvents: [UsageEvent] = []
    private var totalDeltaEvents: [UsageEvent] = []
    private let decoder = JSONDecoder()

    public init(fileID: String) {
        self.fileID = fileID
    }

    /// The usage events found so far. Uses per-response records if the file has
    /// any; otherwise falls back to the running-total deltas.
    public var events: [UsageEvent] {
        recordEvents.isEmpty ? totalDeltaEvents : recordEvents
    }

    // MARK: - Line shapes

    private struct Envelope: Decodable {
        let timestamp: String?
        let type: String?
        let payload: Payload?
    }

    private struct Payload: Decodable {
        let type: String?
        // session_meta / turn_context
        let id: String?
        let session_id: String?
        let cwd: String?
        let model: String?
        // token_count
        let info: TokenInfo?
        let rate_limits: RateLimits?
        // token_usage_record
        let response_id: String?
        let turn_id: String?
        let usage: CodexUsage?
    }

    private struct TokenInfo: Decodable {
        let total_token_usage: CodexUsage?
        let last_token_usage: CodexUsage?
    }

    private struct CodexUsage: Decodable {
        let input_tokens: Int?
        let cached_input_tokens: Int?
        let cache_write_input_tokens: Int?
        let output_tokens: Int?
        let reasoning_output_tokens: Int?

        /// Codex's `input_tokens` includes cached tokens, so subtract them out.
        var normalized: TokenUsage {
            let cached = cached_input_tokens ?? 0
            let written = cache_write_input_tokens ?? 0
            return TokenUsage(
                input: max(0, (input_tokens ?? 0) - cached - written),
                cacheRead: cached,
                cacheWrite: written,
                output: output_tokens ?? 0,
                reasoning: reasoning_output_tokens ?? 0
            )
        }
    }

    private struct RateLimits: Decodable {
        let limit_id: String?
        let primary: Window?
        let secondary: Window?
        let plan_type: String?
    }

    private struct Window: Decodable {
        let used_percent: Double?
        let window_minutes: Int?
        let resets_at: Double?

        var limitWindow: LimitWindow? {
            guard let used_percent else { return nil }
            return LimitWindow(
                usedPercent: used_percent,
                windowMinutes: window_minutes,
                resetsAt: resets_at.map { Date(timeIntervalSince1970: $0) }
            )
        }
    }

    // MARK: - Parsing

    public mutating func consume(line: Data) {
        guard Self.interestingMarkers.contains(where: { line.containsBytes($0) }) else { return }
        guard let envelope = try? decoder.decode(Envelope.self, from: line),
              let payload = envelope.payload
        else { return }
        let timestamp = ISODate.parse(envelope.timestamp)

        switch (envelope.type, payload.type) {
        case ("session_meta", _):
            sessionID = payload.session_id ?? payload.id ?? sessionID
            cwd = payload.cwd ?? cwd
            model = payload.model ?? model

        case ("turn_context", _):
            cwd = payload.cwd ?? cwd
            model = payload.model ?? model

        case ("token_usage_record", _):
            guard let timestamp, let usage = payload.usage?.normalized, !usage.isZero else { return }
            let key = payload.response_id ?? "\(payload.turn_id ?? "turn"):\(timestamp.timeIntervalSince1970)"
            recordEvents.append(makeEvent(id: "codex:\(key)", timestamp: timestamp, usage: usage))

        case ("event_msg", "token_count"):
            if let timestamp, let total = payload.info?.total_token_usage?.normalized {
                let delta: TokenUsage
                if let lastTotal, total.total >= lastTotal.total {
                    delta = total.clampedSubtracting(lastTotal)
                } else if lastTotal != nil {
                    // The total went down (history was compacted or reset), so trust this turn's own count.
                    delta = payload.info?.last_token_usage?.normalized ?? .zero
                } else {
                    delta = total
                }
                lastTotal = total
                if !delta.isZero {
                    let key = "\(sessionID ?? fileID):\(timestamp.timeIntervalSince1970):\(total.total)"
                    totalDeltaEvents.append(makeEvent(id: "codex:\(key)", timestamp: timestamp, usage: delta))
                }
            }
            if let timestamp, let limits = payload.rate_limits {
                recordLimits(limits, at: timestamp)
            }

        default:
            break
        }
    }

    private func makeEvent(id: String, timestamp: Date, usage: TokenUsage) -> UsageEvent {
        UsageEvent(provider: .codex, id: id, timestamp: timestamp, model: model, project: cwd, sessionID: sessionID ?? fileID, usage: usage)
    }

    private mutating func recordLimits(_ raw: RateLimits, at timestamp: Date) {
        var session: LimitWindow?
        var weekly: LimitWindow?
        var other: [String: LimitWindow] = [:]
        for (name, window) in [("primary", raw.primary), ("secondary", raw.secondary)] {
            guard let window = window?.limitWindow else { continue }
            switch window.windowMinutes {
            case .some(let minutes) where minutes <= 12 * 60: session = window
            case .some(let minutes) where minutes >= 6 * 24 * 60: weekly = window
            case .none where name == "primary": session = window
            case .none where name == "secondary": weekly = window
            default: other[name] = window
            }
        }
        let id = raw.limit_id ?? "codex"
        if let existing = limits[id], existing.capturedAt > timestamp { return }
        limits[id] = LimitSnapshot(
            provider: .codex,
            source: .codexLog,
            capturedAt: timestamp,
            session: session,
            weekly: weekly,
            otherWindows: other,
            plan: raw.plan_type
        )
    }

    /// Parses a whole file.
    public static func parse(file url: URL) throws -> CodexSessionParser {
        var parser = CodexSessionParser(fileID: url.deletingPathExtension().lastPathComponent)
        try JSONLines.forEachLine(in: url) { parser.consume(line: $0) }
        return parser
    }
}
