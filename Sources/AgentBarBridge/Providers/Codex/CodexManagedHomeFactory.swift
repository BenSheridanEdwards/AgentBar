import AgentBarKit
import CodexBarCore
import Foundation

/// Promotion may preserve the displaced account only inside this explicitly supplied directory.
package struct CodexManagedHomeFactory: ManagedCodexHomeProducing {
    package let root: URL

    package init(root: URL) {
        self.root = root
    }

    package func makeHomeURL() -> URL {
        self.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    package func validateManagedHomeForDeletion(_ url: URL) throws {
        let root = self.root.resolvingSymlinksInPath().standardizedFileURL
        let home = url.resolvingSymlinksInPath().standardizedFileURL
        guard home.deletingLastPathComponent() == root, UUID(uuidString: home.lastPathComponent) != nil else {
            throw SwitchRefusal(code: .adapterFailed, detail: "Agent Bar cannot access this managed account home")
        }
    }
}
