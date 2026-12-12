import Foundation

/// Makes a value safe to hand to `JSONSerialization`, which answers a NaN or an infinite number with an **Objective-C
/// exception**, not a Swift error: `try?` does not catch it, it unwinds through Swift and the app crashes later somewhere
/// unrelated. AppKit's geometry is where such numbers come from (`CGRect.null` has an infinite origin).
public enum FiniteJSON {
    /// `value` with every NaN / infinite number inside its dictionaries and arrays replaced by 0; everything else as it was.
    public static func sanitized(_ value: Any) -> Any {
        if let dictionary = value as? [String: Any] { return dictionary.mapValues(sanitized) }
        if let array = value as? [Any] { return array.map(sanitized) }
        if let number = value as? NSNumber, !number.doubleValue.isFinite { return 0 }
        return value
    }

    /// `object` as JSON, or `nil` when it cannot be written. Never raises.
    public static func data(_ object: Any) -> Data? {
        let safe = JSONSerialization.isValidJSONObject(object) ? object : sanitized(object)
        guard JSONSerialization.isValidJSONObject(safe) else { return nil }
        return try? JSONSerialization.data(withJSONObject: safe)
    }
}
