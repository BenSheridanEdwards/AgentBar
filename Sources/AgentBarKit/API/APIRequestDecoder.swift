import Foundation

public enum APIRequestDecoder {
    public static func decode<T: StrictRequest>(
        _ type: T.Type,
        from body: Data,
        maxBytes: Int) throws(AgentBarServiceError) -> T
    {
        guard body.count <= maxBytes else { throw .payloadTooLarge }
        guard String(data: body, encoding: .utf8) != nil else {
            throw .invalidRequest(field: "body", code: "invalid-utf8")
        }
        guard !body.starts(with: [0xEF, 0xBB, 0xBF]) else {
            throw .invalidRequest(field: "body", code: "bom")
        }
        // JSON forbids raw NUL. Refuse it before JSONDecoder can auto-detect UTF-16 or UTF-32.
        guard !body.contains(0) else { throw .invalidRequest(field: "body", code: "invalid-json") }
        try self.checkDepth(body)
        let tree: ConfigJSON
        do {
            tree = try AgentBarJSON.decoder().decode(ConfigJSON.self, from: body)
        } catch {
            throw .invalidRequest(field: "body", code: "invalid-json")
        }
        guard case .object = tree else { throw .invalidRequest(field: "body", code: "object-required") }
        try self.checkKeys(tree, path: "", shape: T.shape)
        try self.checkStrings(tree, path: "")
        let request: T
        do {
            request = try AgentBarJSON.decoder().decode(type, from: body)
        } catch {
            throw .invalidRequest(field: "body", code: "invalid-json")
        }
        try request.validateRequest()
        return request
    }

    static func checkDepth(_ body: Data, limit: Int = APIRequestLimits.maxDepth) throws(AgentBarServiceError) {
        var depth = 0
        var inString = false
        var escaped = false
        for byte in body {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == 0x5C {
                    escaped = true
                } else if byte == 0x22 {
                    inString = false
                }
            } else {
                switch byte {
                case 0x22: inString = true
                case 0x7B, 0x5B:
                    depth += 1
                    guard depth <= limit else {
                        throw .invalidRequest(field: "body", code: "too-deep")
                    }
                case 0x7D, 0x5D: depth -= 1
                default: break
                }
            }
        }
    }

    private static func checkKeys(
        _ value: ConfigJSON,
        path: String,
        shape: StrictShape) throws(AgentBarServiceError)
    {
        switch value {
        case let .object(fields):
            let allowed = shape.objects[path] ?? []
            for key in fields.keys.sorted() where !allowed.contains(key) {
                throw .invalidRequest(field: self.field(key, in: path), code: "unknown-key")
            }
            for key in fields.keys.sorted() {
                if let child = fields[key] {
                    try self.checkKeys(child, path: self.field(key, in: path), shape: shape)
                }
            }
        case let .array(values):
            for child in values {
                try self.checkKeys(child, path: path, shape: shape)
            }
        default: break
        }
    }

    private static func checkStrings(_ value: ConfigJSON, path: String) throws(AgentBarServiceError) {
        switch value {
        case let .string(text):
            guard text.utf8.count <= APIRequestLimits.maxStringBytes else {
                throw .invalidRequest(field: path, code: "string-too-long")
            }
        case let .object(fields):
            for key in fields.keys.sorted() {
                if let child = fields[key] { try self.checkStrings(child, path: self.field(key, in: path)) }
            }
        case let .array(values):
            for child in values {
                try self.checkStrings(child, path: path)
            }
        default: break
        }
    }

    private static func field(_ key: String, in path: String) -> String {
        path.isEmpty ? key : "\(path).\(key)"
    }
}
