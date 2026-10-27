import AppKit
import TestHostPolicy
import XCTest

@MainActor
final class TestHostActivationPolicyTests: XCTestCase {
    func test_regularPolicyCannotMakeTheTestHostDockVisible() throws {
        guard TestHostPolicyIsInstalled() else { return XCTFail("TestHostPolicy constructor did not run") }
        try XCTSkipIf(ProcessInfo.processInfo.environment["AGENTBAR_ALLOW_DOCK_TEST_UI"] == "1")
        let application = NSApplication.shared
        let previousPolicy = application.activationPolicy()
        // Restoring .prohibited may leave the shared host accessory; it stays out of the Dock.
        defer { _ = application.setActivationPolicy(previousPolicy) }

        _ = application.setActivationPolicy(.regular)

        XCTAssertEqual(application.activationPolicy(), .accessory)
    }

    func test_onlyExplicitOptInPassesRegularPolicyThroughWithoutPromoting() {
        let regular = NSApplication.ActivationPolicy.regular.rawValue
        let accessory = NSApplication.ActivationPolicy.accessory.rawValue
        XCTAssertEqual(TestHostPolicyActivationPolicy(regular, "1"), regular)
        XCTAssertEqual(TestHostPolicyActivationPolicy(regular, nil), accessory)
        for value in ["", "0", "true", "01"] {
            XCTAssertEqual(TestHostPolicyActivationPolicy(regular, value), accessory)
        }
        for policy in [NSApplication.ActivationPolicy.accessory, .prohibited] {
            XCTAssertEqual(TestHostPolicyActivationPolicy(policy.rawValue, nil), policy.rawValue)
            XCTAssertEqual(TestHostPolicyActivationPolicy(policy.rawValue, "1"), policy.rawValue)
        }
    }
}
