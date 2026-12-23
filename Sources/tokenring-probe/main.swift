import Foundation
import TokenringCore

// tokenring-probe: M0 command-line check that Tokenring can read your usage.
//
//   tokenring-probe                  today's tokens for Claude Code and Codex, plus Codex limits
//   tokenring-probe --days 7         the last 7 days instead of today
//   tokenring-probe --claude-limits  also fetch Claude's 5-hour/weekly limits (unofficial endpoint)
//   tokenring-probe --only claude    one tool only (claude | codex)

struct Options {
    var days = 1
    var claudeLimits = false
    var providers: Set<Provider> = Set(Provider.allCases)
    var top = 5

    static func parse(_ args: [String]) -> Options {
        var options = Options()
        var iterator = args.makeIterator()
        while let arg = iterator.next() {
            switch arg {
            case "--days": options.days = max(1, Int(iterator.next() ?? "") ?? 1)
            case "--claude-limits": options.claudeLimits = true
            case "--top": options.top = max(1, Int(iterator.next() ?? "") ?? 5)
            case "--only":
                if let value = iterator.next(), let provider = Provider(rawValue: value) {
                    options.providers = [provider]
                }
            case "-h", "--help":
                print("""
                usage: tokenring-probe [--days N] [--only claude|codex] [--claude-limits] [--top N]
                """)
                exit(0)
            default:
                FileHandle.standardError.write(Data("unknown option: \(arg)\n".utf8))
                exit(2)
            }
        }
        return options
    }
}

let options = Options.parse(Array(CommandLine.arguments.dropFirst()))
let now = Date()
let locations = DataLocations.standard()
let enabled = options.providers.filter { locations.isPresent($0) }
let engine = UsageEngine(locations: locations, providers: Set(enabled))
let snapshot = await engine.refresh(now: now)
let interval = DateInterval.lastDays(options.days, now: now)
let periodLabel = options.days == 1 ? "Today" : "Last \(options.days) days"

func pad(_ s: String, _ width: Int) -> String {
    s.count >= width ? s : s + String(repeating: " ", count: width - s.count)
}

func lpad(_ s: String, _ width: Int) -> String {
    s.count >= width ? s : String(repeating: " ", count: width - s.count) + s
}

func percent(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...1))) + "%"
}

func bar(_ value: Double, width: Int = 20) -> String {
    let filled = Int((min(100, max(0, value)) / 100 * Double(width)).rounded())
    return "[" + String(repeating: "█", count: filled) + String(repeating: "·", count: width - filled) + "]"
}

func describe(_ window: LimitWindow?, label: String) {
    guard let window else {
        print("    \(pad(label, 8)) not reported")
        return
    }
    if window.isExpired(now: now) {
        print("    \(pad(label, 8)) \(bar(0)) window reset since this was recorded (was \(percent(window.usedPercent)))")
        return
    }
    var line = "    \(pad(label, 8)) \(bar(window.usedPercent)) \(lpad(percent(window.usedPercent), 6))"
    if let resetsAt = window.resetsAt {
        line += "   resets in \(TokenFormat.duration(resetsAt.timeIntervalSince(now)))"
        line += " (\(resetsAt.formatted(date: .abbreviated, time: .shortened)))"
    }
    print(line)
}

func describe(_ snapshot: LimitSnapshot) {
    let age = now.timeIntervalSince(snapshot.capturedAt)
    let plan = snapshot.plan.map { " · plan: \($0)" } ?? ""
    print("  Limits (as of \(TokenFormat.duration(age)) ago\(plan))")
    describe(snapshot.session, label: "5-hour")
    describe(snapshot.weekly, label: "weekly")
    for (name, window) in snapshot.otherWindows.sorted(by: { $0.key < $1.key }) {
        describe(window, label: name)
    }
}

func printSummary(_ provider: Provider, _ summary: UsageSummary) {
    let files = snapshot.usage[provider]?.filesWatched ?? 0
    print("\n\(provider.displayName.uppercased())  ·  \(files) log files")

    let u = summary.usage
    print("  \(periodLabel): \(TokenFormat.compact(u.total)) tokens across \(summary.responses) responses")
    print("    input \(TokenFormat.compact(u.input)) · output \(TokenFormat.compact(u.output))"
        + " (reasoning \(TokenFormat.compact(u.reasoning)))"
        + " · cache read \(TokenFormat.compact(u.cacheRead)) · cache write \(TokenFormat.compact(u.cacheWrite))")

    for (title, table) in [("By model", summary.byModel), ("By project", summary.byProject)] where !table.isEmpty {
        print("  \(title):")
        for (name, usage) in table.sorted(by: { $0.value.total > $1.value.total }).prefix(options.top) {
            print("    \(pad(name, 28)) \(lpad(TokenFormat.compact(usage.total), 8))")
        }
    }
}

print("Tokenring probe · \(now.formatted(date: .complete, time: .shortened))")
print("Scanned in \(String(format: "%.2f", snapshot.duration))s · \(await engine.uniqueResponses) unique responses")

for provider in Provider.allCases where options.providers.contains(provider) {
    guard enabled.contains(provider) else {
        print("\n\(provider.displayName.uppercased())  ·  not found on this Mac (skipped)")
        continue
    }
    printSummary(provider, await engine.summary(for: provider, in: interval))

    switch provider {
    case .codex:
        if let limits = snapshot.codexLimits {
            describe(limits)
        } else {
            print("  Limits: none recorded yet (they appear after your next Codex request)")
        }
    case .claude:
        if options.claudeLimits {
            do {
                describe(try await ClaudeLimitsClient().fetch(now: now))
            } catch let error as ClaudeLimitsError {
                print("  Limits: \(error)")
            } catch {
                print("  Limits: \(error.localizedDescription)")
            }
        } else {
            print("  Limits: add --claude-limits to fetch them (reads Claude Code's login from the Keychain and calls api.anthropic.com)")
        }
    }
}
