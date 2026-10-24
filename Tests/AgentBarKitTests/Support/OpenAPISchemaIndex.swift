import Foundation

/// Reads the checked-in OpenAPI subset for enum, object, scope, response and example contract tests, not general YAML.
/// Validation extensions support block mappings/sequences and nested flow maps; unsupported schemas throw.
/// Existing shape and enum checks remain strict so formatting changes cannot silently weaken assertions.
struct OpenAPISchemaIndex: Sendable {
    struct ObjectShape: Sendable {
        let properties: Set<String>
        let required: Set<String>
    }

    struct ExtractionError: Error, CustomStringConvertible, Sendable {
        let description: String
    }

    struct Line: Sendable {
        let number: Int
        let indent: Int
        let text: String
    }

    struct Field: Sendable {
        let value: String
        let children: [Line]
    }

    let schemas: [String: Field]
    let paths: Field?
    let responses: Field?

    init(yaml: String) throws {
        let lines = try yaml.components(separatedBy: .newlines).enumerated().compactMap { offset, raw -> Line? in
            let text = raw.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, !text.hasPrefix("#") else { return nil }
            guard !raw.contains("\t") else {
                throw ExtractionError(description: "Tabs are unsupported at line \(offset + 1)")
            }
            return Line(number: offset + 1, indent: raw.prefix(while: { $0 == " " }).count, text: text)
        }
        let root = try Self.fields(lines, indent: 0)
        self.paths = root["paths"]
        let components = try Self.requireBlock(root["components"], named: "components")
        let componentFields = try Self.fields(components, indent: 2)
        self.responses = componentFields["responses"]
        let schemas = try Self.requireBlock(componentFields["schemas"], named: "components.schemas")
        self.schemas = try Self.fields(schemas, indent: 4)
        guard !self.schemas.isEmpty, self.schemas.values.allSatisfy(\.value.isEmpty) else {
            throw ExtractionError(description: "Expected block schema definitions in components.schemas")
        }
    }

    static func load() throws -> Self {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent("docs/openapi/agentbar-v1.yaml")
        return try Self(yaml: String(contentsOf: url, encoding: .utf8))
    }

    func enumValues(schema: String, property: String? = nil) throws -> Set<String> {
        let fields = try Self.fields(self.schema(named: schema), indent: 6)
        let enumField: Field?
        if let property {
            let properties = try Self.requireBlock(fields["properties"], named: "\(schema).properties")
            let propertyFields = try Self.fields(properties, indent: 8)
            guard let field = propertyFields[property] else {
                throw ExtractionError(description: "Missing property \(schema).\(property)")
            }
            if field.value.isEmpty {
                enumField = try Self.fields(field.children, indent: 10)["enum"]
            } else {
                guard field.children.isEmpty else {
                    throw ExtractionError(description: "Unexpected children of inline property \(schema).\(property)")
                }
                enumField = try Self.inlineFields(field.value)["enum"]
            }
        } else {
            enumField = fields["enum"]
        }
        guard let enumField, enumField.children.isEmpty else {
            throw ExtractionError(description: "Missing or unsupported enum in \(schema).\(property ?? "enum")")
        }
        let values = try Self.scalarList(enumField.value)
        guard !values.isEmpty else { throw ExtractionError(description: "Empty enum in \(schema)") }
        return values
    }

    func objectShape(schema: String) throws -> ObjectShape {
        try self.objectShape(schema: schema, visited: [])
    }

    /// Keys combine an uppercase HTTP method and path, such as `GET /health`.
    func operationScopes() throws -> [String: Set<String>] {
        let paths = try Self.fields(Self.requireBlock(self.paths, named: "paths"), indent: 2)
        let methods: Set = ["get", "post", "put", "patch", "delete", "head", "options", "trace"]
        let metadata: Set = ["summary", "description", "parameters", "servers"]
        var result: [String: Set<String>] = [:]
        for (path, field) in paths {
            guard path.hasPrefix("/") else {
                throw ExtractionError(description: "Unsupported path: \(path)")
            }
            let operations = try Self.fields(Self.requireBlock(field, named: path), indent: 4)
            guard !Set(operations.keys).isDisjoint(with: methods),
                  Set(operations.keys).isSubset(of: methods.union(metadata))
            else {
                throw ExtractionError(description: "Missing or unsupported operations for \(path)")
            }
            for (method, operation) in operations where methods.contains(method) {
                let name = "\(method.uppercased()) \(path)"
                let fields = try Self.fields(Self.requireBlock(operation, named: name), indent: 6)
                let security = try Self.requireBlock(fields["security"], named: "\(name).security")
                var scopes: Set<String> = []
                for line in security {
                    guard line.indent == 8, line.text.hasPrefix("- bearerAuth: ") else {
                        throw ExtractionError(description: "Unsupported bearer security at line \(line.number)")
                    }
                    let value = String(line.text.dropFirst("- bearerAuth: ".count))
                    let requirement = try Self.scalarList(value, allowingScopeSeparator: true)
                    guard requirement.count == 1 else {
                        throw ExtractionError(description: "Expected single-scope bearer alternatives for \(name)")
                    }
                    scopes.formUnion(requirement)
                }
                result[name] = scopes
            }
        }
        return result
    }

    private func schema(named name: String) throws -> [Line] {
        try Self.requireBlock(self.schemas[name], named: "schema \(name)")
    }

    private func objectShape(schema: String, visited: Set<String>) throws -> ObjectShape {
        guard !visited.contains(schema) else {
            throw ExtractionError(description: "Cyclic allOf reference to \(schema)")
        }
        return try self.shape(
            lines: self.schema(named: schema),
            indent: 6,
            visited: visited.union([schema]))
    }

    private func shape(lines: [Line], indent: Int, visited: Set<String>) throws -> ObjectShape {
        let fields = try Self.fields(lines, indent: indent)
        guard fields["oneOf"] == nil, fields["anyOf"] == nil else {
            throw ExtractionError(description: "Object unions other than allOf are unsupported")
        }
        var properties: Set<String> = []
        var required: Set<String> = []
        var foundShape = false
        if let field = fields["properties"] {
            let children = try Self.requireBlock(field, named: "properties")
            try properties.formUnion(Self.fields(children, indent: indent + 2).keys)
            foundShape = true
        }
        if let field = fields["required"] {
            guard field.children.isEmpty else {
                throw ExtractionError(description: "Expected an inline required list")
            }
            try required.formUnion(Self.scalarList(field.value))
        }
        if let field = fields["$ref"] {
            let reference = Self.unquote(field.value)
            let prefix = "#/components/schemas/"
            guard reference.hasPrefix(prefix), field.children.isEmpty else {
                throw ExtractionError(description: "Unsupported object reference \(reference)")
            }
            let inherited = try self.objectShape(schema: String(reference.dropFirst(prefix.count)), visited: visited)
            properties.formUnion(inherited.properties)
            required.formUnion(inherited.required)
            foundShape = true
        }
        if let field = fields["allOf"] {
            let children = try Self.requireBlock(field, named: "allOf")
            for branch in try Self.allOfBranches(children, indent: indent + 2) {
                let inherited = try self.shape(lines: branch, indent: indent + 4, visited: visited)
                properties.formUnion(inherited.properties)
                required.formUnion(inherited.required)
            }
            foundShape = true
        }
        guard foundShape, !properties.isEmpty, required.isSubset(of: properties) else {
            throw ExtractionError(description: "Missing properties or required keys outside properties")
        }
        return ObjectShape(properties: properties, required: required)
    }

    static func requireBlock(_ field: Field?, named name: String) throws -> [Line] {
        guard let field, field.value.isEmpty, !field.children.isEmpty else {
            throw ExtractionError(description: "Missing or unsupported block: \(name)")
        }
        return field.children
    }

    static func fields(_ lines: [Line], indent: Int) throws -> [String: Field] {
        var result: [String: Field] = [:]
        var offset = 0
        while offset < lines.count {
            let line = lines[offset]
            guard line.indent == indent else {
                throw ExtractionError(description: "Unexpected indentation at line \(line.number)")
            }
            let (name, value) = try Self.keyValue(line.text)
            guard result[name] == nil else {
                throw ExtractionError(description: "Duplicate key \(name) at line \(line.number)")
            }
            let start = offset + 1
            offset = start
            while offset < lines.count, lines[offset].indent > indent {
                offset += 1
            }
            result[name] = Field(value: value, children: Array(lines[start..<offset]))
        }
        return result
    }

    static func allOfBranches(_ lines: [Line], indent: Int) throws -> [[Line]] {
        var branches: [[Line]] = []
        for line in lines {
            if line.indent == indent, line.text.hasPrefix("- ") {
                branches.append([Line(
                    number: line.number,
                    indent: indent + 2,
                    text: String(line.text.dropFirst(2)))])
            } else {
                guard line.indent >= indent + 2, !branches.isEmpty else {
                    throw ExtractionError(description: "Unsupported allOf entry at line \(line.number)")
                }
                branches[branches.count - 1].append(line)
            }
        }
        return branches
    }

    static func keyValue(_ text: String) throws -> (String, String) {
        guard let colon = text.firstIndex(of: ":") else {
            throw ExtractionError(description: "Expected a mapping entry: \(text)")
        }
        let name = Self.unquote(String(text[..<colon]))
        let permittedCharacters = "/{}._$-"
        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || permittedCharacters.contains($0) }) else {
            throw ExtractionError(description: "Unsupported mapping key: \(name)")
        }
        return (name, text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces))
    }

    private static func scalarList(_ value: String, allowingScopeSeparator: Bool = false) throws -> Set<String> {
        guard value.hasPrefix("["), value.hasSuffix("]") else {
            throw ExtractionError(description: "Expected an inline scalar list: \(value)")
        }
        let contents = value.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
        if contents.isEmpty { return [] }
        let values = contents.split(separator: ",", omittingEmptySubsequences: false).map {
            Self.unquote($0.trimmingCharacters(in: .whitespaces))
        }
        let permittedCharacters = allowingScopeSeparator ? "_:-" : "_-"
        guard values.allSatisfy({
            !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || permittedCharacters.contains($0) }
        }),
            Set(values).count == values.count
        else {
            throw ExtractionError(description: "Unsupported or duplicate list values: \(value)")
        }
        return Set(values)
    }

    static func unquote(_ value: String) -> String {
        if let first = value.first, first == "'" || first == "\"", value.last == first, value.count >= 2 {
            return String(value.dropFirst().dropLast())
        }
        return value
    }

    static func inlineFields(_ value: String) throws -> [String: Field] {
        guard value.hasPrefix("{"), value.hasSuffix("}") else {
            throw ExtractionError(description: "Expected an inline property schema: \(value)")
        }
        var parts: [String] = []
        var part = ""
        var depth = 0
        var quote: Character?
        var escaped = false
        for character in value.dropFirst().dropLast() {
            if let activeQuote = quote {
                if escaped {
                    escaped = false
                } else if character == "\\", activeQuote == "\"" {
                    escaped = true
                } else if character == activeQuote {
                    quote = nil
                }
            } else if character == "'" || character == "\"" {
                quote = character
            } else if character == "[" || character == "{" {
                depth += 1
            } else if character == "]" || character == "}" {
                depth -= 1
            } else if character == ",", depth == 0 {
                parts.append(part)
                part = ""
                continue
            }
            guard depth >= 0 else { throw ExtractionError(description: "Unbalanced inline property schema") }
            part.append(character)
        }
        guard depth == 0, quote == nil else { throw ExtractionError(description: "Unbalanced inline property schema") }
        parts.append(part)
        var fields: [String: Field] = [:]
        for part in parts {
            let (name, value) = try Self.keyValue(part.trimmingCharacters(in: .whitespaces))
            guard fields[name] == nil else { throw ExtractionError(description: "Duplicate inline key \(name)") }
            fields[name] = Field(value: value, children: [])
        }
        return fields
    }
}
