import Foundation

/// A real defaults suite is needed for tests that reopen a store. On macOS an absolute
/// domain keeps the plist (even the empty file left by removePersistentDomain) under TMPDIR.
private final class TestPreferences: @unchecked Sendable {
    static let shared = TestPreferences()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let lock = NSLock()
    private var paths: [String: String] = [:]

    private init() {
        do {
            try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: false)
        } catch {
            fatalError("Cannot create test preferences directory: \(error)")
        }
        atexit {
            do {
                try FileManager.default.removeItem(at: TestPreferences.shared.root)
            } catch {
                print("Failed to remove test preferences: \(error)")
            }
        }
    }

    func path(for name: String) -> String {
        self.lock.withLock {
            if let path = self.paths[name] { return path }
            let path = self.root.appendingPathComponent(UUID().uuidString).path
            self.paths[name] = path
            return path
        }
    }
}

func testDefaultsDomain(_ name: String) -> String {
    TestPreferences.shared.path(for: name)
}
