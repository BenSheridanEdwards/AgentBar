import Foundation

public enum AgentBarServiceError: Error, Equatable, Sendable {
    case invalidRequest(field: String, code: String)
    case unknownAgent(AgentID)
    case registryFull(max: Int)
    case usageUnavailable(detail: String)

    public var dto: ErrorDTO {
        switch self {
        case let .invalidRequest(field, code):
            ErrorDTO(error: "invalid-request", detail: "\(field): \(code)")
        case let .unknownAgent(id):
            ErrorDTO(error: "unknown-agent", detail: "Unknown agent: \(id.rawValue)")
        case let .registryFull(max):
            ErrorDTO(error: "registry-full", detail: "Agent registry is full (maximum \(max))")
        case let .usageUnavailable(detail):
            ErrorDTO(error: "usage-unavailable", detail: detail)
        }
    }

    init(_ issue: RegistrationIssue) {
        switch issue {
        case let .invalid(field, code): self = .invalidRequest(field: field, code: code)
        }
    }

    init(_ error: RegistryError) {
        switch error {
        case let .unknownAgent(id): self = .unknownAgent(id)
        case let .registryFull(max): self = .registryFull(max: max)
        }
    }
}
