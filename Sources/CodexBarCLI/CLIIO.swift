import CodexBarCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

final class CLIStderrBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    var contents: String {
        self.lock.withLock { self.text }
    }

    func append(_ string: String) {
        self.lock.withLock { self.text += string }
    }
}

extension CodexBarCLI {
    @TaskLocal static var stderrBuffer: CLIStderrBuffer?

    static func writeStderr(_ string: String) {
        if let buffer = stderrBuffer {
            buffer.append(string)
            return
        }
        guard let data = string.data(using: .utf8) else { return }
        FileHandle.standardError.write(data)
    }

    static func printVersion() -> Never {
        if let version = currentVersion() {
            print("\(ProductIdentity.displayName) \(version)")
        } else {
            print(ProductIdentity.displayName)
        }
        Self.platformExit(0)
    }

    static func printHelp(for command: String?) -> Never {
        print(self.helpText(for: command, version: self.currentVersion() ?? "unknown"))
        self.platformExit(0)
    }

    static func helpText(for command: String?, version: String) -> String {
        switch command {
        case "cards":
            cardsHelp(version: version)
        case "usage":
            usageHelp(version: version)
        case "codex-accounts":
            codexAccountsHelp(version: version)
        case "accounts", "run", "runs", "floor-check":
            accountCommandHelp(command: command, version: version)
        case "leases":
            leasesHelp(version: version)
        case "agents":
            agentsHelp(version: version)
        case "tokens":
            tokensHelp(version: version)
        case "grok-accounts":
            grokAccountsHelp(version: version)
        case "cost":
            costHelp(version: version)
        case "sessions", "focus":
            sessionsHelp(version: version)
        case "dashboard":
            dashboardHelp(version: version)
        case "serve", "mcp":
            self.serverHelp(for: command, version: version)
        case "config", "validate", "dump":
            configHelp(version: version)
        case "hooks":
            hooksHelp(version: version)
        case "cache", "clear":
            cacheHelp(version: version)
        case "cookie", "refresh":
            cookieHelp(version: version)
        case "diagnose":
            diagnoseHelp(version: version)
        case "guard":
            guardHelp(version: version)
        case "plugins":
            pluginsHelp(version: version)
        default:
            rootHelp(version: version)
        }
    }

    private static func serverHelp(for command: String?, version: String) -> String {
        command == "mcp" ? self.mcpHelp(version: version) : self.serveHelp(version: version)
    }

    static func currentVersion(
        bundle: Bundle = .main,
        executablePath: String? = nil) -> String?
    {
        let executablePath = executablePath ?? Self.runningExecutablePath(bundle: bundle)
        if let version = self.currentVersion(bundleVersion: nil, executablePath: executablePath) {
            return version
        }
        return self.currentVersion(
            bundleVersion: bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
            executablePath: nil)
    }

    static func runningExecutablePath(bundle: Bundle = .main) -> String? {
        // Bundle.executableURL keeps this seam deterministic for app bundles and tests; the
        // platform-specific fallbacks cover direct standalone launches without a usable bundle.
        if let path = bundle.executableURL?.path, !path.isEmpty {
            return path
        }

        #if canImport(Darwin)
        var size: UInt32 = 0
        guard _NSGetExecutablePath(nil, &size) != 0 else { return nil }
        var buffer = [Int8](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        let bytes = buffer.map { UInt8(bitPattern: $0) }
        return String(decodingCString: bytes, as: UTF8.self)
        #elseif os(Linux)
        let path = "/proc/self/exe"
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        #else
        return nil
        #endif
    }

    static func currentVersion(bundleVersion: String?, executablePath: String?) -> String? {
        if let executablePath, !executablePath.isEmpty {
            let executableURL = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
            if let version = Self.adjacentVersionFileVersion(for: executableURL) {
                return version
            }
            if let version = Self.containingAppVersion(for: executableURL) {
                return version
            }
        }
        return Self.normalizedBundleVersion(bundleVersion)
    }

    static func containingAppVersion(for executableURL: URL) -> String? {
        var currentURL = executableURL
        let fileManager = FileManager.default

        while let ancestorURL = Self.nextAncestor(from: currentURL) {
            currentURL = ancestorURL
            if currentURL.pathExtension == "app" {
                let infoURL = currentURL
                    .appendingPathComponent("Contents")
                    .appendingPathComponent("Info.plist")
                guard let data = fileManager.contents(atPath: infoURL.path),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                else { return nil }
                return Self.normalizedBundleVersion(plist["CFBundleShortVersionString"] as? String)
            }
        }

        return nil
    }

    static func nextAncestor(
        from url: URL,
        parentProvider: (URL) -> URL = { $0.deletingLastPathComponent() }) -> URL?
    {
        let parent = parentProvider(url)
        return parent.pathComponents.count < url.pathComponents.count ? parent : nil
    }

    static func adjacentVersionFileVersion(for executableURL: URL) -> String? {
        let versionURL = executableURL
            .deletingLastPathComponent()
            .appendingPathComponent("VERSION")
        guard let raw = try? String(contentsOf: versionURL, encoding: .utf8) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("v"), trimmed.dropFirst().first?.isNumber == true {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    static func normalizedBundleVersion(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !["CodexBar", ProductIdentity.displayName, ProductIdentity.executableName].contains(trimmed)
        else { return nil }
        return trimmed
    }

    static func platformExit(_ code: Int32) -> Never {
        #if canImport(Darwin)
        Darwin.exit(code)
        #elseif canImport(Glibc)
        Glibc.exit(code)
        #elseif canImport(Musl)
        Musl.exit(code)
        #endif
    }
}
