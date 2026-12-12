import Foundation
import Testing

@testable import SuperExplorerCore

/// R1 · plain words for a folder that cannot be read, and the privacy pane that lets the app in (Hap's Q2.4).
@Suite("Folder errors in plain words")
struct FolderErrorTests {
    private let home = "/Users/anna"

    private func describe(_ path: String, _ code: Int32?, raw: String = "") -> FolderErrorView {
        describeFolderError(path: path, code: code, rawMessage: raw, home: home)
    }

    @Test func macOSSayingNoUnderDocumentsOffersFilesAndFolders() {
        let view = describe("/Users/anna/Documents", EPERM)
        #expect(view.kind == .protected)
        #expect(view.message == "Super Explorer can’t open “Documents” because macOS hasn’t given it access.")
        #expect(view.privacy == .filesAndFolders)
        #expect(view.hint?.contains("Files & Folders") == true)
    }

    @Test func everyFolderMacOSGuardsOffersFilesAndFolders() {
        for path in ["/Users/anna/Desktop", "/Users/anna/Downloads", "/Users/anna/Documents/Taxes/2026", "/Volumes/Backup", "/Volumes/Backup/Photos"] {
            #expect(describe(path, EPERM).privacy == .filesAndFolders, "\(path)")
        }
    }

    @Test func macOSSayingNoElsewhereOffersFullDiskAccess() {
        let view = describe("/Users/anna/Library/Mail", EPERM)
        #expect(view.kind == .protected)
        #expect(view.privacy == .fullDiskAccess)
        #expect(view.message == "Super Explorer can’t open “Mail” because macOS hasn’t given it access.")
        #expect(view.hint?.contains("Full Disk Access") == true)
    }

    @Test func aFolderNamedLikeAGuardedOneElsewhereIsNotGuarded() {
        #expect(describe("/Users/bob/Documents", EPERM).privacy == .fullDiskAccess, "somebody else's Documents")
        #expect(describe("/Users/anna/DocumentsOld", EPERM).privacy == .fullDiskAccess)
        #expect(describe("/Volumes", EPERM).privacy == .fullDiskAccess, "/Volumes itself is not a drive")
    }

    @Test func theFoldersOwnPermissionsAreSaidPlainly() {
        let view = describe("/Users/anna/Secret", EACCES)
        #expect(view.kind == .denied)
        #expect(view.message == "You don’t have permission to see the contents of “Secret”.")
        #expect(view.privacy == nil, "no button: Privacy settings cannot change what chmod says")
    }

    @Test func aFolderThatIsGoneSaysSo() {
        let view = describe("/Users/anna/Old Projects", ENOENT)
        #expect(view.kind == .gone)
        #expect(view.message == "“Old Projects” no longer exists.")
        #expect(view.privacy == nil)
    }

    @Test func aFileThatTookTheNameIsNotAFolder() {
        let view = describe("/Users/anna/notes", ENOTDIR)
        #expect(view.kind == .notFolder)
        #expect(view.message == "“notes” is a file, not a folder.")
    }

    @Test func anythingElseKeepsTheSystemsOwnWordsSmall() {
        let view = describe("/Users/anna/x", EIO, raw: "Input/output error")
        #expect(view.kind == .other)
        #expect(view.message == "Super Explorer can’t open “x”.")
        #expect(view.technical == "Input/output error")
        #expect(describe("/Users/anna/x", nil).technical == nil)
    }

    @Test func theRootIsCalledByItsDiskName() {
        #expect(describe("/", EACCES).message.contains("Macintosh HD"))
    }

    @Test func onlyThePrivacyPanesWeKnowCanBeOpened() {
        // the URLs are fixed: no folder name or path is ever part of one
        #expect(PrivacyPane.filesAndFolders.url.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")
        #expect(PrivacyPane.fullDiskAccess.url.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        #expect(PrivacyPane.allCases.count == 2)
        for path in ["/Users/anna/Documents/x?y#z", "/Volumes/a b", "/Users/anna/Library/Mail"] {
            let url = describe(path, EPERM).privacy?.url.absoluteString ?? ""
            #expect(url.hasPrefix("x-apple.systempreferences:com.apple.preference.security?Privacy_"))
            #expect(!url.contains(" ") && !url.contains("#"))
        }
    }

    // MARK: the errno behind a Foundation error

    private func cocoa(_ code: Int, underlying: NSError? = nil) -> NSError {
        NSError(domain: NSCocoaErrorDomain, code: code, userInfo: underlying.map { [NSUnderlyingErrorKey: $0] } ?? [:])
    }

    @Test func theUnderlyingPOSIXErrorTellsEPERMFromEACCES() {
        let posix: (Int32) -> NSError = { NSError(domain: NSPOSIXErrorDomain, code: Int($0)) }
        #expect(FolderErrors.posixCode(of: cocoa(NSFileReadNoPermissionError, underlying: posix(EPERM))) == EPERM)
        #expect(FolderErrors.posixCode(of: cocoa(NSFileReadNoPermissionError, underlying: posix(EACCES))) == EACCES)
        #expect(FolderErrors.posixCode(of: posix(ENOTDIR)) == ENOTDIR)
        #expect(FolderErrors.posixCode(of: cocoa(NSFileReadUnknownError, underlying: posix(ENOTDIR))) == ENOTDIR)
    }

    @Test func aCocoaCodeAloneIsTheBestGuess() {
        #expect(FolderErrors.posixCode(of: cocoa(NSFileReadNoPermissionError)) == EACCES)
        #expect(FolderErrors.posixCode(of: cocoa(NSFileReadNoSuchFileError)) == ENOENT)
        #expect(FolderErrors.posixCode(of: cocoa(NSFileNoSuchFileError)) == ENOENT)
        #expect(FolderErrors.posixCode(of: cocoa(NSFileReadUnknownError)) == nil)
    }

    @Test func theOldFileManagersNotFoundIsENOENT() {
        let fnf = NSError(domain: NSOSStatusErrorDomain, code: -43)
        #expect(FolderErrors.posixCode(of: cocoa(NSFileReadNoSuchFileError, underlying: fnf)) == ENOENT)
        #expect(FolderErrors.posixCode(of: NSError(domain: "Other", code: 5)) == nil)
    }

    @Test func goneMeansTheFolderIsNotThereAnyMore() {
        #expect(FolderErrors.isGone(ENOENT) && FolderErrors.isGone(ENOTDIR))
        #expect(!FolderErrors.isGone(EPERM) && !FolderErrors.isGone(EACCES) && !FolderErrors.isGone(nil))
    }

    @Test func realListingFailuresCarryTheirErrno() throws {
        let base = URL(fileURLWithPath: "/private/tmp/se-R1-errors-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: base.appendingPathComponent("Locked"), withIntermediateDirectories: true)
        try "x".write(to: base.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: base.appendingPathComponent("Locked").path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.appendingPathComponent("Locked").path)
            try? fm.removeItem(at: base)
        }
        func code(_ name: String) -> Int32? {
            do { _ = try DirectoryLister.listSync(base.appendingPathComponent(name)); return nil } catch { return FolderErrors.posixCode(of: error) }
        }
        #expect(code("Locked") == EACCES)
        #expect(code("missing") == ENOENT)
        #expect(code("file") == ENOTDIR)
    }
}

@Suite("R1 test seams (SE_E2E only)")
struct AtHomeEnvironmentTests {
    @Test func nothingIsOnWithoutE2E() {
        let env = AtHomeEnvironment(env: ["SE_FAKE_EPERM": "/a", "SE_VANISHED_SETTLE_MS": "5", "SE_E2E_OPEN_ON_LAUNCH": "[\"/a\"]"])
        #expect(env == AtHomeEnvironment())
        #expect(!env.failsWithPermissionDenied(URL(fileURLWithPath: "/a")))
        #expect(env.settleMilliseconds == 600)
    }

    @Test func aFakeFolderAndEverythingInsideItFailWithEPERM() {
        let env = AtHomeEnvironment(env: ["SE_E2E": "1", "SE_FAKE_EPERM": "/fx/Documents:/fx/Other"])
        #expect(env.failsWithPermissionDenied(URL(fileURLWithPath: "/fx/Documents")))
        #expect(env.failsWithPermissionDenied(URL(fileURLWithPath: "/fx/Documents/Taxes/2026")))
        #expect(env.failsWithPermissionDenied(URL(fileURLWithPath: "/fx/Other")))
        #expect(!env.failsWithPermissionDenied(URL(fileURLWithPath: "/fx/DocumentsOld")))
        #expect(!env.failsWithPermissionDenied(URL(fileURLWithPath: "/fx")))
    }

    @Test func theFakeErrorReadsLikeARealOne() {
        let error = AtHomeEnvironment.permissionDeniedError(for: URL(fileURLWithPath: "/fx/Documents"))
        #expect(FolderErrors.posixCode(of: error) == EPERM)
    }

    @Test func theSettleAndTheLaunchDeliveryAreRead() {
        let env = AtHomeEnvironment(env: ["SE_E2E": "1", "SE_VANISHED_SETTLE_MS": "25", "SE_E2E_OPEN_ON_LAUNCH": "[\"/a\",\"/b c\"]"])
        #expect(env.settleMilliseconds == 25)
        #expect(env.openOnLaunch.map(\.path) == ["/a", "/b c"])
        #expect(AtHomeEnvironment(env: ["SE_E2E": "1", "SE_E2E_OPEN_ON_LAUNCH": "not json"]).openOnLaunch.isEmpty)
    }
}
