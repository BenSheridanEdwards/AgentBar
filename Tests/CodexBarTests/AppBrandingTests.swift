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
            #expect(titles.allSatisfy { !$0.contains("CodexBar") })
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
            let staleKeys = catalog.keys.filter { $0.contains("CodexBar") }.sorted()
            let staleValues = catalog.filter { $0.value.contains("CodexBar") }.keys.sorted()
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
        CodexBar QuickJS provider plugin
        CodexBar pipe capture
        CodexBar starting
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
        CodexBarClaudeWatchdog: failed to spawn child: \(childBinary) (rc=\(spawnResult))\n
        CodexBarCombinedBurnDownWidget
        CodexBarCompactWidget
        CodexBarConfig.rawProviders
        CodexBarConfig.rawTopLevel
        CodexBarCore resource bundle is missing next to the executable; reinstall or update Agent Bar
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
        Setup: https://github.com/steipete/CodexBar/blob/main/docs/devin.md#manual-auth
        Unbundled CodexBar executable detected; disabling keychain access to avoid repeated prompts
        Usage: CodexBarClaudeWatchdog -- <binary> [args...]\n
        Use CodexBarConfig.decode(from:) and encodedData() for opaque JSON.
        com.steipete.CodexBar.reset-credit-id.v1\0\(providerID)
        https://github.com/steipete/CodexBar
        https://github.com/steipete/CodexBar/blob/main/docs/keychain-prompts.md
        Claude OAuth credentials expired and CodexBar cannot read them back
        """#.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) })
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        for case let file as URL in files where ["swift", "js", "ts"].contains(file.pathExtension) {
            let source = try String(contentsOf: file, encoding: .utf8)
            for literal in try Self.sourceLiterals(in: source, language: file.pathExtension)
                where literal.value.contains("CodexBar")
            {
                #expect(
                    allowed.contains(literal.value) || Self.isCompatibilityLiteral(
                        literal,
                        file: file.lastPathComponent),
                    "Unreviewed legacy literal in \(file.lastPathComponent): \(literal.value)")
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

    private static func isCompatibilityLiteral(_ literal: SourceLiteral, file: String) -> Bool {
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
