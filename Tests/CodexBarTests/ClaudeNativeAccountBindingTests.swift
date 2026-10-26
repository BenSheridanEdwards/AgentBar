import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeAccountBindingTests {
    static var mappings: [AccountMapping] {
        [("claude-1", "Claude (CodeWalnut)", "1"), ("claude-2", "Claude (Gmail)", "2")].map {
            AccountMapping(
                accountKey: AccountKey(rawValue: $0.0)!,
                provider: .claude,
                label: $0.1,
                source: .init(kind: .claudeSwap, id: $0.2))
        }
    }

    @Test func `legacy mappings bind independently without changing keys labels or sources`() {
        for (email, key) in [("ben@codewalnut.com", "claude-1"), ("bensheridanedwards@gmail.com", "claude-2")] {
            let match = ClaudeNativeAccountBindingResolver.resolve(
                email: email, mappings: Self.mappings, bindings: [:], attested: true)
            #expect(match?.accountKey.rawValue == key)
            #expect(match?.label == Self.mappings.first { $0.accountKey.rawValue == key }?.label)
            #expect(match?.source.kind == .claudeSwap)
        }
    }

    @Test func `ambiguous suffix and unattested login stay unmapped`() {
        var ambiguous = Self.mappings
        ambiguous[0].label = "Claude (Gmail)"
        #expect(ClaudeNativeAccountBindingResolver.resolve(
            email: "first@gmail.com", mappings: ambiguous, bindings: [:], attested: true) == nil)
        #expect(ClaudeNativeAccountBindingResolver.resolve(
            email: "first@gmail.com", mappings: Self.mappings, bindings: [:], attested: false) == nil)
    }

    @Test func `learned binding cannot be reassigned by a matching domain`() {
        let binding = ClaudeNativeAccountBinding(email: "first@gmail.com", source: "claude-swap:2")
        #expect(ClaudeNativeAccountBindingResolver.resolve(
            email: "second@gmail.com",
            mappings: Self.mappings,
            bindings: ["claude-2": binding],
            attested: true) == nil)
    }

    @Test func `retained ownership fingerprint outranks the label bootstrap`() throws {
        let prior = ProviderAccountUsageSnapshot(
            id: .init(
                source: "claude-swap",
                opaqueID: "1"),
            provider: .claude,
            displayLabel: "",
            accountEmail: "first@gmail.com",
            isActive: false,
            snapshot: nil,
            error: nil,
            sourceLabel: nil)
        let fingerprint = try #require(ClaudeSwapRetainedUsageStore.ownershipFingerprint(for: prior))
        let match = ClaudeNativeAccountBindingResolver.resolve(
            email: "first@gmail.com",
            mappings: Self.mappings,
            bindings: [:],
            fingerprints: ["claude-1": fingerprint],
            attested: true)
        #expect(match?.accountKey.rawValue == "claude-1")
    }

    @Test func `explicit email outranks a conflicting learned binding and round trips`() throws {
        let data = Data(
            #"""
            {"machine":{"id":"fixture"},"accounts":[{"accountKey":"claude-2","provider":"claude",
            "label":"Claude (Gmail)","source":{"kind":"claude-code","id":"gmail"},"email":"first@gmail.com"}]}
            """#
                .utf8)
        let config = try AgentBarConfigLoader.decode(data).config
        #expect(config.accounts.count == 1)
        let mapping = try #require(config.accounts.first)
        #expect(mapping.email == "first@gmail.com")
        #expect(try JSONDecoder().decode(AccountMapping.self, from: JSONEncoder().encode(mapping)).email == mapping
            .email)
        let match = ClaudeNativeAccountBindingResolver.resolve(
            email: "first@gmail.com",
            mappings: config.accounts,
            bindings: ["claude-2": .init(
                email: "other@example.com",
                source: "claude-code:gmail")],
            attested: false)
        #expect(match?.accountKey == mapping.accountKey)
    }
}

struct ClaudeNativeUsageStoreTests {
    @Test func `concurrent writers preserve measurements and serialized state is non secret`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeNativeUsageStore(root: root)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<12 {
                group.addTask {
                    try store.save(
                        email: "fixture\(index)@example.com",
                        usage: UsageSnapshot(
                            primary: .init(
                                usedPercent: Double(index),
                                windowMinutes: 300,
                                resetsAt: nil,
                                resetDescription: nil),
                            secondary: nil,
                            updatedAt: Date(timeIntervalSince1970: 100)),
                        accountKey: "claude-\(index)")
                }
            }
            try await group.waitForAll()
        }
        for index in 0..<12 {
            #expect(try store.load().measurements["fixture\(index)@example.com"]?.accountKey == "claude-\(index)")
        }
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        for forbidden in ["accessToken", "refreshToken", "Authorization"] {
            #expect(!text.contains(forbidden))
        }
        #expect(try store.load().measurements["fixture0@example.com"]?.usage
            .updatedAt == Date(timeIntervalSince1970: 100))
    }
}
