import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ClaudeTokenFileResult: Sendable {
    public var usage: UsageSnapshot?
    public var issue: ClaudeTokenFileIssue?
    public var retryAt: Date?
    public var status: String?
    public var sessionStatus: String?
    public var weeklyStatus: String?
    public var hasCredential = false
}

/// Non-secret account-scoped evidence, kept separately from attested live-login email measurements.
public struct ClaudeTokenFileStoredProbe: Codable, Sendable {
    public let fileID: String
    public var lastProbeAt: Date?
    public var usage: UsageSnapshot?
    public var issue: ClaudeTokenFileIssue?
    public var status: String?
    public var sessionStatus: String?
    public var weeklyStatus: String?
}

public struct ClaudeTokenFileUsageService: Sendable {
    private let store: ClaudeNativeUsageStore
    private let transport: any ProviderHTTPTransport
    private var backoff: ClaudeUsageBackoffStore {
        .init(root: self.store.fileURL.deletingLastPathComponent())
    }

    private static let transport = ProviderHTTPClient(session: URLSession(
        configuration: ClaudeOAuthUsageFetcher.usageSessionConfiguration(),
        delegate: ClaudeTokenFileRedirectDelegate(),
        delegateQueue: nil))

    package static func defaultTransport(underlying: any ProviderHTTPTransport) -> any ProviderHTTPTransport {
        ProviderHTTPTransportHandler { request in
            guard !CodexCredentialFileAccess.isTestContext else { throw ClaudeNativeReadError.disabled }
            return try await underlying.data(for: request)
        }
    }

    public init(
        store: ClaudeNativeUsageStore,
        transport: (any ProviderHTTPTransport)? = nil)
    {
        self.store = store
        self.transport = transport ?? Self.defaultTransport(underlying: Self.transport)
    }

    public func cached(
        accountKey: String,
        fileURL: URL,
        now: Date) -> ClaudeTokenFileResult
    {
        do {
            _ = try ClaudeTokenFileReader.read(at: fileURL)
        } catch {
            return .init(issue: error as? ClaudeTokenFileIssue ?? .unreadable)
        }
        do {
            return try self.stored(accountKey: accountKey, fileURL: fileURL, now: now)
        } catch {
            return .init(issue: .usageUnavailable, hasCredential: true)
        }
    }

    public func refresh(
        accountKey: String,
        fileURL: URL,
        model: String = "claude-haiku-4-5",
        manual: Bool = false,
        now: Date) async -> ClaudeTokenFileResult
    {
        await self.refresh(
            accountKey: accountKey,
            fileURL: fileURL,
            model: model,
            manual: manual,
            clock: { now })
    }

    package func refresh(
        accountKey: String,
        fileURL: URL,
        model: String = "claude-haiku-4-5",
        manual: Bool = false,
        clock: @escaping @Sendable () -> Date) async -> ClaudeTokenFileResult
    {
        var hasCredential = false
        do {
            let credential = try ClaudeTokenFileReader.read(at: fileURL)
            hasCredential = true
            let startedAt = clock()
            let cached = try self.stored(
                accountKey: accountKey,
                fileURL: fileURL,
                now: startedAt)
            guard cached.retryAt == nil else { return cached }
            let fileID = Self.fileID(
                accountKey: accountKey,
                fileURL: fileURL)
            guard try self.store.reserveTokenProbe(
                accountKey: accountKey,
                fileID: fileID,
                manual: manual,
                now: startedAt)
            else { return try self.stored(
                accountKey: accountKey,
                fileURL: fileURL,
                now: clock()) }
            try Task.checkCancellation()
            if let retryAt = try self.backoff.retryAt(
                accountID: Self.backoffID(accountKey: accountKey),
                now: clock())
            {
                var result = cached
                result.retryAt = retryAt
                return result
            }
            let result = await self.probe(
                credential: credential,
                backoffID: Self.backoffID(accountKey: accountKey),
                model: model,
                now: clock)
            try self.store.finishTokenProbe(
                accountKey: accountKey,
                fileID: fileID,
                startedAt: startedAt,
                result: result)
            return try self.stored(
                accountKey: accountKey,
                fileURL: fileURL,
                now: clock())
        } catch {
            return .init(
                issue: error as? ClaudeTokenFileIssue ?? .usageUnavailable,
                hasCredential: hasCredential)
        }
    }

    private func stored(
        accountKey: String,
        fileURL: URL,
        now: Date) throws -> ClaudeTokenFileResult
    {
        let fileID = Self.fileID(
            accountKey: accountKey,
            fileURL: fileURL)
        let entry = try self.store.load().tokenFiles?[accountKey]
        let matching = entry?.fileID == fileID ? entry : nil
        return try .init(
            usage: matching?.usage,
            issue: matching?.issue,
            retryAt: self.backoff.retryAt(
                accountID: Self.backoffID(accountKey: accountKey),
                now: now),
            status: matching?.status,
            sessionStatus: matching?.sessionStatus,
            weeklyStatus: matching?.weeklyStatus,
            hasCredential: matching?.issue != .rejected)
    }

    private static func backoffID(accountKey: String) -> String {
        // Account cooldowns survive path overrides and symlink retargets; the separate file hash guards cache
        // ownership.
        "setup-account:" + ClaudeNativeGeneration.digest(Data(accountKey.utf8))
    }

    private static func fileID(
        accountKey: String,
        fileURL: URL) -> String
    {
        "setup-file:" + ClaudeNativeGeneration.digest(Data((accountKey + "\0" + fileURL.standardizedFileURL.path).utf8))
    }

    private func probe(
        credential: ClaudeTokenFileCredential,
        backoffID: String,
        model: String,
        now: @Sendable () -> Date) async -> ClaudeTokenFileResult
    {
        do {
            var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 30
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue(
                "Bearer " + credential.value,
                forHTTPHeaderField: "Authorization")
            request.setValue(
                "oauth-2025-04-20",
                forHTTPHeaderField: "anthropic-beta")
            request.setValue(
                "2023-06-01",
                forHTTPHeaderField: "anthropic-version")
            request.setValue(
                "application/json",
                forHTTPHeaderField: "Content-Type")
            // Compatibility identifier, not an assertion about the installed Claude Code version. Keep this
            // pinned value under review as Anthropic's OAuth client contract evolves; never launch the owner
            // CLI for version detection just to make a probe.
            request.setValue(
                "claude-cli/2.1.0 (external, cli)",
                forHTTPHeaderField: "User-Agent")
            let configuredModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": configuredModel.isEmpty ? "claude-haiku-4-5" : configuredModel,
                "max_tokens": 1,
                "system": "You are Claude Code, Anthropic's official CLI for Claude.",
                "messages": [["role": "user", "content": "hi"]],
            ])
            // No retries: a transport failure may already have incurred inference cost.
            let response = try await self.transport.response(for: request)
            if [401, 403].contains(response.statusCode) { return .init(issue: .rejected) }
            guard response.statusCode == 200 || response.statusCode == 429 else {
                return .init(
                    issue: .usageUnavailable,
                    hasCredential: true)
            }
            let measuredAt = now()
            let usage = Self.usage(
                from: response.response,
                now: measuredAt)
            var result = ClaudeTokenFileResult(
                usage: usage,
                issue: usage == nil ? .usageUnavailable : nil,
                status: Self.status(
                    response.response,
                    name: "status"),
                sessionStatus: Self.status(
                    response.response,
                    name: "5h-status"),
                weeklyStatus: Self.status(
                    response.response,
                    name: "7d-status"),
                hasCredential: true)
            if response.statusCode == 429 {
                result.retryAt = try self.backoff.record(
                    accountID: backoffID,
                    retryAt: ClaudeOAuthUsageFetcher.retryAfterDate(
                        from: response.response,
                        now: measuredAt),
                    now: measuredAt)
            } else { try self.backoff.recordSuccess(
                accountID: backoffID,
                now: measuredAt) }
            return result
        } catch {
            // Underlying errors and response bodies can echo credentials. Do not retain or describe them.
            return .init(
                issue: .usageUnavailable,
                hasCredential: true)
        }
    }

    private static func usage(
        from response: HTTPURLResponse,
        now: Date) -> UsageSnapshot?
    {
        guard let status = self.status(response, name: "status"),
              let weeklyStatus = self.status(response, name: "7d-status"),
              let weekly = window(response, prefix: "7d", minutes: 10080) else { return nil }
        let session: RateWindow?
        let hasSessionHeaders = response.allHeaderFields.keys.contains {
            String(describing: $0).lowercased().hasPrefix("anthropic-ratelimit-unified-5h-")
        }
        if hasSessionHeaders {
            guard self.status(response, name: "5h-status") != nil,
                  let parsed = window(response, prefix: "5h", minutes: 300) else { return nil }
            session = parsed
        } else {
            guard status == "allowed" || (status == "allowed_warning" && weeklyStatus == "allowed_warning")
            else { return nil }
            session = nil
        }
        return UsageSnapshot(
            primary: session,
            secondary: weekly,
            updatedAt: now,
            identity: .init(
                providerID: .claude,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: nil),
            dataConfidence: .exact)
    }

    private static func window(
        _ response: HTTPURLResponse,
        prefix: String,
        minutes: Int) -> RateWindow?
    {
        let name = "anthropic-ratelimit-unified-" + prefix
        guard let raw = response.value(forHTTPHeaderField: name + "-utilization"),
              let utilization = Double(raw), utilization.isFinite, (0...1).contains(utilization),
              let reset = response.value(forHTTPHeaderField: name + "-reset"),
              let seconds = Double(reset), seconds.isFinite, seconds > 0, seconds < 253_402_300_800 else { return nil }
        return .init(
            usedPercent: utilization * 100,
            windowMinutes: minutes,
            resetsAt: Date(timeIntervalSince1970: seconds),
            resetDescription: nil)
    }

    private static func status(
        _ response: HTTPURLResponse,
        name: String) -> String?
    {
        guard let value = response.value(forHTTPHeaderField: "anthropic-ratelimit-unified-" + name),
              ["allowed", "allowed_warning", "rejected"].contains(value) else { return nil }
        return value
    }
}

/// A redirect must never turn a single reserved inference probe into another request.
private final class ClaudeTokenFileRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void)
    {
        completionHandler(nil)
    }
}
