import Foundation

public enum CodexHomeScope {
    public static func isAppServerProcess(_ pid: Int32) -> Bool {
        #if canImport(Darwin)
        guard pid > 0, let arguments = DarwinProcessEnumerator.arguments(pid: pid) else { return false }
        return self.isAppServer(arguments: arguments)
        #else
        return false
        #endif
    }

    static func isAppServer(arguments: [String]) -> Bool {
        guard let executable = arguments.first else { return false }
        // Provider-specific by design: match the managed Codex daemon's native command.
        return URL(fileURLWithPath: executable).lastPathComponent == "codex" &&
            arguments.dropFirst().starts(with: ["app-server"]) &&
            arguments.contains("--listen") && arguments.contains("unix://")
    }

    public static func normalizedHomePath(
        _ rawPath: String?,
        fileManager: FileManager = .default)
        -> String?
    {
        guard var path = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
            return nil
        }
        if path == "~" {
            path = fileManager.homeDirectoryForCurrentUser.path
        } else if path.hasPrefix("~/") {
            path = fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent(String(path.dropFirst(2)), isDirectory: true)
                .path
        } else if path.hasPrefix("~") {
            return nil
        }
        guard (path as NSString).isAbsolutePath else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
    }

    public static func ambientHomeURL(
        env: [String: String],
        fileManager: FileManager = .default)
        -> URL
    {
        // Provider-specific by design: Invalid ambient Codex overrides fall back to the native .codex home.
        self.homeURL(env: env, userHome: fileManager.homeDirectoryForCurrentUser)
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    /// Shared validated path resolution for live markers, CLI adapters and promotion.
    public static func homeURL(env: [String: String], userHome: @autoclosure () -> URL) -> URL? {
        guard let raw = env["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return userHome().appendingPathComponent(".codex", isDirectory: true)
        }
        if (raw as NSString).isAbsolutePath { return URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL }
        guard raw == "~" || raw.hasPrefix("~/"),
              let path = GrokHomeScope.normalizedHomePath(raw, userHome: userHome()) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    public static func scopedEnvironment(base: [String: String], codexHome: String?) -> [String: String] {
        guard let codexHome, !codexHome.isEmpty else { return base }
        var env = base
        env["CODEX_HOME"] = codexHome
        return env
    }
}
