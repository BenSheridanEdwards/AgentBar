import CodexBarCore
import Foundation

public enum AgentBarStatePathsError: LocalizedError, Equatable, Sendable {
    case testContext
    case applicationSupportUnavailable

    public var errorDescription: String? {
        switch self {
        case .testContext:
            "Agent Bar tests must inject their state directory."
        case .applicationSupportUnavailable:
            "Agent Bar could not locate the application support directory."
        }
    }
}

/// State locations only. Constructing these paths never creates or reads any files.
public struct AgentBarStatePaths: Sendable {
    public let root: URL

    public var claudeNativeUsage: URL {
        self.root.appendingPathComponent("claude-native-usage.json")
    }

    public var switchLock: URL {
        self.root.appendingPathComponent("account-switch.lock")
    }

    public var leases: URL {
        self.root.appendingPathComponent("leases.json")
    }

    public var leasesLock: URL {
        self.root.appendingPathComponent("leases.json.lock")
    }

    public var agentsDirectory: URL {
        self.root.appendingPathComponent("agents", isDirectory: true)
    }

    public var apiTokensDirectory: URL {
        self.root.appendingPathComponent("api-tokens", isDirectory: true)
    }

    public var apiTokens: URL {
        self.apiTokensDirectory.appendingPathComponent("tokens.json")
    }

    public var apiTokensLock: URL {
        self.apiTokensDirectory.appendingPathComponent("tokens.json.lock")
    }

    public var agentRegistry: URL {
        self.agentsDirectory.appendingPathComponent("registry.json")
    }

    public var agentRegistryLock: URL {
        self.agentsDirectory.appendingPathComponent("registry.json.lock")
    }

    public var audit: URL {
        self.root.appendingPathComponent("account-switch-audit.jsonl")
    }

    public var floorBreaches: URL {
        self.root.appendingPathComponent("floor-breaches.json")
    }

    public var latches: URL {
        self.root.appendingPathComponent("floor-latches.json")
    }

    public var postChecks: URL {
        self.root.appendingPathComponent("switch-postchecks.json")
    }

    public var managedGrokAccounts: URL {
        self.root.appendingPathComponent("managed-grok-accounts.json")
    }

    public var managedGrokHomes: URL {
        self.root.appendingPathComponent("managed-grok-homes", isDirectory: true)
    }

    public init(root: URL) {
        self.root = root
    }

    /// Resolve the production directory only outside tests; tests must always supply their own root.
    public static func production(fileManager: FileManager = .default) throws -> Self {
        guard !CodexCredentialFileAccess.isTestContext else { throw AgentBarStatePathsError.testContext }
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw AgentBarStatePathsError.applicationSupportUnavailable
        }
        return Self(root: support.appendingPathComponent(ProductIdentity.supportDirectoryName, isDirectory: true))
    }
}
