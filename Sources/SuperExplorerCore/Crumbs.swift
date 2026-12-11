import Foundation

/// One step of the path shown in the status bar's centre ("Macintosh HD › Users › me › Projects").
public struct Crumb: Sendable, Equatable {
    public var label: String
    /// The folder this crumb opens.
    public var url: URL

    public init(label: String, url: URL) {
        self.label = label
        self.url = url
    }
}

public enum Crumbs {
    /// The folders from the volume down to `folder`: `/` is `rootName` ("Macintosh HD"), and a path under `/Volumes/X` starts
    /// at X (Hap's `breadcrumbsOf`). `/Users/me/Projects` → [Macintosh HD, Users, me, Projects].
    public static func folders(of folder: URL, rootName: String) -> [Crumb] {
        let parts = PathUtil.normalize(folder.path).split(separator: "/").map(String.init)
        var crumbs: [Crumb] = []
        var current: String
        var rest: ArraySlice<String>
        if parts.count >= 2, parts[0] == "Volumes" {
            current = "/Volumes/" + parts[1]
            crumbs.append(Crumb(label: parts[1], url: PathUtil.url(current)))
            rest = parts.dropFirst(2)
        } else {
            current = ""
            crumbs.append(Crumb(label: rootName, url: PathUtil.url("/")))
            rest = parts[...]
        }
        for part in rest {
            current += "/" + part
            crumbs.append(Crumb(label: part, url: PathUtil.url(current)))
        }
        return crumbs
    }
}
