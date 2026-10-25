import Foundation

public enum AccountStatus: String, Codable, CaseIterable, Sendable {
    case active, exhausted, disabled
}

public enum AccountNoteError: Error, Equatable, Sendable {
    case empty
    case tooLong
    case invalidCharacters
}

/// A trimmed local note of 1–512 Unicode scalars and at most 2048 UTF-8 bytes.
public enum AccountNote {
    public static let maxScalars = 512
    public static let maxUTF8Bytes = 2048

    public static func normalize(_ raw: String) -> Result<String, AccountNoteError> {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard trimmed.unicodeScalars.count <= Self.maxScalars, trimmed.utf8.count <= Self.maxUTF8Bytes else {
            return .failure(.tooLong)
        }
        guard trimmed.unicodeScalars.allSatisfy(Self.allowed) else { return .failure(.invalidCharacters) }
        return .success(trimmed)
    }

    private static func allowed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator:
            false
        default:
            !self.bidi(scalar.value)
        }
    }

    private static func bidi(_ value: UInt32) -> Bool {
        value == 0x061C || (0x200E...0x200F).contains(value) || (0x202A...0x202E).contains(value)
            || (0x2066...0x206F).contains(value)
    }
}

public enum AccountFieldEdit<Value: Sendable>: Sendable {
    case unchanged
    case set(Value)
    case clear
}

extension AccountFieldEdit: Equatable where Value: Equatable {}

public struct AccountAnnotationPatch: Equatable, Sendable {
    public var status: AccountStatus?
    public var expiresAt: AccountFieldEdit<AccountExpiry>
    public var note: AccountFieldEdit<String>

    public init(
        status: AccountStatus? = nil,
        expiresAt: AccountFieldEdit<AccountExpiry> = .unchanged,
        note: AccountFieldEdit<String> = .unchanged)
    {
        self.status = status
        self.expiresAt = expiresAt
        self.note = note
    }
}

public struct AccountAnnotationSnapshot: Equatable, Sendable {
    public static let redactedNote = "[redacted]"

    public var status: AccountStatus?
    public var expiresAt: AccountExpiry?
    public var note: String?

    public init(status: AccountStatus? = nil, expiresAt: AccountExpiry? = nil, note: String? = nil) {
        self.status = status
        self.expiresAt = expiresAt
        self.note = note
    }
}

extension AccountAnnotationSnapshot: Codable {
    private enum CodingKeys: String, CodingKey {
        case status, expiresAt, note
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.status = try container.decodeIfPresent(AccountStatus.self, forKey: .status)
        self.expiresAt = try container.decodeIfPresent(AccountExpiry.self, forKey: .expiresAt)
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeNullable(self.status, forKey: .status)
        try container.encodeNullable(self.expiresAt, forKey: .expiresAt)
        if self.note == nil {
            try container.encodeNil(forKey: .note)
        } else {
            try container.encode(Self.redactedNote, forKey: .note)
        }
    }
}

public struct AccountAnnotationChange: Codable, Equatable, Sendable {
    public let accountKey: AccountKey
    public let applied: Bool
    public let changed: Bool
    public let before: AccountAnnotationSnapshot
    public let after: AccountAnnotationSnapshot

    public init(
        accountKey: AccountKey,
        applied: Bool,
        changed: Bool,
        before: AccountAnnotationSnapshot,
        after: AccountAnnotationSnapshot)
    {
        self.accountKey = accountKey
        self.applied = applied
        self.changed = changed
        self.before = before
        self.after = after
    }
}

public enum AccountConfigEditError: Error, Equatable, Sendable, LocalizedError {
    case missingAccount
    case duplicateAccount
    case duplicateSource
    case malformedAccounts
    case invalidAnnotation

    public var errorDescription: String? {
        switch self {
        case .missingAccount: "No mapped account has that key."
        case .duplicateAccount: "That account key is ambiguous."
        case .duplicateSource: "That account ID is already mapped to another key."
        case .malformedAccounts: "The account list is malformed."
        case .invalidAnnotation: "Invalid account annotation."
        }
    }
}

enum AccountAnnotationMessages {
    static let invalidStatus = "Invalid account status; the account is disabled."
    static let invalidExpiry = "Invalid account expiry; the account is disabled."

    static func noteCode(_ error: AccountNoteError) -> PolicyIssueCode {
        error == .tooLong ? .outOfRange : .invalidValue
    }

    static func note(_ code: PolicyIssueCode) -> String {
        switch code {
        case .outOfRange: "Account note is outside its supported length; ignoring it."
        default: "Invalid account note; ignoring it."
        }
    }
}
