import AgentBarBridge
import CodexBarCore
import Foundation

struct AppLiveAccountContext: Sendable {
    let paths: AgentBarStatePaths
    let homes: AgentBarHomes
    let audit: AppAccountSwitchAudit
    let go: OpenCodeGoAccountPromotionCoordinator

    init(paths: AgentBarStatePaths, homes: AgentBarHomes, audit: AppAccountSwitchAudit) {
        self.paths = paths
        self.homes = homes
        self.audit = audit
        let root = homes.openCodeDataHome()
        self.go = .init(
            authURL: root.appendingPathComponent("auth.json"),
            databaseURL: root.appendingPathComponent("opencode.db"),
            audit: audit,
            environment: homes.baseEnvironment)
    }

    static func production() throws -> Self {
        try .init(
            paths: .production(),
            homes: .init(
                baseEnvironment: ProcessInfo.processInfo.environment,
                userHome: FileManager.default.homeDirectoryForCurrentUser),
            audit: .production())
    }

    var grok: GrokAccountPromotionCoordinator {
        .init(store: .init(fileURL: self.paths.managedGrokAccounts), homes: self.homes, audit: self.audit)
    }
}

/// Menu construction reads this memory-only snapshot. Detection runs on a worker, once per refresh.
@MainActor
final class AppLiveAccountDetection {
    #if DEBUG
    @TaskLocal static var beforeSnapshotForTesting: (@Sendable () async -> Void)?
    #endif

    private(set) var context: AppLiveAccountContext?
    private(set) var liveGrokID: String?
    private(set) var liveGoIDs: Set<String> = []
    private(set) var grokError: String?
    private(set) var goError: String?
    private(set) var refreshedAt: Date?
    private(set) var isRefreshing = false
    private var pendingGoAccounts: [ProviderTokenAccount]?
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []

    init(context: AppLiveAccountContext? = nil) { self.context = context }

    func refresh(goAccounts: [ProviderTokenAccount]) async {
        self.pendingGoAccounts = goAccounts
        if self.isRefreshing {
            await withCheckedContinuation { self.refreshWaiters.append($0) }
            return
        }
        self.isRefreshing = true
        defer {
            self.isRefreshing = false
            self.refreshedAt = Date()
            let waiters = self.refreshWaiters
            self.refreshWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }
        // A post-switch request must outlive an older menu-open read. Coalesce pending requests,
        // then let every caller return only after the newest requested snapshot has been published.
        while let accounts = self.pendingGoAccounts {
            self.pendingGoAccounts = nil
            await self.refreshSnapshot(goAccounts: accounts)
        }
    }

    private func refreshSnapshot(goAccounts: [ProviderTokenAccount]) async {
        #if DEBUG
        await Self.beforeSnapshotForTesting?()
        #endif
        if self.context == nil, !CodexCredentialFileAccess.isTestContext {
            self.context = try? await Task.detached { try AppLiveAccountContext.production() }.value
        }
        guard let context else { return }
        let result = await Task.detached { () -> Snapshot in
            var result = Snapshot()
            do {
                result.grokID = try context.grok.liveManagedAccountID()?.uuidString.lowercased()
            } catch { result.grokError = "Live Grok login is unavailable. Repair it before switching." }
            do {
                // Read one SQLite/JSON snapshot, rather than one read and busy timeout for each row.
                let key = try context.go.currentKey()
                // Provider-specific by design: Go live identity matches CLI API keys, excluding usage cookies.
                result.goIDs = Set(goAccounts.filter {
                    TokenAccountSupportCatalog
                        .envOverride(for: .opencodego, token: $0.token)?["OPENCODE_API_KEY"] == key
                        && key != nil
                }.map { $0.id.uuidString.lowercased() })
            } catch {
                result.goError = (error as? AppAccountPromotionError)?.refusal == .lockBusy
                    ? error.localizedDescription
                    : "Live OpenCode Go login is unavailable. Repair it before switching."
            }
            return result
        }.value
        self.liveGrokID = result.grokID
        self.liveGoIDs = result.goIDs
        self.grokError = result.grokError
        self.goError = result.goError
    }

    private struct Snapshot: Sendable {
        var grokID: String?
        var goIDs: Set<String> = []
        var grokError: String?
        var goError: String?
    }
}
