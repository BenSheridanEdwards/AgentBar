import Foundation

struct MCPLimits: Sendable {
    let maxLineBytes: Int
    let maxDepth: Int
    let maxIDBytes: Int
    let maxMethodBytes: Int
    let maxToolNameBytes: Int

    static let standard = Self(
        maxLineBytes: 1_048_576, maxDepth: 16, maxIDBytes: 128, maxMethodBytes: 128, maxToolNameBytes: 64)
}

struct MCPRPCError: Sendable {
    let code: Int
    let message: String
    var data: ConfigJSON?

    static let parse = Self(code: -32700, message: "Parse error")
    static let invalidRequest = Self(code: -32600, message: "Invalid request")
    static let methodNotFound = Self(code: -32601, message: "Method not found")
    static let invalidParams = Self(code: -32602, message: "Invalid params")
    static let internalError = Self(code: -32603, message: "Internal error")

    static func oversized(maxBytes: Int) -> Self {
        Self(code: -32600, message: "Request too large", data: .object(["maxBytes": .integer(maxBytes)]))
    }

    var json: ConfigJSON {
        var fields: [String: ConfigJSON] = ["code": .integer(self.code), "message": .string(self.message)]
        if let data { fields["data"] = data }
        return .object(fields)
    }
}

enum MCPMessage: Sendable {
    struct Request: Sendable {
        let id: ConfigJSON
        let method: String
        let params: ConfigJSON?
    }

    case request(Request)
    case ignored
    case failure(id: ConfigJSON, error: MCPRPCError)

    static func decode(_ line: Data, limits: MCPLimits) -> Self {
        guard line.count <= limits.maxLineBytes else {
            return .failure(id: .null, error: .oversized(maxBytes: limits.maxLineBytes))
        }
        guard String(data: line, encoding: .utf8) != nil,
              !line.starts(with: [0xEF, 0xBB, 0xBF]), !line.contains(0)
        else { return .failure(id: .null, error: .parse) }
        let tree: ConfigJSON
        do {
            try APIRequestDecoder.checkDepth(line, limit: limits.maxDepth)
            tree = try AgentBarJSON.decoder().decode(ConfigJSON.self, from: line)
        } catch {
            return .failure(id: .null, error: .parse)
        }
        if case .array = tree {
            return .failure(id: .null, error: MCPRPCError(code: -32600, message: "Batch requests are not supported"))
        }
        guard case let .object(fields) = tree else { return .failure(id: .null, error: .invalidRequest) }
        // Client error responses may have null IDs. Never answer a response with another response.
        if fields["method"] == nil, fields["result"] != nil || fields["error"] != nil,
           case .string("2.0") = fields["jsonrpc"]
        { return .ignored }
        let id = fields["id"] ?? .null
        if let suppliedID = fields["id"], !self.validID(suppliedID, line: line, limits: limits) {
            return .failure(id: .null, error: .invalidRequest)
        }
        guard case .string("2.0") = fields["jsonrpc"] else {
            return .failure(id: id, error: .invalidRequest)
        }
        guard case let .string(method) = fields["method"], method.utf8.count <= limits.maxMethodBytes else {
            return .failure(id: id, error: .invalidRequest)
        }
        // No notification can initialize the session or dispatch a tool, including unknown notifications.
        guard fields["id"] != nil else { return .ignored }
        return .request(Request(id: id, method: method, params: fields["params"]))
    }

    static func result(_ result: ConfigJSON, id: ConfigJSON) -> Data {
        self.encode(.object(["jsonrpc": .string("2.0"), "id": id, "result": result]), id: id)
    }

    static func error(_ error: MCPRPCError, id: ConfigJSON = .null) -> Data {
        self.encode(self.errorEnvelope(error, id: id), id: id)
    }

    private static func errorEnvelope(_ error: MCPRPCError, id: ConfigJSON) -> ConfigJSON {
        .object(["jsonrpc": .string("2.0"), "id": id, "error": error.json])
    }

    private static func encode(_ envelope: ConfigJSON, id: ConfigJSON) -> Data {
        // Redaction belongs to the operation/tool adapter. Redacting the envelope would corrupt request IDs.
        do {
            return try AgentBarJSON.encoder().encode(envelope)
        } catch {
            // Validated IDs and this constant error cannot contain an unencodable JSON number.
            return (try? AgentBarJSON.encoder().encode(self.errorEnvelope(.internalError, id: id)))
                ?? Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error"}}"#.utf8)
        }
    }

    private static func validID(_ value: ConfigJSON, line: Data, limits: MCPLimits) -> Bool {
        switch value {
        case let .string(text): text.utf8.count <= limits.maxIDBytes
        case .integer: self.hasIntegerIDSpelling(line)
        default: false
        }
    }

    /// JSONDecoder accepts 1.0 and 1e0 as Int. Inspect only root ID tokens after JSON syntax validation
    /// so floating-point spellings are rejected without changing the shared config/argument decoder.
    private static func hasIntegerIDSpelling(_ line: Data) -> Bool {
        let bytes = Array(line)
        var index = 0
        var depth = 0
        while index < bytes.count {
            switch bytes[index] {
            case 0x7B, 0x5B: depth += 1
            case 0x7D, 0x5D: depth -= 1
            case 0x22:
                let start = index
                index += 1
                while index < bytes.count {
                    if bytes[index] == 0x5C {
                        index += 2
                    } else if bytes[index] == 0x22 {
                        break
                    } else {
                        index += 1
                    }
                }
                if depth == 1, !self.integerIDToken(bytes, key: start...index) { return false }
            default: break
            }
            index += 1
        }
        return true
    }

    private static func integerIDToken(_ bytes: [UInt8], key: ClosedRange<Int>) -> Bool {
        var position = key.upperBound + 1
        while position < bytes.count, self.isWhitespace(bytes[position]) {
            position += 1
        }
        guard position < bytes.count, bytes[position] == 0x3A,
              (try? AgentBarJSON.decoder().decode(String.self, from: Data(bytes[key]))) == "id"
        else { return true }
        position += 1
        while position < bytes.count, self.isWhitespace(bytes[position]) {
            position += 1
        }
        if position < bytes.count, bytes[position] == 0x2D { position += 1 }
        let start = position
        while position < bytes.count, (0x30...0x39).contains(bytes[position]) {
            position += 1
        }
        guard position > start, position < bytes.count else { return false }
        return self.isWhitespace(bytes[position]) || bytes[position] == 0x2C || bytes[position] == 0x7D
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
}
