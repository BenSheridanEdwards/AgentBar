import Foundation

/// Single source of truth for Agent Bar's runtime identity. Packaging reads the same values from
/// `Scripts/product-identity.env`; `ProductIdentityTests` keeps the two in sync.
public enum ProductIdentity {
    public enum Flavor: String, Sendable, CaseIterable {
        case release, debug
    }

    // MARK: - Names

    public static let displayName = "Agent Bar"
    public static let appBundleName = "Agent Bar.app"
    public static let executableName = "AgentBar"
    public static let cliCommandName = "agentbar"
    public static let cliHelperRelativePath = "Contents/Helpers/agentbar"
    public static let installedAppPath = "/Applications/Agent Bar.app"
    public static let cliInstallLinkPaths = ["/usr/local/bin/agentbar", "/opt/homebrew/bin/agentbar"]
    public static var installedCLIHelperPath: String {
        "\(self.installedAppPath)/\(self.cliHelperRelativePath)"
    }

    // MARK: - Bundle identifiers

    public static let releaseBundleIdentifier = "com.bensheridanedwards.agentbar"
    public static var debugBundleIdentifier: String {
        self.releaseBundleIdentifier + ".debug"
    }

    public static func bundleIdentifier(for flavor: Flavor) -> String {
        switch flavor {
        case .release: self.releaseBundleIdentifier
        case .debug: self.debugBundleIdentifier
        }
    }

    public static func widgetBundleIdentifier(for flavor: Flavor) -> String {
        self.bundleIdentifier(for: flavor) + ".widget"
    }

    /// nil when the identifier is not Agent Bar's. Debug wins: it is a child of the release id.
    public static func flavor(forBundleIdentifier id: String?) -> Flavor? {
        guard let id else { return nil }
        if id == self.debugBundleIdentifier || id.hasPrefix(self.debugBundleIdentifier + ".") {
            return .debug
        }
        if id == self.releaseBundleIdentifier || id.hasPrefix(self.releaseBundleIdentifier + ".") {
            return .release
        }
        return nil
    }

    public static var currentFlavor: Flavor {
        self.flavor(forBundleIdentifier: Bundle.main.bundleIdentifier) ?? .release
    }

    // MARK: - Defaults / notifications / UTType / logging

    public static var applicationDefaultsDomains: [String] {
        [self.releaseBundleIdentifier, self.debugBundleIdentifier]
    }

    public static var preferencesImportNotificationName: String {
        self.releaseBundleIdentifier + ".preferencesImport"
    }

    public static var menuLayoutItemTypeIdentifier: String {
        self.releaseBundleIdentifier + ".menu-layout-item"
    }

    public static var logSubsystem: String {
        self.releaseBundleIdentifier
    }

    public static func label(_ suffix: String) -> String { "\(self.releaseBundleIdentifier).\(suffix)" }

    // MARK: - Keychain

    public static var keychainServicePrefix: String {
        self.releaseBundleIdentifier
    }

    public static var keychainStringStoreService: String {
        self.keychainServicePrefix
    }

    public static var keychainCacheService: String {
        self.keychainServicePrefix + ".cache"
    }

    public static let keychainCacheLabel = "Agent Bar Cache"

    // MARK: - App group / CloudKit

    /// Used only when neither the code signature nor Info.plist supplies a team (ad-hoc dev builds).
    public static let fallbackTeamID = "AGENTBARDV"
    public static var cloudKitContainerIdentifier: String {
        "iCloud." + self.releaseBundleIdentifier
    }

    // MARK: - Filesystem

    public static let supportDirectoryName = "Agent Bar"
    public static let bundleScopedSupportDirectoryName = "Agent Bar"
    public static let logFileName = "AgentBar.log"
    public static let dotCacheDirectoryName = ".agentbar-cache"
    public static let configDirectoryName = "agentbar"

    /// The fixed-home config directory; no legacy fallback exists.
    public static func configDirectory(home: URL) -> URL {
        home.appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent(self.configDirectoryName, isDirectory: true)
    }

    /// Fixed-location state (Antigravity, Claude OAuth lock, MiMo cache). Same directory as config; not XDG-aware.
    public static func stateDirectory(home: URL) -> URL {
        self.configDirectory(home: home)
    }

    // MARK: - Environment

    public static let configPathEnvironmentKey = "AGENTBAR_CONFIG"
    public static let serveTokenEnvironmentKey = "AGENTBAR_SERVE_TOKEN"
    /// Upstream names that Agent Bar must never read. Documentation and tests only.
    public static let ignoredUpstreamEnvironmentKeys = ["CODEXBAR_CONFIG", "CODEXBAR_DASHBOARD_TOKEN"]

    // MARK: - Serve

    public static let defaultServePort: UInt16 = 8765

    // MARK: - Shell

    /// A POSIX double-quoted word, safe inside an outer single-quoted `sh -lc '…'`. Escapes \ " $ `.
    /// Precondition: value contains no single quote.
    public static func shellDoubleQuoted(_ value: String) -> String {
        precondition(!value.contains("'"))
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "`", with: "\\`")
        return "\"\(escaped)\""
    }
}
