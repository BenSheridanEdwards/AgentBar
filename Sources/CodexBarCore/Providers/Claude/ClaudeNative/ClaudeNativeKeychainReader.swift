import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension ClaudeNativeKeychainReader {
    /// The owner-installed ACL trusts Apple's security tool. Never use a shell, credential cache, or writer.
    public static func productionRead(environment: [String: String]) throws -> Data {
        let disabled = environment["CODEXBAR_DISABLE_KEYCHAIN_ACCESS"] == "1" || KeychainAccessGate.isDisabled
        guard !disabled, !CodexCredentialFileAccess.isTestContext else { throw ClaudeNativeReadError.disabled }
        guard let root = ClaudeUsageBackoffStore.current?.fileURL.deletingLastPathComponent() else {
            throw ClaudeNativeReadError.disabled
        }
        return try Self(cooldownStore: .init(root: root), securityRunner: Self.runSecurity).read(
            username: NSUserName(),
            disabled: false,
            manual: ProviderInteractionContext.current == .userInitiated,
            loginEmail: try? ClaudeNativeLoginReader().readIdentity(environment: environment).email)
    }

    enum SecurityResult: Sendable {
        case exited(Int32, Data)
        case timedOut
    }

    init(
        cooldownStore: ClaudeNativeUsageStore?,
        securityRunner: @escaping @Sendable (ClaudeNativeSecurityRequest) throws -> SecurityResult)
    {
        self.init(runner: { request in
            switch try securityRunner(request) {
            case .timedOut: throw ClaudeNativeReadError.timedOut
            case let .exited(status, data):
                switch status {
                case 0:
                    guard !data.isEmpty else { throw ClaudeNativeReadError.malformed }
                    return data
                case 44: throw ClaudeNativeReadError.missing
                // Truncated errSecAuthFailed, errSecNoAccessForItem, and errSecUserCanceled.
                // Match MuseCredentials: authentication refusal must keep the long cooldown.
                case 51, 101, 128: throw ClaudeNativeReadError.denied
                default: throw ClaudeNativeReadError.unreadable
                }
            }
        }, cooldownStore: cooldownStore)
    }

    private static func runSecurity(_ request: ClaudeNativeSecurityRequest) throws -> SecurityResult {
        // Defense in depth: even an accidental direct call under tests cannot start the system tool.
        guard !KeychainAccessGate.isDisabled, !CodexCredentialFileAccess.isTestContext else {
            throw ClaudeNativeReadError.disabled
        }
        #if os(macOS)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: request.executable)
        process.arguments = request.arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let capture = ProcessPipeCapture(pipe: pipe, maxBytes: 131_072)
        capture.start()
        defer { capture.stop() }
        let completion = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in completion.signal() }
        do { try process.run() } catch { throw ClaudeNativeReadError.unreadable }
        guard completion.wait(timeout: .now() + request.timeout) == .success else {
            if process.isRunning { process.terminate() }
            if completion.wait(timeout: .now() + 0.2) != .success, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            return .timedOut
        }
        if process.terminationReason == .uncaughtSignal { return .timedOut }
        return .exited(process.terminationStatus, capture.finishSynchronously(timeout: 0.1))
        #else
        throw ClaudeNativeReadError.missing
        #endif
    }
}
