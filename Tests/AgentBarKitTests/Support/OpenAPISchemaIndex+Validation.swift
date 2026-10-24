import Foundation

extension OpenAPISchemaIndex {
    func definition(named name: String) throws -> OpenAPIValue {
        guard let field = self.schemas[name] else { throw ExtractionError(description: "Missing schema \(name)") }
        return try OpenAPIValue.parse(field)
    }

    func documentedResponse(method: String, path: String, status: Int) throws -> OpenAPIValue {
        let paths = try Self.fields(Self.requireBlock(self.paths, named: "paths"), indent: 2)
        guard let pathField = paths[path] else { throw ExtractionError(description: "Undocumented path \(path)") }
        let operations = try Self.fields(Self.requireBlock(pathField, named: path), indent: 4)
        guard let operation = operations[method.lowercased()] else {
            throw ExtractionError(description: "Undocumented operation \(method) \(path)")
        }
        let fields = try Self.fields(Self.requireBlock(operation, named: method), indent: 6)
        let responses = try Self.fields(Self.requireBlock(fields["responses"], named: "responses"), indent: 8)
        guard let response = responses[String(status)] else {
            throw ExtractionError(description: "Undocumented response \(method) \(path) \(status)")
        }
        return try self.resolveResponse(OpenAPIValue.parse(response))
    }

    func resolveResponse(_ value: OpenAPIValue, visited: Set<String> = []) throws -> OpenAPIValue {
        guard let fields = value.object else { throw ExtractionError(description: "Malformed response") }
        guard let reference = fields["$ref"] else { return value }
        guard let reference = reference.string, reference.hasPrefix("#/components/responses/"), fields.count == 1 else {
            throw ExtractionError(description: "Unsupported response reference")
        }
        let name = String(reference.dropFirst("#/components/responses/".count))
        guard !visited.contains(name) else { throw ExtractionError(description: "Cyclic response reference") }
        let definitions = try Self.fields(Self.requireBlock(self.responses, named: "responses"), indent: 4)
        guard let response = definitions[name] else { throw ExtractionError(description: "Missing response \(name)") }
        return try self.resolveResponse(OpenAPIValue.parse(response), visited: visited.union([name]))
    }

    func collectedExamples() throws -> [OpenAPIExample] {
        var result: [OpenAPIExample] = []
        for name in self.schemas.keys.sorted() {
            try Self.schemaExamples(self.definition(named: name), location: "schemas.\(name)", result: &result)
        }
        if let responses = self.responses {
            try Self.mediaExamples(OpenAPIValue.parse(responses), location: "responses", result: &result)
        }
        if let paths = self.paths {
            try Self.mediaExamples(OpenAPIValue.parse(paths), location: "paths", result: &result)
        }
        return result
    }

    private static func schemaExamples(
        _ schema: OpenAPIValue,
        location: String,
        result: inout [OpenAPIExample]) throws
    {
        guard let fields = schema.object else { throw ExtractionError(description: "Malformed schema at \(location)") }
        if let example = fields["example"] {
            result.append(OpenAPIExample(location: "\(location).example", schema: schema, value: example))
        }
        if let examples = fields["examples"] {
            guard let examples = examples.array else { throw ExtractionError(description: "Malformed schema examples") }
            for (offset, value) in examples.enumerated() {
                result.append(OpenAPIExample(location: "\(location).examples[\(offset)]", schema: schema, value: value))
            }
        }
        for (name, property) in fields["properties"]?.object ?? [:] {
            try self.schemaExamples(property, location: "\(location).\(name)", result: &result)
        }
        for keyword in ["items", "propertyNames", "additionalProperties"] {
            if let child = fields[keyword], child.object != nil {
                try self.schemaExamples(child, location: "\(location).\(keyword)", result: &result)
            }
        }
        for keyword in ["allOf", "anyOf", "oneOf"] {
            for (offset, child) in (fields[keyword]?.array ?? []).enumerated() {
                try self.schemaExamples(child, location: "\(location).\(keyword)[\(offset)]", result: &result)
            }
        }
    }

    private static func mediaExamples(_ value: OpenAPIValue, location: String, result: inout [OpenAPIExample]) throws {
        if let fields = value.object {
            if fields["schema"] == nil, fields["example"] != nil || fields["examples"] != nil {
                throw ExtractionError(description: "Examples without a schema at \(location)")
            }
            if let schema = fields["schema"] {
                if let example = fields["example"] {
                    result.append(OpenAPIExample(location: "\(location).example", schema: schema, value: example))
                }
                if let examples = fields["examples"] {
                    guard let examples = examples.object
                    else { throw ExtractionError(description: "Malformed media examples") }
                    for (name, example) in examples {
                        guard let value = example.object?["value"] else {
                            throw ExtractionError(description: "Unsupported media example \(location).\(name)")
                        }
                        result.append(OpenAPIExample(location: "\(location).\(name)", schema: schema, value: value))
                    }
                }
            }
            for (key, child) in fields where !["example", "examples", "schema"].contains(key) {
                try self.mediaExamples(child, location: "\(location).\(key)", result: &result)
            }
        } else if let array = value.array {
            for (offset, child) in array.enumerated() {
                try self.mediaExamples(child, location: "\(location)[\(offset)]", result: &result)
            }
        }
    }
}
