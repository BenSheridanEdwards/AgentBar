import AgentBarKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

private let requestReadTimeoutMilliseconds: Int32 = 5000
/// Ceiling on how long one client may take to deliver a complete request (head and body).
///
/// `requestReadTimeoutMilliseconds` only bounds a single `recv`, so a client that
/// sends one byte just inside that window can hold its connection and its socket
/// worker indefinitely. Both the Host allowlist
/// and the bearer-token check run only after the head has been read, so without an
/// overall bound a few such clients exhaust `maximumConnections` pre-auth.
private let requestTotalReadTimeoutMilliseconds: Int64 = 10000

/// Host header values a `CLILocalHTTPServer` accepts. Loopback names are always allowed;
/// non-loopback bind hosts extend the set instead of replacing the loopback check.
enum CLILocalHTTPAllowedHosts: Equatable, Sendable {
    /// Only loopback names (`127.0.0.1`, `localhost`, `[::1]`).
    case loopbackOnly
    /// Loopback names plus the given lowercased host names (without port).
    case loopbackAnd(Set<String>)
    /// Any syntactically valid host, for wildcard binds such as `0.0.0.0`.
    case any
}

struct CLILocalHTTPRequest: Sendable {
    let method: String
    let target: String
    let host: String
    let path: String
    let queryItems: [String: String]
    let authorization: String?
    let remoteAddress: String?
    let queryPairs: [(String, String?)]
    let contentType: String?
    let contentLength: Int?
    let origin: String?
    let ifNoneMatch: String?
    let expectContinue: Bool
    fileprivate(set) var body: Data

    init(
        method: String,
        target: String,
        host: String,
        path: String,
        queryItems: [String: String],
        authorization: String?,
        remoteAddress: String? = nil,
        queryPairs: [(String, String?)]? = nil,
        contentType: String? = nil,
        contentLength: Int? = nil,
        origin: String? = nil,
        ifNoneMatch: String? = nil,
        expectContinue: Bool = false,
        body: Data = Data())
    {
        self.method = method
        self.target = target
        self.host = host
        self.path = path
        self.queryItems = queryItems
        self.authorization = authorization
        self.remoteAddress = remoteAddress
        self.queryPairs = queryPairs ?? queryItems.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        self.contentType = contentType
        self.contentLength = contentLength
        self.origin = origin
        self.ifNoneMatch = ifNoneMatch
        self.expectContinue = expectContinue
        self.body = body
    }

    static func parse(
        _ data: Data,
        allowedHosts: CLILocalHTTPAllowedHosts = .loopbackOnly,
        remoteAddress: String? = nil)
        -> Result<CLILocalHTTPRequest, CLILocalHTTPRequestParseError>
    {
        var parser = CLILocalHTTPParser(allowedHosts: allowedHosts, remoteAddress: remoteAddress)
        switch parser.append(data) {
        case let .success(request):
            return request.map { .success($0) } ?? parser.finish()
        case let .failure(error):
            return .failure(error)
        }
    }

    fileprivate static func parseHead(
        _ data: Data,
        allowedHosts: CLILocalHTTPAllowedHosts,
        remoteAddress: String?) throws(CLILocalHTTPRequestParseError) -> CLILocalHTTPRequest
    {
        guard let raw = String(data: data, encoding: .utf8),
              let firstLine = raw.components(separatedBy: "\r\n").first
        else { throw .invalidRequest }
        let parts = firstLine.split(separator: " ")
        guard parts.count == 3, ["HTTP/1.0", "HTTP/1.1"].contains(parts[2]) else { throw .invalidRequest }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        guard target.hasPrefix("/"), let components = URLComponents(string: "http://localhost\(target)") else {
            throw .invalidRequest
        }
        let headers = try Self.parseHeaders(raw).get()
        let hosts = headers.filter { $0.0 == "host" }.map(\.1)
        guard let host = hosts.first else { throw .missingHost }
        guard hosts.count == 1 else { throw .duplicateHost }
        guard Self.isAllowedHost(host, allowedHosts: allowedHosts) else { throw .disallowedHost }
        let authorizations = headers.filter { $0.0 == "authorization" }.map(\.1)
        guard authorizations.count <= 1 else { throw .duplicateAuthorization }
        let contentLength = try Self.parseContentLength(headers, method: method)
        let singles = ["content-type", "origin", "if-none-match", "expect"]
        for name in singles where headers.filter({ $0.0 == name }).count > 1 {
            throw .invalidRequest
        }
        let queryPairs = (components.queryItems ?? []).map { ($0.name, $0.value) }
        var queryItems: [String: String] = [:]
        for (name, value) in queryPairs {
            if let value { queryItems[name] = value }
        }
        return CLILocalHTTPRequest(
            method: method,
            target: target,
            host: host,
            path: components.path,
            queryItems: queryItems,
            authorization: authorizations.first,
            remoteAddress: remoteAddress,
            queryPairs: queryPairs,
            contentType: headers.first { $0.0 == "content-type" }?.1,
            contentLength: contentLength,
            origin: headers.first { $0.0 == "origin" }?.1,
            ifNoneMatch: headers.first { $0.0 == "if-none-match" }?.1,
            expectContinue: headers.first { $0.0 == "expect" }?.1.lowercased() == "100-continue")
    }

    private static func parseContentLength(
        _ headers: [(String, String)], method: String) throws(CLILocalHTTPRequestParseError) -> Int?
    {
        guard !headers.contains(where: { $0.0 == "transfer-encoding" }) else { throw .unsupportedTransferEncoding }
        let lengths = headers.filter { $0.0 == "content-length" }.map(\.1)
        guard lengths.count <= 1 else { throw .invalidRequest }
        guard let raw = lengths.first else {
            if method == "POST" { throw .lengthRequired }
            return nil
        }
        guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }) else { throw .invalidRequest }
        var length = 0
        for byte in raw.utf8 {
            length = length * 10 + Int(byte - 48)
            guard length <= CLILocalHTTPParser.maximumBodyBytes else { throw .payloadTooLarge }
        }
        guard method != "GET" || length == 0 else { throw .invalidRequest }
        return length
    }

    private static func parseHeaders(_ raw: String) -> Result<[(String, String)], CLILocalHTTPRequestParseError> {
        let lines = raw.components(separatedBy: "\r\n")
        var headers: [(String, String)] = []

        for line in lines.dropFirst() {
            if line.isEmpty {
                break
            }
            guard let separator = line.firstIndex(of: ":") else {
                return .failure(.invalidRequest)
            }
            let name = String(line[..<separator])
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            let tokenCharacters = "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
            guard !name.isEmpty, name.allSatisfy({ tokenCharacters.contains($0) }),
                  value.utf8.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) })
            else { return .failure(.invalidRequest) }
            headers.append((name.lowercased(), value))
        }

        return .success(headers)
    }

    private static func isAllowedHost(_ host: String, allowedHosts: CLILocalHTTPAllowedHosts) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(",") else { return false }

        let hostWithoutPort: String
        if trimmed.hasPrefix("[") {
            guard let closingBracket = trimmed.firstIndex(of: "]") else { return false }
            hostWithoutPort = String(trimmed[...closingBracket])
            let remainder = trimmed[trimmed.index(after: closingBracket)...]
            guard remainder.isEmpty || Self.isValidPortSuffix(String(remainder)) else { return false }
        } else {
            let segments = trimmed.split(separator: ":", omittingEmptySubsequences: false)
            switch segments.count {
            case 1:
                hostWithoutPort = String(segments[0])
            case 2:
                guard Self.isValidPort(String(segments[1])) else { return false }
                hostWithoutPort = String(segments[0])
            default:
                return false
            }
        }

        switch hostWithoutPort.lowercased() {
        case "127.0.0.1", "localhost", "localhost.", "[::1]":
            return true
        default:
            switch allowedHosts {
            case .loopbackOnly:
                return false
            case let .loopbackAnd(hosts):
                return hosts.contains(hostWithoutPort.lowercased())
            case .any:
                return true
            }
        }
    }

    private static func isValidPortSuffix(_ raw: String) -> Bool {
        guard raw.hasPrefix(":") else { return false }
        return self.isValidPort(String(raw.dropFirst()))
    }

    private static func isValidPort(_ raw: String) -> Bool {
        guard let port = Int(raw), port > 0, port <= Int(UInt16.max) else { return false }
        return true
    }
}

/// Incremental, bounded framing shared by the socket reader and in-process clients.
/// The head alone determines rejection and whether an interim response is permitted.
struct CLILocalHTTPParser {
    static let maximumHeadBytes = 16384
    static let maximumBodyBytes = 65536
    private let allowedHosts: CLILocalHTTPAllowedHosts
    private let remoteAddress: String?
    private var headData = Data()
    private var request: CLILocalHTTPRequest?
    private var failure: CLILocalHTTPRequestParseError?
    private var continuePending = false

    init(allowedHosts: CLILocalHTTPAllowedHosts = .loopbackOnly, remoteAddress: String? = nil) {
        self.allowedHosts = allowedHosts
        self.remoteAddress = remoteAddress
    }

    /// Once the head is accepted, never ask the socket for more than the remaining body.
    var remainingBytes: Int {
        if let request { return (request.contentLength ?? 0) - request.body.count }
        return Self.maximumHeadBytes - self.headData.count
    }

    mutating func append(_ chunk: Data) -> Result<CLILocalHTTPRequest?, CLILocalHTTPRequestParseError> {
        if let failure { return .failure(failure) }
        do {
            return try .success(self.consume(chunk))
        } catch {
            self.failure = error
            self.continuePending = false
            return .failure(error)
        }
    }

    private mutating func consume(_ chunk: Data) throws(CLILocalHTTPRequestParseError) -> CLILocalHTTPRequest? {
        if self.request == nil {
            let prefix = chunk.prefix(self.remainingBytes)
            self.headData.append(prefix)
            guard let separator = self.headData.range(of: Data("\r\n\r\n".utf8)) else {
                guard self.headData.count < Self.maximumHeadBytes else { throw .invalidRequest }
                return nil
            }
            var parsed = try CLILocalHTTPRequest.parseHead(
                self.headData[..<separator.upperBound],
                allowedHosts: self.allowedHosts,
                remoteAddress: self.remoteAddress)
            parsed.body.append(self.headData[separator.upperBound...].prefix(parsed.contentLength ?? 0))
            self.request = parsed
            self.headData = Data()
            self.continuePending = parsed.expectContinue && parsed.contentLength != nil
            let remaining = self.remainingBytes
            self.request?.body.append(chunk.dropFirst(prefix.count).prefix(remaining))
        } else {
            let remaining = self.remainingBytes
            self.request?.body.append(chunk.prefix(remaining))
        }
        return self.remainingBytes == 0 ? self.request : nil
    }

    func finish() -> Result<CLILocalHTTPRequest, CLILocalHTTPRequestParseError> {
        if let failure { return .failure(failure) }
        guard let request, self.remainingBytes == 0 else { return .failure(.invalidRequest) }
        return .success(request)
    }

    mutating func takeContinueResponse() -> Data? {
        guard self.continuePending else { return nil }
        self.continuePending = false
        return Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)
    }
}

enum CLILocalHTTPRequestParseError: Error, Equatable {
    case invalidRequest
    case missingHost
    case duplicateHost
    case disallowedHost
    case duplicateAuthorization

    case unsupportedTransferEncoding
    case lengthRequired
    case payloadTooLarge

    var response: CLILocalHTTPResponse {
        let status: CLIHTTPStatus
        let code: String
        switch self {
        case .disallowedHost:
            status = .forbidden
            code = "forbidden-host"
        case .unsupportedTransferEncoding:
            status = .badRequest
            code = "unsupported-transfer-encoding"
        case .lengthRequired:
            status = .lengthRequired
            code = "length-required"
        case .payloadTooLarge:
            status = .payloadTooLarge
            code = "payload-too-large"
        default:
            status = .badRequest
            code = "invalid-request"
        }
        let body = (try? AgentBarJSON.encodeRedacted(ErrorDTO(error: code))) ??
            Data(#"{"error":"internal-error","schemaVersion":1}"#.utf8)
        return CodexBarCLI.addingSecurityHeaders(CLILocalHTTPResponse(status: status, body: body))
    }
}

enum CLIHTTPStatus: Sendable {
    case ok
    case notModified
    case conflict
    case gone
    case lengthRequired
    case payloadTooLarge
    case unsupportedMediaType
    case unprocessableEntity
    case notImplemented
    case serviceUnavailable
    case badRequest
    case unauthorized
    case forbidden
    case notFound
    case methodNotAllowed
    case tooManyRequests
    case internalServerError
    case gatewayTimeout
    var code: Int {
        switch self {
        case .notModified: 304
        case .conflict: 409
        case .gone: 410
        case .lengthRequired: 411
        case .payloadTooLarge: 413
        case .unsupportedMediaType: 415
        case .unprocessableEntity: 422
        case .notImplemented: 501
        case .serviceUnavailable: 503
        case .ok: 200
        case .badRequest: 400
        case .unauthorized: 401
        case .forbidden: 403
        case .notFound: 404
        case .methodNotAllowed: 405
        case .tooManyRequests: 429
        case .internalServerError: 500
        case .gatewayTimeout: 504
        }
    }

    var reason: String {
        switch self {
        case .notModified: "Not Modified"
        case .conflict: "Conflict"
        case .gone: "Gone"
        case .lengthRequired: "Length Required"
        case .payloadTooLarge: "Payload Too Large"
        case .unsupportedMediaType: "Unsupported Media Type"
        case .unprocessableEntity: "Unprocessable Entity"
        case .notImplemented: "Not Implemented"
        case .serviceUnavailable: "Service Unavailable"
        case .ok: "OK"
        case .badRequest: "Bad Request"
        case .unauthorized: "Unauthorized"
        case .forbidden: "Forbidden"
        case .notFound: "Not Found"
        case .methodNotAllowed: "Method Not Allowed"
        case .tooManyRequests: "Too Many Requests"
        case .internalServerError: "Internal Server Error"
        case .gatewayTimeout: "Gateway Timeout"
        }
    }
}

struct CLILocalHTTPResponse: Sendable {
    let status: CLIHTTPStatus
    let body: Data
    let contentType: String
    let extraHeaders: [(String, String)]
    let usageCacheKeys: [String?]?

    init(
        status: CLIHTTPStatus,
        body: Data,
        contentType: String = "application/json; charset=utf-8",
        extraHeaders: [(String, String)] = [],
        usageCacheKeys: [String?]? = nil)
    {
        self.status = status
        self.body = body
        self.contentType = contentType
        self.extraHeaders = extraHeaders
        self.usageCacheKeys = usageCacheKeys
    }

    var serialized: Data {
        var headers = "HTTP/1.1 \(self.status.code) \(self.status.reason)\r\n"
        headers += "Content-Type: \(self.contentType)\r\n"
        if self.status != .notModified {
            headers += "Content-Length: \(self.body.count)\r\n"
        }
        headers += "Connection: close\r\n"
        for (name, value) in self.extraHeaders {
            headers += "\(name): \(value)\r\n"
        }
        headers += "\r\n"

        var data = Data(headers.utf8)
        if self.status != .notModified { data.append(self.body) }
        return data
    }
}

/// Hard cap on accepted connections. Acquisition happens before spawning the
/// per-client task, so slow or partial pre-auth requests cannot create an
/// unbounded task or file-descriptor population.
final class CLILocalHTTPConnectionGate: @unchecked Sendable {
    private let maximumConnections: Int
    private let lock = NSLock()
    private var activeConnections = 0

    init(maximumConnections: Int) {
        precondition(maximumConnections > 0)
        self.maximumConnections = maximumConnections
    }

    func tryAcquire() -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard self.activeConnections < self.maximumConnections else { return false }
        self.activeConnections += 1
        return true
    }

    func release() {
        self.lock.lock()
        defer { self.lock.unlock() }
        precondition(self.activeConnections > 0)
        self.activeConnections -= 1
    }

    var activeCount: Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.activeConnections
    }
}

final class CLILocalHTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (CLILocalHTTPRequest) async -> CLILocalHTTPResponse

    private let host: String
    private let port: UInt16
    private let allowedHosts: CLILocalHTTPAllowedHosts
    private let connectionGate: CLILocalHTTPConnectionGate
    /// Overall budget for reading one request head and body. Injectable so tests can use a
    /// short deadline instead of occupying a socket worker for the production one.
    private let totalReadTimeout: Int64
    private let handler: Handler
    private let stateLock = NSLock()
    private var listeningFD: Int32?
    private var boundPort: UInt16?
    private var stopRequested = false

    init(
        host: String,
        port: UInt16,
        allowedHosts: CLILocalHTTPAllowedHosts = .loopbackOnly,
        maximumConnections: Int = 16,
        totalReadTimeoutMilliseconds: Int64 = requestTotalReadTimeoutMilliseconds,
        handler: @escaping Handler)
    {
        self.host = host
        self.port = port
        self.allowedHosts = allowedHosts
        self.connectionGate = CLILocalHTTPConnectionGate(maximumConnections: maximumConnections)
        self.totalReadTimeout = totalReadTimeoutMilliseconds
        self.handler = handler
    }

    /// The port the listening socket is bound to, once `run` is accepting connections.
    /// Resolves ephemeral (`0`) port requests to the kernel-assigned port.
    var listeningPort: UInt16? {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        return self.boundPort
    }

    func stop() {
        self.stateLock.lock()
        self.stopRequested = true
        self.stateLock.unlock()
    }

    func run(onListening: @escaping @Sendable () -> Void = {}) async throws {
        let priority = Task.currentPriority
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                CLILocalHTTPSocketIO.makeQueue(label: "agentbar.http.accept").async {
                    do {
                        try self.acceptConnections(priority: priority, onListening: onListening)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            self.stop()
        }
    }

    private func acceptConnections(priority: TaskPriority, onListening: @Sendable () -> Void) throws {
        ignoreSIGPIPE()

        #if canImport(Darwin)
        let streamType = SOCK_STREAM
        #elseif canImport(Glibc)
        let streamType = Int32(SOCK_STREAM.rawValue)
        #elseif canImport(Musl)
        let streamType = Int32(SOCK_STREAM)
        #endif

        let serverFD = socket(AF_INET, streamType, 0)
        guard serverFD >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var ownsServerFD = true
        defer {
            if ownsServerFD {
                closeSocket(serverFD)
            }
        }

        var reuse: Int32 = 1
        setsockopt(
            serverFD,
            SOL_SOCKET,
            SO_REUSEADDR,
            &reuse,
            socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = self.port.bigEndian
        guard inet_pton(AF_INET, self.host, &address.sin_addr) == 1 else {
            throw POSIXError(.EADDRNOTAVAIL)
        }

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                bind(serverFD, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        guard listen(serverFD, 16) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard self.installListeningFD(serverFD, port: Self.resolvedPort(of: serverFD) ?? self.port) else {
            return
        }
        ownsServerFD = false
        defer {
            if self.releaseListeningFD(serverFD) {
                closeSocket(serverFD)
            }
        }
        onListening()

        while !self.isStopRequested {
            guard waitForReadable(serverFD, timeoutMilliseconds: 250) else {
                continue
            }
            var clientAddress = sockaddr_in()
            var clientLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddress) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                    accept(serverFD, socketAddress, &clientLength)
                }
            }
            guard clientFD >= 0 else {
                if self.isStopRequested {
                    return
                }
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK || errno == ECONNABORTED {
                    continue
                }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard self.connectionGate.tryAcquire() else {
                closeSocket(clientFD)
                continue
            }
            let handler = self.handler
            let allowedHosts = self.allowedHosts
            let connectionGate = self.connectionGate
            let remoteAddress = Self.remoteIPv4Address(clientAddress)
            Task(priority: priority) {
                defer {
                    closeSocket(clientFD)
                    connectionGate.release()
                }
                await handleClient(
                    clientFD,
                    allowedHosts: allowedHosts,
                    remoteAddress: remoteAddress,
                    totalReadTimeoutMilliseconds: self.totalReadTimeout,
                    handler: handler)
            }
        }
    }

    private var isStopRequested: Bool {
        self.stateLock.lock()
        let value = self.stopRequested
        self.stateLock.unlock()
        return value
    }

    private static func remoteIPv4Address(_ address: sockaddr_in) -> String? {
        guard Int32(address.sin_family) == AF_INET else { return nil }
        var ipv4 = address.sin_addr
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &ipv4, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        return String(bytes: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8)
    }

    private func installListeningFD(_ fd: Int32, port: UInt16) -> Bool {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        guard !self.stopRequested else { return false }
        self.listeningFD = fd
        self.boundPort = port
        return true
    }

    private static func resolvedPort(of fd: Int32) -> UInt16? {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                getsockname(fd, socketAddress, &length)
            }
        }
        guard result == 0 else { return nil }
        return UInt16(bigEndian: address.sin_port)
    }

    private func releaseListeningFD(_ fd: Int32) -> Bool {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        guard self.listeningFD == fd else { return false }
        self.listeningFD = nil
        return true
    }
}

private func handleClient(
    _ clientFD: Int32,
    allowedHosts: CLILocalHTTPAllowedHosts,
    remoteAddress: String?,
    totalReadTimeoutMilliseconds: Int64,
    handler: @Sendable (CLILocalHTTPRequest) async -> CLILocalHTTPResponse) async
{
    let queue = CLILocalHTTPSocketIO.makeQueue(label: "agentbar.http.connection")
    let request: CLILocalHTTPRequest
    let parsed = await CLILocalHTTPSocketIO.run(on: queue) {
        readRequest(
            clientFD,
            allowedHosts: allowedHosts,
            remoteAddress: remoteAddress,
            totalReadTimeoutMilliseconds: totalReadTimeoutMilliseconds)
    }
    switch parsed {
    case let .success(parsedRequest):
        request = parsedRequest
    case let .failure(error):
        await CLILocalHTTPSocketIO.run(on: queue) { sendResponse(error.response, to: clientFD) }
        return
    }

    let response = await handler(request)
    await CLILocalHTTPSocketIO.run(on: queue) { sendResponse(response, to: clientFD) }
}

/// Blocking accept, poll, recv and send must never occupy Swift's bounded cooperative pool.
/// Connection admission still bounds concurrent readers; async handlers run on their caller's priority.
enum CLILocalHTTPSocketIO {
    static func makeQueue(label: String) -> DispatchQueue {
        // Serial queues use overcommit workers, unlike a shared concurrent queue on Linux.
        // Give each listener and admitted connection its own queue so blocked reads cannot
        // consume the workers needed to accept or serve another client. The connection gate
        // bounds the number of active client queues.
        DispatchQueue(label: label, qos: .userInitiated)
    }

    static func run<Value: Sendable>(
        on queue: DispatchQueue,
        _ operation: @escaping @Sendable () -> Value) async -> Value
    {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: operation()) }
        }
    }
}

private func readRequest(
    _ fd: Int32,
    allowedHosts: CLILocalHTTPAllowedHosts,
    remoteAddress: String?,
    totalReadTimeoutMilliseconds: Int64) -> Result<CLILocalHTTPRequest, CLILocalHTTPRequestParseError>
{
    var parser = CLILocalHTTPParser(allowedHosts: allowedHosts, remoteAddress: remoteAddress)
    var buffer = [UInt8](repeating: 0, count: 4096)
    let startedAt = DispatchTime.now().uptimeNanoseconds

    while true {
        // The same total deadline covers both head and body, even for trickling clients.
        let elapsedMilliseconds = Int64((DispatchTime.now().uptimeNanoseconds &- startedAt) / 1_000_000)
        let remainingMilliseconds = totalReadTimeoutMilliseconds - elapsedMilliseconds
        guard remainingMilliseconds > 0 else { return .failure(.invalidRequest) }
        let waitMilliseconds = Int32(min(Int64(requestReadTimeoutMilliseconds), remainingMilliseconds))
        guard waitForReadable(fd, timeoutMilliseconds: waitMilliseconds) else { return .failure(.invalidRequest) }
        let readSize = min(buffer.count, parser.remainingBytes)
        let count = buffer.withUnsafeMutableBytes { rawBuffer in
            recv(fd, rawBuffer.baseAddress, readSize, 0)
        }
        guard count > 0 else { return parser.finish() }
        switch parser.append(Data(buffer.prefix(count))) {
        case let .failure(error):
            return .failure(error)
        case let .success(request):
            if let interim = parser.takeContinueResponse(), !sendData(interim, to: fd) {
                return .failure(.invalidRequest)
            }
            if let request { return .success(request) }
        }
    }
}

private func sendResponse(_ response: CLILocalHTTPResponse, to fd: Int32) {
    _ = sendData(response.serialized, to: fd)
}

private func sendData(_ data: Data, to fd: Int32) -> Bool {
    data.withUnsafeBytes { rawBuffer in
        guard let base = rawBuffer.baseAddress else { return data.isEmpty }
        var sent = 0
        while sent < data.count {
            let count = send(fd, base.advanced(by: sent), data.count - sent, sendNoSignalFlags())
            if count == -1, errno == EINTR { continue }
            guard count > 0 else { return false }
            sent += count
        }
        return true
    }
}

private func waitForReadable(_ fd: Int32, timeoutMilliseconds: Int32) -> Bool {
    var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    // An interrupted wait fails closed instead of restarting the full read budget.
    let result = poll(&pollFD, 1, timeoutMilliseconds)
    return result > 0 && (pollFD.revents & Int16(POLLIN)) != 0
}

private func sendNoSignalFlags() -> Int32 {
    #if canImport(Darwin)
    0
    #else
    Int32(MSG_NOSIGNAL)
    #endif
}

private func closeSocket(_ fd: Int32) {
    #if canImport(Darwin)
    Darwin.close(fd)
    #elseif canImport(Glibc)
    Glibc.close(fd)
    #elseif canImport(Musl)
    Musl.close(fd)
    #endif
}
