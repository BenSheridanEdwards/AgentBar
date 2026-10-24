import AgentBarKit
import CodexBarCore
import Commander

enum CLIServePortSource: String, Sendable {
    case flag, config
    case `default`
}

extension CodexBarCLI {
    static func decodeServePort(from values: ParsedValues) -> UInt16? {
        let raw = values.options["port"]?.last
        let parsed: Int
        if let raw {
            guard let value = Int(raw) else { return nil }
            parsed = value
        } else {
            parsed = Int(ProductIdentity.defaultServePort)
        }
        guard parsed > 0, parsed <= Int(UInt16.max) else { return nil }
        return UInt16(parsed)
    }

    static func resolveServePort(
        from values: ParsedValues,
        loadConfig: () throws -> AgentBarConfigLoader.Loaded,
        warning: (String) -> Void) throws -> (port: UInt16, source: CLIServePortSource)
    {
        if values.options["port"]?.last != nil {
            guard let port = self.decodeServePort(from: values) else { throw CLIServeArgumentError.invalidPort }
            return (port, .flag)
        }
        let fallback = (UInt16(ServeSettings.defaultPort), CLIServePortSource.default)
        let loaded: AgentBarConfigLoader.Loaded
        do {
            loaded = try loadConfig()
        } catch {
            warning("Warning: Agent Bar config could not be read; using default serve port 8765.")
            return fallback
        }
        if loaded.issues.contains(where: { $0.path == "serve" || $0.path == "serve.port" }) {
            warning("Warning: Invalid serve.port in Agent Bar config; using default port 8765.")
            return fallback
        }
        guard let configuredPort = loaded.config.serve.configuredPort else { return fallback }
        guard let port = UInt16(exactly: configuredPort), port > 0 else {
            warning("Warning: Invalid serve.port in Agent Bar config; using default port 8765.")
            return fallback
        }
        return (port, .config)
    }
}
