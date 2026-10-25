import Foundation

public struct AccountExpiryError: Error, Equatable, Sendable, LocalizedError {
    public init() {}

    public var errorDescription: String? {
        "Invalid account expiry."
    }
}

/// An absolute expiry instant. Parsing uses Gregorian UTC arithmetic only.
public struct AccountExpiry: Codable, Hashable, Sendable {
    public let instant: Date
    /// Date-only input stays `YYYY-MM-DD`. Timestamps are canonical UTC.
    public let configText: String
    /// UTC date-time, preserving the accepted fractional digits.
    public let wireText: String

    public init(parsing raw: String) throws {
        let parsed = try Parser.parse(raw)
        self.instant = parsed.instant
        self.configText = parsed.configText
        self.wireText = parsed.wireText
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        do {
            self = try Self(parsing: raw)
        } catch {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid account expiry.")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self.wireText)
    }
}

extension AccountExpiry {
    private struct Parsed {
        let instant: Date
        let configText: String
        let wireText: String
    }

    /// Rejects local timezones, missing offsets, invalid calendar dates and inputs over 64 UTF-8 bytes.
    private enum Parser {
        static func parse(_ raw: String) throws -> Parsed {
            guard raw.utf8.count <= 64, raw.unicodeScalars.allSatisfy(self.printableASCII) else {
                throw AccountExpiryError()
            }
            if let date = self.date(raw) {
                let days = Self.daysFromCivil(year: date.year, month: date.month, day: date.day) + 1
                let instant = Date(timeIntervalSince1970: TimeInterval(days) * 86400)
                let civil = Self.civil(from: days)
                let midnight = CivilTime(
                    year: civil.year,
                    month: civil.month,
                    day: civil.day,
                    hour: 0,
                    minute: 0,
                    second: 0)
                return Parsed(instant: instant, configText: raw, wireText: Self.format(midnight, fraction: ""))
            }
            guard let stamp = self.stamp(raw) else { throw AccountExpiryError() }
            let utc = try self.utc(stamp)
            return Parsed(instant: utc.instant, configText: utc.wire, wireText: utc.wire)
        }

        private struct UTCInstant {
            let instant: Date
            let wire: String
        }

        private static func utc(_ stamp: Stamp) throws -> UTCInstant {
            let local = Self.daysFromCivil(year: stamp.year, month: stamp.month, day: stamp.day)
            let localSeconds = Int64(local) * 86400 + Int64(stamp.hour * 3600 + stamp.minute * 60 + stamp.second)
            let utcSeconds = localSeconds - Int64(stamp.offset)
            let days = Self.floorDivide(utcSeconds, by: 86400)
            let timeOfDay = Int(utcSeconds - Int64(days) * 86400)
            let civil = Self.civil(from: days)
            let fraction = try self.fractionValue(stamp.fraction)
            let clock = CivilTime(
                year: civil.year,
                month: civil.month,
                day: civil.day,
                hour: timeOfDay / 3600,
                minute: (timeOfDay % 3600) / 60,
                second: timeOfDay % 60)
            let wire = Self.format(clock, fraction: stamp.fraction)
            let whole = Date(timeIntervalSince1970: TimeInterval(utcSeconds))
            return UTCInstant(instant: whole.addingTimeInterval(fraction), wire: wire)
        }

        private static func fractionValue(_ digits: String) throws -> Double {
            guard !digits.isEmpty else { return 0 }
            guard let value = Double("0.\(digits)") else { throw AccountExpiryError() }
            return value
        }

        private static func printableASCII(_ scalar: Unicode.Scalar) -> Bool {
            (0x21...0x7E).contains(scalar.value)
        }

        private static func date(_ raw: String) -> (year: Int, month: Int, day: Int)? {
            let bytes = Array(raw.utf8)
            guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45,
                  let year = self.number(bytes[0..<4]), let month = self.number(bytes[5..<7]),
                  let day = self.number(bytes[8..<10]), self.valid(year: year, month: month, day: day)
            else { return nil }
            return (year, month, day)
        }

        private struct Scanner {
            let bytes: [UInt8]
            var index = 0

            mutating func digits(_ count: Int) -> Int? {
                guard self.index + count <= self.bytes.count else { return nil }
                let slice = self.bytes[self.index..<(self.index + count)]
                guard let value = Parser.number(slice) else { return nil }
                self.index += count
                return value
            }

            mutating func expect(_ byte: UInt8) -> Bool {
                guard self.index < self.bytes.count, self.bytes[self.index] == byte else { return false }
                self.index += 1
                return true
            }

            mutating func fraction() -> String? {
                guard self.index < self.bytes.count, self.bytes[self.index] == 46 else { return "" }
                self.index += 1
                let start = self.index
                while self.index < self.bytes.count, (48...57).contains(self.bytes[self.index]) {
                    self.index += 1
                }
                let count = self.index - start
                guard (1...3).contains(count) else { return nil }
                return String(bytes: self.bytes[start..<self.index], encoding: .utf8)
            }

            var finished: Bool {
                self.index == self.bytes.count
            }

            mutating func dateParts() -> (year: Int, month: Int, day: Int)? {
                guard let year = self.digits(4), self.expect(45), let month = self.digits(2), self.expect(45),
                      let day = self.digits(2), Parser.valid(year: year, month: month, day: day)
                else { return nil }
                return (year, month, day)
            }

            mutating func clockParts() -> (hour: Int, minute: Int, second: Int)? {
                guard let hour = self.digits(2), self.expect(58), let minute = self.digits(2), self.expect(58),
                      let second = self.digits(2),
                      (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second)
                else { return nil }
                return (hour, minute, second)
            }

            mutating func offset() -> Int? {
                guard self.index < self.bytes.count else { return nil }
                if self.bytes[self.index] == 90 {
                    self.index += 1
                    return 0
                }
                guard self.bytes[self.index] == 43 || self.bytes[self.index] == 45 else { return nil }
                let sign = self.bytes[self.index] == 43 ? 1 : -1
                self.index += 1
                guard let hour = self.digits(2), self.expect(58), let minute = self.digits(2),
                      (0...23).contains(hour), (0...59).contains(minute)
                else { return nil }
                return sign * (hour * 3600 + minute * 60)
            }
        }

        private struct Stamp {
            let year: Int
            let month: Int
            let day: Int
            let hour: Int
            let minute: Int
            let second: Int
            let fraction: String
            let offset: Int
        }

        private struct CivilTime {
            let year: Int
            let month: Int
            let day: Int
            let hour: Int
            let minute: Int
            let second: Int
        }

        private static func stamp(_ raw: String) -> Stamp? {
            var scanner = Scanner(bytes: Array(raw.utf8))
            guard let date = scanner.dateParts(), scanner.expect(84), let time = scanner.clockParts(),
                  let fraction = scanner.fraction(), let offset = scanner.offset(), scanner.finished
            else { return nil }
            return Stamp(
                year: date.year,
                month: date.month,
                day: date.day,
                hour: time.hour,
                minute: time.minute,
                second: time.second,
                fraction: fraction,
                offset: offset)
        }

        private static func number(_ bytes: ArraySlice<UInt8>) -> Int? {
            guard !bytes.isEmpty else { return nil }
            var value = 0
            for byte in bytes {
                guard (48...57).contains(byte) else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }

        private static func valid(year: Int, month: Int, day: Int) -> Bool {
            guard (1...12).contains(month), day >= 1 else { return false }
            let lengths = [0, 31, self.leap(year) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            return day <= lengths[month]
        }

        private static func leap(_ year: Int) -> Bool {
            if year % 400 == 0 { return true }
            if year % 100 == 0 { return false }
            return year % 4 == 0
        }

        private static func floorDivide(_ value: Int64, by divisor: Int64) -> Int {
            let quotient = value / divisor
            let remainder = value % divisor
            return Int(remainder < 0 ? quotient - 1 : quotient)
        }

        private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
            let shifted = year - (month <= 2 ? 1 : 0)
            let era = (shifted >= 0 ? shifted : shifted - 399) / 400
            let yearOfEra = shifted - era * 400
            let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
            let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
            return era * 146_097 + dayOfEra - 719_468
        }

        private static func civil(from days: Int) -> (year: Int, month: Int, day: Int) {
            let z = days + 719_468
            let era = (z >= 0 ? z : z - 146_096) / 146_097
            let dayOfEra = z - era * 146_097
            let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
            var year = yearOfEra + era * 400
            let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
            let monthPart = (5 * dayOfYear + 2) / 153
            let day = dayOfYear - (153 * monthPart + 2) / 5 + 1
            let month = monthPart + (monthPart < 10 ? 3 : -9)
            year += month <= 2 ? 1 : 0
            return (year, month, day)
        }

        private static func format(_ time: CivilTime, fraction: String) -> String {
            var text = "\(self.padded(time.year, 4))-\(self.padded(time.month, 2))-\(self.padded(time.day, 2))"
            text += "T\(self.padded(time.hour, 2)):\(self.padded(time.minute, 2)):\(self.padded(time.second, 2))"
            if !fraction.isEmpty { text += ".\(fraction)" }
            return text + "Z"
        }

        private static func padded(_ value: Int, _ width: Int) -> String {
            let text = String(value)
            guard text.count < width else { return text }
            return String(repeating: "0", count: width - text.count) + text
        }
    }
}
