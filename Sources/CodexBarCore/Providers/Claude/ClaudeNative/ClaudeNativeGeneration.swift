import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

enum ClaudeNativeGeneration {
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension ClaudeNativeLoginReader {
    /// Re-resolve credential links, but only oauthAccount contributes config identity. Claude Code routinely
    /// rewrites counters, project state and flags in this file without changing the login.
    func signature(environment: [String: String]) throws -> String {
        let identity = try self.readIdentity(environment: environment)
        let credentialsURL = ClaudeConfigPaths.credentialsURL(
            environment: environment,
            workingDirectory: self.workingDirectory)
        let credentials = try? FileManager.default.attributesOfItem(atPath: credentialsURL.path)
        let metadata = [
            identity.email,
            identity.accountUUID?.lowercased() ?? "",
            credentialsURL.resolvingSymlinksInPath().path,
            String(describing: credentials?[.systemFileNumber]),
            String(describing: credentials?[.modificationDate]), String(describing: credentials?[.size]),
        ].joined(separator: "\0")
        return ClaudeNativeGeneration.digest(Data(metadata.utf8))
    }
}

public struct ClaudeNativeCredentialLoader: Sendable {
    private let keychainReader: @Sendable () throws -> Data
    private let readFile: @Sendable (URL) throws -> Data

    public init(
        keychainReader: @escaping @Sendable () throws -> Data,
        readFile: @escaping @Sendable (URL) throws -> Data)
    {
        self.keychainReader = keychainReader
        self.readFile = readFile
    }

    public func read(
        environment: [String: String],
        keychainDisabled: Bool,
        workingDirectory: URL? = nil) throws -> Data
    {
        var failure: ClaudeNativeReadError = .disabled
        if !keychainDisabled, environment["CODEXBAR_DISABLE_KEYCHAIN_ACCESS"] != "1" {
            do { return try self.keychainReader() } catch { failure = error as? ClaudeNativeReadError ?? .unreadable }
        }
        do { return try self.readFile(ClaudeConfigPaths.credentialsURL(
            environment: environment,
            workingDirectory: workingDirectory ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)))
        } catch {
            throw failure
        }
    }

    static func productionRead(environment: [String: String]) throws -> Data {
        guard !CodexCredentialFileAccess.isTestContext else { throw ClaudeNativeReadError.disabled }
        return try Self(
            keychainReader: { try ClaudeNativeKeychainReader.productionRead(environment: environment) },
            readFile: { try Data(contentsOf: $0) }).read(
            environment: environment,
            keychainDisabled: environment["CODEXBAR_DISABLE_KEYCHAIN_ACCESS"] == "1" || KeychainAccessGate.isDisabled)
    }
}
