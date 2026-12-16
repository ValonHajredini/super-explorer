import Foundation

extension URL {
    /// Tag a file with the system's own setter. `URLResourceValues.tagNames` only has a setter on macOS 26 and later (the app runs on
    /// macOS 15 too, so the tests build against it); the Foundation key behind it writes the same tags everywhere.
    func setTagNamesForTest(_ names: [String]) throws {
        try (self as NSURL).setResourceValue(names as NSArray, forKey: .tagNamesKey)
    }
}
