import Foundation

public enum AgentBarServiceError: Error, Equatable, Sendable {
    case invalidRequest(field: String, code: String)
    case payloadTooLarge
    case unknownAgent(AgentID)
    case registryFull(max: Int)
    case registryBusy
    case registryUnavailable
    case usageUnavailable(detail: String)

    public var httpStatus: Int {
        switch self {
        case .invalidRequest: 400
        case .payloadTooLarge: 413
        case .unknownAgent: 404
        case .registryFull, .registryBusy: 409
        case .registryUnavailable, .usageUnavailable: 503
        }
    }

    /// Whether an HTTP adapter should suggest a short retry after temporary contention.
    public var retryable: Bool {
        self == .registryBusy
    }

    public var dto: ErrorDTO {
        switch self {
        case let .invalidRequest(field, code):
            ErrorDTO(error: "invalid-request", detail: "\(field): \(code)")
        case .payloadTooLarge:
            ErrorDTO(error: "payload-too-large", detail: "Request body exceeds the size limit")
        case let .unknownAgent(id):
            ErrorDTO(error: "unknown-agent", detail: "Unknown agent: \(id.rawValue)")
        case let .registryFull(max):
            ErrorDTO(error: "registry-full", detail: "Agent registry is full (maximum \(max))")
        case .registryBusy:
            ErrorDTO(error: "registry-busy", detail: "Agent registry is busy; retry shortly")
        case .registryUnavailable:
            ErrorDTO(error: "registry-unavailable", detail: "Agent registry is unavailable")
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
        case .recordTooLarge: self = .invalidRequest(field: "agent", code: "too-large")
        case .busy: self = .registryBusy
        case .unavailable: self = .registryUnavailable
        }
    }
}
