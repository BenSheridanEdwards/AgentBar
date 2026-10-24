import Foundation

public enum GrokHomeScope {
    public static func normalizedHomePath(_ rawPath: String?, userHome: URL) -> String? {
        guard var path = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
            return nil
        }
        if path == "~" {
            path = userHome.path
        } else if path.hasPrefix("~/") {
            path = userHome.appendingPathComponent(String(path.dropFirst(2)), isDirectory: true).path
        } else if path.hasPrefix("~") {
            return nil
        }
        guard (path as NSString).isAbsolutePath else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
    }

    public static func ambientHomeURL(env: [String: String], userHome: URL) -> URL {
        if let path = self.normalizedHomePath(env["GROK_HOME"], userHome: userHome) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        // Provider-specific by design: Grok's CLI owns its default .grok authentication home.
        return userHome.appendingPathComponent(".grok", isDirectory: true)
    }

    public static func scopedEnvironment(base: [String: String], grokHome: String?) -> [String: String] {
        var env = base
        if let grokHome, !grokHome.isEmpty {
            env["GROK_HOME"] = grokHome
        }
        env.removeValue(forKey: GrokSettingsReader.oauthTokenEnvironmentKey)
        return env
    }
}
