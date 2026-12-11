import Foundation

/// What a cancelled transfer leaves to do — pure, so the rule is unit-tested.
public enum TransferPlan {
    /// After a MOVE the user cancelled part-way: the sources it neither finished, skipped nor failed on — what ⌘V should pick up again
    /// ("still cut"). Original order, each once. Empty when everything is accounted for.
    public static func unfinishedSources(_ sources: [URL], after result: PasteResult) -> [URL] {
        let done = Set((result.moved + result.copied).compactMap { $0.from?.fileNormalized } + result.skipped.map(\.fileNormalized))
        let failed = Set(result.failures.map { $0.url.fileNormalized })
        var seen = Set<URL>()
        return sources.map(\.fileNormalized).filter { url in
            guard !done.contains(url), !failed.contains(url) else { return false }
            return seen.insert(url).inserted
        }
    }
}
