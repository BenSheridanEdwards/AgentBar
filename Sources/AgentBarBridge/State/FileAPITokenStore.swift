import AgentBarKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public enum FileAPITokenStoreError: Error, Equatable, Sendable {
    case tokenExists
    case unavailable
    case busy
    case full
    case invalidRequest
}

public struct FileAPITokenStore: APITokenStore {
    public let paths: AgentBarStatePaths
    private let hasher: any APITokenHashing
    private let lock: FileSwitchLock
    private let lockTimeout: Duration
    private static let maximumBytes = 65536
    private static let maximumRecords = 64

    /// Content and safety metadata both participate so permission or link changes invalidate a cached snapshot.
    public struct FileStamp: Equatable, Sendable {
        public let device: UInt64
        public let inode: UInt64
        public let size: Int64
        public let modifiedSeconds: Int64
        public let modifiedNanoseconds: Int64
        public let changedSeconds: Int64
        public let changedNanoseconds: Int64
        public let mode: UInt32
        public let owner: UInt32
        public let links: UInt64

        fileprivate init(_ status: stat) {
            self.device = UInt64(truncatingIfNeeded: status.st_dev)
            self.inode = UInt64(truncatingIfNeeded: status.st_ino)
            self.size = Int64(status.st_size)
            self.mode = UInt32(status.st_mode)
            self.owner = UInt32(status.st_uid)
            self.links = UInt64(status.st_nlink)
            #if canImport(Darwin)
            self.modifiedSeconds = Int64(status.st_mtimespec.tv_sec)
            self.modifiedNanoseconds = Int64(status.st_mtimespec.tv_nsec)
            self.changedSeconds = Int64(status.st_ctimespec.tv_sec)
            self.changedNanoseconds = Int64(status.st_ctimespec.tv_nsec)
            #else
            self.modifiedSeconds = Int64(status.st_mtim.tv_sec)
            self.modifiedNanoseconds = Int64(status.st_mtim.tv_nsec)
            self.changedSeconds = Int64(status.st_ctim.tv_sec)
            self.changedNanoseconds = Int64(status.st_ctim.tv_nsec)
            #endif
        }
    }

    public init(
        paths: AgentBarStatePaths,
        hasher: any APITokenHashing,
        lockTimeout: Duration = .milliseconds(500))
    {
        self.paths = paths
        self.hasher = hasher
        self.lock = FileSwitchLock(fileURL: paths.apiTokensLock, strictPermissions: true)
        self.lockTimeout = lockTimeout
    }

    public func loadRecords() throws(FileAPITokenStoreError) -> [APITokenRecord] {
        do {
            guard let data = try PrivateFile.read(
                at: self.paths.apiTokens, maxBytes: Self.maximumBytes, strictPermissions: true)
            else { return [] }
            return try APITokenDocument.decode(data, allowsEmpty: true).tokens
        } catch { throw .unavailable }
    }

    public func create(
        name: String,
        scopes: Set<APIScope>,
        expiresAt: Date? = nil,
        now: Date,
        random: @Sendable () -> [UInt8] = FileAPITokenStore.randomBytes)
        async throws(FileAPITokenStoreError) -> (record: APITokenRecord, rawToken: String)
    {
        guard Self.validCreationName(name), !scopes.isEmpty, now.timeIntervalSince1970.isFinite,
              expiresAt.map({ $0.timeIntervalSince1970.isFinite && $0 > now }) ?? true
        else { throw .invalidRequest }
        return try await self.mutate { records throws(FileAPITokenStoreError) in
            guard !records.contains(where: { $0.name == name }) else { throw .tokenExists }
            guard records.count < Self.maximumRecords else { throw .full }
            let bytes = random()
            guard bytes.count == 32 else { throw .invalidRequest }
            let rawToken = "abt_" + Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            let digest = self.hasher.digest(of: rawToken)
            guard !records.contains(where: { $0.digest == digest }) else { throw .tokenExists }
            let record = APITokenRecord(
                name: name, digest: digest, scopes: scopes, createdAt: now, expiresAt: expiresAt)
            return (records + [record], (record, rawToken))
        }
    }

    public func revoke(name: String) async throws(FileAPITokenStoreError) -> Bool {
        guard APITokenDocument.isValidName(name) else { throw .invalidRequest }
        return try await self.mutate { records in
            let kept = records.filter { $0.name != name }
            return (kept, kept.count != records.count)
        }
    }

    public func stamp() throws(FileAPITokenStoreError) -> FileStamp? {
        do {
            guard let descriptor = try PrivateFile.openFile(
                at: self.paths.apiTokens, flags: O_RDONLY, missingAllowed: true, strictPermissions: true)
            else { return nil }
            defer { _ = close(descriptor) }
            try PrivateFile.validate(descriptor, at: self.paths.apiTokens, strictPermissions: true)
            var status = stat()
            guard fstat(descriptor, &status) == 0, status.st_size >= 0, status.st_size <= Self.maximumBytes else {
                throw FileAPITokenStoreError.unavailable
            }
            return FileStamp(status)
        } catch { throw .unavailable }
    }

    public static func randomBytes() -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }

    private static func validCreationName(_ name: String) -> Bool {
        APITokenDocument.isValidName(name) && name != "env" && name != "token-file"
    }

    private func mutate<T: Sendable>(
        _ body: @Sendable ([APITokenRecord]) throws(FileAPITokenStoreError) -> ([APITokenRecord], T))
        async throws(FileAPITokenStoreError) -> T
    {
        let result: Result<T, FileAPITokenStoreError>
        do {
            result = try await self.lock.withLock(timeout: self.lockTimeout) {
                do throws(FileAPITokenStoreError) {
                    let records = try self.loadRecords()
                    let (updated, value) = try body(records)
                    if updated != records { try self.save(updated) }
                    return .success(value)
                } catch { return .failure(error) }
            }
        } catch {
            switch error {
            case .busy: throw .busy
            case .unavailable: throw .unavailable
            }
        }
        return try result.get()
    }

    private func save(_ records: [APITokenRecord]) throws(FileAPITokenStoreError) {
        do {
            let data = try APITokenDocument(tokens: records).encode()
            guard data.count <= Self.maximumBytes else { throw FileAPITokenStoreError.unavailable }
            try PrivateFile.write(data, to: self.paths.apiTokens, strictPermissions: true)
        } catch { throw .unavailable }
    }
}
