import AgentBarBridge
import CodexBarCore
import Foundation
import Testing

struct AgentBarStatePathsTests {
    @Test
    func `state paths are confined to the injected root without creating files`() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let paths = AgentBarStatePaths(root: root)
        let expected: [(URL, String)] = [
            (paths.switchLock, "account-switch.lock"),
            (paths.leases, "leases.json"),
            (paths.leasesLock, "leases.json.lock"),
            (paths.agentsDirectory, "agents"),
            (paths.apiTokensDirectory, "api-tokens"),
            (paths.audit, "account-switch-audit.jsonl"),
            (paths.latches, "floor-latches.json"),
            (paths.postChecks, "switch-postchecks.json"),
            (paths.managedGrokAccounts, "managed-grok-accounts.json"),
            (paths.managedGrokHomes, "managed-grok-homes"),
        ]
        for (url, filename) in expected {
            #expect(url.deletingLastPathComponent() == root)
            #expect(url.lastPathComponent == filename)
        }
        #expect(paths.agentRegistry.deletingLastPathComponent() == paths.agentsDirectory)
        #expect(paths.agentRegistry.lastPathComponent == "registry.json")
        #expect(paths.agentRegistryLock.deletingLastPathComponent() == paths.agentsDirectory)
        #expect(paths.agentRegistryLock.lastPathComponent == "registry.json.lock")
        #expect(paths.apiTokens.deletingLastPathComponent() == paths.apiTokensDirectory)
        #expect(paths.apiTokens.lastPathComponent == "tokens.json")
        #expect(paths.apiTokensLock.deletingLastPathComponent() == paths.apiTokensDirectory)
        #expect(paths.apiTokensLock.lastPathComponent == "tokens.json.lock")
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test
    func `production state discovery refuses tests before consulting the file manager`() {
        #expect(CodexCredentialFileAccess.isTestContext)
        #expect(throws: AgentBarStatePathsError.testContext) {
            try AgentBarStatePaths.production(fileManager: UndiscoverableFileManager())
        }
    }

    @Test
    func `homes retain only the supplied environment with redacted diagnostics`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let homes = AgentBarHomes(
            baseEnvironment: [
                "HOME": root.path,
                "CODEX_HOME": root.appendingPathComponent("codex").path,
                "GROK_HOME": root.appendingPathComponent("grok").path,
                "SYNTHETIC_SECRET": "fixture-environment-value",
            ],
            userHome: root)
        #expect(homes.userHome == root)
        #expect(homes.baseEnvironment.count == 4)
        #expect(homes.baseEnvironment["HOME"] == root.path)
        #expect(homes.baseEnvironment["CODEX_HOME"] == root.appendingPathComponent("codex").path)
        #expect(homes.baseEnvironment["GROK_HOME"] == root.appendingPathComponent("grok").path)
        let wrapped = try #require(Mirror(reflecting: homes).children.first { $0.label == "_baseEnvironment" })
        #expect(!String(reflecting: wrapped.value).contains(root.path))
        #expect(!String(reflecting: homes).contains("fixture-environment-value"))
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}

private final class UndiscoverableFileManager: FileManager, @unchecked Sendable {
    override func urls(for _: FileManager.SearchPathDirectory, in _: FileManager.SearchPathDomainMask) -> [URL] {
        Issue.record("Tests must not discover production state directories")
        return []
    }
}
