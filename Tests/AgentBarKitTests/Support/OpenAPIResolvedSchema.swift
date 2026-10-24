import Foundation

/// Compiles the supported JSON Schema vocabulary before checking any value, including absent optional fields.
struct OpenAPIResolvedSchema {
    typealias ParseError = OpenAPISchemaIndex.ExtractionError

    indirect enum AdditionalProperties {
        case allowed
        case forbidden
        case schema(OpenAPIResolvedSchema)
    }

    var types: Set<String> = []
    var allowedValues: [OpenAPIValue]?
    var constant: OpenAPIValue?
    var properties: [String: Self]?
    var required: Set<String> = []
    var additional: AdditionalProperties?
    var propertyNames: [Self] = []
    var items: [Self] = []
    var allOf: [Self] = []
    var anyOf: [Self] = []
    var oneOf: [Self] = []
    var pattern: NSRegularExpression?
    var minLength: Double?
    var maxLength: Double?
    var minimum: Double?
    var maximum: Double?

    var declaredKeys: Set<String> {
        self.allOf.reduce(Set(self.properties?.keys.map(\.self) ?? [])) { $0.union($1.declaredKeys) }
    }

    init(_ value: OpenAPIValue, index: OpenAPISchemaIndex, visited: Set<String> = []) throws {
        guard let fields = value.object else { throw ParseError(description: "Expected a schema mapping") }
        let supported: Set = [
            "$ref", "type", "enum", "const", "properties", "required", "additionalProperties", "propertyNames", "items",
            "allOf", "anyOf", "oneOf", "pattern", "minLength", "maxLength", "minimum", "maximum",
            "description", "title", "default", "example", "examples", "readOnly", "deprecated", "format",
        ]
        guard Set(fields.keys).isSubset(of: supported) else {
            throw ParseError(
                description: "Unsupported schema keywords: \(Set(fields.keys).subtracting(supported).sorted())")
        }
        if let reference = fields["$ref"] {
            guard let reference = reference.string, reference.hasPrefix("#/components/schemas/") else {
                throw ParseError(description: "Unsupported schema reference")
            }
            let name = String(reference.dropFirst("#/components/schemas/".count))
            guard !visited.contains(name) else { throw ParseError(description: "Cyclic schema reference \(name)") }
            self.allOf = try [Self(index.definition(named: name), index: index, visited: visited.union([name]))]
        }
        try self.compileValues(fields)
        try self.compileMembers(fields, index: index, visited: visited)
        for keyword in ["allOf", "anyOf", "oneOf"] {
            guard let value = fields[keyword] else { continue }
            guard let branches = value.array, !branches.isEmpty else {
                throw ParseError(description: "Expected nonempty \(keyword) array")
            }
            let compiled = try branches.map { try Self($0, index: index, visited: visited) }
            switch keyword {
            case "allOf": self.allOf += compiled
            case "anyOf": self.anyOf = compiled
            default: self.oneOf = compiled
            }
        }
        guard self.required.isSubset(of: self.declaredKeys) else {
            throw ParseError(description: "Required keys outside declared properties")
        }
    }

    private mutating func compileValues(_ fields: [String: OpenAPIValue]) throws {
        if let type = fields["type"] {
            self.types = try Self.strings(type.string == nil ? type : .array([type]))
            guard !self.types.isEmpty,
                  self.types.isSubset(of: ["object", "array", "string", "number", "integer", "boolean", "null"])
            else { throw ParseError(description: "Unsupported schema type") }
        }
        if let values = fields["enum"] {
            guard let array = values.array, !array.isEmpty,
                  array.indices.allSatisfy({ !array.prefix($0).contains(array[$0]) })
            else { throw ParseError(description: "Malformed enum") }
            self.allowedValues = array
        }
        self.constant = fields["const"]
        if let pattern = fields["pattern"] {
            guard let pattern = pattern.string, let regex = try? NSRegularExpression(pattern: pattern) else {
                throw ParseError(description: "Invalid schema pattern")
            }
            self.pattern = regex
        }
        self.minLength = try Self.bound(fields["minLength"], length: true)
        self.maxLength = try Self.bound(fields["maxLength"], length: true)
        self.minimum = try Self.bound(fields["minimum"])
        self.maximum = try Self.bound(fields["maximum"])
        if let format = fields["format"], format.string != "date-time" {
            throw ParseError(description: "Unsupported schema format")
        }
    }

    private mutating func compileMembers(
        _ fields: [String: OpenAPIValue],
        index: OpenAPISchemaIndex,
        visited: Set<String>) throws
    {
        if let properties = fields["properties"] {
            guard let properties = properties.object else { throw ParseError(description: "Malformed properties") }
            self.properties = try properties.mapValues { try Self($0, index: index, visited: visited) }
        }
        if let required = fields["required"] { self.required = try Self.strings(required) }
        if let additional = fields["additionalProperties"] {
            switch additional {
            case .bool(true): self.additional = .allowed
            case .bool(false): self.additional = .forbidden
            default: self.additional = try .schema(Self(additional, index: index, visited: visited))
            }
        }
        if let names = fields["propertyNames"] { self.propertyNames = try [Self(names, index: index, visited: visited)]
        }
        if let items = fields["items"] { self.items = try [Self(items, index: index, visited: visited)] }
    }

    private static func strings(_ value: OpenAPIValue) throws -> Set<String> {
        guard let array = value.array, array.allSatisfy({ $0.string != nil }) else {
            throw ParseError(description: "Expected string array")
        }
        let values = array.compactMap(\.string)
        guard Set(values).count == values.count else { throw ParseError(description: "Duplicate string array entries") }
        return Set(values)
    }

    private static func bound(_ value: OpenAPIValue?, length: Bool = false) throws -> Double? {
        guard let value else { return nil }
        guard let number = value.number, !length || (number >= 0 && number.rounded() == number) else {
            throw ParseError(description: "Malformed schema bound")
        }
        return number
    }
}
