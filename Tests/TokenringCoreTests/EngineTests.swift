import Foundation
import Testing
@testable import TokenringCore

/// A throwaway ~/.claude/projects and ~/.codex/sessions pair.
private struct Sandbox {
    let root: URL
    let locations: DataLocations

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("tokenring-\(UUID().uuidString)", isDirectory: true)
        locations = DataLocations(
            claudeProjects: root.appendingPathComponent("claude/projects/-Users-dev-Alpha", isDirectory: true),
            codexSessions: root.appendingPathComponent("codex/sessions/2026/12/13", isDirectory: true)
        )
        try FileManager.default.createDirectory(at: locations.claudeProjects, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: locations.codexSessions, withIntermediateDirectories: true)
    }

    func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }
}

private func claudeLine(id: String, output: Int, at time: String = "2026-12-13T09:00:00Z") -> String {
    #"{"type":"assistant","timestamp":"\#(time)","requestId":"r-\#(id)","sessionId":"s","cwd":"/Users/dev/Alpha","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":\#(output)}}}"# + "\n"
}

private func codexRecord(id: String, input: Int, at time: String) -> String {
    #"{"timestamp":"\#(time)","type":"token_usage_record","payload":{"response_id":"\#(id)","usage":{"input_tokens":\#(input),"cached_input_tokens":0,"output_tokens":10}}}"# + "\n"
}

private func codexCount(total: Int, at time: String, percent: Double) -> String {
    #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(total - 10),"output_tokens":10},"last_token_usage":{"input_tokens":\#(total - 10),"output_tokens":10}},"rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(percent),"window_minutes":300,"resets_at":1797000000},"secondary":{"used_percent":5,"window_minutes":10080,"resets_at":1797500000},"plan_type":"plus"}}}"# + "\n"
}

@Suite("Usage engine (live updates)")
struct EngineTests {
    let now = ISODate.parse("2026-12-13T12:00:00Z")!

    @Test func readsOnlyAppendedLinesAndIgnoresRepeats() async throws {
        let box = try Sandbox()
        let file = box.locations.claudeProjects.appendingPathComponent("session.jsonl")
        try box.write(claudeLine(id: "a", output: 5) + claudeLine(id: "a", output: 90), to: file)

        let engine = UsageEngine(locations: box.locations, providers: [.claude])
        var snapshot = await engine.refresh(now: now)
        #expect(snapshot.usage[.claude]?.today.responses == 1)
        #expect(snapshot.usage[.claude]?.today.usage.total == 100)

        // Claude Code writes another response, plus a half-written line.
        try box.append(claudeLine(id: "b", output: 40) + #"{"type":"assistant","timest"#, to: file)
        snapshot = await engine.refresh(now: now)
        #expect(snapshot.usage[.claude]?.today.responses == 2)
        #expect(snapshot.usage[.claude]?.today.usage.total == 150)

        // Refreshing with no change adds nothing.
        snapshot = await engine.refresh(now: now)
        #expect(snapshot.usage[.claude]?.today.usage.total == 150)
    }

    @Test func replacedFileIsReReadWithoutDoubleCounting() async throws {
        let box = try Sandbox()
        let file = box.locations.claudeProjects.appendingPathComponent("session.jsonl")
        try box.write(claudeLine(id: "a", output: 90) + claudeLine(id: "b", output: 40), to: file)
        let engine = UsageEngine(locations: box.locations, providers: [.claude])
        _ = await engine.refresh(now: now)

        // The file is rewritten shorter (e.g. compacted).
        try FileManager.default.removeItem(at: file)
        try box.write(claudeLine(id: "a", output: 90), to: file)
        let snapshot = await engine.refresh(now: now)
        #expect(snapshot.usage[.claude]?.today.usage.total == 150)
        #expect(snapshot.usage[.claude]?.today.responses == 2)
    }

    @Test func codexFileIsReDerivedAsItGrows() async throws {
        let box = try Sandbox()
        let file = box.locations.codexSessions.appendingPathComponent("rollout-1.jsonl")
        // An older-style start: running totals only.
        try box.write(codexCount(total: 100, at: "2026-12-13T09:00:00Z", percent: 10), to: file)

        let engine = UsageEngine(locations: box.locations, providers: [.codex])
        var snapshot = await engine.refresh(now: now)
        #expect(snapshot.usage[.codex]?.today.usage.total == 100)
        #expect(snapshot.codexLimits?.session?.usedPercent == 10)

        // Per-response records appear: the file switches source, with no double counting.
        try box.append(
            codexRecord(id: "r1", input: 200, at: "2026-12-13T09:05:00Z")
                + codexCount(total: 310, at: "2026-12-13T09:05:01Z", percent: 22),
            to: file
        )
        snapshot = await engine.refresh(now: now)
        #expect(snapshot.usage[.codex]?.today.usage.total == 210)
        #expect(snapshot.usage[.codex]?.today.responses == 1)
        #expect(snapshot.codexLimits?.session?.usedPercent == 22)
        #expect(snapshot.codexLimits?.plan == "plus")
    }

    @Test func hidingAToolDropsItsData() async throws {
        let box = try Sandbox()
        try box.write(claudeLine(id: "a", output: 90), to: box.locations.claudeProjects.appendingPathComponent("s.jsonl"))
        try box.write(codexRecord(id: "r1", input: 200, at: "2026-12-13T09:05:00Z"), to: box.locations.codexSessions.appendingPathComponent("c.jsonl"))

        let engine = UsageEngine(locations: box.locations)
        var snapshot = await engine.refresh(now: now)
        #expect(snapshot.usage[.claude]?.today.usage.total == 100)
        #expect(snapshot.usage[.codex]?.today.usage.total == 210)

        await engine.setProviders([.codex])
        snapshot = await engine.refresh(now: now)
        #expect(snapshot.usage[.claude] == nil)
        #expect(snapshot.usage[.codex]?.today.usage.total == 210)
        #expect(await engine.summary(for: .claude, in: .lastDays(1, now: now)).responses == 0)

        // Turning it back on reads it again from scratch.
        await engine.setProviders([.claude, .codex])
        snapshot = await engine.refresh(now: now)
        #expect(snapshot.usage[.claude]?.today.usage.total == 100)
    }

    @Test func missingFoldersAreFine() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString)")
        let engine = UsageEngine(locations: DataLocations(claudeProjects: missing, codexSessions: missing))
        let snapshot = await engine.refresh(now: now)
        #expect(snapshot.usage[.claude]?.today.responses == 0)
        #expect(snapshot.codexLimits == nil)
    }

    @Test func hourlyBucketsEndWithTheCurrentHour() {
        var ledger = UsageLedger()
        let event = { (id: String, time: String) in
            UsageEvent(provider: .claude, id: id, timestamp: ISODate.parse(time)!, model: nil, project: nil, sessionID: nil, usage: TokenUsage(output: 5))
        }
        ledger.add([event("x", "2026-12-13T11:59:00Z"), event("y", "2026-12-13T11:00:00Z"), event("z", "2026-12-12T12:30:00Z"), event("old", "2026-12-12T11:59:00Z")])
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let buckets = ledger.hourlyTotals(for: .claude, now: ISODate.parse("2026-12-13T11:59:30Z")!, calendar: utc)
        #expect(buckets.count == 24)
        #expect(buckets.last == 10)
        #expect(buckets.first == 5)
        #expect(buckets.reduce(0, +) == 15)
    }
}
