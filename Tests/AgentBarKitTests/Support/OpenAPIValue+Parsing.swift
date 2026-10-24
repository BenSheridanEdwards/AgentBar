import Foundation

extension OpenAPIValue {
    typealias ParseError = OpenAPISchemaIndex.ExtractionError

    var object: [String: Self]? {
        guard case let .object(value) = self else { return nil }
        return value
    }

    var array: [Self]? {
        guard case let .array(value) = self else { return nil }
        return value
    }

    var string: String? {
        guard case let .string(value) = self else { return nil }
        return value
    }

    var number: Double? {
        guard case let .number(value) = self else { return nil }
        return value
    }

    static func parse(_ field: OpenAPISchemaIndex.Field) throws -> Self {
        if field.value == "|" || field.value == ">" {
            return .string(field.children.map(\.text).joined(separator: field.value == "|" ? "\n" : " "))
        }
        if !field.value.isEmpty {
            guard field.children.isEmpty else { throw ParseError(description: "Inline value has block children") }
            return try self.flow(field.value)
        }
        guard let first = field.children.first else { throw ParseError(description: "Empty YAML block") }
        if first.text.hasPrefix("- ") {
            return try .array(OpenAPISchemaIndex.allOfBranches(field.children, indent: first.indent).map { branch in
                guard let first = branch.first else { throw ParseError(description: "Empty YAML sequence entry") }
                if first.text.hasPrefix("{") || !first.text.contains(": ") {
                    guard branch.count == 1 else { throw ParseError(description: "Scalar sequence entry has children") }
                    return try self.flow(first.text)
                }
                return try self.parse(OpenAPISchemaIndex.Field(value: "", children: branch))
            })
        }
        return try .object(OpenAPISchemaIndex.fields(field.children, indent: first.indent).mapValues(self.parse))
    }

    static func flow(_ raw: String) throws -> Self {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { throw ParseError(description: "Empty flow value") }
        if text.hasPrefix("{") {
            guard text.hasSuffix("}") else { throw ParseError(description: "Unclosed flow map") }
            let parts = try self.parts(String(text.dropFirst().dropLast()))
            var fields: [String: Self] = [:]
            for part in parts {
                let (key, value) = try OpenAPISchemaIndex.keyValue(part)
                guard fields[key] == nil else { throw ParseError(description: "Duplicate flow key \(key)") }
                fields[key] = try self.flow(value)
            }
            return .object(fields)
        }
        if text.hasPrefix("[") {
            guard text.hasSuffix("]") else { throw ParseError(description: "Unclosed flow sequence") }
            return try .array(self.parts(String(text.dropFirst().dropLast())).map(self.flow))
        }
        if text.hasPrefix("'") {
            guard text.hasSuffix("'"), text.count >= 2 else { throw ParseError(description: "Unclosed YAML quote") }
            let body = String(text.dropFirst().dropLast())
            guard !body.replacingOccurrences(of: "''", with: "").contains("'") else {
                throw ParseError(description: "Unescaped YAML quote")
            }
            return .string(body.replacingOccurrences(of: "''", with: "'"))
        }
        if text.hasPrefix("\"") {
            guard let decoded = try? JSONSerialization.jsonObject(
                with: Data(text.utf8), options: [.fragmentsAllowed]) as? String
            else { throw ParseError(description: "Unsupported double quoted YAML string") }
            return .string(decoded)
        }
        guard let first = text.first, !"&*!|>".contains(first), !text.hasSuffix("]"), !text.hasSuffix("}") else {
            throw ParseError(description: "Unsupported YAML scalar \(text)")
        }
        switch text {
        case "null": return .null
        case "true": return .bool(true)
        case "false": return .bool(false)
        default:
            if let number = Double(text), number.isFinite { return .number(number) }
            return .string(text)
        }
    }

    private static func parts(_ text: String) throws -> [String] {
        if text.trimmingCharacters(in: .whitespaces).isEmpty { return [] }
        var result: [String] = []
        var part = ""
        var stack: [Character] = []
        var quote: Character?
        var escaped = false
        for character in text {
            if let active = quote {
                if escaped {
                    escaped = false
                } else if character == "\\", active == "\"" {
                    escaped = true
                } else if character == active {
                    quote = nil
                }
            } else if character == "'" || character == "\"" {
                quote = character
            } else if character == "[" || character == "{" {
                stack.append(character)
            } else if character == "]" || character == "}" {
                guard stack.popLast() == (character == "]" ? "[" : "{") else {
                    throw ParseError(description: "Mismatched flow delimiter")
                }
            } else if character == ",", stack.isEmpty {
                guard !part.trimmingCharacters(in: .whitespaces).isEmpty else {
                    throw ParseError(description: "Empty flow entry")
                }
                result.append(part.trimmingCharacters(in: .whitespaces))
                part = ""
                continue
            }
            part.append(character)
        }
        guard quote == nil, stack.isEmpty, !part.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ParseError(description: "Unbalanced or empty flow entry")
        }
        result.append(part.trimmingCharacters(in: .whitespaces))
        return result
    }
}
