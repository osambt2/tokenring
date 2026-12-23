import Foundation

/// Where each tool keeps its session logs on this Mac.
public struct DataLocations: Sendable, Equatable {
    public var claudeProjects: URL
    public var codexSessions: URL

    public init(claudeProjects: URL, codexSessions: URL) {
        self.claudeProjects = claudeProjects
        self.codexSessions = codexSessions
    }

    /// Default locations, honouring `CLAUDE_CONFIG_DIR` and `CODEX_HOME` if set.
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> DataLocations {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let claudeRoot = environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".claude", isDirectory: true)
        let codexRoot = environment["CODEX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".codex", isDirectory: true)
        return DataLocations(
            claudeProjects: claudeRoot.appendingPathComponent("projects", isDirectory: true),
            codexSessions: codexRoot.appendingPathComponent("sessions", isDirectory: true)
        )
    }

    /// Whether the tool appears to be installed (its log folder exists).
    public func isPresent(_ provider: Provider) -> Bool {
        let url = provider == .claude ? claudeProjects : codexSessions
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
