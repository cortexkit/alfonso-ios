import CoreFoundation
import Foundation

enum CatalogPackageLabel {
    /// Two publishers can use the same title, so it only stands alone for CortexKit's own.
    static func title(_ title: String?, for name: String) -> String {
        guard let title, title != name, name.hasPrefix("@"), let slash = name.firstIndex(of: "/") else { return name }
        let scope = name[..<slash]
        return scope == "@cortexkit" ? title : "\(title) · \(scope)"
    }
}

/// Strict conversions for optional wire fields. A field of the wrong shape is
/// absent rather than a reason to reject otherwise usable rows.
enum CatalogJSON {
    static func title(_ raw: Any?) -> String? {
        guard let title = raw as? String, (1...64).contains(title.utf8.count),
              title.unicodeScalars.first?.properties.isWhitespace == false,
              title.unicodeScalars.last?.properties.isWhitespace == false,
              !title.unicodeScalars.contains(where: { scalar in
                  scalar.properties.generalCategory == .control || scalar.properties.isBidiControl
                      || scalar.value == 0x2028 || scalar.value == 0x2029
              }) else { return nil }
        return title
    }

    static func isNotBlank(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func requiredString(_ value: Any?) -> String? {
        guard let value = value as? String, isNotBlank(value) else { return nil }
        return value
    }

    static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    static func nonNegativeInt(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        guard let count = Int(exactly: number), count >= 0 else { return nil }
        return count
    }

    static func strings(_ value: Any?) -> [String]? {
        guard let values = value as? [Any] else { return nil }
        var result: [String] = []
        for value in values {
            guard let value = value as? String else { return nil }
            result.append(value)
        }
        return result
    }
}
