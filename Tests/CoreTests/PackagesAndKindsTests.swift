import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Packages and kinds")
struct PackagesAndKindsTests {
    @Test func packageExtensionsAreRecognised() {
        for name in ["Safari.app", "Proj.xcodeproj", "Lib.photoslibrary", "X.BUNDLE", "Thing.plugin", "A.pkg"] {
            #expect(Packages.isPackageName(name), "\(name) should be a package")
        }
    }

    @Test func foldersAndFrameworksAreNotPackages() {
        for name in ["Documents", "Foo.framework", "Foo.xcframework", "en.lproj", "Assets.xcassets", "app", ".app", "notes.txt"] {
            #expect(!Packages.isPackageName(name), "\(name) should not be a package")
        }
    }

    @Test func packageKinds() {
        #expect(Packages.kind(forName: "Safari.app") == "Application")
        #expect(Packages.kind(forName: "P.xcodeproj") == "Xcode Project")
        #expect(Packages.kind(forName: "plain") == nil)
        #expect(Packages.isApplication(name: "A.app", isPackage: true))
        #expect(!Packages.isApplication(name: "A.bundle", isPackage: true))
    }

    @Test func extensions() {
        #expect(Kinds.ext(of: "Report.PDF") == "pdf")
        #expect(Kinds.ext(of: "archive.tar.gz") == "gz")
        #expect(Kinds.ext(of: ".gitignore") == "")
        #expect(Kinds.ext(of: "trailing.") == "")
        #expect(Kinds.ext(of: "noext") == "")
    }

    @Test func fallbackKinds() {
        #expect(Kinds.kind(forName: "a.pdf", isDirectory: false) == "PDF document")
        #expect(Kinds.kind(forName: "notes.md", isDirectory: false) == "Markdown")
        #expect(Kinds.kind(forName: "x.weird", isDirectory: false) == "WEIRD file")
        #expect(Kinds.kind(forName: "README", isDirectory: false) == "Document")
        #expect(Kinds.kind(forName: "Folder", isDirectory: true) == "Folder")
        #expect(Kinds.kind(forName: "Foo.app", isDirectory: false, isPackage: true) == "Application")
    }
}
