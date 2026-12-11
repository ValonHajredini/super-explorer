import Foundation

/// Packages (macOS "bundles"): directories Finder shows and opens as ONE item — `Safari.app`, `Proj.xcodeproj`,
/// `Photos Library.photoslibrary`. To the user a package is a FILE: double-click launches / opens it; only
/// "Show Package Contents" goes inside. Told by extension alone (no syscall), so a 20,000-entry listing costs nothing.
///
/// Ported from Hap's `src/shared/packages.ts`. A `.framework`, `.xcframework`, `.lproj` or `.xcassets` is NOT a
/// package: Finder shows those as folders.
public enum Packages {
    /// The `kind` label of each package extension (lowercase, no dot).
    public static let kinds: [String: String] = [
        "app": "Application",
        "xcodeproj": "Xcode Project",
        "xcworkspace": "Xcode Workspace",
        "playground": "Swift Playground",
        "photoslibrary": "Photos Library",
        "photolibrary": "Photo Library",
        "rtfd": "Rich Text Document",
        "pages": "Pages document",
        "numbers": "Numbers spreadsheet",
        "key": "Keynote presentation",
        "bundle": "Bundle",
        "plugin": "Plug-in",
        "kext": "Kernel Extension",
        "appex": "App Extension",
        "dext": "Driver Extension",
        "systemextension": "System Extension",
        "xpc": "XPC Service",
        "prefpane": "Preference Pane",
        "saver": "Screen Saver",
        "qlgenerator": "Quick Look Generator",
        "mdimporter": "Spotlight Importer",
        "scptd": "Script Bundle",
        "wdgt": "Widget",
        "workflow": "Automator Workflow",
        "dsym": "Debug Symbols",
        "docset": "Documentation Set",
        "sparsebundle": "Sparse Bundle Disk Image",
        "pkg": "Installer package",
        "mpkg": "Installer package",
        "xcarchive": "Xcode Archive",
        "xcdatamodeld": "Core Data Model",
        "nib": "Interface Builder Document",
        "storyboardc": "Compiled Storyboard",
        "download": "Safari Download",
        "musiclibrary": "Music Library",
        "tvlibrary": "TV Library",
        "imovielibrary": "iMovie Library",
        "fcpbundle": "Final Cut Library",
        "logicx": "Logic Pro Project",
        "band": "GarageBand Project",
    ]

    /// Lowercase extensions of the directories that count as packages.
    public static let extensions: Set<String> = Set(kinds.keys)

    /// Is a directory with this name a package? (The caller knows it is a directory.)
    public static func isPackageName(_ name: String) -> Bool {
        extensions.contains(Kinds.ext(of: name))
    }

    /// "Application", "Xcode Project"…; "Package" for an extension without a label; `nil` when `name` is no package name.
    public static func kind(forName name: String) -> String? {
        let ext = Kinds.ext(of: name)
        guard extensions.contains(ext) else { return nil }
        return kinds[ext] ?? "Package"
    }

    /// An application bundle (`.app`)?
    public static func isApplication(name: String, isPackage: Bool) -> Bool {
        isPackage && Kinds.ext(of: name) == "app"
    }
}
