import AgentBarKit
import CodexBarCore
import Foundation

/// Provider homes and subprocess environment supplied by the caller, never discovered implicitly.
public struct AgentBarHomes: Sendable {
    @ProcessEnvironment public var baseEnvironment: [String: String]
    public let userHome: URL

    public init(baseEnvironment: [String: String], userHome: URL) {
        self.baseEnvironment = baseEnvironment
        self.userHome = userHome
    }
}

extension AgentBarHomes {
    public func grokLiveHome() throws -> URL {
        let raw = self.baseEnvironment["GROK_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Provider-specific by design: Grok uses GROK_HOME; OpenCode uses its native XDG data subdirectory.
        guard let raw, !raw.isEmpty else { return self.userHome.appendingPathComponent(".grok", isDirectory: true) }
        guard let path = GrokHomeScope.normalizedHomePath(raw, userHome: self.userHome) else {
            throw SwitchRefusal(code: .adapterFailed, detail: "Agent Bar requires an absolute Grok home path")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    public func openCodeDataHome() -> URL {
        let data = self.baseEnvironment["XDG_DATA_HOME"].flatMap {
            ($0 as NSString).isAbsolutePath ? URL(fileURLWithPath: $0, isDirectory: true) : nil
        } ?? self.userHome.appendingPathComponent(".local/share", isDirectory: true)
        return data.appendingPathComponent("opencode", isDirectory: true).resolvingSymlinksInPath()
    }
}
