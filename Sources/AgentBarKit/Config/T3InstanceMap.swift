import Foundation

public enum T3InstanceTarget: Equatable, Sendable { case account(AccountKey), followsLogin(AccountProvider) }
public struct T3InstanceID: RawRepresentable, Hashable, Comparable, Codable, Sendable {
    public let rawValue: String
    public init?(rawValue: String) {
        guard rawValue.range(of: #"\A[A-Za-z0-9._-]{1,64}\z"#, options: .regularExpression) != nil else { return nil }
        self.rawValue = rawValue
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct T3InstanceEntry: Codable, Equatable, Sendable {
    public let instanceId: String, accountKey: AccountKey?, followsLogin: AccountProvider?
    public init(id: T3InstanceID, target: T3InstanceTarget) {
        self.instanceId = id.rawValue
        switch target {
        case let .account(key): self.accountKey = key; self.followsLogin = nil
        case let .followsLogin(provider): self.accountKey = nil; self.followsLogin = provider
        }
    }
}

public struct T3InstanceMap: Sendable {
    public var entries: [T3InstanceID: T3InstanceTarget] = [:]
    public var rows: [T3InstanceEntry] {
        self.entries.keys.sorted().compactMap { id in self.entries[id].map { T3InstanceEntry(id: id, target: $0) } }
    }

    public static func parse(_ value: Data?) -> (map: T3InstanceMap, issues: [PolicyIssue]) {
        var map = Self(), issues: [PolicyIssue] = []
        guard let value else { return (map, issues) }
        func issue(_ path: String, _ code: PolicyIssueCode, _ detail: String) {
            issues.append(PolicyIssue(path: path, code: code, severity: .warning, detail: detail))
        }
        guard let fields = try? AccountConfigJSON.objectFields(in: value) else {
            issue("t3Instances", .invalidType, "t3Instances is not an object; fix config.json"); return (map, issues)
        }
        for field in fields {
            let path = "t3Instances.\(field.key)"
            guard let id = T3InstanceID(rawValue: field.key) else {
                issue(path, .invalidInstanceID, "Expected 1–64 characters: A–Z a–z 0–9 . _ -."); continue
            }
            let entry = try? JSONDecoder().decode([String: String].self, from: field.value)
            guard let target = entry?.first, entry?.count == 1 else {
                issue(path, entry == nil ? .invalidType : .invalidValue, "Expected one string target."); continue
            }
            let raw = target.value
            if target.key == "accountKey", let key = AccountKey(rawValue: raw) {
                map.entries[id] = .account(key)
            } else if target.key == "followsLogin", let provider = AccountProvider(rawValue: raw),
                      SwitchCapabilities.current.supports(.machine, for: provider)
            {
                map.entries[id] = .followsLogin(provider)
            } else {
                issue(path, target.key == "accountKey" ? .invalidAccountKey : .unknownValue, "Invalid instance target.")
            }
        }
        return (map, issues)
    }
}

public struct T3InstanceChange: Codable, Equatable, Sendable {
    public let instanceId: String, applied: Bool, changed: Bool
    public let before: T3InstanceEntry?, after: T3InstanceEntry?
    public init(id: T3InstanceID, applied: Bool, changed: Bool, from: T3InstanceTarget?, to: T3InstanceTarget?) {
        self.instanceId = id.rawValue
        self.applied = applied
        self.changed = changed
        self.before = from.map { T3InstanceEntry(id: id, target: $0) }
        self.after = to.map { T3InstanceEntry(id: id, target: $0) }
    }
}

public enum T3InstanceEditor {
    public static func edit(_ value: Data?, id: T3InstanceID, target: T3InstanceTarget?) throws
        -> (json: Data?, before: T3InstanceTarget?)
    {
        let original = value ?? Data("{}".utf8)
        let fields = try AccountConfigJSON.objectFields(in: original)
        let before = T3InstanceMap.parse(value).map.entries[id]
        var editor = AccountConfigJSON.Editor(original: original, fields: fields)
        if let target {
            if before == target { return (value, before) }
            let entry = T3InstanceEntry(id: id, target: target)
            let key = entry.accountKey == nil ? "followsLogin" : "accountKey"
            let raw = entry.accountKey?.rawValue ?? entry.followsLogin!.rawValue
            try editor.set(id.rawValue, JSONEncoder().encode([key: raw]))
        } else { editor.remove(id.rawValue) }
        return try (AccountConfigJSON.objectFields(in: editor.data()).isEmpty ? nil : editor.data(), before)
    }
}
