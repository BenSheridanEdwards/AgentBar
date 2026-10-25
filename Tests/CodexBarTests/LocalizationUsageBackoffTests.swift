import Foundation
import Testing

struct LocalizationUsageBackoffTests {
    @Test
    func `every localization explicitly contains pending usage and retry time messages`() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let keys = ["No usage fetched yet", "Stale · retrying at %@", "Rate limited · retrying at %@"]
        for module in ["CodexBar", "CodexBarWidget"] {
            let resources = sources.appendingPathComponent("\(module)/Resources")
            let languages = try FileManager.default.contentsOfDirectory(
                at: resources, includingPropertiesForKeys: nil).filter { $0.pathExtension == "lproj" }
            #expect(languages.count == 23)
            for language in languages {
                let data = try Data(contentsOf: language.appendingPathComponent("Localizable.strings"))
                let values = try #require(PropertyListSerialization.propertyList(
                    from: data, format: nil) as? [String: String])
                for key in keys {
                    let value = try #require(values[key], "Missing \(key) in \(language.path)")
                    #expect(!value.isEmpty)
                    #expect(value.components(separatedBy: "%@").count == key.components(separatedBy: "%@").count)
                }
            }
        }
    }
}
