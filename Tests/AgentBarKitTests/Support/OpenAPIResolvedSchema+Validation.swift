import Foundation

extension OpenAPIResolvedSchema {
    typealias Violation = OpenAPIValidator.Violation

    func violations(_ value: OpenAPIValue, path: String = "$", inheritedKeys: Set<String>? = nil) -> [Violation] {
        let keys = inheritedKeys ?? self.declaredKeys
        var violations = self.allOf.flatMap { $0.violations(value, path: path, inheritedKeys: keys) }
        if !self.types.isEmpty, !self.types.contains(where: { Self.matches(value, type: $0) }) {
            violations.append(Violation(
                path: path,
                message: "Expected \(self.types.sorted().joined(separator: " or "))"))
            return violations
        }
        if let allowedValues = self.allowedValues, !allowedValues.contains(value) {
            violations.append(Violation(path: path, message: "Value is outside enum"))
        }
        if let constant = self.constant, value != constant {
            violations.append(Violation(path: path, message: "Value differs from const"))
        }
        if !self.anyOf.isEmpty, !self.anyOf.contains(where: { $0.violations(value, path: path).isEmpty }) {
            violations.append(Violation(path: path, message: "No anyOf alternative matched"))
        }
        if !self.oneOf.isEmpty, self.oneOf.filter({ $0.violations(value, path: path).isEmpty }).count != 1 {
            violations.append(Violation(path: path, message: "Expected exactly one matching oneOf alternative"))
        }
        switch value {
        case let .object(object): violations += self.objectViolations(object, path: path, allowedKeys: keys)
        case let .array(array):
            for (offset, item) in array.enumerated() {
                violations += self.items.flatMap { $0.violations(item, path: "\(path)[\(offset)]") }
            }
        case let .string(string): violations += self.stringViolations(string, path: path)
        case let .number(number):
            if let minimum = self.minimum, number < minimum {
                violations.append(Violation(path: path, message: "Number is below minimum"))
            }
            if let maximum = self.maximum, number > maximum {
                violations.append(Violation(path: path, message: "Number exceeds maximum"))
            }
        default: break
        }
        return violations
    }

    private func objectViolations(
        _ object: [String: OpenAPIValue],
        path: String,
        allowedKeys: Set<String>) -> [Violation]
    {
        let acceptedKeys: Set<String> = if case .forbidden = self.additional {
            Set(self.properties?.keys.map(\.self) ?? [])
        } else {
            allowedKeys
        }
        var violations = self.required.subtracting(object.keys).sorted().map {
            Violation(path: "\(path).\($0)", message: "Missing required property")
        }
        for key in object.keys.sorted() {
            guard let value = object[key] else { continue }
            let childPath = "\(path).\(key)"
            violations += self.propertyNames.flatMap { $0.violations(.string(key), path: childPath) }
            if let property = self.properties?[key] {
                violations += property.violations(value, path: childPath)
            } else if !acceptedKeys.contains(key) {
                switch self.additional {
                case let .schema(schema): violations += schema.violations(value, path: childPath)
                case .allowed: break
                case .forbidden: violations.append(Violation(path: childPath, message: "Undeclared property"))
                case nil:
                    if self.properties != nil {
                        violations.append(Violation(path: childPath, message: "Undeclared property"))
                    }
                }
            }
        }
        return violations
    }

    private func stringViolations(_ value: String, path: String) -> [Violation] {
        var violations: [Violation] = []
        let length = Double(value.unicodeScalars.count)
        if let minLength = self.minLength, length < minLength {
            violations.append(Violation(path: path, message: "String is shorter than minLength"))
        }
        if let maxLength = self.maxLength, length > maxLength {
            violations.append(Violation(path: path, message: "String exceeds maxLength"))
        }
        if let pattern = self.pattern,
           pattern.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) == nil
        {
            violations.append(Violation(path: path, message: "String does not match pattern"))
        }
        return violations
    }

    private static func matches(_ value: OpenAPIValue, type: String) -> Bool {
        switch (value, type) {
        case (.object, "object"), (.array, "array"), (.string, "string"), (.number, "number"),
             (.bool, "boolean"), (.null, "null"): true
        case let (.number(number), "integer"): number.isFinite && number.rounded() == number
        default: false
        }
    }
}
