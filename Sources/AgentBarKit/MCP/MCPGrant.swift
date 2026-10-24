import Foundation

/// A startup snapshot of the local MCP session's permissions. Peer access is never granted.
public struct MCPGrant: Sendable, Equatable {
    public let scopes: Set<APIScope>
    public let switchSource: Source

    public enum Source: String, Sendable {
        case flag, config, defaultValue = "default"
    }

    public static func resolve(
        allowSwitchFlag: Bool?,
        readOnly: Bool,
        config: AgentBarConfigLoader.Loaded?) -> Result<Self, MCPGrantError>
    {
        if readOnly {
            guard allowSwitchFlag != true else { return .failure(.conflict) }
            return .success(Self(scopes: [.read], switchSource: .flag))
        }

        let allowSwitch: Bool
        let source: Source
        if let flag = allowSwitchFlag {
            allowSwitch = flag
            source = .flag
        } else if let configured = config?.config.mcp.allowSwitch {
            allowSwitch = configured
            source = .config
        } else {
            allowSwitch = false
            source = .defaultValue
        }
        var scopes: Set<APIScope> = [.read, .agentsWrite]
        if allowSwitch { scopes.insert(.accountsSwitch) }
        return .success(Self(scopes: scopes, switchSource: source))
    }
}

public enum MCPGrantError: Error, Sendable, Equatable {
    case conflict
}
