import Foundation
import Synchronization
import UniformTypeIdentifiers

/// The Kind label and content type of a file, without asking LaunchServices once per file.
///
/// `URLResourceValues.localizedTypeDescription` is what Finder's Kind column shows, and it costs ~30 µs a file — three
/// seconds for 100,000 files, more than reading the whole folder. Two files with the same extension (or, with none, the same
/// content type) share one answer, so a listing asks once per extension and remembers it for the rest of the run.
public enum KindResolver {
    public struct Resolved: Sendable, Equatable {
        public var kind: String
        public var contentType: String?
    }

    private struct Cache {
        var byExtension: [String: Resolved] = [:]
        var descriptionByType: [String: String] = [:]
    }

    private static let shared = Mutex(Cache())

    /// One listing's view of the cache: a lock-free local copy in front of the shared one, and a budget of LaunchServices
    /// questions — a folder of 100,000 files with 100,000 different "extensions" (`log.20240101`) must not turn into
    /// 100,000 questions; past the budget the built-in table answers (`Kinds`).
    public struct Session: Sendable {
        private var local: [String: Resolved] = [:]
        private var localTypes: [String: String] = [:]
        private var budget: Int

        public init(budget: Int = 400) { self.budget = budget }

        /// Kind and content type of the regular file `name` in the folder `directory`.
        public mutating func resolve(name: String, directory: URL) -> Resolved {
            let ext = Kinds.ext(of: name)
            if Self.isPlausibleExtension(ext) {
                if let hit = local[ext] { return hit }
                if let hit = KindResolver.shared.withLock({ $0.byExtension[ext] }) {
                    local[ext] = hit
                    return hit
                }
                let resolved: Resolved
                if budget > 0 {
                    budget -= 1
                    resolved = KindResolver.ask(directory.appendingPathComponent(name, isDirectory: false)) ?? fallback(name, ext)
                    KindResolver.shared.withLock { $0.byExtension[ext] = resolved }
                } else {
                    resolved = fallback(name, ext)  // not remembered: a later listing with budget to spare may do better
                }
                local[ext] = resolved
                return resolved
            }
            // no usable extension ("Makefile", an executable): the content type is per file (cheap), the words per type
            let url = directory.appendingPathComponent(name, isDirectory: false)
            guard let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType else {
                return Resolved(kind: Kinds.kind(forName: name, isDirectory: false), contentType: nil)
            }
            let id = type.identifier
            if let words = localTypes[id] { return Resolved(kind: words, contentType: id) }
            if let words = KindResolver.shared.withLock({ $0.descriptionByType[id] }) {
                localTypes[id] = words
                return Resolved(kind: words, contentType: id)
            }
            var words = Kinds.kind(forName: name, isDirectory: false)
            if budget > 0 {
                budget -= 1
                if let said = (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription, !said.isEmpty {
                    words = said
                    KindResolver.shared.withLock { $0.descriptionByType[id] = said }
                }
            }
            localTypes[id] = words
            return Resolved(kind: words, contentType: id)
        }

        private func fallback(_ name: String, _ ext: String) -> Resolved {
            Resolved(kind: Kinds.kind(forName: name, isDirectory: false), contentType: UTType(filenameExtension: ext)?.identifier)
        }

        /// 1–10 letters / digits: what a real extension looks like ("pdf", "m4a", "xcodeproj", "7z"); "15 notes" is not one.
        static func isPlausibleExtension(_ ext: String) -> Bool {
            guard !ext.isEmpty, ext.utf8.count <= 10 else { return false }
            return ext.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) }
        }
    }

    /// Ask LaunchServices about one real file.
    static func ask(_ url: URL) -> Resolved? {
        guard let v = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .contentTypeKey]) else { return nil }
        let words = v.localizedTypeDescription.flatMap { $0.isEmpty ? nil : $0 }
        guard let words else { return nil }
        return Resolved(kind: words, contentType: v.contentType?.identifier)
    }

    /// Forget everything learned (tests).
    static func reset() { shared.withLock { $0 = Cache() } }
}
