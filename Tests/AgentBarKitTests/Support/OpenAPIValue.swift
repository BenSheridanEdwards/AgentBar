import CoreFoundation
import Foundation

/// JSON-shaped values used by the deliberately small OpenAPI test reader.
indirect enum OpenAPIValue: Equatable, Sendable {
    case object([String: OpenAPIValue])
    case array([OpenAPIValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(json: Any) throws {
        switch json {
        case is NSNull: self = .null
        case let value as NSNumber:
            self = CFGetTypeID(value) == CFBooleanGetTypeID() ? .bool(value.boolValue) : .number(value.doubleValue)
        case let value as String: self = .string(value)
        case let value as [String: Any]: self = try .object(value.mapValues { try Self(json: $0) })
        case let value as [Any]: self = try .array(value.map { try Self(json: $0) })
        default: throw OpenAPISchemaIndex.ExtractionError(description: "Value is not JSON")
        }
    }

    var json: Any {
        switch self {
        case let .object(values): values.mapValues(\.json)
        case let .array(values): values.map(\.json)
        case let .string(value): value
        case let .number(value): value
        case let .bool(value): value
        case .null: NSNull()
        }
    }
}

struct OpenAPIExample: Sendable {
    let location: String
    let schema: OpenAPIValue
    let value: OpenAPIValue
}
