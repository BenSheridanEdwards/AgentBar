import Crypto
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

package enum ManagedLiveCredentialHomeError: Error, Equatable, Sendable, LocalizedError {
    case repairNeeded
    case differentVolume

    package var errorDescription: String? {
        switch self {
        case .repairNeeded:
            "Managed account home repair is needed. Stop CLI sessions and bots using this account. "
                + "Repair the managed-home layout and check its recovery files before re-authenticating."
        case .differentVolume:
            "Managed and parked account homes are on different volumes. "
                + "Re-authenticate into a managed home on the same volume before switching."
        }
    }
}

/// Alias the directory, rather than auth.json: CLIs atomically rename auth.json when refreshing.
/// Park outside the managed-home inventory, keyed by canonical path independently of the live home.
/// Recovery and managed directories must share a volume. Legacy parks remain readable until switching.
package struct ManagedLiveCredentialHome: Sendable {
    #if DEBUG
    @TaskLocal package static var faultForTesting: (@Sendable (String) throws -> Void)?
    #endif
    package let home: URL
    package let live: URL

    package init(home: URL, live: URL) {
        self.home = Self.canonicalHome(home)
        self.live = live.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func canonicalHome(_ home: URL) -> URL {
        let normalized = home.standardizedFileURL
        return normalized.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(normalized.lastPathComponent, isDirectory: true).standardizedFileURL
    }

    private var newParkedHome: URL {
        let key = SHA256.hash(data: Data(self.home.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return self.home.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".agentbar-managed-homes", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
    }

    package var parkedHome: URL {
        get throws {
            var status = stat()
            if lstat(self.newParkedHome.path, &status) == 0 { return self.newParkedHome }
            guard errno == ENOENT else { throw ManagedLiveCredentialHomeError.repairNeeded }
            return self.live.appendingPathComponent(".agentbar-managed-homes", isDirectory: true)
                .appendingPathComponent(self.home.lastPathComponent, isDirectory: true)
        }
    }

    package func isLinked() throws -> Bool {
        // Ordinary bot homes never acquire a dependency on our private-parent policy.
        var initial = stat()
        guard lstat(self.home.path, &initial) == 0 else {
            if errno == ENOENT { return false }
            throw ManagedPrivateDirectoryError.unsafe
        }
        guard initial.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK) else {
            try Self.requireNoRepairMarker(at: self.home)
            return false
        }
        guard let parent = try ManagedPrivateDirectory.open(self.home.deletingLastPathComponent(), create: false)
        else { throw ManagedLiveCredentialHomeError.repairNeeded }
        defer { _ = close(parent) }
        var status = stat()
        guard fstatat(parent, self.home.lastPathComponent, &status, AT_SYMLINK_NOFOLLOW) == 0,
              status.st_uid == getuid(), status.st_ino == initial.st_ino, status.st_dev == initial.st_dev
        else { throw ManagedPrivateDirectoryError.unsafe }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlinkat(parent, self.home.lastPathComponent, &buffer, Int(PATH_MAX))
        guard length > 0, String(cString: buffer) == self.live.path else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        try self.validateParkedHome()
        return true
    }

    /// Ordinary bot homes need no private parent. Reserved markers in a regular directory mean
    /// an interrupted detach or failed rollback, including failures that could not write a new marker.
    package static func requireNoRepairMarker(at home: URL) throws {
        var status = stat()
        guard lstat(home.path, &status) == 0 else {
            if errno == ENOENT { return }
            throw ManagedLiveCredentialHomeError.repairNeeded
        }
        guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return }
        for name in [".agentbar-repair-needed", ".agentbar-live-home"] {
            var marker = stat()
            guard lstat(home.appendingPathComponent(name).path, &marker) != 0, errno == ENOENT else {
                throw ManagedLiveCredentialHomeError.repairNeeded
            }
        }
    }

    package static func recordPendingRepair(at home: URL) throws {
        guard let directory = try ManagedPrivateDirectory.open(canonicalHome(home), create: false) else {
            throw ManagedLiveCredentialHomeError.repairNeeded
        }
        defer { _ = close(directory) }
        try Self.markRepair(in: directory)
    }

    private static func markRepair(in directory: Int32) throws {
        try CredentialFileWriter.writePrivate(
            Data("repair-needed".utf8), toFileName: ".agentbar-repair-needed", inDirectory: directory)
    }

    private func validateParkedHome() throws {
        guard let parked = try ManagedPrivateDirectory.open(self.parkedHome, create: false)
        else { throw ManagedLiveCredentialHomeError.repairNeeded }
        defer { _ = close(parked) }
        try self.validateTransitionMarker(in: parked)
    }

    private func validateTransitionMarker(in directory: Int32) throws {
        var repair = stat()
        guard fstatat(directory, ".agentbar-repair-needed", &repair, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
            throw ManagedLiveCredentialHomeError.repairNeeded
        }
        let marker = openat(directory, ".agentbar-live-home", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard marker >= 0 else { throw ManagedLiveCredentialHomeError.repairNeeded }
        let handle = FileHandle(fileDescriptor: marker, closeOnDealloc: true)
        defer { try? handle.close() }
        try ManagedPrivateDirectory.validateOwnedRegularFile(marker)
        guard let data = try handle.readToEnd(), let path = String(data: data, encoding: .utf8),
              path.hasPrefix("/"), Self.canonicalHome(URL(fileURLWithPath: path)) == self.home
        else { throw ManagedLiveCredentialHomeError.repairNeeded }
    }

    package func attach(expectedAuth: Data) throws {
        if try self.isLinked() { return }
        guard self.home.resolvingSymlinksInPath() != self.live,
              let parent = try ManagedPrivateDirectory.open(self.home.deletingLastPathComponent(), create: false),
              let directory = try ManagedPrivateDirectory.open(self.home, create: false)
        else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = close(parent); _ = close(directory) }
        guard let parkedParent = try ManagedPrivateDirectory.open(
            self.newParkedHome.deletingLastPathComponent(), create: true)
        else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = close(parkedParent) }
        var managedStatus = stat()
        var homeStatus = stat()
        var recoveryStatus = stat()
        guard fstat(parent, &managedStatus) == 0, fstat(directory, &homeStatus) == 0,
              fstat(parkedParent, &recoveryStatus) == 0
        else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        guard managedStatus.st_dev == recoveryStatus.st_dev, homeStatus.st_dev == recoveryStatus.st_dev else {
            throw ManagedLiveCredentialHomeError.differentVolume
        }
        let parkedName = self.newParkedHome.lastPathComponent
        var status = stat()
        guard fstatat(parkedParent, parkedName, &status, AT_SYMLINK_NOFOLLOW) != 0,
              errno == ENOENT else { throw ManagedLiveCredentialHomeError.repairNeeded }
        try self.verifyAuth(expectedAuth, directory: directory)
        try CredentialBackups.save(expectedAuth, beside: self.home.appendingPathComponent("auth.json"))
        try CredentialFileWriter.writePrivate(
            Data(self.home.path.utf8), toFileName: ".agentbar-live-home", inDirectory: directory)
        var didExchange = false
        defer {
            if !didExchange { _ = unlinkat(directory, ".agentbar-live-home", 0) }
        }
        let staging = ".agentbar-link-" + UUID().uuidString
        guard symlinkat(self.live.path, parent, staging) == 0 else { throw ManagedPrivateDirectoryError.unsafe }
        // If undo fails this may be the original directory. unlinkat without AT_REMOVEDIR leaves it intact.
        defer { _ = unlinkat(parent, staging, 0) }
        try self.verifyAuth(expectedAuth, directory: directory)
        var opened = stat()
        var current = stat()
        guard fstat(directory, &opened) == 0,
              fstatat(parent, self.home.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0,
              opened.st_dev == current.st_dev, opened.st_ino == current.st_ino
        else { throw ManagedPrivateDirectoryError.unsafe }
        try Self.exchange(parent, staging, parent, self.home.lastPathComponent)
        didExchange = true
        var parked = false
        do {
            #if DEBUG
            try Self.faultForTesting?("afterExchange")
            #endif
            guard renameat(parent, staging, parkedParent, parkedName) == 0 else {
                throw Self.exchangeError(errno)
            }
            parked = true
            #if DEBUG
            try Self.faultForTesting?("afterPark")
            #endif
            guard unlinkat(directory, "auth.json", 0) == 0 else { throw ManagedPrivateDirectoryError.unsafe }
        } catch {
            do {
                #if DEBUG
                try Self.faultForTesting?("beforeUndo")
                #endif
                if parked, renameat(parkedParent, parkedName, parent, staging) != 0 {
                    throw Self.exchangeError(errno)
                }
                try Self.exchange(parent, staging, parent, self.home.lastPathComponent)
                _ = unlinkat(directory, ".agentbar-live-home", 0)
            } catch {
                try? Self.markRepair(in: directory)
                throw ManagedLiveCredentialHomeError.repairNeeded
            }
            throw error
        }
    }

    /// Publish a private directory containing the preserved owner before the machine login changes.
    package func detach(auth: Data, retainingTransitionMarker: Bool = false) throws {
        guard try self.isLinked() else { throw ManagedPrivateDirectoryError.unsafe }
        let parked = try self.parkedHome
        guard let parent = try ManagedPrivateDirectory.open(self.home.deletingLastPathComponent(), create: false),
              let parkedParent = try ManagedPrivateDirectory.open(parked.deletingLastPathComponent(), create: false),
              let directory = try ManagedPrivateDirectory.open(parked, create: false)
        else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = close(parent); _ = close(parkedParent); _ = close(directory) }
        try CredentialFileWriter.writePrivate(auth, toFileName: "auth.json", inDirectory: directory)
        try Self.exchange(parent, self.home.lastPathComponent, parkedParent, parked.lastPathComponent)
        do {
            #if DEBUG
            try Self.faultForTesting?("beforeDetachUnlink")
            #endif
            guard unlinkat(parkedParent, parked.lastPathComponent, 0) == 0 else {
                throw ManagedLiveCredentialHomeError.repairNeeded
            }
            if !retainingTransitionMarker, unlinkat(directory, ".agentbar-live-home", 0) != 0 {
                throw ManagedLiveCredentialHomeError.repairNeeded
            }
        } catch {
            try? Self.markRepair(in: directory)
            throw ManagedLiveCredentialHomeError.repairNeeded
        }
    }

    /// Release a detached owner only after preservation verification and metadata commit succeed.
    /// Keep the existing marker on failure: allocating a replacement may itself fail with ENOSPC.
    package func completeDetach(expectedAuth: Data) throws {
        guard let parent = try ManagedPrivateDirectory.open(self.home.deletingLastPathComponent(), create: false)
        else { throw ManagedLiveCredentialHomeError.repairNeeded }
        defer { _ = close(parent) }
        guard let directory = try ManagedPrivateDirectory.open(self.home, create: false)
        else { throw ManagedLiveCredentialHomeError.repairNeeded }
        defer { _ = close(directory) }
        try self.verifyAuth(expectedAuth, directory: directory)
        try self.validateTransitionMarker(in: directory)
        var opened = stat()
        var current = stat()
        guard fstat(directory, &opened) == 0,
              fstatat(parent, self.home.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0,
              opened.st_dev == current.st_dev, opened.st_ino == current.st_ino
        else { throw ManagedLiveCredentialHomeError.repairNeeded }
        // No throwing work follows removal of the refusal marker.
        guard unlinkat(directory, ".agentbar-live-home", 0) == 0 else {
            throw ManagedLiveCredentialHomeError.repairNeeded
        }
    }

    private func verifyAuth(_ data: Data, directory: Int32) throws {
        let descriptor = openat(directory, "auth.json", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw ManagedPrivateDirectoryError.unsafe }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try ManagedPrivateDirectory.validateOwnedRegularFile(descriptor)
        guard try handle.readToEnd() == data else { throw ManagedPrivateDirectoryError.unsafe }
    }

    private static func exchange(_ first: Int32, _ firstName: String, _ second: Int32, _ secondName: String) throws {
        #if DEBUG
        do {
            try self.faultForTesting?("beforeExchange")
        } catch let error as POSIXError where error.code == .EXDEV {
            throw ManagedLiveCredentialHomeError.differentVolume
        }
        #endif
        #if canImport(Darwin)
        guard renameatx_np(first, firstName, second, secondName, UInt32(RENAME_SWAP)) == 0 else {
            throw Self.exchangeError(errno)
        }
        #else
        throw ManagedPrivateDirectoryError.unsafe
        #endif
    }

    private static func exchangeError(_ code: Int32) -> any Error {
        code == EXDEV ? ManagedLiveCredentialHomeError.differentVolume : ManagedPrivateDirectoryError.unsafe
    }
}
