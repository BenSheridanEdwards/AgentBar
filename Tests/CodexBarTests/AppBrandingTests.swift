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
        CodexBar
        CodexBar Cursor.app local auth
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
        let regex = try NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#)
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        for case let file as URL in files where ["swift", "js", "ts"].contains(file.pathExtension) {
            let source = try String(contentsOf: file, encoding: .utf8)
            for line in source.components(separatedBy: .newlines)
                where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
            {
                let text = line as NSString
                for match in regex.matches(in: line, range: NSRange(location: 0, length: text.length)) {
                    let literal = text.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                    if literal.contains("CodexBar") {
                        #expect(
                            allowed.contains(literal),
                            "Unreviewed legacy literal in \(file.lastPathComponent): \(literal)")
                    }
                }
            }
        }
    }
}
