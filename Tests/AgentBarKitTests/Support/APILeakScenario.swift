import Foundation
@testable import AgentBarKit

enum APILeakScenario: CaseIterable, Sendable {
    case unknownField, unknownAgent, unknownPath, wrongMethod, cursor, oversize, media, origin
    case conflict, refusal, switchUnavailable, usageUnavailable, notModified

    var refusal: SwitchRefusalCode? {
        switch self {
        case .conflict: .lockBusy
        case .refusal: .unknownTarget
        case .switchUnavailable: .adapterFailed
        default: nil
        }
    }

    var status: Int {
        switch self {
        case .unknownField: 400
        case .unknownAgent, .unknownPath: 404
        case .wrongMethod: 405
        case .cursor: 410
        case .oversize: 413
        case .media: 415
        case .origin: 403
        case .conflict: 409
        case .refusal: 422
        case .switchUnavailable, .usageUnavailable: 503
        case .notModified: 304
        }
    }

    private var path: String {
        switch self {
        case .unknownField, .oversize, .media, .origin: "/api/v1/agents/register"
        case .unknownAgent: "/api/v1/agents/heartbeat"
        case .unknownPath: "/api/v1/" + APILeakMarkers.email
        case .wrongMethod, .usageUnavailable: "/api/v1/usage"
        case .cursor, .notModified: "/api/v1/agents"
        case .conflict, .refusal, .switchUnavailable: "/api/v1/accounts/switch"
        }
    }

    private var scope: APIScope {
        switch self {
        case .unknownField, .unknownAgent, .oversize, .media, .origin: .agentsWrite
        case .conflict, .refusal, .switchUnavailable: .accountsSwitch
        default: .read
        }
    }

    func expectedStatus(credential: APIContractCredential) -> Int {
        if self == .unknownPath || self == .wrongMethod { return self.status }
        guard credential.authenticated else { return 401 }
        guard credential.scopes.contains(self.scope) else { return 403 }
        return self.status
    }

    func request(credential: APIContractCredential) throws -> APIRequest {
        let post = self.scope != .read
        var request = APIRequest(
            method: post ? "POST" : "GET",
            path: self.path,
            authorization: credential.authorization,
            contentType: "application/json",
            host: "127.0.0.1:8765",
            remoteKey: "127.0.0.1")
        switch self {
        case .unknownField:
            request.body = try JSONSerialization.data(withJSONObject: [APILeakMarkers.detail: true])
        case .unknownAgent:
            request.body = try AgentBarJSON.encoder().encode(HeartbeatRequest(agentId: APILeakMarkers.token))
        case .wrongMethod:
            request.method = "DELETE"
        case .cursor:
            request.query = [("since", APILeakMarkers.detail)]
        case .oversize:
            request.body = Data(APILeakMarkers.detail.utf8) + Data(repeating: 32, count: 65537)
        case .media:
            request.contentType = APILeakMarkers.email
        case .origin:
            request.origin = "http://" + APILeakMarkers.token + ".test"
        case .conflict, .refusal, .switchUnavailable:
            request.body = try AgentBarJSON.encoder().encode(SwitchRequest(
                agentId: ServiceFixture.id.rawValue,
                target: "codex-2",
                scope: .agent,
                apply: true,
                reason: APILeakMarkers.detail))
        case .unknownPath, .usageUnavailable, .notModified: break
        }
        return request
    }
}
