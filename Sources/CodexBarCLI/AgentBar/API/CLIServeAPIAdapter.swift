import AgentBarKit
import Foundation

extension CLILocalHTTPRequest {
    var apiRequest: APIRequest {
        APIRequest(
            method: self.method,
            path: self.path,
            query: self.queryPairs,
            authorization: self.authorization,
            contentType: self.contentType,
            origin: self.origin,
            host: self.host,
            ifNoneMatch: self.ifNoneMatch,
            body: self.body,
            remoteKey: self.remoteAddress ?? "unknown")
    }
}

extension CLILocalHTTPResponse {
    init(api response: APIResponse) {
        self.init(
            status: CLIHTTPStatus(apiStatus: response.status),
            body: response.body,
            contentType: response.contentType,
            extraHeaders: response.headers)
    }
}

extension CLIHTTPStatus {
    fileprivate init(apiStatus: Int) {
        self = switch apiStatus {
        case 200: .ok
        case 304: .notModified
        case 400: .badRequest
        case 401: .unauthorized
        case 403: .forbidden
        case 404: .notFound
        case 405: .methodNotAllowed
        case 409: .conflict
        case 410: .gone
        case 411: .lengthRequired
        case 413: .payloadTooLarge
        case 415: .unsupportedMediaType
        case 422: .unprocessableEntity
        case 429: .tooManyRequests
        case 501: .notImplemented
        case 503: .serviceUnavailable
        case 504: .gatewayTimeout
        default: .internalServerError
        }
    }
}
