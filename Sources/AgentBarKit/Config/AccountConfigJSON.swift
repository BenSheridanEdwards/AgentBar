import Foundation

/// Byte-preserving JSON slices for account rows. Numbers stay spelled exactly as they were stored.
enum AccountConfigJSON {
    struct Field {
        var key: String
        var keyJSON: Data
        var value: Data
    }

    struct Row {
        let raw: Data
        let fields: [Field]
        let accountKey: AccountKey
    }

    struct Editor {
        private let original: Data
        private var fields: [Field]
        private(set) var hasChanges = false

        init(original: Data, fields: [Field]) {
            self.original = original
            self.fields = fields
        }

        mutating func set(_ key: String, _ value: Data) throws {
            if let index = self.fields.firstIndex(where: { $0.key == key }) {
                guard self.fields[index].value != value else { return }
                self.fields[index].value = value
                self.hasChanges = true
                return
            }
            let keyJSON = try AccountConfigJSON.jsonString(key)
            self.fields.append(Field(key: key, keyJSON: keyJSON, value: value))
            self.hasChanges = true
        }

        mutating func remove(_ key: String) {
            let before = self.fields.count
            self.fields.removeAll { $0.key == key }
            if self.fields.count != before { self.hasChanges = true }
        }

        func data() -> Data {
            self.hasChanges ? AccountConfigJSON.object(self.fields) : self.original
        }
    }

    static func value(forKey key: String, in document: Data) throws -> Data? {
        try self.validate(document)
        var cursor = Cursor(bytes: Array(document))
        guard cursor.peek == 123 else { throw AccountConfigEditError.malformedAccounts }
        let fields = try cursor.fields()
        guard cursor.peek == nil else { throw AccountConfigEditError.malformedAccounts }
        return fields.first { $0.key == key }?.value
    }

    static func rows(in data: Data) throws -> [Row] {
        try self.elements(in: data).map { element in
            let fields = try self.objectFields(in: element)
            guard let raw = fields.first(where: { $0.key == "accountKey" }).flatMap({ self.stringValue($0.value) }),
                  let key = AccountKey(rawValue: raw)
            else { throw AccountConfigEditError.malformedAccounts }
            return Row(raw: element, fields: fields, accountKey: key)
        }
    }

    static func objectFields(in data: Data) throws -> [Field] {
        var cursor = Cursor(bytes: Array(data))
        guard cursor.peek == 123 else { throw AccountConfigEditError.malformedAccounts }
        let fields = try cursor.fields()
        guard cursor.peek == nil else { throw AccountConfigEditError.malformedAccounts }
        return fields
    }

    static func jsonString(_ value: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        do { return try encoder.encode(value) } catch { throw AccountConfigEditError.malformedAccounts }
    }

    static func stringValue(_ data: Data) -> String? {
        try? JSONDecoder().decode(String.self, from: data)
    }

    static func object(_ fields: [Field]) -> Data {
        self.joined(fields.map { $0.keyJSON + Data(":".utf8) + $0.value }, open: 123, close: 125)
    }

    static func array(_ elements: [Data]) -> Data {
        self.joined(elements, open: 91, close: 93)
    }

    private static func elements(in data: Data) throws -> [Data] {
        try self.validate(data)
        var cursor = Cursor(bytes: Array(data))
        guard cursor.peek == 91 else { throw AccountConfigEditError.malformedAccounts }
        let elements = try cursor.elements()
        guard cursor.peek == nil else { throw AccountConfigEditError.malformedAccounts }
        return elements
    }

    private static func validate(_ data: Data) throws {
        guard (try? JSONSerialization.jsonObject(with: data)) != nil else {
            throw AccountConfigEditError.malformedAccounts
        }
    }

    private static func joined(_ parts: [Data], open: UInt8, close: UInt8) -> Data {
        var data = Data([open])
        for (index, part) in parts.enumerated() {
            if index > 0 { data.append(Data(",".utf8)) }
            data.append(part)
        }
        data.append(Data([close]))
        return data
    }
}

extension AccountConfigJSON {
    private struct Cursor {
        let bytes: [UInt8]
        var index = 0

        var peek: UInt8? {
            mutating get {
                while self.index < self.bytes.count, Self.whitespace(self.bytes[self.index]) {
                    self.index += 1
                }
                guard self.index < self.bytes.count else { return nil }
                return self.bytes[self.index]
            }
        }

        mutating func fields() throws -> [Field] {
            try self.consume(123)
            if self.peek == 125 {
                try self.consume(125)
                return []
            }
            var fields: [Field] = []
            var seen: Set<String> = []
            while true {
                try fields.append(self.field(&seen))
                if self.peek != 44 { break }
                try self.consume(44)
                if self.peek == 125 { throw AccountConfigEditError.malformedAccounts }
            }
            try self.consume(125)
            return fields
        }

        mutating func elements() throws -> [Data] {
            try self.consume(91)
            if self.peek == 93 {
                try self.consume(93)
                return []
            }
            var elements: [Data] = []
            while true {
                let range = try self.slice()
                elements.append(Data(self.bytes[range]))
                if self.peek != 44 { break }
                try self.consume(44)
                if self.peek == 93 { throw AccountConfigEditError.malformedAccounts }
            }
            try self.consume(93)
            return elements
        }

        private mutating func field(_ seen: inout Set<String>) throws -> Field {
            let keyJSON = try self.slice()
            guard self.bytes[keyJSON.startIndex] == 34,
                  let key = AccountConfigJSON.stringValue(Data(self.bytes[keyJSON])), seen.insert(key).inserted
            else { throw AccountConfigEditError.malformedAccounts }
            try self.consume(58)
            let value = try self.slice()
            return Field(key: key, keyJSON: Data(self.bytes[keyJSON]), value: Data(self.bytes[value]))
        }

        private mutating func slice() throws -> Range<Int> {
            guard let first = self.peek else { throw AccountConfigEditError.malformedAccounts }
            let start = self.index
            if first == 34 {
                try self.string()
            } else if first == 91 || first == 123 {
                try self.container()
            } else {
                self.literal()
            }
            guard self.index > start else { throw AccountConfigEditError.malformedAccounts }
            return start..<self.index
        }

        private mutating func consume(_ byte: UInt8) throws {
            guard self.peek == byte else { throw AccountConfigEditError.malformedAccounts }
            self.index += 1
        }

        private mutating func string() throws {
            try self.consume(34)
            while self.index < self.bytes.count {
                let byte = self.bytes[self.index]
                self.index += 1
                if byte == 34 { return }
                if byte == 92 {
                    guard self.index < self.bytes.count else { throw AccountConfigEditError.malformedAccounts }
                    self.index += 1
                }
            }
            throw AccountConfigEditError.malformedAccounts
        }

        private mutating func container() throws {
            var depth = 0
            repeat {
                guard let byte = self.peek else { throw AccountConfigEditError.malformedAccounts }
                if byte == 34 {
                    try self.string()
                    continue
                }
                if byte == 91 || byte == 123 { depth += 1 }
                if byte == 93 || byte == 125 { depth -= 1 }
                self.index += 1
            } while depth > 0
        }

        private mutating func literal() {
            while self.index < self.bytes.count, !Self.delimiter(self.bytes[self.index]) {
                self.index += 1
            }
        }

        private static func whitespace(_ byte: UInt8) -> Bool {
            byte == 9 || byte == 10 || byte == 13 || byte == 32
        }

        private static func delimiter(_ byte: UInt8) -> Bool {
            self.whitespace(byte) || byte == 44 || byte == 93 || byte == 125
        }
    }
}
