import Foundation
import Testing
@testable import TokenringCore

private func fixture(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures")
        .appendingPathComponent(name)
}

private func copyToTemp(_ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dest = dir.appendingPathComponent(name)
    try FileManager.default.copyItem(at: fixture(name), to: dest)
    return dest
}

@Suite("Claude log parser")
struct ClaudeParserTests {
    @Test func skipsNoiseAndDeduplicatesStreamedLines() throws {
        let (events, _) = try ClaudeLogParser.parse(file: fixture("claude_session.jsonl"))
        // 3 streamed copies of msg_1 + msg_2. The user line, synthetic message,
        // broken line, summary and unterminated last line are all ignored.
        #expect(events.count == 4)

        var ledger = UsageLedger()
        ledger.add(events)
        #expect(ledger.events.count == 2)
        #expect(ledger.duplicatesSkipped == 2)

        let msg1 = try #require(ledger.events["claude:msg_1:req_1"])
        // The copy with the final (largest) output count wins.
        #expect(msg1.usage == TokenUsage(input: 10, cacheRead: 5000, cacheWrite: 1000, output: 250, reasoning: 40))
        #expect(msg1.usage.total == 6260)
        #expect(msg1.model == "claude-opus-5-5")
        #expect(msg1.project == "/Users/dev/Alpha")
        #expect(msg1.sessionID == "s1")
    }

    @Test func toleratesUnknownFields() throws {
        let line = Data(#"{"type":"assistant","timestamp":"2026-12-12T22:10:00Z","requestId":"r","message":{"id":"m","model":"x","usage":{"input_tokens":3,"output_tokens":7,"brand_new":{"a":[1,2]}}},"another_new_top_level":true}"#.utf8)
        let event = try #require(ClaudeLogParser.parse(line: line))
        #expect(event.usage.total == 10)
    }

    @Test func incrementalReadPicksUpLineOnceItIsFinished() throws {
        let file = try copyToTemp("claude_session.jsonl")
        let first = try ClaudeLogParser.parse(file: file)
        #expect(!first.events.contains { $0.id.contains("msg_9") })

        // Claude Code finishes writing the last line.
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n".utf8))
        try handle.close()

        let second = try ClaudeLogParser.parse(file: file, from: first.nextOffset)
        #expect(second.events.map(\.id) == ["claude:msg_9:req_9"])
        #expect(second.nextOffset > first.nextOffset)

        // Nothing new: nothing returned.
        let third = try ClaudeLogParser.parse(file: file, from: second.nextOffset)
        #expect(third.events.isEmpty)
    }

    @Test(arguments: [7, 64, 333, 4096])
    func linesSpanningChunksAreReassembled(chunkSize: Int) throws {
        let url = fixture("claude_session.jsonl")
        var whole: [Data] = []
        let wholeOffset = try JSONLines.forEachLine(in: url) { whole.append(Data($0)) }
        var chunked: [Data] = []
        let chunkedOffset = try JSONLines.forEachLine(in: url, chunkSize: chunkSize) { chunked.append(Data($0)) }
        #expect(chunked == whole)
        #expect(chunkedOffset == wholeOffset)
        #expect(whole.count == 8)
    }

    @Test func truncatedFileIsReadFromStart() throws {
        let file = try copyToTemp("claude_session.jsonl")
        let result = try ClaudeLogParser.parse(file: file, from: 999_999)
        #expect(result.events.count == 4)
    }
}

@Suite("Codex log parser")
struct CodexParserTests {
    @Test func prefersPerResponseRecords() throws {
        let parser = try CodexSessionParser.parse(file: fixture("codex_session.jsonl"))
        let events = parser.events
        #expect(events.map(\.id) == ["codex:resp_1", "codex:resp_2"])
        // Codex input includes cached tokens, so they are split out.
        #expect(events[0].usage == TokenUsage(input: 400, cacheRead: 600, cacheWrite: 0, output: 50, reasoning: 10))
        #expect(events.reduce(TokenUsage.zero) { $0 + $1.usage }.total == 3150)
        #expect(events.allSatisfy { $0.model == "gpt-6.2-sol" && $0.project == "/Users/dev/Gamma" && $0.sessionID == "sess-A" })
    }

    @Test func readsLatestRateLimits() throws {
        let parser = try CodexSessionParser.parse(file: fixture("codex_session.jsonl"))
        let limits = try #require(parser.limits["codex"])
        #expect(limits.plan == "plus")
        #expect(limits.session?.usedPercent == 15.0)
        #expect(limits.session?.windowMinutes == 300)
        #expect(limits.session?.resetsAt == Date(timeIntervalSince1970: 1_797_000_000))
        #expect(limits.weekly?.usedPercent == 41.0)
        #expect(limits.weekly?.windowMinutes == 10_080)
    }

    @Test func legacyLogsUseRunningTotalDeltas() throws {
        let parser = try CodexSessionParser.parse(file: fixture("codex_legacy.jsonl"))
        let events = parser.events
        // 520 (first), the repeat is skipped, +1040 (delta), then a reset that uses last_token_usage (310).
        #expect(events.map(\.usage.total) == [520, 1040, 310])
        #expect(events[1].usage == TokenUsage(input: 200, cacheRead: 800, cacheWrite: 0, output: 40, reasoning: 0))
        #expect(events.allSatisfy { $0.model == "gpt-6.1" })
        #expect(parser.limits.isEmpty)
    }
}

@Suite("Claude limits endpoint")
struct ClaudeLimitsTests {
    @Test func parsesKnownAndExtraWindows() throws {
        let data = try Data(contentsOf: fixture("claude_oauth_usage.json"))
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        let snapshot = try ClaudeLimitsClient.parse(data, plan: "pro", capturedAt: now)
        #expect(snapshot.provider == .claude)
        #expect(snapshot.plan == "pro")
        #expect(snapshot.session?.usedPercent == 47.0)
        #expect(snapshot.session?.resetsAt != nil)
        #expect(snapshot.weekly?.usedPercent == 30.975)
        #expect(snapshot.weekly?.resetsAt == ISODate.parse("2026-12-18T09:00:00Z"))
        #expect(Set(snapshot.otherWindows.keys) == ["seven_day_opus"])
        #expect(snapshot.otherWindows["seven_day_opus"]?.resetsAt == nil)
    }

    @Test func rejectsUnrecognizedResponse() {
        #expect(throws: ClaudeLimitsError.unexpectedResponse) {
            try ClaudeLimitsClient.parse(Data(#"{"error":"nope"}"#.utf8), plan: nil, capturedAt: Date())
        }
        #expect(throws: ClaudeLimitsError.unexpectedResponse) {
            try ClaudeLimitsClient.parse(Data("not json".utf8), plan: nil, capturedAt: Date())
        }
    }

    @Test func parsesCredentialBlob() throws {
        let blob = Data(#"{"claudeAiOauth":{"accessToken":"test-token","refreshToken":"r","expiresAt":1797000000000,"subscriptionType":"pro"},"mcpOAuth":{}}"#.utf8)
        let credential = try ClaudeCredential.parse(blob)
        #expect(credential.accessToken == "test-token")
        #expect(credential.subscriptionType == "pro")
        #expect(credential.expiresAt == Date(timeIntervalSince1970: 1_797_000_000))
        #expect(credential.isExpired(now: Date(timeIntervalSince1970: 1_797_000_001)))
        #expect(!credential.isExpired(now: Date(timeIntervalSince1970: 1_796_999_999)))

        // Claude Code clears the tokens when signed out.
        #expect(throws: ClaudeLimitsError.signedOut) {
            try ClaudeCredential.parse(Data(#"{"claudeAiOauth":{"accessToken":""}}"#.utf8))
        }
        #expect(throws: ClaudeLimitsError.signedOut) {
            try ClaudeCredential.parse(Data(#"{"mcpOAuth":{}}"#.utf8))
        }
        #expect(throws: ClaudeLimitsError.credentialMalformed) {
            try ClaudeCredential.parse(Data("not json".utf8))
        }
    }

    struct StubCredentials: ClaudeCredentialProvider {
        let value: ClaudeCredential
        func credential() throws -> ClaudeCredential { value }
    }

    @Test func expiredTokenIsNeverSent() async {
        let expired = ClaudeCredential(accessToken: "t", expiresAt: Date(timeIntervalSince1970: 0), refreshExpiresAt: .distantFuture, subscriptionType: nil)
        let client = ClaudeLimitsClient(credentials: StubCredentials(value: expired))
        await #expect(throws: ClaudeLimitsError.credentialExpired) {
            try await client.fetch()
        }
    }

    @Test func expiredRenewalMeansSignInAgain() async {
        let dead = ClaudeCredential(accessToken: "t", expiresAt: Date(timeIntervalSince1970: 0), refreshExpiresAt: Date(timeIntervalSince1970: 0), subscriptionType: nil)
        let client = ClaudeLimitsClient(credentials: StubCredentials(value: dead))
        await #expect(throws: ClaudeLimitsError.signedOut) {
            try await client.fetch()
        }
        #expect(ClaudeLimitsError.signedOut.needsLogin)
        #expect(!ClaudeLimitsError.signedOut.needsTerminalRefresh)
    }
}

@Suite("Ledger and formatting")
struct LedgerTests {
    @Test func summaryFiltersByProviderAndPeriod() throws {
        var ledger = UsageLedger()
        ledger.add(try ClaudeLogParser.parse(file: fixture("claude_session.jsonl")).events)
        ledger.add(try CodexSessionParser.parse(file: fixture("codex_session.jsonl")).events)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let now = try #require(ISODate.parse("2026-12-13T12:00:00Z"))

        let today = DateInterval.lastDays(1, now: now, calendar: utc)
        let claudeToday = ledger.summary(for: .claude, in: today)
        #expect(claudeToday.responses == 1)
        #expect(claudeToday.usage.total == 6260)
        #expect(claudeToday.byProject == ["Alpha": claudeToday.usage])

        let twoDays = DateInterval.lastDays(2, now: now, calendar: utc)
        let claudeTwoDays = ledger.summary(for: .claude, in: twoDays)
        #expect(claudeTwoDays.responses == 2)
        #expect(claudeTwoDays.byModel["claude-haiku-5-5"]?.total == 10)

        #expect(ledger.summary(for: .codex, in: today).usage.total == 3150)
    }

    @Test func compactNumbers() {
        #expect(TokenFormat.compact(950) == "950")
        #expect(TokenFormat.compact(12_400) == "12.4K")
        #expect(TokenFormat.compact(1_204_551) == "1.2M")
        #expect(TokenFormat.compact(968_105_036) == "968M")
    }

    @Test func durations() {
        #expect(TokenFormat.duration(30) == "<1m")
        #expect(TokenFormat.duration(8_040) == "2h 14m")
        #expect(TokenFormat.duration(3 * 86_400 + 4 * 3_600) == "3d 4h")
    }

    @Test func expiredWindow() {
        let window = LimitWindow(usedPercent: 80, windowMinutes: 300, resetsAt: Date(timeIntervalSince1970: 100))
        #expect(window.isExpired(now: Date(timeIntervalSince1970: 101)))
        #expect(!window.isExpired(now: Date(timeIntervalSince1970: 99)))
    }
}
