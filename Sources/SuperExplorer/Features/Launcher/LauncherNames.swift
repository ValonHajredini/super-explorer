import Foundation
import SuperExplorerCore

/// Which of the "show when" patterns a folder's names match (`*.xcodeproj`, `Package.swift`…). The folder is read and matched off
/// the main thread, hidden entries included (a condition may name `.git`), and only the answer comes back: a 100,000-file folder's
/// names never reach the main actor. A folder that cannot be read matches nothing.
enum LauncherNames {
    @concurrent
    static func matched(in folder: URL, patterns: [String]) async -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return LauncherGlob.matched(patterns: patterns, names: names)
    }
}
