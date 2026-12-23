import Foundation

/// Claude Code's OAuth login, as read from the Keychain.
public struct ClaudeCredential: Sendable {
    public let accessToken: String
    public let expiresAt: Date?
    /// When the renewal token runs out. After that, `claude` can't refresh
    /// the login; the user has to sign in again with `/login`.
    public let refreshExpiresAt: Date?
    public let subscriptionType: String?

    public init(accessToken: String, expiresAt: Date?, refreshExpiresAt: Date? = nil, subscriptionType: String?) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
        self.refreshExpiresAt = refreshExpiresAt
        self.subscriptionType = subscriptionType
    }

    public func isExpired(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }

    public func canRefresh(now: Date = Date()) -> Bool {
        guard let refreshExpiresAt else { return true }
        return refreshExpiresAt > now
    }

    /// Parses the JSON blob Claude Code stores in its Keychain item.
    public static func parse(_ data: Data) throws -> ClaudeCredential {
        struct Blob: Decodable {
            struct OAuth: Decodable {
                let accessToken: String?
                let expiresAt: Double?
                let refreshTokenExpiresAt: Double?
                let subscriptionType: String?
            }
            let claudeAiOauth: OAuth?
        }
        guard let blob = try? JSONDecoder().decode(Blob.self, from: data) else {
            throw ClaudeLimitsError.credentialMalformed
        }
        // Claude Code clears the tokens when it signs out (or finds the login unusable).
        guard let oauth = blob.claudeAiOauth, let token = oauth.accessToken, !token.isEmpty else {
            throw ClaudeLimitsError.signedOut
        }
        // Both times are in milliseconds since 1970.
        let expiry = oauth.expiresAt.map { Date(timeIntervalSince1970: $0 / 1000) }
        let refreshExpiry = oauth.refreshTokenExpiresAt.map { Date(timeIntervalSince1970: $0 / 1000) }
        return ClaudeCredential(accessToken: token, expiresAt: expiry, refreshExpiresAt: refreshExpiry, subscriptionType: oauth.subscriptionType)
    }
}

public protocol ClaudeCredentialProvider: Sendable {
    func credential() throws -> ClaudeCredential
}

/// Reads Claude Code's credential with Apple's `/usr/bin/security` tool.
///
/// Claude Code creates its Keychain item with this same tool, so the item
/// already trusts it. That means no extra Keychain prompt, and it keeps working
/// after Tokenring updates even without an Apple signature.
/// The token is kept in memory only. It is never logged or written to disk,
/// and it is never refreshed: refreshing would rotate Claude Code's own login.
public struct KeychainCLICredentialProvider: ClaudeCredentialProvider {
    public static let serviceName = "Claude Code-credentials"

    public init() {}

    public func credential() throws -> ClaudeCredential {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", Self.serviceName, "-w"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            throw ClaudeLimitsError.credentialNotFound
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !data.isEmpty else {
            throw ClaudeLimitsError.credentialNotFound
        }
        return try ClaudeCredential.parse(data)
    }
}

public enum ClaudeLimitsError: Error, Equatable, CustomStringConvertible {
    case credentialNotFound
    case credentialMalformed
    /// Claude Code isn't signed in, or its login can no longer be renewed.
    case signedOut
    case credentialExpired
    case unauthorized
    case rateLimited
    case http(Int)
    case network(String)
    case unexpectedResponse

    /// True when running `claude` in Terminal will renew the saved login.
    public var needsTerminalRefresh: Bool {
        self == .credentialExpired || self == .unauthorized
    }

    /// True when the user has to sign in again: `claude`, then `/login`.
    public var needsLogin: Bool {
        self == .signedOut || self == .credentialNotFound
    }

    /// The slash command to type inside `claude` when `needsLogin` is true.
    public static let loginCommand = "/login"

    /// The command to show (with a copy button) when `needsTerminalRefresh` is true.
    public static let refreshCommand = "claude"

    public var description: String {
        switch self {
        case .credentialNotFound: "Claude Code isn't signed in on this Mac. Run `claude` in Terminal, then type /login."
        case .signedOut: "Claude Code isn't signed in. Run `claude` in Terminal, then type /login."
        case .credentialMalformed: "Claude Code's saved login couldn't be read."
        case .credentialExpired: "Claude Code's saved login has expired. Run `claude` once in Terminal to refresh it."
        case .unauthorized: "Claude rejected the saved login. Run `claude` once in Terminal to refresh it."
        case .rateLimited: "Claude is rate-limiting usage checks (429). Try again in a few minutes."
        case .http(let code): "Claude's usage endpoint returned HTTP \(code)."
        case .network(let message): "Network error: \(message)"
        case .unexpectedResponse: "Claude's usage endpoint returned data in an unexpected format."
        }
    }
}

/// Fetches Claude plan limits from the unofficial OAuth usage endpoint that
/// Claude Code's `/usage` command uses.
///
/// All knowledge of this endpoint lives in this type, so a format change can
/// be fixed in one place.
public struct ClaudeLimitsClient: Sendable {
    public static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    public static let betaHeader = "oauth-2025-04-20"

    private let credentials: any ClaudeCredentialProvider
    private let session: URLSession

    public init(credentials: any ClaudeCredentialProvider = KeychainCLICredentialProvider(), session: URLSession = .shared) {
        self.credentials = credentials
        self.session = session
    }

    public func fetch(now: Date = Date()) async throws -> LimitSnapshot {
        let credential = try credentials.credential()
        if credential.isExpired(now: now) {
            throw credential.canRefresh(now: now) ? ClaudeLimitsError.credentialExpired : ClaudeLimitsError.signedOut
        }

        var request = URLRequest(url: Self.endpoint, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.betaHeader, forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Tokenring", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ClaudeLimitsError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw ClaudeLimitsError.unexpectedResponse }
        switch http.statusCode {
        case 200: break
        case 401, 403: throw ClaudeLimitsError.unauthorized
        case 429: throw ClaudeLimitsError.rateLimited
        default: throw ClaudeLimitsError.http(http.statusCode)
        }
        return try Self.parse(data, plan: credential.subscriptionType, capturedAt: now)
    }

    /// Parses the endpoint's response.
    ///
    /// Any top-level object with a numeric `utilization` (0–100) counts as a
    /// window, so new windows show up without a code change. `five_hour` maps
    /// to the session window and `seven_day` to the weekly one.
    public static func parse(_ data: Data, plan: String?, capturedAt: Date) throws -> LimitSnapshot {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClaudeLimitsError.unexpectedResponse
        }
        var windows: [String: LimitWindow] = [:]
        for (key, value) in root {
            guard let object = value as? [String: Any],
                  let utilization = (object["utilization"] as? NSNumber)?.doubleValue
            else { continue }
            let minutes: Int? = switch key {
            case "five_hour": 300
            case let k where k.hasPrefix("seven_day"): 10_080
            default: nil
            }
            windows[key] = LimitWindow(
                usedPercent: utilization,
                windowMinutes: minutes,
                resetsAt: ISODate.parse(object["resets_at"] as? String)
            )
        }
        let session = windows.removeValue(forKey: "five_hour")
        let weekly = windows.removeValue(forKey: "seven_day")
        guard session != nil || weekly != nil else { throw ClaudeLimitsError.unexpectedResponse }
        return LimitSnapshot(
            provider: .claude,
            source: .claudeOAuth,
            capturedAt: capturedAt,
            session: session,
            weekly: weekly,
            otherWindows: windows,
            plan: plan
        )
    }
}
