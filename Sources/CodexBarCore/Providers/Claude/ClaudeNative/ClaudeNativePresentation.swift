import Foundation

public enum ClaudeNativePresentation {
    public static let manualLoginRequired =
        "Agent Bar does not switch Claude logins. Log in with claude /login in Terminal, then refresh."

    /// Old adapter diagnostics are never evidence that the current Claude Code login needs repair.
    public static func neutralDiagnostic(_ message: String?) -> String? {
        guard let message, !message.isEmpty else { return nil }
        let normalized = message.lowercased()
        if ["re-login", "relogin", "re-authenticate", "cswap", "claude-swap", "codexbar"]
            .contains(where: normalized.contains)
        {
            return self.message(state: .notSignedInHere)
        }
        return message
    }

    public static func message(
        state: ClaudeNativeLoginState,
        credentialsUnavailable: Bool = false,
        changing: Bool = false,
        unmapped: Bool = false,
        usageUnavailable: Bool = false) -> String
    {
        if changing { return "Claude Code login is changing — refresh again shortly" }
        switch state {
        case .signedInAwaitingRefresh:
            return "Signed in · usage updates after Claude Code refreshes its login"
        case .notSignedInHere:
            return "Not signed in on this Mac — log in with claude /login"
        case .unavailable:
            return "Claude Code login could not be determined"
        case .signedIn:
            if credentialsUnavailable {
                return "Signed in · usage unavailable because Claude Code’s credentials could not be read "
                    + "without a Keychain prompt"
            }
            if usageUnavailable { return "Signed in · usage unavailable" }
            return unmapped ? "Signed in, not in Agent Bar config" : "Signed in on this Mac"
        }
    }
}

public struct ClaudeNativeUsageError: LocalizedError, Sendable {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? {
        self.message
    }
}

extension ClaudeNativeIdentity {
    public var historyKey: String {
        "claude/native:" + ClaudeNativeGeneration.digest(Data(self.email.utf8))
    }
}

extension ClaudeNativeReadError {
    public var isCredentialUnavailable: Bool {
        switch self {
        case .missing, .unreadable, .disabled, .denied, .timedOut: true
        case .malformed, .changing, .usageUnavailable: false
        }
    }
}
