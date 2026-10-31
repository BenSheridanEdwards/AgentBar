import Foundation

public struct AccountConfigEditResult: Equatable, Sendable {
    public var accountsJSON: Data
    public var change: AccountAnnotationChange
}

/// Raw account-array edits. Unknown row, source and credential values keep their original bytes.
public enum AccountConfigEditor {
    public static func preflight(_ patch: AccountAnnotationPatch) throws {
        if case let .set(note) = patch.note, case .failure = AccountNote.normalize(note) {
            throw AccountConfigEditError.invalidAnnotation
        }
    }

    public static func annotations(
        in accountsJSON: Data?,
        key: AccountKey,
        patch: AccountAnnotationPatch,
        applied: Bool) throws -> AccountConfigEditResult
    {
        try self.preflight(patch)
        guard let accountsJSON else { throw AccountConfigEditError.missingAccount }
        let rows = try self.uniqueRows(in: accountsJSON)
        guard let index = rows.firstIndex(where: { $0.accountKey == key }) else {
            throw AccountConfigEditError.missingAccount
        }
        let before = self.snapshot(rows[index])
        let planned = try self.plan(patch, row: rows[index], before: before)
        let edited = planned.editor.data()
        return AccountConfigEditResult(
            accountsJSON: self.replacing(rows, at: index, with: edited, original: accountsJSON),
            change: AccountAnnotationChange(
                accountKey: key,
                applied: applied,
                changed: planned.editor.hasChanges,
                before: before,
                after: planned.after))
    }

    public static func mapAccount(
        in accountsJSON: Data?,
        key: AccountKey,
        provider: AccountProvider,
        source: AccountSourceRef,
        label: String?) throws -> Data
    {
        let original = accountsJSON ?? Data("[]".utf8)
        let rows = try self.uniqueRows(in: original)
        let desired = SourceIdentity(source: source)
        if rows.contains(where: { $0.accountKey != key && SourceIdentity(fields: $0.fields) == desired }) {
            throw AccountConfigEditError.duplicateSource
        }
        guard let index = rows.firstIndex(where: { $0.accountKey == key }) else {
            let created = try self.newRow(key: key, provider: provider, source: source, label: label ?? key.rawValue)
            return AccountConfigJSON.array(rows.map(\.raw) + [created])
        }
        let edited = try self.remap(
            rows[index], provider: provider, source: source, label: label, identity: desired)
        return self.replacing(rows, at: index, with: edited, original: original)
    }

    public static func removingAccount(in accountsJSON: Data, key: AccountKey) throws -> Data {
        let rows = try self.uniqueRows(in: accountsJSON)
        return AccountConfigJSON.array(rows.filter { $0.accountKey != key }.map(\.raw))
    }

    public static func accountsValue(in document: Data) throws -> Data? {
        try self.value(forKey: "accounts", in: document)
    }

    public static func value(forKey key: String, in document: Data) throws -> Data? {
        try AccountConfigJSON.value(forKey: key, in: document)
    }

    private static func uniqueRows(in data: Data) throws -> [AccountConfigJSON.Row] {
        let rows = try AccountConfigJSON.rows(in: data)
        var seen: Set<AccountKey> = []
        for row in rows {
            guard seen.insert(row.accountKey).inserted else { throw AccountConfigEditError.duplicateAccount }
        }
        return rows
    }

    private static func replacing(
        _ rows: [AccountConfigJSON.Row], at index: Int, with edited: Data, original: Data) -> Data
    {
        guard edited != rows[index].raw else { return original }
        var elements = rows.map(\.raw)
        elements[index] = edited
        return AccountConfigJSON.array(elements)
    }

    private static func plan(
        _ patch: AccountAnnotationPatch,
        row: AccountConfigJSON.Row,
        before: AccountAnnotationSnapshot) throws -> AnnotationPlan
    {
        var editor = AccountConfigJSON.Editor(original: row.raw, fields: row.fields)
        var after = before
        try self.applyStatus(patch, before: before, editor: &editor, after: &after)
        try self.applyExpiry(patch, row: row, editor: &editor, after: &after)
        try self.applyNote(patch, row: row, editor: &editor, after: &after)
        return AnnotationPlan(editor: editor, after: after)
    }

    private static func applyStatus(
        _ patch: AccountAnnotationPatch,
        before: AccountAnnotationSnapshot,
        editor: inout AccountConfigJSON.Editor,
        after: inout AccountAnnotationSnapshot) throws
    {
        guard let status = patch.status else { return }
        after.status = status
        guard before.status != status else { return }
        try editor.set("status", AccountConfigJSON.jsonString(status.rawValue))
    }

    private static func applyExpiry(
        _ patch: AccountAnnotationPatch,
        row: AccountConfigJSON.Row,
        editor: inout AccountConfigJSON.Editor,
        after: inout AccountAnnotationSnapshot) throws
    {
        let stored = self.expiry(in: row)
        switch patch.expiresAt {
        case .unchanged:
            return
        case .clear:
            after.expiresAt = nil
            if stored.presence == .value || stored.presence == .invalid { editor.remove("expiresAt") }
        case let .set(expiry):
            after.expiresAt = expiry
            guard stored.expiry?.wireText != expiry.wireText else { return }
            try editor.set("expiresAt", AccountConfigJSON.jsonString(expiry.configText))
        }
    }

    private static func applyNote(
        _ patch: AccountAnnotationPatch,
        row: AccountConfigJSON.Row,
        editor: inout AccountConfigJSON.Editor,
        after: inout AccountAnnotationSnapshot) throws
    {
        let stored = self.note(in: row)
        switch patch.note {
        case .unchanged:
            return
        case .clear:
            after.note = nil
            if stored.presence == .value || stored.presence == .invalid { editor.remove("note") }
        case let .set(raw):
            guard case let .success(note) = AccountNote.normalize(raw) else {
                throw AccountConfigEditError.invalidAnnotation
            }
            after.note = note
            guard stored.note != note else { return }
            try editor.set("note", AccountConfigJSON.jsonString(note))
        }
    }

    private static func snapshot(_ row: AccountConfigJSON.Row) -> AccountAnnotationSnapshot {
        AccountAnnotationSnapshot(
            status: self.status(in: row).status,
            expiresAt: self.expiry(in: row).expiry,
            note: self.note(in: row).note)
    }

    private static func status(in row: AccountConfigJSON.Row) -> StatusField {
        switch self.presence(row, key: "status", parse: { AccountStatus(rawValue: $0) }) {
        case .absent: StatusField(status: nil, presence: .absent)
        case .null: StatusField(status: nil, presence: .null)
        case let .value(status): StatusField(status: status, presence: .value)
        case .invalid: StatusField(status: nil, presence: .invalid)
        }
    }

    private static func expiry(in row: AccountConfigJSON.Row) -> ExpiryField {
        switch self.presence(row, key: "expiresAt", parse: { try? AccountExpiry(parsing: $0) }) {
        case .absent: ExpiryField(expiry: nil, presence: .absent)
        case .null: ExpiryField(expiry: nil, presence: .null)
        case let .value(expiry): ExpiryField(expiry: expiry, presence: .value)
        case .invalid: ExpiryField(expiry: nil, presence: .invalid)
        }
    }

    private static func note(in row: AccountConfigJSON.Row) -> NoteField {
        switch self.presence(row, key: "note", parse: self.normalizedNote) {
        case .absent: NoteField(note: nil, presence: .absent)
        case .null: NoteField(note: nil, presence: .null)
        case let .value(note): NoteField(note: note, presence: .value)
        case .invalid: NoteField(note: nil, presence: .invalid)
        }
    }

    private static func normalizedNote(_ raw: String) -> String? {
        guard case let .success(note) = AccountNote.normalize(raw) else { return nil }
        return note
    }

    private static func presence<Value>(
        _ row: AccountConfigJSON.Row,
        key: String,
        parse: (String) -> Value?) -> FieldValue<Value>
    {
        guard let field = row.fields.first(where: { $0.key == key }) else { return .absent }
        if field.value == Data("null".utf8) { return .null }
        guard let raw = AccountConfigJSON.stringValue(field.value), let value = parse(raw) else { return .invalid }
        return .value(value)
    }

    private static func remap(
        _ row: AccountConfigJSON.Row,
        provider: AccountProvider,
        source: AccountSourceRef,
        label: String?,
        identity: SourceIdentity) throws -> Data
    {
        var editor = AccountConfigJSON.Editor(original: row.raw, fields: row.fields)
        try editor.set("provider", AccountConfigJSON.jsonString(provider.rawValue))
        if let label { try editor.set("label", AccountConfigJSON.jsonString(label)) }
        if SourceIdentity(fields: row.fields) != identity {
            try editor.set("source", self.rewrittenSource(row, source: source))
            editor.remove("credentialRef")
        }
        return editor.data()
    }

    private static func rewrittenSource(_ row: AccountConfigJSON.Row, source: AccountSourceRef) throws -> Data {
        let existing = row.fields.first { $0.key == "source" }?.value
        let fields = existing.flatMap { try? AccountConfigJSON.objectFields(in: $0) } ?? []
        var editor = AccountConfigJSON.Editor(original: existing ?? Data("{}".utf8), fields: fields)
        try editor.set("kind", AccountConfigJSON.jsonString(source.kind.rawValue))
        try editor.set("id", AccountConfigJSON.jsonString(source.id))
        return editor.data()
    }

    private static func newRow(
        key: AccountKey, provider: AccountProvider, source: AccountSourceRef, label: String) throws -> Data
    {
        let sourceJSON = try AccountConfigJSON.jsonString(source.kind.rawValue)
        let idJSON = try AccountConfigJSON.jsonString(source.id)
        let nested = try AccountConfigJSON.object([
            AccountConfigJSON.Field(key: "kind", keyJSON: AccountConfigJSON.jsonString("kind"), value: sourceJSON),
            AccountConfigJSON.Field(key: "id", keyJSON: AccountConfigJSON.jsonString("id"), value: idJSON),
        ])
        return try AccountConfigJSON.object([
            self.field("accountKey", key.rawValue),
            self.field("provider", provider.rawValue),
            self.field("label", label),
            AccountConfigJSON.Field(key: "source", keyJSON: AccountConfigJSON.jsonString("source"), value: nested),
        ])
    }

    private static func field(_ key: String, _ value: String) throws -> AccountConfigJSON.Field {
        try AccountConfigJSON.Field(
            key: key, keyJSON: AccountConfigJSON.jsonString(key), value: AccountConfigJSON.jsonString(value))
    }
}

private struct AnnotationPlan {
    var editor: AccountConfigJSON.Editor
    var after: AccountAnnotationSnapshot
}

private struct StatusField {
    var status: AccountStatus?
    var presence: Presence
}

private struct ExpiryField {
    var expiry: AccountExpiry?
    var presence: Presence
}

private struct NoteField {
    var note: String?
    var presence: Presence
}

private enum Presence {
    case absent, null, value, invalid
}

private enum FieldValue<Value> {
    case absent
    case null
    case value(Value)
    case invalid
}

private struct SourceIdentity: Equatable {
    let kind: String
    let id: String

    init(source: AccountSourceRef) {
        self.kind = source.kind.rawValue
        self.id = Self.canonical(kind: self.kind, id: source.id)
    }

    init?(fields: [AccountConfigJSON.Field]) {
        guard let source = fields.first(where: { $0.key == "source" }),
              let object = try? AccountConfigJSON.objectFields(in: source.value),
              let kind = Self.string(object, key: "kind"),
              let id = Self.string(object, key: "id")
        else { return nil }
        self.kind = kind
        self.id = Self.canonical(kind: kind, id: id)
    }

    private static func string(_ fields: [AccountConfigJSON.Field], key: String) -> String? {
        fields.first { $0.key == key }.flatMap { AccountConfigJSON.stringValue($0.value) }
    }

    private static func canonical(kind: String, id: String) -> String {
        switch kind {
        case AccountSourceKind.codexManaged.rawValue,
             AccountSourceKind.grokManaged.rawValue,
             AccountSourceKind.tokenAccount.rawValue:
            UUID(uuidString: id)?.uuidString.lowercased() ?? id
        default:
            id
        }
    }
}
