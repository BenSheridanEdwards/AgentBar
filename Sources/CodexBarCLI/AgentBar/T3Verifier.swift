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
        func identity(_ mapping: AccountMapping) -> String? { // Provider-specific by design: only one CLI records run creator ids.
            guard mapping.provider == .codex, mapping.source.kind == .codexManaged else { return nil }
            return managed?.accounts.first { $0.id == UUID(uuidString: mapping.source.id) }?.effectiveWorkspaceAccountID
        }
        let rows = runs.map { run in
            var row = T3RunVerdict(runId: run.runId, ordinal: run.ordinal, instanceId: run.instanceId)
            func unknown(_ reason: String) -> T3RunVerdict { row.reason = reason; return row }
            guard let raw = run.instanceId, !raw.isEmpty else { return unknown("no-instance-id") }
            guard let id = T3InstanceID(rawValue: raw), let target = map.entries[id]
            else { return unknown("instance-not-mapped") }
            guard case let .account(key) = target else {
                row.expectedVia = "follows-login"; return unknown("follows-login-pending")
            }
            row.expectedAccountKey = key; row.expectedVia = "map"
            guard let expected = config.accounts.first(where: { $0.accountKey == key })
            else { return unknown("account-not-configured") }
            if expected.source.kind == .codexSystem { return unknown("system-login-not-compared") }
            guard let instance = settings?[raw], let driver = instance["driver"]
            else { return unknown("instance-settings-missing") } // Provider-specific by design: T3 driver names map to providers.
            var providers: [String: AccountProvider] = ["codex": .codex, "claudeAgent": .claude, "grok": .grok]
            providers["opencode"] = .opencodego
            guard providers[driver] == expected.provider else { return unknown("driver-provider-mismatch") }
            guard expected.provider == .codex else {
                return unknown(expected.provider == .opencodego ? "label-only" : "provider-check-pending")
            }
            guard let sid = run.nativeSessionId else { return unknown("no-native-session") }
            guard sid.range(of: #"\A[A-Za-z0-9-]{1,64}\z"#, options: .regularExpression) != nil
            else { return unknown("bad-session-id") }
            let home = instance["homePath"].flatMap {
                $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
            } ?? env.codexHome
            guard let rollout = self.rollout(home: home, session: sid) else { return unknown("rollout-missing") }
            guard let creator = self.creator(rollout) else { return unknown("rollout-unparseable") }
            row.seenId = creator
            row.seenAccountKey = config.accounts.first { identity($0) == creator }?.accountKey
            guard let wanted = identity(expected) else { return unknown("expected-identity-unknown") }
            row.verdict = wanted == creator ? .match : .mismatch
            return row
        }
        return T3VerifyDocument(threadId: thread, runs: rows, unavailable: nil)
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
