import Foundation

public struct ClaudeNativeIdentity: Codable, Equatable, Sendable {
    public let email: String
    public let accountUUID: String?

    public init(email: String, accountUUID: String? = nil) {
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.accountUUID = accountUUID
    }
}

public enum ClaudeNativeLoginState: String, Codable, Sendable {
    case signedIn, signedInAwaitingRefresh, notSignedInHere, unavailable
}

public enum ClaudeNativeReadError: Error, Equatable, Sendable {
    case missing, malformed, unreadable, disabled, denied, timedOut, changing, usageUnavailable
}

/// Deliberately non-Codable, with a redacted description. No refresh token is decoded.
struct ClaudeNativeAccessCredential: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let accessToken: String
    let expiresAt: Date?
    let scopes: [String]
    let subscriptionType: String?
    let rateLimitTier: String?
    var description: String {
        "ClaudeNativeAccessCredential(<redacted>)"
    }

    var debugDescription: String {
        self.description
    }

    static func decode(_ data: Data) throws -> Self {
        struct Payload: Decodable {
            struct OAuth: Decodable {
                let accessToken: String
                let expiresAt: Double?
                let scopes: [String]?
                let subscriptionType: String?
                let rateLimitTier: String?
            }

            let claudeAiOauth: OAuth
        }
        guard let value = try? JSONDecoder().decode(Payload.self, from: data).claudeAiOauth,
              !value.accessToken.isEmpty else { throw ClaudeNativeReadError.malformed }
        return Self(
            accessToken: value.accessToken,
            expiresAt: value.expiresAt.flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0 / 1000) : nil },
            scopes: value.scopes ?? [],
            subscriptionType: value.subscriptionType,
            rateLimitTier: value.rateLimitTier)
    }
}

public struct ClaudeNativeLoginReader: Sendable {
    public typealias ReadFile = @Sendable (URL) throws -> Data
    private let readFile: ReadFile
    private let hasInjectedReader: Bool
    let workingDirectory: URL?

    public init(readFile: ReadFile? = nil, workingDirectory: URL? = nil) {
        self.workingDirectory = workingDirectory ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        self.hasInjectedReader = readFile != nil
        self.readFile = readFile ?? { url in
            if CodexCredentialFileAccess.isTestContext {
                let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
                guard url.resolvingSymlinksInPath().path.hasPrefix(temporary + "/") else {
                    throw ClaudeNativeReadError.disabled
                }
            }
            return try Data(contentsOf: url)
        }
    }

    public func readIdentity(environment: [String: String]) throws -> ClaudeNativeIdentity {
        guard environment["HOME"] != nil else { throw ClaudeNativeReadError.unreadable }
        if CodexCredentialFileAccess.isTestContext, !self.hasInjectedReader {
            let home = URL(fileURLWithPath: environment["HOME"]!).resolvingSymlinksInPath().path
            let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
            let roots = [
                URL(fileURLWithPath: home),
                ClaudeConfigPaths.configRoot(environment: environment, workingDirectory: self.workingDirectory),
                ClaudeConfigPaths.credentialsURL(environment: environment, workingDirectory: self.workingDirectory),
            ]
            guard roots.allSatisfy({ $0.resolvingSymlinksInPath().path.hasPrefix(temporary + "/") }) else {
                throw ClaudeNativeReadError.disabled
            }
        }
        let url = ClaudeConfigPaths.accountConfigURL(environment: environment, workingDirectory: self.workingDirectory)
        let data: Data
        do { data = try self.readFile(url) } catch let failure as ClaudeNativeReadError {
            throw failure
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileReadNoSuchFile.rawValue {
                throw ClaudeNativeReadError.missing
            }
            throw ClaudeNativeReadError.unreadable
        }
        struct Config: Decodable {
            struct Account: Decodable {
                let emailAddress: String
                let accountUuid: String?
            }

            let oauthAccount: Account
        }
        guard let account = try? JSONDecoder().decode(Config.self, from: data).oauthAccount,
              account.emailAddress.contains("@") else { throw ClaudeNativeReadError.malformed }
        return ClaudeNativeIdentity(email: account.emailAddress, accountUUID: account.accountUuid)
    }

    func configData(at url: URL) throws -> Data { try self.readFile(url) }
}

public struct ClaudeNativeSecurityRequest: Sendable {
    public let executable: String
    public let arguments: [String]
    public let timeout: TimeInterval
}

public struct ClaudeNativeKeychainReader: Sendable {
    public typealias Runner = @Sendable (ClaudeNativeSecurityRequest) throws -> Data
    private let runner: Runner
    private let cooldownStore: ClaudeNativeUsageStore?

    public init(runner: @escaping Runner, cooldownStore: ClaudeNativeUsageStore? = nil) {
        self.runner = runner
        self.cooldownStore = cooldownStore
    }

    public func read(
        username: String,
        disabled: Bool,
        manual: Bool = false,
        now: Date = Date(),
        loginEmail: String? = nil) throws -> Data
    {
        guard !disabled else { throw ClaudeNativeReadError.disabled }
        guard !username.isEmpty else { throw ClaudeNativeReadError.malformed }
        try self.cooldownStore?.beginKeychainRead(manual: manual, now: now, loginEmail: loginEmail)
        do {
            let data = try self.runner(ClaudeNativeSecurityRequest(
                executable: "/usr/bin/security",
                arguments: ["find-generic-password", "-s", "Claude Code-credentials", "-a", username, "-w"],
                timeout: 1.5))
            try self.cooldownStore?.finishKeychainRead(failure: nil, startedAt: now)
            return data
        } catch {
            try? self.cooldownStore?.finishKeychainRead(
                failure: error as? ClaudeNativeReadError ?? .unreadable, startedAt: now)
            throw error
        }
    }
}
