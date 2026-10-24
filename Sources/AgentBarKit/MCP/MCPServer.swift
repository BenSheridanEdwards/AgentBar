import Foundation

protocol MCPToolHandling: Sendable {
    func list(version: MCPProtocolVersion) -> [ConfigJSON]
    /// The tool adapter owns argument decoding, authorization and rendering redacted operation bodies.
    func call(name: String, arguments: ConfigJSON?, version: MCPProtocolVersion) async -> MCPCallOutcome
}

enum MCPCallOutcome: Sendable {
    case result(ConfigJSON)
    case unknownTool
    case failure(MCPRPCError)
}

struct MCPServerInfo: Sendable {
    let appVersion: String?

    func json(version: MCPProtocolVersion) -> ConfigJSON {
        var fields: [String: ConfigJSON] = [
            "name": .string("agentbar"), "version": .string(self.appVersion ?? "0.0.0-dev"),
        ]
        if version.hasStructuredContent { fields["title"] = .string("Agent Bar") }
        return .object(fields)
    }
}

public enum MCPExit: Sendable {
    case eof, outputClosed
}

public actor MCPServer {
    private let tools: any MCPToolHandling
    private let serverInfo: MCPServerInfo
    private let instructions: String
    private let limits: MCPLimits
    private var version: MCPProtocolVersion?

    init(
        tools: any MCPToolHandling,
        serverInfo: MCPServerInfo,
        instructions: String,
        limits: MCPLimits = .standard)
    {
        self.tools = tools
        self.serverInfo = serverInfo
        self.instructions = instructions
        self.limits = limits
    }

    func handle(line: Data) async -> Data? {
        switch MCPMessage.decode(line, limits: self.limits) {
        case .ignored: nil
        case let .failure(id, error): MCPMessage.error(error, id: id)
        case let .request(request): await self.respond(to: request)
        }
    }

    /// A single input stream is drained sequentially, including its final unterminated line at EOF.
    /// The injected writer receives complete newline-terminated JSON-RPC messages and nothing else.
    public func run(input: AsyncStream<Data>, write: @Sendable (Data) async throws -> Void) async -> MCPExit {
        var framer = MCPLineFramer(maxLineBytes: self.limits.maxLineBytes)
        for await chunk in input {
            guard await self.write(framer.append(chunk), using: write) else { return .outputClosed }
        }
        return await self.write(framer.finish(), using: write) ? .eof : .outputClosed
    }

    private func write(_ frames: [MCPFrame], using writer: @Sendable (Data) async throws -> Void) async -> Bool {
        for frame in frames {
            let response: Data? = switch frame {
            case let .line(line): await self.handle(line: line)
            case .oversized: MCPMessage.error(.oversized(maxBytes: self.limits.maxLineBytes))
            }
            if let response {
                do { try await writer(response + Data([0x0A])) } catch { return false }
            }
        }
        return true
    }

    private func respond(to request: MCPMessage.Request) async -> Data {
        switch request.method {
        case "initialize":
            return self.initialize(request)
        case "ping":
            return MCPMessage.result(.object([:]), id: request.id)
        case "tools/list", "tools/call":
            guard let version else {
                return MCPMessage.error(.init(code: -32600, message: "Server not initialized"), id: request.id)
            }
            if request.method == "tools/list" { return self.list(request, version: version) }
            return await self.call(request, version: version)
        default:
            return MCPMessage.error(.methodNotFound, id: request.id)
        }
    }

    private func initialize(_ request: MCPMessage.Request) -> Data {
        guard self.version == nil else {
            return MCPMessage.error(.init(code: -32600, message: "Already initialized"), id: request.id)
        }
        guard case let .object(params) = request.params,
              case let .string(requestedVersion) = params["protocolVersion"],
              requestedVersion.utf8.count <= APIRequestLimits.maxStringBytes
        else { return MCPMessage.error(.invalidParams, id: request.id) }
        let version = MCPProtocolVersion(rawValue: requestedVersion) ?? .latest
        self.version = version
        return MCPMessage.result(.object([
            "protocolVersion": .string(version.rawValue),
            "capabilities": .object(["tools": .object(["listChanged": .bool(false)])]),
            "serverInfo": self.serverInfo.json(version: version),
            "instructions": .string(self.instructions),
        ]), id: request.id)
    }

    private func list(_ request: MCPMessage.Request, version: MCPProtocolVersion) -> Data {
        // Provider-specific by design: MCP pagination reserves the wire field named cursor.
        if case let .object(params) = request.params, let cursor = params["cursor"] {
            guard case .null = cursor else { return MCPMessage.error(.invalidParams, id: request.id) }
        }
        return MCPMessage.result(.object(["tools": .array(self.tools.list(version: version))]), id: request.id)
    }

    private func call(_ request: MCPMessage.Request, version: MCPProtocolVersion) async -> Data {
        guard case let .object(params) = request.params, case let .string(name) = params["name"] else {
            return MCPMessage.error(.invalidParams, id: request.id)
        }
        guard name.utf8.count <= self.limits.maxToolNameBytes else {
            return MCPMessage.error(.init(code: -32602, message: "Tool name too long"), id: request.id)
        }
        if let arguments = params["arguments"] {
            guard case .object = arguments else { return MCPMessage.error(.invalidParams, id: request.id) }
        }
        switch await self.tools.call(name: name, arguments: params["arguments"], version: version) {
        case let .result(result):
            return MCPMessage.result(result, id: request.id)
        case let .failure(error):
            return MCPMessage.error(error, id: request.id)
        case .unknownTool:
            return MCPMessage.error(
                .init(code: -32602, message: "Unknown tool: \(AgentBarRedaction.scrub(name))"), id: request.id)
        }
    }
}
