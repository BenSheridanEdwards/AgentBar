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
            let staleKeys = catalog.keys.filter { $0.contains("CodexBar") }.sorted()
            let staleValues = catalog.filter { $0.value.contains("CodexBar") }.keys.sorted()
            #expect(staleKeys.isEmpty, "\(locale.lastPathComponent): stale keys: \(staleKeys)")
            #expect(staleValues.isEmpty, "\(locale.lastPathComponent): stale values: \(staleValues)")
        }
    }
}
