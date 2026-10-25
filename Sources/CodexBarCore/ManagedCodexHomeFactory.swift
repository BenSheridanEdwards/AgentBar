import Foundation

package struct ManagedCodexHomeFactory: ManagedCodexHomeProducing {
    package let root: URL
    private let newID: @Sendable () -> UUID

    package init(root: URL, newID: @escaping @Sendable () -> UUID) {
        self.root = root.standardizedFileURL
        self.newID = newID
    }

    package func makeHomeURL() -> URL {
        self.root.appendingPathComponent(self.newID().uuidString, isDirectory: true)
    }

    package func validateManagedHomeForDeletion(_ url: URL) throws {
        do {
            try ManagedPrivateDirectory.requireDirectUUIDChild(url, root: self.root)
        } catch {
            throw ManagedCodexAccountServiceError.unsafeManagedHome(url.path)
        }
    }

    package static func rootURL(applicationSupportDirectory: URL) -> URL {
        applicationSupportDirectory
            .appendingPathComponent(ProductIdentity.supportDirectoryName, isDirectory: true)
            .appendingPathComponent("managed-codex-homes", isDirectory: true)
    }
}
