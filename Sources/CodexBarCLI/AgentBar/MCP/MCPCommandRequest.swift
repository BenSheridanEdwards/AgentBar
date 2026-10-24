import Commander
import Foundation

struct MCPOptions: CommanderParsable {
    @Flag(name: .long("allow-switch"), help: "Allow applied account switches for this session")
    var allowSwitch = false

    @Flag(name: .long("no-allow-switch"), help: "Disable applied switches, overriding mcp.allowSwitch")
    var noAllowSwitch = false

    @Flag(name: .long("read-only"), help: "Allow reads only, without agent registration or account switches")
    var readOnly = false

    @Option(name: .long("refresh-interval"), help: "Usage cache TTL in seconds (default: 60; 0 disables)")
    var refreshInterval: String?
}

struct MCPCommandRequest: Sendable {
    let allowSwitchFlag: Bool?
    let readOnly: Bool
    let refreshInterval: TimeInterval

    init(values: ParsedValues) throws {
        guard values.positional.isEmpty,
              Set(values.flags).isSubset(of: ["allowSwitch", "noAllowSwitch", "readOnly"]),
              Set(values.options.keys).isSubset(of: ["refreshInterval"]),
              values.options.values.allSatisfy({ $0.count == 1 })
        else { throw MCPCommandError.invalidArguments }
        let allow = values.flags.contains("allowSwitch")
        let deny = values.flags.contains("noAllowSwitch")
        self.readOnly = values.flags.contains("readOnly")
        guard !(allow && deny), !(allow && self.readOnly) else { throw MCPCommandError.invalidArguments }
        self.allowSwitchFlag = allow ? true : (deny ? false : nil)
        guard let interval = CodexBarCLI.decodeServeRefreshInterval(from: values) else {
            throw MCPCommandError.invalidArguments
        }
        self.refreshInterval = interval
    }
}

enum MCPCommandError: Error {
    case invalidArguments
}
