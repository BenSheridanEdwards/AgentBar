import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation

extension CodexBarCLI {
    static func mcpCommandDescriptor() -> CommandDescriptor {
        CommandDescriptor(
            name: "mcp",
            abstract: "Serve Agent Bar tools over MCP stdio",
            discussion: nil,
            signature: CommandSignature.describe(MCPOptions()).flattened())
    }

    static func runMCP(_ values: ParsedValues) async {
        ignoreSIGPIPE()
        // Reject usage errors before resolving production roots or starting stdin reads.
        do { _ = try MCPCommandRequest(values: values) } catch {
            self.platformExit(self.mcpParserError { CLIMCPStdio.writeDiagnostic($0, to: .standardError) })
        }
        do {
            // production() refuses test processes before any real home or config is resolved.
            let paths = try AgentBarStatePaths.production()
            let home = FileManager.default.homeDirectoryForCurrentUser
            let environment = ProcessInfo.processInfo.environment
            let configURL = CodexBarConfigStore.defaultURL(home: home, environment: environment)
            let homes = AgentBarHomes(baseEnvironment: environment, userHome: home)
            let version = self.currentVersion()
            let code = await CLIMCPCommand.serve(
                values: values,
                input: CLIMCPStdio.input(handle: .standardInput),
                write: CLIMCPStdio.writer(handle: .standardOutput),
                stderr: { CLIMCPStdio.writeDiagnostic($0, to: .standardError) },
                dependencies: .init(
                    makeBackend: { interval in
                        CLIServeAPIBackend(
                            paths: paths,
                            homes: homes,
                            configURL: configURL,
                            appVersion: version,
                            refreshInterval: interval)
                    },
                    loadConfig: { try AgentBarConfigFile.load(url: configURL) }))
            if code != 0 { self.platformExit(code) }
        } catch {
            CLIMCPStdio.writeDiagnostic("agentbar mcp: local state is unavailable.\n", to: .standardError)
            self.platformExit(69)
        }
    }
}

enum CLIMCPCommand {
    struct Dependencies: Sendable {
        let makeBackend: @Sendable (TimeInterval) -> any AgentBarAPIBackend
        let loadConfig: @Sendable () throws -> AgentBarConfigLoader.Loaded
    }

    static func serve(
        values: [String],
        input: AsyncStream<Data>,
        write: @escaping @Sendable (Data) async throws -> Void,
        stderr: @escaping @Sendable (String) async -> Void,
        dependencies: Dependencies) async -> Int32
    {
        do {
            let invocation = try Program(descriptors: [CodexBarCLI.mcpCommandDescriptor()]).resolve(arguments: values)
            guard invocation.path == ["mcp"] else { throw MCPCommandError.invalidArguments }
            return await self.serve(
                values: invocation.parsedValues,
                input: input,
                write: write,
                stderr: stderr,
                dependencies: dependencies)
        } catch {
            return await self.usageError(stderr: stderr)
        }
    }

    static func serve(
        values: ParsedValues,
        input: AsyncStream<Data>,
        write: @escaping @Sendable (Data) async throws -> Void,
        stderr: @escaping @Sendable (String) async -> Void,
        dependencies: Dependencies) async -> Int32
    {
        let request: MCPCommandRequest
        do { request = try MCPCommandRequest(values: values) } catch {
            return await self.usageError(stderr: stderr)
        }
        let config: AgentBarConfigLoader.Loaded?
        do { config = try dependencies.loadConfig() } catch {
            config = nil
            await stderr("agentbar mcp: configuration is unavailable; tools will retry when called.\n")
        }
        let grant: MCPGrant
        do {
            grant = try MCPGrant.resolve(
                allowSwitchFlag: request.allowSwitchFlag, readOnly: request.readOnly, config: config).get()
        } catch {
            return await self.usageError(stderr: stderr)
        }
        let backend = dependencies.makeBackend(request.refreshInterval)
        let server = AgentBarMCP.server(backend: backend, grants: grant, appVersion: backend.appVersion)
        await stderr(self.grantNotice(grant))
        switch await server.run(input: input, write: write) {
        case .eof:
            return 0
        case .outputClosed:
            await stderr("agentbar mcp: stdout is closed or unavailable.\n")
            return 74
        }
    }

    private static func usageError(stderr: @Sendable (String) async -> Void) async -> Int32 {
        var message = ""
        let code = CodexBarCLI.mcpParserError { message += $0 }
        await stderr(message)
        return code
    }

    private static func grantNotice(_ grant: MCPGrant) -> String {
        let scopes = [APIScope.read, .agentsWrite, .accountsSwitch]
            .filter { grant.scopes.contains($0) }.map(\.rawValue).joined(separator: ", ")
        let switching = grant.scopes.contains(.accountsSwitch)
            ? "enabled (source: \(grant.switchSource.rawValue))"
            : "disabled (enable with --allow-switch)"
        return "agentbar mcp: grants \(scopes); switch apply \(switching)\n"
    }
}
