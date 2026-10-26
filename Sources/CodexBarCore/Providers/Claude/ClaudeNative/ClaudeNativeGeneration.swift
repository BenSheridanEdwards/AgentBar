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
    /// Re-resolve links on every read. Contents detect rewrites even when an owner preserves mtime and size.
    func signature(environment: [String: String]) throws -> String {
        _ = try self.readIdentity(environment: environment)
        let url = ClaudeConfigPaths.accountConfigURL(environment: environment, workingDirectory: self.workingDirectory)
        let resolved = url.resolvingSymlinksInPath()
        let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path)
        let linkAttributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let credentialsURL = ClaudeConfigPaths.credentialsURL(
            environment: environment,
            workingDirectory: self.workingDirectory)
        let credentials = try? FileManager.default.attributesOfItem(atPath: credentialsURL.path)
        let metadata = [
            credentialsURL.resolvingSymlinksInPath().path,
            String(describing: credentials?[.systemFileNumber]),
            String(describing: credentials?[.modificationDate]), String(describing: credentials?[.size]),
            url.path,
            resolved.path,
            String(describing: attributes?[.systemFileNumber]),
            String(describing: attributes?[.modificationDate]),
            String(describing: attributes?[.size]),
            String(describing: linkAttributes?[.systemFileNumber]),
        ].joined(separator: "\0")
        return try ClaudeNativeGeneration.digest(Data(metadata.utf8) + self.configData(at: url))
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
