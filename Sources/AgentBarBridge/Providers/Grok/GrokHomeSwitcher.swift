import AgentBarKit
import CodexBarCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Selects the next process's home without writing or refreshing any credential.
public struct GrokHomeSwitcher: AccountSwitcher {
    private let store: any ManagedGrokAccountStoring
    private let matcher: GrokLiveAccountMatcher

    public init(store: any ManagedGrokAccountStoring, homes: AgentBarHomes) {
        self.store = store
        self.matcher = GrokLiveAccountMatcher(homes: homes)
    }

    public func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        guard plan.provider == .grok, plan.targetRef.provider == .grok else {
            throw SwitchRefusal(
                code: .switcherUnavailable, detail: "No Agent Bar adapter is available for this account")
        }
        guard plan.scope == .agent else {
            throw SwitchRefusal(code: .scopeUnsupported, detail: "Agent Bar supports only per-agent Grok switches")
        }
        if plan.targetRef.source == .grokSystem, plan.targetRef.opaqueID == "live" {
            guard try self.matcher.liveAccount(in: []) != nil else {
                throw GrokLiveAccountMatcher.credentialRefusal
            }
            return Self.defaultHomeOutcome
        }
        let account: ManagedGrokAccount
        do {
            guard plan.targetRef.source == .grokManaged,
                  let id = UUID(uuidString: plan.targetRef.opaqueID),
                  let stored = try self.store.loadAccounts().account(id: id)
            else {
                throw SwitchRefusal(code: .unknownTarget, detail: "The target managed account no longer exists")
            }
            account = stored
        } catch let refusal as SwitchRefusal {
            throw refusal
        } catch {
            throw SwitchRefusal(code: .adapterFailed, detail: "Agent Bar could not read the managed Grok accounts")
        }
        if try self.matcher.isLive(account) { return Self.defaultHomeOutcome }
        return try SwitchOutcome(env: SwitchEnvironment(
            grokHome: self.matcher.managedHome(account).path, unset: ["GROK_OAUTH_TOKEN"]))
    }

    private static var defaultHomeOutcome: SwitchOutcome {
        SwitchOutcome(
            env: SwitchEnvironment(unset: ["GROK_HOME", "GROK_OAUTH_TOKEN"]),
            warnings: ["uses-default-home"])
    }
}

/// Principal-bound identity reads shared by switching and the live-account resolver.
public struct GrokLiveAccountMatcher: Sendable {
    private let homes: AgentBarHomes

    public init(homes: AgentBarHomes) {
        self.homes = homes
    }

    public func isLive(_ account: ManagedGrokAccount) throws(SwitchRefusal) -> Bool {
        let target = try self.targetIdentity(account)
        guard let live = try self.identity(at: self.liveHome()) else { return false }
        return target.userID == live.userID
    }

    public func liveAccount(in accounts: [ManagedGrokAccount]) throws(SwitchRefusal) -> AccountRef? {
        guard let live = try self.identity(at: self.liveHome()) else { return nil }
        for account in accounts {
            if let userID = account.userID {
                if userID == live.userID {
                    return AccountRef(provider: .grok, source: .grokManaged, opaqueID: account.id.uuidString)
                }
            } else if let target = try? self.targetIdentity(account), target.userID == live.userID {
                // Legacy metadata may have only email; compare actual principal IDs before sharing a home.
                return AccountRef(provider: .grok, source: .grokManaged, opaqueID: account.id.uuidString)
            }
        }
        return AccountRef(provider: .grok, source: .grokSystem, opaqueID: "live")
    }

    fileprivate func managedHome(_ account: ManagedGrokAccount) throws(SwitchRefusal) -> URL {
        guard let path = GrokHomeScope.normalizedHomePath(account.managedHomePath, userHome: self.homes.userHome) else {
            throw Self.credentialRefusal
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private func liveHome() throws(SwitchRefusal) -> URL {
        if let raw = self.homes.baseEnvironment["GROK_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty
        {
            guard let path = GrokHomeScope.normalizedHomePath(raw, userHome: self.homes.userHome) else {
                throw SwitchRefusal(code: .adapterFailed, detail: "Agent Bar requires an absolute Grok home path")
            }
            return URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        }
        // The machine layout may place the CLI home behind a user-owned directory alias.
        return self.homes.userHome.appendingPathComponent(".grok", isDirectory: true).resolvingSymlinksInPath()
    }

    private func targetIdentity(_ account: ManagedGrokAccount) throws(SwitchRefusal) -> Identity {
        guard let identity = try self.identity(at: self.managedHome(account)),
              account.matchesOwner(userID: identity.userID, email: identity.email)
        else { throw Self.credentialRefusal }
        return identity
    }

    private struct Identity {
        let userID: String
        let email: String?
    }

    private func identity(at home: URL) throws(SwitchRefusal) -> Identity? {
        do {
            guard let data = try Self.readAuth(at: home) else { return nil }
            let credentials = try GrokCredentialsStore.parse(data: data)
            guard let userID = credentials.userId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !userID.isEmpty
            else { throw Self.credentialRefusal }
            return Identity(userID: userID, email: credentials.email)
        } catch {
            throw Self.credentialRefusal
        }
    }

    /// Unlike state-file reads, inspecting a CLI-owned home never creates directories or changes permissions.
    private static func readAuth(at home: URL) throws -> Data? {
        guard let directory = try GrokStoreFile.openDirectory(home, create: false) else { return nil }
        defer { _ = close(directory) }
        let descriptor = openat(directory, "auth.json", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw FileManagedGrokAccountStoreError.unavailable
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try GrokStoreFile.validate(descriptor)
        return try handle.readToEnd() ?? Data()
    }

    fileprivate static var credentialRefusal: SwitchRefusal {
        SwitchRefusal(code: .credential, detail: "Grok account identity could not be read safely")
    }
}
