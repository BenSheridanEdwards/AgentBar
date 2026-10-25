import CodexBarCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Destructive operations stay relative to an opened managed root, even if its pathname is replaced.
enum GrokManagedHomeFiles {
    #if DEBUG
    @TaskLocal static var beforeQuarantineForTesting: (@Sendable () throws -> Void)?
    #endif

    static func withRoot<T>(_ root: URL, operation: (Int32) throws -> T) throws -> T {
        let descriptor: Int32
        do {
            guard let opened = try ManagedPrivateDirectory.open(root, create: false) else {
                throw GrokAccountsCommandError.unsafeHome
            }
            descriptor = opened
        } catch let error as GrokAccountsCommandError {
            throw error
        } catch {
            throw GrokAccountsCommandError.unsafeHome
        }
        defer { _ = close(descriptor) }
        return try operation(descriptor)
    }

    static func quarantine(_ name: String, to destination: String, directory: Int32) throws -> Bool {
        try self.withQuarantineHook {
            try self.translating {
                try ManagedPrivateDirectory.quarantine(name, to: destination, directory: directory)
            }
        }
    }

    static func move(_ name: String, to destination: String, directory: Int32) throws {
        try self.translating {
            try ManagedPrivateDirectory.move(name, to: destination, directory: directory)
        }
    }

    static func remove(_ name: String, directory: Int32) throws {
        try self.translating {
            try ManagedPrivateDirectory.remove(name, directory: directory)
        }
    }

    private static func withQuarantineHook<T>(_ body: () throws -> T) throws -> T {
        #if DEBUG
        try ManagedPrivateDirectory.$beforeQuarantineForTesting.withValue(
            self.beforeQuarantineForTesting,
            operation: body)
        #else
        try body()
        #endif
    }

    private static func translating<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as GrokAccountsCommandError {
            throw error
        } catch {
            throw GrokAccountsCommandError.unsafeHome
        }
    }
}
