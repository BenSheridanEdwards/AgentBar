import AgentBarBridge
import CodexBarCore
import Foundation

struct T3VerifyEnvironment {
    let t3UserData: URL, configURL: URL, paths: AgentBarStatePaths, homes: AgentBarHomes
    let auditURL: URL

    init(t3UserData: URL, configURL: URL, paths: AgentBarStatePaths, homes: AgentBarHomes, auditURL: URL? = nil) {
        self.t3UserData = t3UserData; self.configURL = configURL; self.paths = paths; self.homes = homes
        self.auditURL = auditURL ?? paths.audit
    }

    var codexHome: URL { // Provider-specific by design: rollouts are read from that CLI's home.
        let path = self.homes.baseEnvironment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? self.homes.userHome.appendingPathComponent(".codex")
    }

    func instanceHome(_ raw: String?) throws -> URL? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let path = GrokHomeScope.normalizedHomePath(raw, userHome: self.homes.userHome)
        else { throw CocoaError(.fileReadInvalidFileName) }
        return URL(fileURLWithPath: path)
    }

    static func production() throws -> Self {
        let paths = try AgentBarStatePaths.production()
        let home = FileManager.default.homeDirectoryForCurrentUser, env = ProcessInfo.processInfo.environment
        let config = CodexBarConfigStore.defaultURL(home: home, environment: env)
        let homes = AgentBarHomes(baseEnvironment: env, userHome: home)
        let data = home.appendingPathComponent(".t3/userdata")
        return Self(t3UserData: data, configURL: config, paths: paths, homes: homes)
    }
}
