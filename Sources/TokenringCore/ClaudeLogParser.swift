import Foundation

/// Parses Claude Code session logs (`~/.claude/projects/**/*.jsonl`).
///
/// Only the token counts, model, timestamp, session and working directory are
/// read. Message content is never decoded.
///
/// Claude Code writes one log line per content block of a streamed response,
/// and each of those lines repeats the same `usage`. Callers must de-duplicate
/// by `UsageEvent.id`; `UsageLedger` does this.
public enum ClaudeLogParser {
    private static let usageMarker = Array(#""usage""#.utf8)

    private struct Line: Decodable {
        let type: String?
        let timestamp: String?
        let requestId: String?
        let sessionId: String?
        let uuid: String?
        let cwd: String?
        let message: Message?
    }

    private struct Message: Decodable {
        let id: String?
        let model: String?
        let usage: Usage?
    }

    private struct Usage: Decodable {
        let input_tokens: Int?
        let output_tokens: Int?
        let cache_creation_input_tokens: Int?
        let cache_read_input_tokens: Int?
        let output_tokens_details: OutputDetails?
    }

    private struct OutputDetails: Decodable {
        let thinking_tokens: Int?
    }

    /// Parses one log line. Returns nil for anything that isn't a usage-bearing
    /// assistant message, including malformed lines.
    public static func parse(line: Data, decoder: JSONDecoder = JSONDecoder()) -> UsageEvent? {
        guard line.containsBytes(usageMarker) else { return nil }
        guard let parsed = try? decoder.decode(Line.self, from: line) else { return nil }
        guard parsed.type == "assistant",
              let message = parsed.message,
              let usage = message.usage,
              let timestamp = ISODate.parse(parsed.timestamp)
        else { return nil }

        // Claude Code writes local placeholder messages with this model name. They aren't real responses.
        if message.model == "<synthetic>" { return nil }

        let tokens = TokenUsage(
            input: usage.input_tokens ?? 0,
            cacheRead: usage.cache_read_input_tokens ?? 0,
            cacheWrite: usage.cache_creation_input_tokens ?? 0,
            output: usage.output_tokens ?? 0,
            reasoning: usage.output_tokens_details?.thinking_tokens ?? 0
        )
        if tokens.isZero { return nil }

        let id: String
        switch (message.id, parsed.requestId) {
        case let (messageID?, requestID?): id = "\(messageID):\(requestID)"
        case let (messageID?, nil): id = messageID
        case let (nil, requestID?): id = requestID
        case (nil, nil):
            guard let uuid = parsed.uuid else { return nil }
            id = uuid
        }

        return UsageEvent(
            provider: .claude,
            id: "claude:\(id)",
            timestamp: timestamp,
            model: message.model,
            project: parsed.cwd,
            sessionID: parsed.sessionId,
            usage: tokens
        )
    }

    /// Parses a whole file, or the part of it after `offset`.
    /// Returns the events and the offset to resume from next time.
    public static func parse(file url: URL, from offset: UInt64 = 0) throws -> (events: [UsageEvent], nextOffset: UInt64) {
        let decoder = JSONDecoder()
        var events: [UsageEvent] = []
        let next = try JSONLines.forEachLine(in: url, from: offset) { line in
            if let event = parse(line: line, decoder: decoder) { events.append(event) }
        }
        return (events, next)
    }
}
