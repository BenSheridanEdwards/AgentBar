import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct AppBrandingTests {
    @MainActor
    @Test(arguments: ["", "0.80.1"])
    func `about menu uses Agent Bar with the optional version`(version: String) {
        CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let section = MenuDescriptor.metaSection(updateReady: false, versionText: version)
            let titles = section.entries.compactMap { entry -> String? in
                guard case let .action(title, .about) = entry else { return nil }
                return title
            }
            #expect(titles == ["About Agent Bar" + (version.isEmpty ? "" : " (v\(version))")])
            #expect(titles.allSatisfy { !Self.hasRetiredName($0) })
        }
    }

    @Test
    func `every app localization uses Agent Bar in keys and values`() throws {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/CodexBar/Resources")
        let locales = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
        #expect(!locales.isEmpty)
        for locale in locales {
            let data = try Data(contentsOf: locale.appendingPathComponent("Localizable.strings"))
            let catalog = try #require(
                PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
            for key in [
                "About %@",
                "Usage unavailable.",
                "Managed Grok account metadata is unavailable.",
                "Mapped account was not found.",
                "Grok account ownership changed. Re-authenticate this account.",
                "Stale · reset elapsed",
            ] {
                #expect(catalog[key] != nil, "\(locale.lastPathComponent): missing \(key)")
            }
            let staleKeys = catalog.keys.filter { Self.hasRetiredName($0) }.sorted()
            let staleValues = catalog.filter { Self.hasRetiredName($0.value) }.keys.sorted()
            #expect(staleKeys.isEmpty, "\(locale.lastPathComponent): stale keys: \(staleKeys)")
            #expect(staleValues.isEmpty, "\(locale.lastPathComponent): stale values: \(staleValues)")
        }
    }

    @Test
    func `source literals retain legacy branding only for explicit internal or compatibility uses`() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        // Module/type names, protocol headers, persisted keys, diagnostics, and upstream attribution URLs.
        // Exact literals make a newly added user-facing message fail, even in an otherwise permitted file.
        let allowed = Set(#"""
        # CodexBar temporary terminal launch\n
        ClaudeOAuthPendingCodexBarOAuthKeychainCacheClearV1
        CodexBar QuickJS TypeScript transpiler
        CodexBar pipe capture
        CodexBar.CurrencyExchangeLastFetch
        CodexBar.CurrencyExchangeRates
        CodexBar.MainThreadHangWatchdog
        CodexBar.SettingsWindow
        CodexBar.StatusItem
        CodexBar.app
        CodexBar.tracked-account:\(input.provider.rawValue):\(normalizedAccountID ??
        CodexBar.widget-snapshot.\(label)
        CodexBar/1.0
        CodexBar/\(version)
        CodexBarAccountUsageWidget
        CodexBarAccountsWidget
        CodexBarBurnDownWidget
        CodexBarCLI
        CodexBarClaudeWatchdog
        CodexBarCombinedBurnDownWidget
        CodexBarCompactWidget
        CodexBarConfig.rawProviders
        CodexBarConfig.rawTopLevel
        CodexBarHistoryWidget
        CodexBarSwitcherWidget
        CodexBarSync
        CodexBarTeamID
        CodexBarUsageWidget
        CodexBarWidget.appex
        CodexBarWindowPrefix
        CodexBar_CodexBar
        CodexBar_CodexBarCore
        Library/Logs/CodexBar
        claude-swap-retained-usage.json
        .claude-swap-backup/sessions
        claude-swap/sessions
        Setup: https://github.com/steipete/CodexBar/blob/main/docs/devin.md#manual-auth
        com.steipete.CodexBar.reset-credit-id.v1\0\(providerID)
        https://github.com/steipete/CodexBar
        https://github.com/steipete/CodexBar/blob/main/docs/keychain-prompts.md
        .\(url.lastPathComponent).codexbar-dashboard-\(UUID().uuidString)
        .codexbar-session-id
        .codexbar-staged-\(UUID().uuidString)
        /.codexbar-unresolved-
        /.codexbar-unresolved-\(dialect.rawValue)
        Caskroom/codexbar/.metadata/INSTALL_RECEIPT.json
        Homebrew/homebrew-cask/master/Casks/c/codexbar.rb
        \(self.rawValue)/codexbar
        ^(codexbar_[0-9a-f]{32}\.toml|\.codexbar_[0-9a-f]{32}\.toml\.tmp)$
        __CODEXBAR_FAILURE_V2__:
        __CODEXBAR_FAILURE_V2__:${kind}:${retryAfter}:${String(message)}
        __CODEXBAR_FAILURE__:
        __CODEXBAR_HTTP_STATUS__:
        __CODEXBAR_PATH__
        __codexbarNowMillis
        __codexbarOptionalRequestTimeoutSeconds
        __codexbarTransportError
        __codexbarTypeScriptSource
        __codexbar_\(cacheNamespace)_api
        __codexbar_\(cacheNamespace)_dashboard
        __codexbar_\(namespace)_api=\(Self.encodeCachedHeader(self.apiCookieHeader))
        __codexbar_\(namespace)_dashboard=\(Self.encodeCachedHeader(self.dashboardCookieHeader))
        __codexbar_invalidated__
        __codexbar_unscoped__
        codexbar-
        codexbar-\(idPrefix)-\(UUID().uuidString)
        codexbar-\(provider.rawValue)
        codexbar-\(provider.rawValue)-probe.txt
        codexbar-agy-scoped-
        codexbar-agy-usage-
        codexbar-buy-credits.log
        codexbar-claude-report-memo
        codexbar-cost-trace-tests-\(UUID().uuidString)
        codexbar-credential-\(episode.uuidString)
        codexbar-fallback:\(modelKey):\(cachedModel.normalizedID)
        codexbar-gemini-curl-\(UUID().uuidString)
        codexbar-homebrew-update-\(version)
        codexbar-merged
        codexbar-scoped
        codexbar-session-tests-\(UUID().uuidString)
        codexbar-synthetic-layout-proof
        codexbar-tests-\(UUID().uuidString)
        codexbar-update-available
        codexbar-usage
        codexbar.antigravity.oauth
        codexbar.legacySecretsMigrationCompleted
        codexbar:claude-oauth-cache-profile:v1\0\(path)
        codexbar:claude-oauth-history-owner:v1\0\(secretKind)\0\(secret)
        codexbarDebugBlinkNow
        codexbarDebugReplayAllAnimations
        codexbarLocalConfigFileDidChange
        codexbarLog
        codexbarProviderConfigDidChange
        codexbarQuotaWarningDidPost
        codexbarSessionLimitReset
        codexbarUsageSnapshotsDidChange
        codexbarWeeklyLimitReset
        codexbar_\(identifier)
        com.steipete.codexbar.deepseek-platform-balance.v1\0
        com.steipete.codexbar.deepseek-profile-scope.v1\0\(accountScope)\0\(apiKey)
        experimental_thread_store={type=\"in_memory\",id=\"codexbar-status\"}
        https://codexbar.app
        steipete/homebrew-tap/main/Casks/codexbar.rb
        sucrase.transform(__codexbarTypeScriptSource, {transforms:['typescript']}).code
        """#.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) })
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        for case let file as URL in files {
            let resources = ["strings", "stringsdict", "xcstrings", "html"].contains(file.pathExtension)
            guard resources || ["swift", "js", "ts"].contains(file.pathExtension) else { continue }
            let source = try String(contentsOf: file, encoding: .utf8)
            if resources {
                let retiredName = Self.hasRetiredName(source)
                #expect(!retiredName, "Retired name in resource: \(file.path)")
                continue
            }
            for literal in try Self.sourceLiterals(in: source, language: file.pathExtension)
                where Self.hasRetiredName(literal.value)
            {
                #expect(
                    allowed.contains(literal.value) || Self.isCompatibilityLiteral(
                        literal,
                        file: file.lastPathComponent),
                    "Unreviewed legacy literal in \(file.lastPathComponent): \(literal.value.prefix(180))")
            }
        }
    }

    @Test
    func `branding scanner covers Swift single line multiline and raw multiline strings`() throws {
        let source = ##"""
        // "Ignored CodexBar comment"
        let single = "CodexBar single line"
        let multiline = """
        CodexBar multiline
        with "quoted" text
        """
        let raw = #"""
        CodexBar raw multiline
        """#
        /* "Ignored CodexBar block comment" */
        """##
        let values = try Self.sourceLiterals(in: source, language: "swift").map(\.value)
        #expect(values == [
            "CodexBar single line",
            "CodexBar multiline\nwith \"quoted\" text",
            "CodexBar raw multiline",
        ])
    }

    @Test(arguments: ["js", "ts"])
    func `branding scanner covers JavaScript and TypeScript template literals`(language: String) throws {
        let source = #"""
        // `Ignored CodexBar comment`
        const single = 'CodexBar single quotes';
        const template = `CodexBar ${account}
        template with "quoted" text`;
        const escaped = `CodexBar \`escaped\` ticks`;
        /* `Ignored CodexBar block comment` */
        """#
        let values = try Self.sourceLiterals(in: source, language: language).map(\.value)
        #expect(values == [
            "CodexBar single quotes",
            "CodexBar ${account}\ntemplate with \"quoted\" text",
            #"CodexBar \`escaped\` ticks"#,
        ])
    }

    @Test
    func `bare legacy brand is allowed only in its compatibility context`() throws {
        let source = #"""
        request.setValue("CodexBar", forHTTPHeaderField: "User-Agent")
        Text("CodexBar")
        let title = "CodexBar"
        """#
        let literals = try Self.sourceLiterals(in: source, language: "swift")
            .filter { $0.value == "CodexBar" }
        #expect(literals.map { Self.isCompatibilityLiteral($0, file: "Example.swift") } == [true, false, false])
        let marker = try #require(Self.sourceLiterals(
            in: #"static let persistedCookieMarker = "CodexBar Cursor.app local auth""#,
            language: "swift").first)
        #expect(Self.isCompatibilityLiteral(marker, file: "CursorAppAuth.swift"))
        #expect(!Self.isCompatibilityLiteral(marker, file: "Other.swift"))
    }

    @Test(arguments: ["cswap", "claude-swap", "codexbar", "Codexbar", "CODEXBAR", "CoDeXbAr"])
    func `retired names are never permitted as visible text`(name: String) throws {
        let literal = try #require(Self.sourceLiterals(in: "Text(\"\(name)\")", language: "swift").first)
        #expect(Self.hasRetiredName(literal.value))
        #expect(!Self.isCompatibilityLiteral(literal, file: "Example.swift"))
    }

    @Test
    func `environment name exemptions do not hide visible legacy branding`() {
        #expect(!Self.hasRetiredName("CODEXBAR_PLUGIN_ENGINE overrides this setting."))
        #expect(!Self.hasRetiredName("CODEXBAR_PLUGIN_ENGINEがこの設定より優先されます。"))
        #expect(!Self.hasRetiredName("Receive event metadata via CODEXBAR_* environment variables."))
        #expect(Self.hasRetiredName("Run codexbar with CODEXBAR_PLUGIN_ENGINE."))
        #expect(Self.hasRetiredName("Restart Codexbar; CODEXBAR_PLUGIN_ENGINE overrides this setting."))
    }

    @Test
    func `embedded code exemptions still reject visible legacy labels`() {
        let code = #"window.__codexbarDidScrollToCredits = true;"#
        let internalLiteral = SourceLiteral(value: code, prefix: "", suffix: "")
        let visibleLiteral = SourceLiteral(value: code + #" title = 'codexbar';"#, prefix: "", suffix: "")
        #expect(Self.isCompatibilityLiteral(internalLiteral, file: "OpenAIDashboardReadinessScript.swift"))
        #expect(!Self.isCompatibilityLiteral(visibleLiteral, file: "OpenAIDashboardReadinessScript.swift"))
        let interpolation = SourceLiteral(
            value: #"\(codexBarLocalizedInteger(count)) Codexbar"#,
            prefix: "",
            suffix: "")
        #expect(!Self.isCompatibilityLiteral(interpolation, file: "Example.swift"))
    }

    private static func hasRetiredName(_ value: String) -> Bool {
        // Environment variable names are a public compatibility interface, not display branding.
        let visible = value.replacingOccurrences(
            of: #"(?<![A-Za-z0-9_])CODEXBAR_(?:[A-Z0-9_]+|\*)(?![A-Za-z0-9_])"#, with: "", options: .regularExpression)
            .lowercased()
        return ["codexbar", "cswap", "claude-swap"].contains(where: visible.contains)
    }

    private struct SourceLiteral {
        let value: String
        let prefix: String
        let suffix: String

        var line: String {
            (self.prefix + "\"" + self.value + "\"" + self.suffix).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func sourceLiterals(in source: String, language: String) throws -> [SourceLiteral] {
        // Match comments before literals so quotes/backticks inside comments cannot open strings.
        // Single-line quotes cannot consume newlines; triple quotes and templates deliberately can.
        var pattern = #"//[^\n]*|/\*[\s\S]*?\*/|"""([\s\S]*?)"""|"((?:[^"\\\r\n]|\\[^\r\n])*)""#
        if language != "swift" {
            pattern += #"|'((?:[^'\\\r\n]|\\[^\r\n])*)'|`((?:[^`\\]|\\[\s\S])*)`"#
        }
        let regex = try NSRegularExpression(pattern: pattern)
        let text = source as NSString
        return regex.matches(in: source, range: NSRange(location: 0, length: text.length)).compactMap { match in
            guard let valueRange = (1..<match.numberOfRanges).map({ match.range(at: $0) })
                .first(where: { $0.location != NSNotFound })
            else { return nil }
            let lineRange = text.lineRange(for: match.range)
            let prefixRange = NSRange(location: lineRange.location, length: match.range.location - lineRange.location)
            let suffixStart = NSMaxRange(match.range)
            let suffixRange = NSRange(location: suffixStart, length: NSMaxRange(lineRange) - suffixStart)
            return SourceLiteral(
                value: text.substring(with: valueRange).trimmingCharacters(in: .whitespacesAndNewlines),
                prefix: text.substring(with: prefixRange),
                suffix: text.substring(with: suffixRange).trimmingCharacters(in: .newlines))
        }
    }

    private static func isEmbeddedCodeLiteral(_ literal: SourceLiteral, file: String) -> Bool {
        // Swift interpolation symbols are code; any remaining retired text must still fail.
        var visible = literal.value.replacingOccurrences(
            of: #"\\\(codexBar(?:LocalizedInteger|LocalizationSignature)\("#,
            with: "",
            options: .regularExpression)
        if [
            "OpenAIDashboardReadinessScript.swift", "OpenAIDashboardScrapeScript.swift",
            "OpenAIDashboardWebViewCache.swift", "OpenAISubscriptionMetadata.swift",
            "OpenAICreditsPurchaseWindowController.swift",
        ].contains(file) {
            visible = visible.replacingOccurrences(
                of: #"\b(?:__codexbar[A-Za-z0-9_]*|codexbarLog)\b"#,
                with: "",
                options: .regularExpression)
        }
        if file == "CLIServeWebUI+HTML.swift" {
            for internalName in [
                "codexbar.dashboardToken", "codexbar.lastSnapshot", "codexbar.dashboard.usageDisplay",
                "host.codexBarVersion",
            ] {
                visible = visible.replacingOccurrences(of: internalName, with: "")
            }
        }
        return visible != literal.value && !Self.hasRetiredName(visible)
    }

    private static func isLowercaseCompatibilityLiteral(_ literal: SourceLiteral, file: String) -> Bool {
        guard literal.value == "codexbar" else { return false }
        switch file {
        case "ClaudeNativePresentation.swift": return literal.line.hasPrefix("if [")
        case "UsageFetcher.swift": return literal.prefix.hasSuffix("clientName: ")
        case "AntigravityStatusProbe.swift": return literal.prefix.hasSuffix(#""installationId": "#)
        case "HomebrewUpdater.swift": return literal.prefix.hasSuffix("candidate.token == ")
        case "InstallOrigin.swift":
            return literal.prefix.hasSuffix("legacyCask.lastPathComponent == ")
                || literal.prefix.hasSuffix("caskroom.appendingPathComponent(")
        default: return false
        }
    }

    private static func isCompatibilityLiteral(_ literal: SourceLiteral, file: String) -> Bool {
        if self.isEmbeddedCodeLiteral(literal, file: file)
            || self.isLowercaseCompatibilityLiteral(literal, file: file) { return true }
        if ["cswap", "claude-swap"].contains(literal.value) {
            if file == "ClaudeNativePresentation.swift" { return literal.line.hasPrefix("if [") }
            return literal.value == "claude-swap" && [
                "AgentBarAccountLabels.swift", "ClaudeProviderConfig.swift", "ClaudeSwapAccountSource.swift",
                "AccountRef.swift",
            ].contains(file)
        }
        if literal.value == "~/.local/bin/cswap" {
            return file == "ClaudeSettingsStore.swift" && literal.line.hasPrefix("return ")
        }
        if file == "AgentBarRedaction.swift", literal.value.hasPrefix(#"\A(?:"#) { return true }
        if literal.value == "Claude OAuth credentials expired and CodexBar cannot read them back" {
            return file == "ClaudeUsageFetcher+DelegatedRefreshMessages.swift"
                && literal.prefix.hasSuffix("description.hasPrefix(")
        }
        if literal.value == "CodexBar Cursor.app local auth" {
            // HTTPCookie.comment marker for recognizing previously persisted Cursor sessions, not a Keychain label.
            return file == "CursorAppAuth.swift"
                && literal.line == #"static let persistedCookieMarker = "CodexBar Cursor.app local auth""#
        }
        guard literal.value == "CodexBar" else { return false }
        if literal.prefix.hasSuffix("request.setValue("),
           ["User-Agent", "MM-API-Source"].contains(where: {
               literal.suffix == ", forHTTPHeaderField: \"\($0)\")"
           })
        {
            return true
        }
        if ["User-Agent", "Client-Name"].contains(where: { literal.prefix.hasSuffix("\"\($0)\": ") }) {
            return true
        }
        switch file {
        case "Localization.swift":
            return literal.line == #"return UserDefaults(suiteName: "CodexBar") ?? .standard"#
        case "KeychainPromptCoordinator.swift":
            return literal.line == #"return executableURL.lastPathComponent == "CodexBar""#
        case "OllamaUIErrorMapper.swift":
            return literal.line == #"for product in ["Agent Bar", "CodexBar"] {"#
        case "CLIIO.swift":
            return literal.line == #"!["CodexBar", ProductIdentity.displayName, "#
                + "ProductIdentity.executableName].contains(trimmed)"
        default:
            return false
        }
    }
}
