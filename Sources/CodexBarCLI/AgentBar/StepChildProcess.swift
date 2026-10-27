import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

enum StepLaunchFailure: Error {
    case interactiveInput
    case insufficientHeadroom(String)
    case interrupted(Int32)
    case commandUnavailable
}

/// Injected children let launcher tests exercise record publication without starting processes.
protocol StepRunningChild: Sendable {
    var processID: Int32 { get }
    var forwardedSignal: Int32? { get }
    var terminationReason: String? { get }
    var groupExists: Bool { get }
    func start(command: [String], environment: [String: String], cwd: URL) throws
    func forward(_ number: Int32, reason: String?)
    func send(_ number: Int32)
    func pollExit() -> Int32?
}

extension StepRunningChild {
    func forward(_ number: Int32) { self.forward(number, reason: nil) }
}

/// A POSIX process group with inherited stdio. No Foundation app or UI lifecycle is involved.
final class StepChildProcess: StepRunningChild, @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t = 0
    private var receivedSignal: Int32?
    private var receivedReason: String?
    private var exitStatus: Int32?

    var terminationReason: String? {
        self.lock.withLock { self.receivedReason }
    }

    var processID: Int32 {
        self.lock.withLock { self.pid }
    }

    var forwardedSignal: Int32? {
        self.lock.withLock { self.receivedSignal }
    }

    func start(
        command: [String],
        environment: [String: String],
        cwd: URL) throws
    {
        guard let executable = command.first, !executable.isEmpty else { throw StepLaunchFailure.commandUnavailable }
        let candidates = executable.contains("/") ? [
            executable.hasPrefix("/") ? executable : cwd.appendingPathComponent(executable).path,
        ] : (environment["PATH"] ?? "/usr/bin:/bin").split(
            separator: ":",
            omittingEmptySubsequences: false).map {
            ($0.isEmpty ? cwd : URL(
                fileURLWithPath: String($0),
                relativeTo: cwd)).appendingPathComponent(executable)
                .path
        }
        guard let resolved = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw StepLaunchFailure.commandUnavailable
        }
        #if canImport(Darwin)
        var attributes: posix_spawnattr_t?
        #else
        var attributes = posix_spawnattr_t()
        #endif
        guard posix_spawnattr_init(&attributes) == 0 else { throw StepLaunchFailure.commandUnavailable }
        defer { posix_spawnattr_destroy(&attributes) }
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)
        for number in CLITerminationSignalMonitor.signalNumbers + [SIGPIPE] {
            sigaddset(&mask, number)
        }
        posix_spawnattr_setsigdefault(&attributes, &mask)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        // Pass cwd and argv as positional arguments; shell interpolation never sees command/task text.
        let argv = ["/bin/sh", "-c", "cd \"$1\" || exit 78; shift; exec \"$@\"", "agentbar-step", cwd.path, resolved]
            + command.dropFirst()
        let arguments = argv.map { strdup($0) } + [nil]
        let env = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in arguments + env {
                free(pointer)
            }
        }
        try self.lock.withLock {
            // Serialize this check with signal forwarding so a signal during selection cannot spawn a child.
            if let receivedSignal { throw StepLaunchFailure.interrupted(receivedSignal) }
            let result = arguments.withUnsafeBufferPointer { args in
                env.withUnsafeBufferPointer { vars in
                    posix_spawn(&self.pid, "/bin/sh", nil, &attributes, args.baseAddress!, vars.baseAddress!)
                }
            }
            guard result == 0 else {
                self.pid = 0
                throw StepLaunchFailure.commandUnavailable
            }
        }
    }

    func forward(_ number: Int32, reason: String? = nil) {
        self.lock.withLock {
            if self.receivedSignal == nil {
                self.receivedSignal = number
                self.receivedReason = reason
            }
            if self.pid > 0 { _ = kill(-self.pid, number) }
        }
    }

    func send(_ number: Int32) {
        self.lock.withLock { if self.pid > 0 { _ = kill(-self.pid, number) } }
    }

    func pollExit() -> Int32? {
        self.lock.withLock {
            if let exitStatus { return exitStatus }
            guard self.pid > 0 else { return nil }
            var status: Int32 = 0
            let result = waitpid(self.pid, &status, WNOHANG)
            guard result == self.pid else { return nil }
            self.exitStatus = status & 0x7F == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F)
            return self.exitStatus
        }
    }

    var groupExists: Bool {
        self.lock.withLock { self.pid > 0 && (kill(-self.pid, 0) == 0 || errno == EPERM) }
    }
}
