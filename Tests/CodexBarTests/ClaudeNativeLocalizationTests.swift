import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeLocalizationTests {
    @Test func `native states use exact neutral text without retired adapter or product names`() {
        let cases: [(ClaudeNativeLoginState, Bool, String)] = [
            (.signedIn, false, "Signed in on this Mac"),
            (.signedInAwaitingRefresh, false, "Signed in · usage updates after Claude Code refreshes its login"),
            (.notSignedInHere, false, "Not signed in on this Mac — log in with claude /login"),
            (.unavailable, false, "Claude Code login could not be determined"),
            (
                .signedIn,
                true,
                "Signed in · usage unavailable because Claude Code’s credentials could not be read " +
                    "without a Keychain prompt"),
        ]
        for (state, unavailable, text) in cases {
            let actual = ClaudeNativePresentation.message(state: state, credentialsUnavailable: unavailable)
            #expect(actual == text)
            for forbidden in ["cswap", "claude-swap", "CodexBar", "Re-login required"] {
                #expect(!actual.contains(forbidden))
            }
        }
    }

    @Test func `English catalogue includes native login guidance and changing state`() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalog = try String(contentsOf: root.appendingPathComponent(
            "Sources/CodexBar/Resources/en.lproj/Localizable.strings"), encoding: .utf8)
        for text in [
            "Log in with claude /login in Terminal",
            "Claude Code login is changing — refresh again shortly",
            "Signed in, not in Agent Bar config",
        ] {
            #expect(catalog.contains(text))
        }
    }
}
