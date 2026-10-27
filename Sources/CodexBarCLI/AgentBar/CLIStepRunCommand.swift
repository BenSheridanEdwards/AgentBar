import AgentBarBridge
import AgentBarKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

struct StepRunRequest: Sendable {
    var agent: String
    var role: AgentRole
    var task: String
    var provider: AccountProvider?
    var pollSeconds: Double = 60
    var marginPercent: Double = 3
    var overrideFloor = false
    var reason: String?
    var command: [String]

    init(arguments: [String]) throws {
        guard let separator = arguments.firstIndex(of: "--") else { throw AccountsCommandError.invalidArguments }
        self.command = Array(arguments.dropFirst(separator + 1))
        var options: [String: String] = [:]
        var index = 0
        while index < separator {
            let key = arguments[index]
            if key == "--override-floor" {
                self.overrideFloor = true
                index += 1
            } else {
                guard index + 1 < separator,
                      ["--agent", "--role", "--task", "--provider", "--poll-seconds", "--margin-percent", "--reason"]
                          .contains(key), options[key] == nil
                else { throw AccountsCommandError.invalidArguments }
                options[key] = arguments[index + 1]
                index += 2
            }
        }
        guard let agent = options["--agent"], AgentID(rawValue: agent) != nil,
              let role = options["--role"].flatMap(AgentRole.init(rawValue:)),
              let task = options["--task"], !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !self.command.isEmpty, self.command.allSatisfy({ !$0.contains("\0") })
        else { throw AccountsCommandError.invalidArguments }
        self.agent = agent
        self.role = role
        self.task = task
        if let raw = options["--provider"] {
            guard let provider = AccountProvider(rawValue: raw), [.codex, .claude].contains(provider)
            else { throw AccountsCommandError.invalidArguments }
            self.provider = provider
        }
        if let raw = options["--poll-seconds"] {
            guard let seconds = Double(raw), seconds.isFinite, seconds > 0 else {
                throw AccountsCommandError.invalidArguments
            }
            self.pollSeconds = seconds
        }
        if let raw = options["--margin-percent"] {
            guard let margin = Double(raw), margin.isFinite, (0...85).contains(margin) else {
                throw AccountsCommandError.invalidArguments
            }
            self.marginPercent = margin
        }
        self.reason = options["--reason"]
        if self.reason != nil, !self.overrideFloor { throw AccountsCommandError.invalidArguments }
        if self.overrideFloor,
           self.reason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        { throw AccountsCommandError.invalidArguments }
    }
}

struct StepRunOutput: Sendable {
    var exitCode: Int32
    var stderr = ""
    var handoffPath: String?
}

struct StepRunTuning: Sendable {
    var interruptGrace: Double = 30
    var terminateGrace: Double = 10
    var heartbeatSeconds: Double = 30
    var stdinIsTerminal: @Sendable () -> Bool = { isatty(STDIN_FILENO) != 0 }
    var now: @Sendable () -> Date = { Date() }
    var sleep: @Sendable (Double) async -> Void = { seconds in
        await Task.detached { try? await Task.sleep(for: .seconds(seconds)) }.value
    }
}
