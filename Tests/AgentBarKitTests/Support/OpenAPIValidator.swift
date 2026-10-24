import Foundation

struct OpenAPIValidator {
    struct Violation: Equatable, CustomStringConvertible {
        let path: String
        let message: String
        var description: String {
            "\(self.path): \(self.message)"
        }
    }

    let index: OpenAPISchemaIndex

    func validate(json: Any, schema: String) throws -> [Violation] {
        try self.validate(json: json, schema: self.index.definition(named: schema))
    }

    func validate(json: Any, schema: OpenAPIValue) throws -> [Violation] {
        try OpenAPIResolvedSchema(schema, index: self.index).violations(OpenAPIValue(json: json))
    }
}

extension OpenAPISchemaIndex {
    /// A nil schema means a documented response without content. Missing operations/statuses throw.
    func responseSchema(method: String, path: String, status: Int) throws -> OpenAPIValue? {
        let response = try self.documentedResponse(method: method, path: path, status: status)
        guard let content = response.object?["content"] else { return nil }
        guard let schema = content.object?["application/json"]?.object?["schema"] else {
            throw ExtractionError(description: "Response does not declare an application/json schema")
        }
        _ = try OpenAPIResolvedSchema(schema, index: self)
        return schema
    }

    func examples() throws -> [OpenAPIExample] {
        try self.collectedExamples()
    }
}
