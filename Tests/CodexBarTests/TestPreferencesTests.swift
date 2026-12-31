import Foundation
import Testing

struct TestPreferencesTests {
    @Test
    func `reopening a suite persists only in the temporary directory`() throws {
        let name = "test/\(UUID().uuidString)"
        let domain = testDefaultsDomain(name)
        let file = URL(fileURLWithPath: domain).appendingPathExtension("plist")
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        #expect(file.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"))
        let first = try #require(UserDefaults(suiteName: domain))
        first.set("saved", forKey: "example")
        #expect(first.synchronize())
        #expect(FileManager.default.fileExists(atPath: file.path))
        let reopened = try #require(UserDefaults(suiteName: testDefaultsDomain(name)))
        #expect(reopened.string(forKey: "example") == "saved")
        #expect(testDefaultsDomain(name + "-other") != domain)
        reopened.removePersistentDomain(forName: domain)
        #expect(first.object(forKey: "example") == nil)
    }
}
