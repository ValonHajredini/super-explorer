import Foundation
import Synchronization
import SuperExplorerCore

/// "Allow Access…" (step 5) reads Desktop, Documents and Downloads, one after the other: that is what makes macOS ask, and the read waits
/// for the answer. Behind a protocol so a test never reads the real folders.
nonisolated protocol FolderAccessProbe: AnyObject, Sendable {
    /// Read the folder (blocking, so never on the main thread) and say whether macOS let the app in.
    func read(_ folder: URL) -> FolderAccessAnswer
}

/// The real thing: `opendir` — macOS's privacy check raises its question here and the call returns when the user has answered. `EPERM` /
/// `EACCES` is "not allowed"; a folder that is not there is not a refusal.
nonisolated final class SystemFolderAccess: FolderAccessProbe {
    func read(_ folder: URL) -> FolderAccessAnswer {
        guard let directory = opendir(folder.path) else { return .from(posixError: errno) }
        closedir(directory)
        return .allowed
    }
}

/// Under `SE_E2E=1`: the answers are in `<SE_USER_DATA>/e2e-welcome-access.json` (`{"Documents": "refused"}`, `{"Downloads": "missing"}` for a folder that is not there; a folder not named — or no file —
/// is allowed). The real folders are never read.
nonisolated final class FakeFolderAccess: FolderAccessProbe {
    private let file: URL
    private let names = Mutex<[String]>([])

    init(userData: URL) { file = userData.appendingPathComponent("e2e-welcome-access.json") }

    var reads: [String] { names.withLock { $0 } }

    func read(_ folder: URL) -> FolderAccessAnswer {
        names.withLock { $0.append(folder.lastPathComponent) }
        let answers = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        switch answers[folder.lastPathComponent] {
        case "refused": return .refused
        case "missing": return .unknown
        default: return .allowed
        }
    }
}
