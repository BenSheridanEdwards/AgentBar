import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

enum T3Verdict: String, Codable { case match = "MATCH", mismatch = "MISMATCH", unverified = "UNVERIFIED" }
struct T3RunVerdict: Codable, Equatable {
    let runId: String, ordinal: Int, instanceId: String?
    var expectedAccountKey: AccountKey?, expectedVia: String?, seenAccountKey: AccountKey?, seenId: String?
    var verdict: T3Verdict = .unverified, reason: String?
}

struct T3VerifyDocument: Codable { let threadId: String, runs: [T3RunVerdict], unavailable: String? }

enum T3Verifier {
    static func verify(thread: String, environment env: T3VerifyEnvironment) -> T3VerifyDocument {
        func unavailable(_ reason: String) -> T3VerifyDocument { .init(threadId: thread, runs: [], unavailable: reason)
        }
        let runs: [T3Run]
        switch T3StateReader.read(env.t3UserData.appendingPathComponent("statev2.sqlite"), thread: thread) {
        case let .unavailable(reason): return unavailable(reason)
        case let .runs(value): runs = value
        }
        let file = AgentBarConfigFile(url: env.configURL)
        guard let config = try? file.load().config, let (map, _) = try? file.t3Instances()
        else { return unavailable("config-unavailable") }
        let settings = T3InstanceSettings.load(env.t3UserData.appendingPathComponent("settings.json"))
        let managed = try? FileManagedCodexAccountStore(fileURL: env.paths.root
            .appendingPathComponent("managed-codex-accounts.json")).loadAccountMetadata()
        func identity(_ mapping: AccountMapping) -> String? { // Provider-specific by design: creator ids.
            guard mapping.provider == .codex, mapping.source.kind == .codexManaged else { return nil }
            return managed?.accounts.first { $0.id == UUID(uuidString: mapping.source.id) }?.effectiveWorkspaceAccountID
        }
        let providers = ["codex": AccountProvider.codex, "claudeAgent": .claude, "grok": .grok, "opencode": .opencodego]
        let rows = runs.map { run in
            var row = T3RunVerdict(runId: run.runId, ordinal: run.ordinal, instanceId: run.instanceId)
            func unknown(_ reason: String) -> T3RunVerdict { row.reason = reason; return row }
            guard let raw = run.instanceId, !raw.isEmpty else { return unknown("no-instance-id") }
            guard let id = T3InstanceID(rawValue: raw), let target = map.entries[id]
            else { return unknown("instance-not-mapped") }
            let key: AccountKey
            let reader = SwitchAuditLogReader(fileURL: env.auditURL, keepFiles: config.accountPolicy.audit.keepFiles)
            let (via, resolution) = self.expected(target, at: run.requestedAt, reader: reader)
            row.expectedVia = via
            switch resolution {
            case let .account(value): key = value
            case let .unknown(reason): return unknown(reason)
            }
            row.expectedAccountKey = key
            guard let expected = config.accounts.first(where: { $0.accountKey == key })
            else { return unknown("account-not-configured") }
            if expected.source.kind == .codexSystem { return unknown("system-login-not-compared") }
            guard let instance = settings?[raw], let driver = instance["driver"]
            else { return unknown("instance-settings-missing") } // Provider-specific by design: T3 drivers.
            guard providers[driver] == expected.provider else { return unknown("driver-provider-mismatch") }
            if expected.provider == .opencodego { return unknown("label-only") }
            let home: URL?
            do { home = try env.instanceHome(instance["homePath"]) } catch {
                return unknown("instance-home-invalid")
            }
            if expected.provider == .claude {
                let loginHome = home ?? env.homes.userHome
                return self.claude(row, expected: key, mappings: config.accounts, home: loginHome, environment: env)
            }
            if expected.provider == .grok { return self.grok(row, expected: expected, home: home, environment: env) }
            guard let sid = run.nativeSessionId else { return unknown("no-native-session") }
            guard sid.range(of: #"\A[A-Za-z0-9-]{1,64}\z"#, options: .regularExpression) != nil
            else { return unknown("bad-session-id") }
            guard let rollout = self.rollout(home: home ?? env.codexHome, session: sid)
            else { return unknown("rollout-missing") }
            guard let creator = self.creator(rollout) else { return unknown("rollout-unparseable") }
            row.seenId = self.scrub(creator, environment: env)
            row.seenAccountKey = config.accounts.first { identity($0) == creator }?.accountKey
            guard let wanted = identity(expected) else { return unknown("expected-identity-unknown") }
            row.verdict = wanted == creator ? .match : .mismatch
            return row
        }
        return T3VerifyDocument(threadId: thread, runs: rows, unavailable: nil)
    }

    private static func expected(
        _ target: T3InstanceTarget,
        at: Date?,
        reader: SwitchAuditLogReader) -> (String, SwitchAuditLogReader.Resolution)
    {
        switch target {
        case let .account(key): return ("map", .account(key))
        case let .followsLogin(provider):
            let resolution = at.map { reader.machineLogin(provider: provider, at: $0) } ?? .unknown("no-requested-at")
            return ("follows-login", resolution)
        }
    }

    private static func scrub(_ value: String, environment env: T3VerifyEnvironment) -> String {
        // Case-insensitive: macOS paths are, and Codex lowercases creator ids.
        let range = value.range(of: env.homes.userHome.path, options: [.anchored, .caseInsensitive])
        guard let end = range?.upperBound, end == value.endIndex || value[end] == "/" else {
            return AgentBarRedaction.scrub(value)
        }
        return AgentBarRedaction.scrub("~" + value[end...])
    }

    private static func claude(
        _ initial: T3RunVerdict,
        expected: AccountKey,
        mappings: [AccountMapping],
        home: URL,
        environment env: T3VerifyEnvironment) -> T3RunVerdict
    {
        var row = initial
        let login: ClaudeNativeIdentity
        do {
            // A claudeAgent homePath is HOME, independent of CLAUDE_CONFIG_DIR.
            login = try ClaudeNativeLoginReader(readFile: { try Data(contentsOf: $0) })
                .readIdentity(environment: ["HOME": home.path])
        } catch {
            switch error as? ClaudeNativeReadError {
            case .missing: row.reason = "claude-login-missing"
            case .malformed: row.reason = "claude-login-unparseable"
            default: row.reason = "claude-login-unavailable"
            }
            return row
        }
        row.seenId = login.accountUUID.map { self.scrub($0, environment: env) }
        guard let state = try? ClaudeNativeUsageStore(root: env.paths.root).load() else {
            row.reason = "claude-bindings-unavailable"; return row
        }
        guard let seen = ClaudeNativeAccountBindingResolver.resolve(
            email: login.email, mappings: mappings, bindings: state.bindings, attested: false)
        else {
            row.reason = "claude-login-unmapped"; return row
        }
        row.seenAccountKey = seen.accountKey
        row.verdict = seen.accountKey == expected ? .match : .mismatch
        row.reason = "current-login"
        return row
    }

    /// realpath of the deepest existing folder; resolvingSymlinksInPath keeps /var only for paths that exist.
    private static func canonical(_ url: URL) -> URL {
        let url = url.standardizedFileURL, parent = url.deletingLastPathComponent()
        let real = realpath(url.path, nil); defer { free(real) }
        if let real { return URL(fileURLWithPath: String(cString: real)) }
        return parent.path == url.path ? url : self.canonical(parent).appendingPathComponent(url.lastPathComponent)
    }

    private static func grok(
        _ initial: T3RunVerdict,
        expected: AccountMapping,
        home: URL?,
        environment env: T3VerifyEnvironment) -> T3RunVerdict
    {
        var row = initial
        guard let seen = home ?? (try? env.homes.grokLiveHome()) else {
            row.reason = "grok-home-unavailable"; return row
        }
        let wanted: URL?
        switch expected.source.kind {
        case .grokSystem where expected.source.id == "live": wanted = try? env.homes.grokLiveHome()
        case .grokManaged:
            let accounts = try? FileManagedGrokAccountStore(fileURL: env.paths.managedGrokAccounts).loadAccounts()
            let path = accounts?.accounts.first { $0.id == UUID(uuidString: expected.source.id) }?.managedHomePath
            wanted = try? env.instanceHome(path)
        default: wanted = nil
        }
        let normalized = self.canonical(seen)
        let homeParts = self.canonical(env.homes.userHome).pathComponents
        row.seenId = AgentBarRedaction.scrub(normalized.pathComponents.starts(with: homeParts)
            ? (["~"] + normalized.pathComponents.dropFirst(homeParts.count)).joined(separator: "/")
            : "…/" + normalized.lastPathComponent)
        guard let wanted else { row.reason = "expected-identity-unknown"; return row }
        row.verdict = normalized == self.canonical(wanted) ? .match : .mismatch
        row.reason = "current-home"
        return row
    }

    private static func rollout(home: URL, session: String) -> URL? {
        func find(_ directory: URL, depth: Int) -> URL? {
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return nil }
            for url in children.sorted(by: { $0.path < $1.path }) {
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    if depth > 0, let found = find(url, depth: depth - 1) { return found }
                } else if url.lastPathComponent.hasPrefix("rollout-"),
                          url.lastPathComponent.hasSuffix("-\(session).jsonl") { return url }
            }
            return nil
        }
        return find(home.appendingPathComponent("sessions"), depth: 3)
            ?? find(home.appendingPathComponent("archived_sessions"), depth: 0)
    }

    private static func creator(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1_048_576), data.count < 1_048_576 || data.contains(10),
              let json = try? JSONSerialization.jsonObject(with: Data(data.prefix { $0 != 10 })) as? [String: Any],
              json["type"] as? String == "session_meta" else { return nil }
        return ManagedCodexAccount
            .normalizeProviderAccountID((json["payload"] as? [String: Any])?["creator_account_id"] as? String)
    }
}
