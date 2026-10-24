import AgentBarKit
import Foundation

enum SwitchShellFormatterError: Error {
    case invalidEnvironment
}

enum SwitchShellFormatter {
    /// Only the declared switch environment can become shell source. Validate before emitting any commands.
    static func format(_ environment: SwitchEnvDTO) throws -> String {
        let allowedUnsets: Set = ["CODEX_HOME", "GROK_HOME", "OPENAI_API_KEY", "GROK_OAUTH_TOKEN"]
        guard environment.unset.allSatisfy(allowedUnsets.contains),
              [environment.CODEX_HOME, environment.GROK_HOME].compactMap(\.self).allSatisfy({ !$0.contains("\0") })
        else { throw SwitchShellFormatterError.invalidEnvironment }
        var commands = environment.unset.map { "unset \($0)" }
        if let home = environment.CODEX_HOME { commands.append("export CODEX_HOME=\(self.quote(home))") }
        if let home = environment.GROK_HOME { commands.append("export GROK_HOME=\(self.quote(home))") }
        return commands.joined(separator: "\n")
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
