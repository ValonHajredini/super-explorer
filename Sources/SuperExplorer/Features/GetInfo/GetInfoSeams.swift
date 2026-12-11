import SwiftUI

/// Where other stories attach to Get Info (set from your own `Feature.register(in:)`).
final class GetInfoSeams {
    static let shared = GetInfoSeams()

    /// **T1 (colour tags):** the "Tags" row of General for these items — their tags as coloured dots with names, and (for one
    /// item) a field to add or remove them, as Finder's Get Info has under the name. `nil` = Get Info shows the tag names it
    /// reads itself (`URLResourceValues.tagNames`) as plain read-only text, no colours. The closure runs inside the window's
    /// SwiftUI body, so reading `@Observable` state there keeps the row live.
    var tagsRow: (@MainActor ([URL]) -> AnyView)?

    private init() {}
}
