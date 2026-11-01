import AgentBarBridge
import CodexBarCore
import Foundation

struct T3VerifyEnvironment {
    let t3UserData: URL, configURL: URL, paths: AgentBarStatePaths, homes: AgentBarHomes
    var codexHome: URL { // Provider-specific by design: rollouts are read from that CLI's home.
        let path = self.homes.baseEnvironment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? self.homes.userHome.appendingPathComponent(".codex")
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
