import Foundation

/// How long the terminal keeps a transaction's result screen up before it
/// puts it away and goes back to its idle screen.
///
/// Passed as `receiptTimeout` (whole seconds) to `sale`, `void`, `refund` and
/// `settlement`, over every link. One value for whichever screen the operation
/// ends on: approved, declined, or the settlement summary. Left out (`nil`),
/// the terminal keeps its own default, 15 seconds.
///
/// Checked before anything is sent: a value outside
/// `minSeconds...maxSeconds` throws `EcrInvalidArgument` (Web Service answers
/// `.failed(.malformed)`), as an invalid merchant reference does. A terminal
/// that receives one outside the range anyway refuses the request with
/// response code `30` and starts nothing.
///
/// Sent as a JSON number, never as text, and covered by the request's
/// signature like every other top-level field.
public enum EcrReceiptTimeout {
    /// Shortest time a result screen may be asked to stay up, in seconds.
    public static let minSeconds = 1

    /// Longest time a result screen may be asked to stay up, in seconds.
    public static let maxSeconds = 60

    /// What the terminal uses when the request does not say, in seconds.
    public static let defaultSeconds = 15

    static let wireKey = "receiptTimeout"

    /// The value to send, or `nil` to send nothing.
    static func checked(_ seconds: Int?) throws -> Int? {
        guard let seconds else { return nil }
        guard (minSeconds...maxSeconds).contains(seconds) else {
            throw EcrInvalidArgument(
                "receiptTimeout: must be from \(minSeconds) to \(maxSeconds) seconds, was \(seconds)"
            )
        }
        return seconds
    }

    /// Whether `type` ends on a result screen, and so carries the field.
    static func applies(to type: EcrTransactionType) -> Bool {
        switch type {
        case .sale, .void, .refund, .settlement: return true
        default: return false
        }
    }
}
