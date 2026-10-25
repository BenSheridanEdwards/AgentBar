import Commander
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct ProductIdentityTests {
    private static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test
    func `bundle identifiers are Agent Bar's`() {
        #expect(ProductIdentity.releaseBundleIdentifier == "com.bensheridanedwards.agentbar")
        #expect(ProductIdentity.debugBundleIdentifier == "com.bensheridanedwards.agentbar.debug")
        #expect(ProductIdentity.widgetBundleIdentifier(for: .release) == "com.bensheridanedwards.agentbar.widget")
        #expect(ProductIdentity.widgetBundleIdentifier(for: .debug) == "com.bensheridanedwards.agentbar.debug.widget")
        for flavor in ProductIdentity.Flavor.allCases {
            #expect(ProductIdentity
                .flavor(forBundleIdentifier: ProductIdentity.bundleIdentifier(for: flavor)) == flavor)
            #expect(ProductIdentity.flavor(
                forBundleIdentifier: ProductIdentity.widgetBundleIdentifier(for: flavor)) == flavor)
        }
        #expect(ProductIdentity.flavor(forBundleIdentifier: "com.steipete.codexbar") == nil)
        #expect(ProductIdentity.flavor(forBundleIdentifier: "com.bensheridanedwards.agentbar-other") == nil)
        #expect(ProductIdentity.flavor(forBundleIdentifier: nil) == nil)
    }

    @Test
    func `runtime identity contains no upstream identity`() {
        let values = [
            ProductIdentity.displayName, ProductIdentity.appBundleName, ProductIdentity.executableName,
            ProductIdentity.cliCommandName, ProductIdentity.releaseBundleIdentifier,
            ProductIdentity.debugBundleIdentifier,
            ProductIdentity.widgetBundleIdentifier(for: .release), ProductIdentity.widgetBundleIdentifier(for: .debug),
            ProductIdentity.keychainServicePrefix, ProductIdentity.keychainCacheService,
            KeychainCacheStore.cacheService,
            ProductIdentity.cloudKitContainerIdentifier, CloudSyncEngine.containerIdentifier,
            AppGroupSupport.currentGroupID(teamID: "TESTTEAM01", bundleID: ProductIdentity.releaseBundleIdentifier),
            AppGroupSupport.legacyReleaseGroupID, AppGroupSupport.legacyDebugGroupID,
            ProductIdentity.preferencesImportNotificationName, PreferencesDocument.defaultsDomain,
            ClaudeOAuthKeychainPromptPreference.releaseApplicationDefaultsDomain,
            ClaudeOAuthKeychainPromptPreference.debugApplicationDefaultsDomain,
            ProductIdentity.menuLayoutItemTypeIdentifier, ProductIdentity.logSubsystem,
            ProductIdentity.installedCLIHelperPath, ProductIdentity.cliHelperRelativePath,
            AppGroupSupport.defaultTeamID,
        ] + ProductIdentity.applicationDefaultsDomains + ProductIdentity.cliInstallLinkPaths
        for value in values {
            #expect(!value.lowercased().contains("steipete"), "Unexpected upstream identity: \(value)")
            #expect(!value.lowercased().contains("codexbar"), "Unexpected upstream identity: \(value)")
            #expect(!value.contains("Y5PE65HELJ"), "Unexpected upstream team: \(value)")
        }
    }

    @Test
    func `runtime paths contain no upstream directories`() {
        let home = URL(fileURLWithPath: "/tmp/agentbar-identity-home", isDirectory: true)
        let fileManager = IdentityPathFileManager(root: home)
        let paths = [
            FileTokenAccountStore.defaultURL(), FileManagedCodexAccountStore.defaultURL(), CLIUsageCache.defaultURL(),
            FileLogSink.defaultURL, AppGroupSupport.localFallbackDirectory(
                fileManager: fileManager,
                homeDirectory: home),
            UsageStore.costUsageCacheDirectory(), CodexBarCLI.costUsageCacheDirectory(),
            HistoricalUsageHistoryStore.defaultFileURL(), FileCodexAccountUsageSnapshotStore.defaultURL(),
            ManagedCodexHomeFactory.defaultRootURL(), CloudSyncPersistence.defaultFileURL(),
            ProviderPluginApprovalStore.defaultURL, UserProviderPluginLoader.defaultProvidersDirectory,
            UserProviderPluginLoader.defaultCacheDirectory,
            AntigravityOAuthCredentialsStore.defaultDirectoryURL(home: home),
            URL(fileURLWithPath: MiMoLocalUsageFallback.defaultCachePath()),
            CodexBarConfigStore.defaultURL(home: home, environment: [:]),
        ]
        let upstreamComponents: Set = ["CodexBar", "com.steipete.codexbar", ".codexbar", "codexbar"]
        for path in paths {
            #expect(upstreamComponents.isDisjoint(with: path.pathComponents), "Unexpected upstream directory: \(path)")
        }
        #expect(fileManager
            .createdDirectories == [home.appendingPathComponent(
                "Library/Application Support/Agent Bar",
                isDirectory: true)])
    }

    @Test
    func `swift identity matches product identity env`() throws {
        let contents = try String(
            contentsOf: Self.repositoryRoot.appendingPathComponent("Scripts/product-identity.env"), encoding: .utf8)
        var values: [String: String] = [:]
        let expression = try NSRegularExpression(pattern: #"^([A-Z0-9_]+)="(.*)"$"#)
        for line in contents.components(separatedBy: .newlines) where !line.isEmpty && !line.hasPrefix("#") {
            let range = NSRange(line.startIndex..., in: line)
            let match = try #require(expression.firstMatch(in: line, range: range), "Invalid identity entry: \(line)")
            let keyRange = try #require(Range(match.range(at: 1), in: line))
            let valueRange = try #require(Range(match.range(at: 2), in: line))
            let key = String(line[keyRange])
            let value = String(line[valueRange])
            #expect(values[key] == nil, "Duplicate identity key: \(key)")
            #expect(!value.contains("$") && !value.contains("`"), "Identity values must be literal")
            values[key] = value
        }
        let expected = [
            "AGENTBAR_APP_NAME": ProductIdentity.displayName,
            "AGENTBAR_APP_BUNDLE_NAME": ProductIdentity.appBundleName,
            "AGENTBAR_EXECUTABLE_NAME": ProductIdentity.executableName,
            "AGENTBAR_CLI_NAME": ProductIdentity.cliCommandName,
            "AGENTBAR_BUNDLE_ID": ProductIdentity.releaseBundleIdentifier,
            "AGENTBAR_DEBUG_BUNDLE_ID": ProductIdentity.debugBundleIdentifier,
            "AGENTBAR_KEYCHAIN_SERVICE_PREFIX": ProductIdentity.keychainServicePrefix,
            "AGENTBAR_KEYCHAIN_CACHE_SERVICE": ProductIdentity.keychainCacheService,
            "AGENTBAR_ICLOUD_CONTAINER_ID": ProductIdentity.cloudKitContainerIdentifier,
            "AGENTBAR_LOG_SUBSYSTEM": ProductIdentity.logSubsystem,
            "AGENTBAR_MENU_LAYOUT_UTTYPE": ProductIdentity.menuLayoutItemTypeIdentifier,
            "AGENTBAR_DEFAULT_SERVE_PORT": String(ProductIdentity.defaultServePort),
            "AGENTBAR_ADHOC_TEAM_ID": ProductIdentity.fallbackTeamID,
            "AGENTBAR_COPYRIGHT": "Agent Bar. Copyright © 2026 Ben Sheridan-Edwards. All rights reserved.",
        ]
        for (key, value) in expected {
            #expect(values[key] == value, "Swift and packaging identity disagree: \(key)")
        }
        #expect(values["AGENTBAR_CLOUDKIT_TEAM_ID"]?.isEmpty == true)
        #expect(!values.keys.contains { $0.contains("FEED") || ["SUFeedURL", "SUPublicEDKey"].contains($0) })
    }

    @Test
    func `remote session commands use agentbar and the Agent Bar helper`() {
        let command = RemoteSessionFetcher.remoteSessionsCommand()
        #expect(command == "agentbar sessions --json-v2 || agentbar sessions --json || " +
            "'/Applications/Agent Bar.app/Contents/Helpers/agentbar' sessions --json-v2 || " +
            "'/Applications/Agent Bar.app/Contents/Helpers/agentbar' sessions --json")
        #expect(!command.lowercased().contains("codexbar"))
    }

    @Test
    func `remote codex cost command quotes the spaced helper path`() throws {
        let arguments = try RemoteCodexCostFetcher.arguments(host: "mini", historyDays: 30, force: false)
        let command = try #require(arguments.last)
        let options = "cost --provider codex --format json --summary-only --provider-native-only --days 30"
        #expect(command == "'if command -v agentbar >/dev/null 2>&1; then exec agentbar \(options); " +
            "else exec \"/Applications/Agent Bar.app/Contents/Helpers/agentbar\" \(options); fi'")
        #expect(!command.lowercased().contains("codexbar"))
        let inner = String(command.dropFirst().dropLast())
        #expect(!inner.contains("'"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-n", "-c", inner]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(ProductIdentity.shellDoubleQuoted("a\"b$c") == "\"a\\\"b\\$c\"")
        #expect(ProductIdentity.shellDoubleQuoted("a\\b`c") == "\"a\\\\b\\`c\"")
    }

    @Test
    func `compiled default serve port is 8765`() {
        #expect(ProductIdentity.defaultServePort == 8765)
        #expect(HTTPServerConfiguration().port == 8765)
        #expect(CodexBarCLI.decodeServePort(
            from: ParsedValues(positional: [], options: [:], flags: [])) == 8765)
        #expect(CodexBarCLI.decodeServePort(
            from: ParsedValues(positional: [], options: ["port": ["8080"]], flags: [])) == 8080)
    }

    @Test
    func `help text advertises agentbar and 8765 never 8080`() throws {
        let serve = CodexBarCLI.serveHelp(version: "0")
        let portHelp = try #require(CommandSignature.describe(ServeOptions()).options.first { $0.label == "port" }?
            .help)
        #expect(serve.contains("agentbar serve --port 8765"))
        #expect(portHelp.contains("8765"))
        let defaultsHelp = try #require(CommandSignature.describe(ConfigPreferencesOptions()).options
            .first { $0.label == "defaultsDomain" }?.help)
        #expect(defaultsHelp.contains(ProductIdentity.releaseBundleIdentifier))
        for help in [serve, CodexBarCLI.rootHelp(version: "0"), CodexBarCLI.usageHelp(version: "0"), portHelp] {
            for upstream in ["8080", "codexbar ", "CODEXBAR_DASHBOARD_TOKEN", "CodexBar 0"] {
                #expect(!help.contains(upstream), "Outdated help: \(upstream)")
            }
        }
        #expect(CodexBarCLI.rootHelp(version: "0").contains("Agent Bar 0"))
    }

    @Test
    func `serve token ignores CODEXBAR_DASHBOARD_TOKEN`() throws {
        let values = ParsedValues(positional: [], options: [:], flags: [])
        #expect(throws: CLIServeTokenError.noTokenConfigured(legacyEnvPresent: true)) {
            try CodexBarCLI.resolveServeTokens(
                from: values, environment: ["CODEXBAR_DASHBOARD_TOKEN": "upstream"])
        }
        let token = String(repeating: "t", count: 32)
        let records = try CodexBarCLI.resolveServeTokens(
            from: values, environment: ["AGENTBAR_SERVE_TOKEN": token])
        #expect(records.count == 1)
        #expect(records.first?.digest == SwiftCryptoTokenHasher().digest(of: token))
        #expect(throws: CLIServeTokenError.tokenTooShort(source: "AGENTBAR_SERVE_TOKEN")) {
            try CodexBarCLI.resolveServeTokens(from: values, environment: ["AGENTBAR_SERVE_TOKEN": " "])
        }
    }

    @Test
    @MainActor
    func `install CLI links agentbar and never codexbar`() {
        #expect(AdvancedPane.cliInstallDestinations == ["/usr/local/bin/agentbar", "/opt/homebrew/bin/agentbar"])
        #expect(!AdvancedPane.cliInstallDestinations
            .contains { URL(fileURLWithPath: $0).lastPathComponent == "codexbar" })
    }

    @Test
    func `hooks and updates remain off by default`() {
        #expect(!HooksConfig().enabled)
        #expect(CodexBarConfig.makeDefault().hooks == nil)
        #if ENABLE_SPARKLE
        Issue.record("Sparkle must be compiled out")
        #endif
    }

    @Test
    func `8080 is not hardcoded in CLI app or core sources`() throws {
        let allowed = "Sources/CodexBarCore/Providers/Antigravity/AntigravityStatusProbe+PortDetection.swift"
        for file in try Self.sourceFiles() where file.pathExtension == "swift" {
            let relativePath = Self.relativePath(file)
            guard relativePath.hasPrefix("Sources/") else { continue }
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines)
            for (index, line) in lines.enumerated()
                where line.range(of: #"\b8080\b"#, options: .regularExpression) != nil
            {
                #expect(
                    relativePath == allowed && line.trimmingCharacters(in: .whitespaces).hasPrefix("//"),
                    "\(relativePath):\(index + 1): hardcoded 8080")
            }
        }
    }

    @Test
    func `identity sources contain no unapproved upstream identity`() throws {
        let patterns = [
            #"com\.steipete\.codexbar"#, #"com\.steipete\.CodexBar"#, "Y5PE65HELJ", #"Peter Steinberger \("#,
            #"iCloud\.com\.steipete"#, #"group\.com\.steipete"#, #"\.config/codexbar"#, #"~/\.codexbar"#,
            #""\.codexbar""#, "Helpers/CodexBarCLI", #"/Applications/CodexBar\.app"#,
            "Application Support/CodexBar", "Caches/CodexBar", #"appendingPathComponent\("CodexBar""#,
            #""CodexBar/"#, #""CODEXBAR_CONFIG""#, "CODEXBAR_DASHBOARD_TOKEN", "SUFeedURL", "SUPublicEDKey", "AGCY8w5",
        ]
        for file in try Self.sourceFiles() {
            let relativePath = Self.relativePath(file)
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines)
            for (index, line) in lines.enumerated() {
                for pattern in patterns where line.range(of: pattern, options: .regularExpression) != nil {
                    #expect(
                        Self.allowedSourcePatterns[relativePath]?.contains(pattern) == true,
                        "\(relativePath):\(index + 1): \(pattern)")
                }
            }
        }
    }

    private static let allowedSourcePatterns: [String: Set<String>] = [
        "Sources/CodexBarCore/Providers/DeepSeek/DeepSeekSettingsReader.swift": [#"com\.steipete\.codexbar"#],
        "Sources/CodexBarCore/Providers/DeepSeek/DeepSeekPlatformBalanceOwner.swift": [#"com\.steipete\.codexbar"#],
        "Sources/CodexBarCore/CreditsModels.swift": [#"com\.steipete\.CodexBar"#],
        "Sources/CodexBarCore/Identity/ProductIdentity.swift": [#""CODEXBAR_CONFIG""#, "CODEXBAR_DASHBOARD_TOKEN"],
        "Sources/CodexBarCore/Providers/Kimi/KimiSettingsReader.swift": [#""CodexBar/"#],
        "Sources/CodexBarCore/Providers/Claude/ClaudeAdminAPIUsageFetcher.swift": [#""CodexBar/"#],
        "Sources/CodexBarCore/Providers/Ollama/OllamaUsageFetcher.swift": [#""CodexBar/"#],
        "Scripts/test_package_info_plist.sh": ["SUFeedURL", "SUPublicEDKey"],
        "Scripts/test_repository_size.sh": [#"/Applications/CodexBar\.app"#],
    ]

    private static func relativePath(_ file: URL) -> String {
        String(file.path.dropFirst(self.repositoryRoot.path.count + 1))
    }

    private static func sourceFiles() throws -> [URL] {
        let manager = FileManager.default
        let sources = self.repositoryRoot.appendingPathComponent("Sources")
        let enumerator = try #require(manager.enumerator(at: sources, includingPropertiesForKeys: nil))
        var files: [URL] = []
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            let path = Self.relativePath(file)
            guard !path.hasPrefix("Sources/CQuickJS/"), !path.contains("/Resources/") else { continue }
            files.append(file)
        }
        for directory in ["Scripts", "bin"] {
            let entries = try manager.contentsOfDirectory(
                at: self.repositoryRoot.appendingPathComponent(directory), includingPropertiesForKeys: nil)
            files += entries.filter {
                directory == "bin" || ["sh", "py"].contains($0.pathExtension) ||
                    $0.lastPathComponent == "product-identity.env"
            }
        }
        files += ["Package.swift", "Makefile", "WidgetExtension/Info.plist", "WidgetExtension/project.yml"]
            .map { self.repositoryRoot.appendingPathComponent($0) }
        return files.sorted { $0.path < $1.path }
    }
}

private final class IdentityPathFileManager: FileManager, @unchecked Sendable {
    let root: URL
    private(set) var createdDirectories: [URL] = []

    init(root: URL) {
        self.root = root
        super.init()
    }

    override func urls(for _: SearchPathDirectory, in _: SearchPathDomainMask) -> [URL] {
        [self.root.appendingPathComponent("Library/Application Support", isDirectory: true)]
    }

    override func createDirectory(
        at url: URL,
        withIntermediateDirectories _: Bool,
        attributes _: [FileAttributeKey: Any]? = nil) throws
    {
        #expect(url.path.hasPrefix(self.root.path + "/"))
        self.createdDirectories.append(url)
    }
}
