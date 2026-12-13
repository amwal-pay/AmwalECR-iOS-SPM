import Foundation

/// One label/value pair a sale carries to the terminal, printed on the receipt
/// as `Label: Value` just above the MERCHANT COPY / CUSTOMER COPY label, in the
/// order given. Two pairs share a line when they fit on it together; otherwise
/// a pair has a line of its own, and long text wraps.
///
/// Sale only, over Wi‑Fi, USB cable and Web Service. Up to `maxFields` pairs;
/// a label is 1…`maxLabelLength` characters after trimming and unique, a value
/// is 0…`maxValueLength` characters (both counted in UTF‑16 code units).
/// Neither may contain `&`, `=` or a control character (newline and tab
/// included). The label is trimmed before sending; the value is sent as given.
/// Long text wraps on the receipt; the limits are safety caps.
public struct EcrCustomField: Equatable {
    public static let maxFields = 10
    public static let maxLabelLength = 50
    public static let maxValueLength = 250

    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

extension EcrCustomField {

    /// The request key.
    static let wireKey = "customField"

    /// The `customField` wire value: a compact JSON object in a string, keys in
    /// the caller's order, or `nil` when there is nothing to send (the key is
    /// then left out). Throws `EcrInvalidArgument` naming the rule broken.
    ///
    /// Built pair by pair from the ordered list — a `[String: Any]` would lose
    /// the order, and the order is the order printed.
    static func wireValue(_ fields: [EcrCustomField]) throws -> String? {
        if fields.isEmpty { return nil }
        guard fields.count <= maxFields else {
            throw EcrInvalidArgument(
                "customFields: at most \(maxFields) fields, was \(fields.count)"
            )
        }

        var seen = Set<String>()
        var pairs: [String] = []
        pairs.reserveCapacity(fields.count)

        for (index, field) in fields.enumerated() {
            let label = field.label.trimmed
            let value = field.value
            let name = "customFields[\(index)]"

            if label.isEmpty {
                throw EcrInvalidArgument("\(name).label: must not be empty")
            }
            if label.utf16.count > maxLabelLength {
                throw EcrInvalidArgument(
                    "\(name).label: at most \(maxLabelLength) characters, was \(label.utf16.count)"
                )
            }
            if let problem = forbidden(label) {
                throw EcrInvalidArgument("\(name).label: \(problem)")
            }
            if value.utf16.count > maxValueLength {
                throw EcrInvalidArgument(
                    "\(name).value: at most \(maxValueLength) characters, was \(value.utf16.count)"
                )
            }
            if let problem = forbidden(value) {
                throw EcrInvalidArgument("\(name).value: \(problem)")
            }
            guard seen.insert(label).inserted else {
                throw EcrInvalidArgument("\(name).label: \"\(label)\" is used more than once")
            }

            pairs.append(jsonString(label) + ":" + jsonString(value))
        }

        return "{" + pairs.joined(separator: ",") + "}"
    }

    /// `&` and `=` would break the signed `key=value&…` string; control
    /// characters (U+0000–U+001F, U+007F) have no place on a receipt line.
    private static func forbidden(_ text: String) -> String? {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x26: return "must not contain '&'"
            case 0x3D: return "must not contain '='"
            case 0x00...0x1F, 0x7F: return "must not contain control characters"
            default: continue
            }
        }
        return nil
    }

    /// A JSON string literal (RFC 8259), quotes included. Non-ASCII text is
    /// kept as UTF‑8; `/` is not escaped.
    static func jsonString(_ text: String) -> String {
        var out = "\""
        out.unicodeScalars.reserveCapacity(text.unicodeScalars.count + 2)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }
}
