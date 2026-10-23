import AgentBarKit
import CodexBarCore
import Commander
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum CLIServeTokenError: LocalizedError, Equatable {
    case argvTokenRejected
    case noTokenConfigured(legacyEnvPresent: Bool)
    case tokenTooShort(source: String)
    case tokenFileNotRegular(path: String)
    case tokenFileSymlink(path: String)
    case tokenFileWrongOwner(path: String)
    case tokenFilePermissions(path: String, mode: UInt32)
    case tokenFileTooLarge(path: String)
    case tokenFileUnreadable(path: String)
    case tokenFileMalformed(path: String, reason: String)
    case duplicateToken(name: String)
    case unknownScope(String)

    var errorDescription: String? {
        switch self {
        case .argvTokenRejected:
            "--dashboard-token is not supported: a token in argv is visible to other processes. "
                + "Set AGENTBAR_SERVE_TOKEN or pass --token-file PATH (a regular file you own, mode 0600)."
        case let .noTokenConfigured(legacyEnvPresent):
            "Agent Bar requires a token: set AGENTBAR_SERVE_TOKEN or pass --token-file PATH."
                + (legacyEnvPresent ? Self.legacyEnvironmentHint : "")
        case let .tokenTooShort(source):
            "Agent Bar token from \(source) must contain at least 32 characters; supply a longer random token."
        case let .tokenFileNotRegular(path):
            "Agent Bar token file '\(path)' is not a regular file; pass a regular file you own with mode 0600."
        case let .tokenFileSymlink(path):
            "Agent Bar token file '\(path)' is a symlink; pass the regular file directly with mode 0600."
        case let .tokenFileWrongOwner(path):
            "Agent Bar token file '\(path)' is not owned by the current user; use a file you own with mode 0600."
        case let .tokenFilePermissions(path, mode):
            "Agent Bar token file '\(path)' has mode \(String(format: "%04o", mode)); run chmod 600 \(path)."
        case let .tokenFileTooLarge(path):
            "Agent Bar token file '\(path)' exceeds 64 KiB; use a smaller token file."
        case let .tokenFileUnreadable(path):
            "Agent Bar could not safely read token file '\(path)'; check the path, ownership and mode 0600."
        case let .tokenFileMalformed(path, reason):
            "Agent Bar token file '\(path)' is malformed: \(reason). Use a raw token or schemaVersion 1 token records."
        case let .duplicateToken(name):
            "Agent Bar token '\(name)' has a duplicate name or digest; use unique names and tokens across all sources."
        case let .unknownScope(scope):
            "Unknown Agent Bar token scope '\(scope)'; use read, agents:write, accounts:switch or peer."
        }
    }

    static var legacyEnvironmentKey: String? {
        ProductIdentity.ignoredUpstreamEnvironmentKeys.first { $0.hasSuffix("_DASHBOARD_TOKEN") }
    }

    private static var legacyEnvironmentHint: String {
        guard let key = self.legacyEnvironmentKey else { return "" }
        return " \(key) is not read by Agent Bar; use AGENTBAR_SERVE_TOKEN."
    }
}

/// Reads only an owner-private regular file, retaining the checked descriptor throughout the read.
struct CLIServeTokenFileReader: Sendable {
    static let maximumBytes = 64 * 1024
    let currentUID: uid_t

    init(currentUID: uid_t = geteuid()) {
        self.currentUID = currentUID
    }

    func read(path: String) throws -> Data {
        guard !path.isEmpty, !path.utf8.contains(0) else {
            throw CLIServeTokenError.tokenFileUnreadable(path: path)
        }
        var before = stat()
        guard lstat(path, &before) == 0 else {
            throw CLIServeTokenError.tokenFileUnreadable(path: path)
        }
        try self.validate(before, path: path)

        // O_NONBLOCK also prevents a replacement FIFO from blocking between lstat and open.
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else {
            throw CLIServeTokenError.tokenFileUnreadable(path: path)
        }
        defer { close(descriptor) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0,
              before.st_dev == opened.st_dev, before.st_ino == opened.st_ino
        else {
            throw CLIServeTokenError.tokenFileUnreadable(path: path)
        }
        try self.validate(opened, path: path)
        let data = try self.readBounded(descriptor: descriptor, path: path)
        var after = stat()
        guard fstat(descriptor, &after) == 0 else {
            throw CLIServeTokenError.tokenFileUnreadable(path: path)
        }
        try self.validate(after, path: path)
        return data
    }

    private func validate(_ info: stat, path: String) throws {
        let type = info.st_mode & mode_t(S_IFMT)
        guard type != mode_t(S_IFLNK) else { throw CLIServeTokenError.tokenFileSymlink(path: path) }
        guard type == mode_t(S_IFREG) else { throw CLIServeTokenError.tokenFileNotRegular(path: path) }
        guard info.st_uid == self.currentUID else { throw CLIServeTokenError.tokenFileWrongOwner(path: path) }
        guard info.st_mode & 0o077 == 0 else {
            throw CLIServeTokenError.tokenFilePermissions(path: path, mode: UInt32(info.st_mode & 0o7777))
        }
        guard info.st_size >= 0, info.st_size <= Self.maximumBytes else {
            throw CLIServeTokenError.tokenFileTooLarge(path: path)
        }
    }

    private func readBounded(descriptor: Int32, path: String) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let remaining = min(buffer.count, Self.maximumBytes + 1 - data.count)
            let count = buffer.withUnsafeMutableBytes { bytes in
                #if canImport(Darwin)
                Darwin.read(descriptor, bytes.baseAddress, remaining)
                #else
                Glibc.read(descriptor, bytes.baseAddress, remaining)
                #endif
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw CLIServeTokenError.tokenFileUnreadable(path: path)
            }
            if count == 0 { return data }
            guard data.count + count <= Self.maximumBytes else {
                throw CLIServeTokenError.tokenFileTooLarge(path: path)
            }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}

private struct CLIServeTokenDocument: Decodable {
    struct Record: Decodable {
        let name: String
        let digest: APITokenDigest
        let scopes: [String]
        let createdAt: Date
        let expiresAt: Date?
    }

    let schemaVersion: Int
    let tokens: [Record]
}

extension CodexBarCLI {
    static func resolveServeTokens(
        from values: ParsedValues,
        environment: [String: String],
        fileReader: CLIServeTokenFileReader = CLIServeTokenFileReader(),
        clock: any AgentBarClock = SystemClock()) throws -> [APITokenRecord]
    {
        // Reject the option even if the environment provides a valid replacement.
        guard !values.options.keys.contains("dashboardBearer") else {
            throw CLIServeTokenError.argvTokenRejected
        }
        var records: [APITokenRecord] = []
        if let raw = environment[ProductIdentity.serveTokenEnvironmentKey] {
            try records.append(self.rawServeToken(
                raw, name: "env", source: ProductIdentity.serveTokenEnvironmentKey, clock: clock))
        }
        if let path = values.options["tokenFile"]?.last {
            let data = try fileReader.read(path: path)
            records += try self.decodeServeTokenFile(data, path: path, clock: clock)
        }
        guard !records.isEmpty else {
            let legacyPresent = CLIServeTokenError.legacyEnvironmentKey.map { environment.keys.contains($0) } ?? false
            throw CLIServeTokenError.noTokenConfigured(legacyEnvPresent: legacyPresent)
        }
        var names: Set<String> = []
        var digests: Set<APITokenDigest> = []
        for record in records {
            guard names.insert(record.name).inserted, digests.insert(record.digest).inserted else {
                throw CLIServeTokenError.duplicateToken(name: record.name)
            }
        }
        return records
    }

    private static func rawServeToken(
        _ raw: String,
        name: String,
        source: String,
        clock: any AgentBarClock) throws -> APITokenRecord
    {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count >= 32 else { throw CLIServeTokenError.tokenTooShort(source: source) }
        return APITokenRecord(
            name: name, digest: SwiftCryptoTokenHasher().digest(of: token), scopes: [.read], createdAt: clock.now())
    }

    private static func decodeServeTokenFile(
        _ data: Data,
        path: String,
        clock: any AgentBarClock) throws -> [APITokenRecord]
    {
        guard let text = String(data: data, encoding: .utf8) else {
            throw CLIServeTokenError.tokenFileMalformed(path: path, reason: "expected UTF-8 text")
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).first != "{" {
            let token = text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
            return try [self.rawServeToken(token, name: "token-file", source: path, clock: clock)]
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document: CLIServeTokenDocument
        do {
            document = try decoder.decode(CLIServeTokenDocument.self, from: data)
        } catch {
            // Decoder diagnostics may contain source values; never echo token-file contents.
            throw CLIServeTokenError.tokenFileMalformed(path: path, reason: "invalid token records, digests or dates")
        }
        guard document.schemaVersion == 1, !document.tokens.isEmpty else {
            throw CLIServeTokenError.tokenFileMalformed(
                path: path,
                reason: "expected schemaVersion 1 and non-empty tokens")
        }
        return try document.tokens.map { record in
            guard !record.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIServeTokenError.tokenFileMalformed(path: path, reason: "token names must not be empty")
            }
            let scopes = try record.scopes.map { raw in
                guard let scope = APIScope(rawValue: raw) else { throw CLIServeTokenError.unknownScope(raw) }
                return scope
            }
            return APITokenRecord(
                name: record.name,
                digest: record.digest,
                scopes: Set(scopes),
                createdAt: record.createdAt,
                expiresAt: record.expiresAt)
        }
    }
}
