import Foundation

/// A tool whose usage Tokenring can track.
public enum Provider: String, Sendable, Codable, CaseIterable, Hashable {
    case claude
    case codex

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }
}

/// Token counts normalized across providers.
///
/// - `input` is *uncached* input only. Codex reports input including cached
///   tokens; the Codex parser subtracts the cached part so both providers mean
///   the same thing here.
/// - `output` includes reasoning/thinking tokens; `reasoning` is informational.
public struct TokenUsage: Sendable, Equatable, Hashable, Codable {
    public var input: Int
    public var cacheRead: Int
    public var cacheWrite: Int
    public var output: Int
    public var reasoning: Int

    public init(input: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, output: Int = 0, reasoning: Int = 0) {
        self.input = input
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.output = output
        self.reasoning = reasoning
    }

    public static let zero = TokenUsage()

    /// Every token processed: uncached input + cache read + cache write + output.
    public var total: Int { input + cacheRead + cacheWrite + output }

    public var isZero: Bool { total == 0 && reasoning == 0 }

    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(
            input: lhs.input + rhs.input,
            cacheRead: lhs.cacheRead + rhs.cacheRead,
            cacheWrite: lhs.cacheWrite + rhs.cacheWrite,
            output: lhs.output + rhs.output,
            reasoning: lhs.reasoning + rhs.reasoning
        )
    }

    public static func += (lhs: inout TokenUsage, rhs: TokenUsage) { lhs = lhs + rhs }

    /// Field-wise difference, clamped at zero.
    public func clampedSubtracting(_ other: TokenUsage) -> TokenUsage {
        TokenUsage(
            input: max(0, input - other.input),
            cacheRead: max(0, cacheRead - other.cacheRead),
            cacheWrite: max(0, cacheWrite - other.cacheWrite),
            output: max(0, output - other.output),
            reasoning: max(0, reasoning - other.reasoning)
        )
    }
}

/// One billable model response, as recorded in a local log.
public struct UsageEvent: Sendable, Equatable, Hashable {
    public let provider: Provider
    /// Stable de-duplication key (unique per provider).
    public let id: String
    public let timestamp: Date
    public let model: String?
    /// Working directory the session ran in.
    public let project: String?
    public let sessionID: String?
    public let usage: TokenUsage

    public init(provider: Provider, id: String, timestamp: Date, model: String?, project: String?, sessionID: String?, usage: TokenUsage) {
        self.provider = provider
        self.id = id
        self.timestamp = timestamp
        self.model = model
        self.project = project
        self.sessionID = sessionID
        self.usage = usage
    }
}

/// One rate-limit window (for example the 5-hour or the weekly window).
public struct LimitWindow: Sendable, Equatable, Codable {
    /// 0–100.
    public let usedPercent: Double
    public let windowMinutes: Int?
    public let resetsAt: Date?

    public init(usedPercent: Double, windowMinutes: Int?, resetsAt: Date?) {
        self.usedPercent = usedPercent
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
    }

    /// True once the reset time has passed, which means the stored percentage no longer applies.
    public func isExpired(now: Date = Date()) -> Bool {
        guard let resetsAt else { return false }
        return resetsAt <= now
    }
}

public enum LimitSource: String, Sendable, Codable {
    /// Parsed from Codex session logs.
    case codexLog
    /// Claude's unofficial OAuth usage endpoint.
    case claudeOAuth
    /// Claude Code status line bridge (not used yet).
    case claudeStatusLine
}

/// The plan limits of one provider at a point in time.
public struct LimitSnapshot: Sendable, Equatable, Codable {
    public let provider: Provider
    public let source: LimitSource
    /// When the data was produced (log line time, or fetch time).
    public let capturedAt: Date
    public let session: LimitWindow?
    public let weekly: LimitWindow?
    /// Any other windows the source reported (for example `seven_day_opus`).
    public let otherWindows: [String: LimitWindow]
    public let plan: String?

    public init(provider: Provider, source: LimitSource, capturedAt: Date, session: LimitWindow?, weekly: LimitWindow?, otherWindows: [String: LimitWindow] = [:], plan: String?) {
        self.provider = provider
        self.source = source
        self.capturedAt = capturedAt
        self.session = session
        self.weekly = weekly
        self.otherWindows = otherWindows
        self.plan = plan
    }
}
