import Foundation

enum CodexChatGPTBaseURLPolicy {
    static let allowedHosts: Set<String> = ["chatgpt.com", "chat.openai.com"]

    enum Verdict: Equatable, Sendable {
        case allowed(String)
        case rejected(Reason)
    }

    enum Reason: String, Sendable {
        case unparsable
        case notHTTPS
        case hostNotAllowed
        case userInfo
        case nonDefaultPort
        case queryOrFragment
    }

    static func evaluate(_ raw: String) -> Verdict {
        guard !raw.isEmpty, var components = URLComponents(string: raw), components.url != nil else {
            return .rejected(.unparsable)
        }
        guard components.scheme?.lowercased() == "https" else { return .rejected(.notHTTPS) }
        guard components.user == nil, components.password == nil else { return .rejected(.userInfo) }
        guard components.port == nil || components.port == 443 else { return .rejected(.nonDefaultPort) }
        guard components.query == nil, components.fragment == nil else { return .rejected(.queryOrFragment) }

        // Inspect the original authority as well: URLComponents may decode escapes or normalize Unicode hosts.
        guard let schemeEnd = raw.range(of: "://") else { return .rejected(.hostNotAllowed) }
        let authority = raw[schemeEnd.upperBound...].prefix { !"/?#".contains($0) }
        guard authority.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }),
              !authority.contains("%"), !authority.contains("\\"),
              let host = components.host?.lowercased(), self.allowedHosts.contains(host)
        else {
            return .rejected(.hostNotAllowed)
        }

        components.scheme = "https"
        components.host = host
        guard let normalized = components.string else { return .rejected(.unparsable) }
        return .allowed(normalized)
    }
}

final class CodexChatGPTBaseURLWarning: @unchecked Sendable {
    static let shared = CodexChatGPTBaseURLWarning()
    @TaskLocal static var overrideForTesting: CodexChatGPTBaseURLWarning?

    private let lock = NSLock()
    private var didLog = false
    private let log: @Sendable (String) -> Void

    init(log: @escaping @Sendable (String) -> Void = { message in
        CodexBarLog.logger(LogCategories.provider(.codex, scope: "config")).warning(message)
    }) {
        self.log = log
    }

    func logOnce(_ reason: CodexChatGPTBaseURLPolicy.Reason) {
        let shouldLog = self.lock.withLock {
            guard !self.didLog else { return false }
            self.didLog = true
            return true
        }
        guard shouldLog else { return }
        self.log("Ignoring chatgpt_base_url from config.toml (\(reason.rawValue)): not an OpenAI host")
    }
}
