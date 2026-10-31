import Foundation

public struct ClaudeNativeLoginSnapshot: Sendable {
    public let identity: ClaudeNativeIdentity?
    public let state: ClaudeNativeLoginState
    public let usage: UsageSnapshot?
    public let attested: Bool
    public let retryAt: Date?
    public let issue: ClaudeNativeReadError?
    public let isTransientFailure: Bool

    public init(
        identity: ClaudeNativeIdentity?,
        state: ClaudeNativeLoginState,
        usage: UsageSnapshot? = nil,
        attested: Bool = false,
        retryAt: Date? = nil,
        issue: ClaudeNativeReadError? = nil,
        isTransientFailure: Bool? = nil)
    {
        self.identity = identity
        self.state = state
        self.usage = usage
        self.attested = attested
        self.retryAt = retryAt
        self.issue = issue
        self.isTransientFailure = isTransientFailure ?? (issue == .usageUnavailable)
    }
}

/// Claude Code owns login and refresh. This service has only read and GET capabilities.
public actor ClaudeNativeUsageService {
    public static let shared = ClaudeNativeUsageService()
    private var rejectedGenerations: Set<String> = []
    private var mismatchedGenerations: Set<String> = []
    private var attestations: [String: String] = [:]
    private var profiles: [String: OAuthProfileResponse] = [:]
    private var profileRequests: [String: Task<OAuthProfileResponse, Error>] = [:]

    private struct LoginFileReadFailure: Error {
        let issue: ClaudeNativeReadError
    }

    private struct Evidence {
        let identity: ClaudeNativeIdentity
        let signature: String
    }

    private static let transport = ProviderHTTPClient(session: ProviderHTTPClient.redirectGuardedSession(
        configuration: ClaudeOAuthUsageFetcher.usageSessionConfiguration()))

    public init() {}

    public func refresh(
        environment: [String: String],
        reader: ClaudeNativeLoginReader = .init(),
        credentialReader: (@Sendable () throws -> Data)? = nil,
        transport: (any ProviderHTTPTransport)? = nil,
        backoffStore: ClaudeUsageBackoffStore? = .current,
        now: @escaping @Sendable () -> Date = { Date() }) async -> ClaudeNativeLoginSnapshot
    {
        let readCredential = credentialReader ??
            { try ClaudeNativeCredentialLoader.productionRead(environment: environment) }
        let transport = transport ?? Self.transport
        var observedCredential: ClaudeNativeAccessCredential?
        // Login writes may be non-atomic. Retry one unstable observation, then fail closed.
        for attempt in 0...1 {
            var identity: ClaudeNativeIdentity?
            var attested = false
            var observedGeneration: String?
            do {
                try Task.checkCancellation()
                identity = try Self.readLoginFile { try reader.readIdentity(environment: environment) }
                let owner = identity!
                let signature = try Self.readLoginFile { try reader.signature(environment: environment) }
                if observedCredential == nil {
                    observedCredential = try ClaudeNativeAccessCredential.decode(readCredential())
                }
                let credential = observedCredential!
                let generation = Self.generation(credential, signature: signature)
                observedGeneration = generation
                if self.rejectedGenerations.contains(generation) {
                    return .init(identity: owner, state: .signedInAwaitingRefresh)
                }
                if self.mismatchedGenerations.contains(generation) {
                    return .init(identity: owner, state: .unavailable, issue: .changing)
                }
                try self.verifyCurrent(
                    Evidence(identity: owner, signature: signature), reader: reader, environment: environment)
                guard let expires = credential.expiresAt, expires > now() else {
                    return .init(identity: owner, state: .signedInAwaitingRefresh)
                }
                attested = self.attestations[generation] == owner.email
                if !attested {
                    let profile = try await self.profile(
                        generation: generation,
                        accessToken: credential.accessToken,
                        transport: transport,
                        backoffStore: backoffStore,
                        now: now)
                    guard profile.emailAddress?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == owner
                        .email,
                        owner.accountUUID == nil || profile.accountUuid == nil ||
                        owner.accountUUID?.lowercased() == profile.accountUuid?.lowercased()
                    else {
                        if self.mismatchedGenerations.count > 16 { self.mismatchedGenerations.removeAll() }
                        self.mismatchedGenerations.insert(generation)
                        throw ClaudeNativeReadError.changing
                    }
                    try self.verifyCurrent(
                        Evidence(identity: owner, signature: signature),
                        reader: reader,
                        environment: environment)
                    if let backoffStore {
                        try ClaudeUsageBackoffIdentity.register(
                            profile: profile, accessToken: credential.accessToken, store: backoffStore, now: now())
                    }
                    if self.attestations.count > 16 { self.attestations.removeAll() }
                    self.attestations[generation] = owner.email
                    attested = true
                }
                let response = try await ClaudeOAuthUsageFetcher.fetchUsage(
                    accessToken: credential.accessToken,
                    detectClaudeVersion: false,
                    environment: environment,
                    transport: transport,
                    backoffStore: backoffStore,
                    now: now)
                try self.verifyCurrent(
                    Evidence(identity: owner, signature: signature),
                    reader: reader,
                    environment: environment)
                var usage = try ClaudeUsageFetcher.mapOAuthUsage(
                    response,
                    subscriptionType: credential.subscriptionType,
                    rateLimitTier: credential.rateLimitTier,
                    now: now())
                usage.accountEmail = owner.email
                usage.accountID = owner.accountUUID
                return .init(
                    identity: owner,
                    state: .signedIn,
                    usage: ClaudeOAuthFetchStrategy.snapshot(from: usage, dataConfidence: .exact),
                    attested: true)
            } catch ClaudeOAuthFetchError.unauthorized {
                if let observedGeneration {
                    if self.rejectedGenerations.count > 16 { self.rejectedGenerations.removeAll() }
                    self.rejectedGenerations.insert(observedGeneration)
                }
                return .init(identity: identity, state: .signedInAwaitingRefresh, attested: attested)
            } catch let ClaudeOAuthFetchError.rateLimited(retryAt) {
                return .init(
                    identity: identity,
                    state: identity == nil ? .unavailable : .signedIn,
                    attested: attested,
                    retryAt: retryAt)
            } catch {
                let failure = error as? ClaudeNativeReadError ?? .usageUnavailable
                // Only unstable login-file observations and identity changes justify another credential read.
                // A missing Keychain item or malformed credential costs one security run per pass.
                if let retryIssue = (error as? LoginFileReadFailure)?.issue
                    ?? (failure == .changing ? failure : nil)
                {
                    if attempt == 0 {
                        observedCredential = nil
                        continue
                    }
                    return .init(identity: identity, state: .unavailable, issue: retryIssue)
                }
                return .init(
                    identity: identity,
                    state: identity == nil || failure == .missing || failure == .malformed ? .unavailable : .signedIn,
                    attested: attested,
                    issue: failure,
                    isTransientFailure: observedCredential != nil && Self.isTransientFailure(error))
            }
        }
        return .init(identity: nil, state: .unavailable, issue: .changing)
    }

    private static func readLoginFile<Value>(_ read: () throws -> Value) throws -> Value {
        do { return try read() } catch let issue as ClaudeNativeReadError
            where issue == .missing || issue == .malformed
        {
            throw LoginFileReadFailure(issue: issue)
        }
    }

    private static func isTransientFailure(_ error: Error) -> Bool {
        guard !ClaudeOAuthFetchError.isCancellation(error) else { return false }
        switch error {
        case let failure as ClaudeNativeReadError:
            return failure == .usageUnavailable
        case let failure as ClaudeOAuthFetchError:
            switch failure {
            case let .networkError(underlying): return underlying is URLError
            case let .serverError(status, _): return (500...599).contains(status)
            default: return false
            }
        default:
            return error is URLError
        }
    }

    private func profile(
        generation: String,
        accessToken: String,
        transport: any ProviderHTTPTransport,
        backoffStore: ClaudeUsageBackoffStore?,
        now: @escaping @Sendable () -> Date) async throws -> OAuthProfileResponse
    {
        if let profile = self.profiles[generation] { return profile }
        if let request = self.profileRequests[generation] { return try await request.value }
        let request = Task {
            try await ClaudeOAuthUsageFetcher.fetchProfile(
                accessToken: accessToken,
                transport: transport,
                registerIdentity: false,
                backoffStore: backoffStore,
                now: now)
        }
        self.profileRequests[generation] = request
        defer { self.profileRequests[generation] = nil }
        let profile = try await request.value
        if self.profiles.count > 16 { self.profiles.removeAll() }
        self.profiles[generation] = profile
        return profile
    }

    private static func generation(_ credential: ClaudeNativeAccessCredential, signature: String) -> String {
        ClaudeNativeGeneration.digest(Data(credential.accessToken.utf8)) + ":" + signature
            + ":" + String(describing: credential.expiresAt)
    }

    private func verifyCurrent(
        _ evidence: Evidence,
        reader: ClaudeNativeLoginReader,
        environment: [String: String]) throws
    {
        try Task.checkCancellation()
        // One credential read per stable attempt. Profile attestation binds that token to the observed account;
        // identity/file-generation checks reject owner changes without re-running security after each GET.
        // Same-account Keychain rotation is observed on the next pass; it cannot attach usage to another email.
        try Self.readLoginFile {
            guard try reader.readIdentity(environment: environment) == evidence.identity,
                  try reader.signature(environment: environment) == evidence.signature
            else { throw ClaudeNativeReadError.changing }
        }
    }
}
