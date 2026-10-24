import Foundation

struct ParsedAccountAnnotations {
    var status: AccountStatus?
    var expiresAt: AccountExpiry?
    var note: String?
}

extension ConfigParser {
    mutating func annotations(in object: [String: ConfigJSON], path: String) -> ParsedAccountAnnotations {
        let status = self.status(object["status"], path: "\(path).status")
        let expiry = self.expiry(object["expiresAt"], path: "\(path).expiresAt")
        let note = self.note(object["note"], path: "\(path).note")
        // An invalid restriction disables the mapping instead of dropping it or leaving it unrestricted.
        let disabled = status.invalid || expiry.invalid
        return ParsedAccountAnnotations(
            status: disabled ? .disabled : status.value,
            expiresAt: expiry.value,
            note: note)
    }

    private mutating func status(
        _ value: ConfigJSON?, path: String) -> OptionalAnnotation<AccountStatus>
    {
        switch self.string(value, path: path, detail: AccountAnnotationMessages.invalidStatus, severity: .error) {
        case .absent: return OptionalAnnotation()
        case .invalid: return OptionalAnnotation(invalid: true)
        case let .text(raw):
            guard let status = AccountStatus(rawValue: raw) else {
                self.issue(path, .unknownValue, AccountAnnotationMessages.invalidStatus, severity: .error)
                return OptionalAnnotation(invalid: true)
            }
            return OptionalAnnotation(value: status)
        }
    }

    private mutating func expiry(_ value: ConfigJSON?, path: String) -> OptionalAnnotation<AccountExpiry> {
        switch self.string(value, path: path, detail: AccountAnnotationMessages.invalidExpiry, severity: .error) {
        case .absent: return OptionalAnnotation()
        case .invalid: return OptionalAnnotation(invalid: true)
        case let .text(raw):
            guard let expiry = try? AccountExpiry(parsing: raw) else {
                self.issue(path, .invalidValue, AccountAnnotationMessages.invalidExpiry, severity: .error)
                return OptionalAnnotation(invalid: true)
            }
            return OptionalAnnotation(value: expiry)
        }
    }

    private mutating func note(_ value: ConfigJSON?, path: String) -> String? {
        let detail = AccountAnnotationMessages.note(.invalidValue)
        switch self.string(value, path: path, detail: detail, severity: .warning) {
        case .absent, .invalid: return nil
        case let .text(raw):
            switch AccountNote.normalize(raw) {
            case let .success(note): return note
            case let .failure(error):
                let code = AccountAnnotationMessages.noteCode(error)
                self.issue(path, code, AccountAnnotationMessages.note(code), severity: .warning)
                return nil
            }
        }
    }

    private mutating func string(
        _ value: ConfigJSON?,
        path: String,
        detail: String,
        severity: PolicyIssueSeverity) -> AnnotationText
    {
        guard let value else { return .absent }
        if case .null = value { return .absent }
        guard case let .string(raw) = value else {
            self.issue(path, .invalidType, detail, severity: severity)
            return .invalid
        }
        return .text(raw)
    }
}

private struct OptionalAnnotation<Value> {
    var value: Value?
    var invalid = false
}

private enum AnnotationText {
    case absent
    case invalid
    case text(String)
}
