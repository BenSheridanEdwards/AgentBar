import Foundation

/// Hash the already-redacted UTF-8 body using the host's SHA-256 implementation.
enum APIETag {
    static func apply(to response: APIResponse, request: APIRequest, hasher: any APITokenHashing) -> APIResponse {
        guard request.method == "GET", response.status == 200 else { return response }
        guard let text = String(bytes: response.body, encoding: .utf8) else { return response }
        let digest = hasher.digest(of: text)
        let hex = digest.bytes.prefix(16).map { String(format: "%02x", $0) }.joined()
        let tag = "\"\(hex)\""
        var response = response
        response.headers.append(("ETag", tag))
        if request.ifNoneMatch == tag {
            response.status = 304
            response.body = Data()
        }
        return response
    }
}
