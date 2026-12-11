import Foundation

/// Kind labels by extension. The listing prefers the system's own localized type description (what Finder shows);
/// this table is the fallback (and what unit tests pin) — ported from Hap's `src/shared/kinds.ts`.
public enum Kinds {
    /// Lowercase extension without the dot. Dotfiles like `.gitignore` have no extension.
    public static func ext(of name: String) -> String {
        guard let i = name.lastIndex(of: "."), i != name.startIndex else { return "" }
        let after = name.index(after: i)
        guard after != name.endIndex else { return "" }
        return String(name[after...]).lowercased()
    }

    static let table: [String: String] = [
        // documents
        "pdf": "PDF document", "md": "Markdown", "markdown": "Markdown", "txt": "Plain text", "rtf": "Rich text",
        "doc": "Word document", "docx": "Word document", "pages": "Pages document",
        "ppt": "PowerPoint presentation", "pptx": "PowerPoint presentation", "key": "Keynote presentation",
        "xls": "Spreadsheet", "xlsx": "Spreadsheet", "numbers": "Numbers spreadsheet", "csv": "CSV document",
        "tsv": "TSV document", "log": "Log file",
        // code
        "ts": "TypeScript", "tsx": "TypeScript React", "js": "JavaScript", "jsx": "JavaScript React",
        "mjs": "JavaScript", "cjs": "JavaScript", "json": "JSON", "html": "HTML document", "htm": "HTML document",
        "css": "CSS stylesheet", "scss": "Sass stylesheet", "xml": "XML", "yml": "YAML", "yaml": "YAML",
        "toml": "TOML", "sql": "SQL", "py": "Python script", "rb": "Ruby script", "go": "Go source",
        "rs": "Rust source", "swift": "Swift source", "java": "Java source", "kt": "Kotlin source",
        "c": "C source", "h": "C header", "cpp": "C++ source", "sh": "Shell script", "zsh": "Shell script",
        "bash": "Shell script",
        // images
        "jpg": "JPEG image", "jpeg": "JPEG image", "png": "PNG image", "gif": "GIF image", "webp": "WebP image",
        "svg": "SVG image", "heic": "HEIC image", "tiff": "TIFF image", "tif": "TIFF image", "bmp": "BMP image",
        "ico": "Icon image",
        // video / audio
        "mp4": "MPEG-4 movie", "m4v": "MPEG-4 movie", "mov": "QuickTime movie", "mkv": "Matroska video",
        "avi": "AVI movie", "webm": "WebM video", "mp3": "MP3 audio", "m4a": "MPEG-4 audio", "wav": "WAV audio",
        "aac": "AAC audio", "flac": "FLAC audio", "ogg": "Ogg audio", "opus": "Opus audio", "aif": "AIFF audio",
        "aiff": "AIFF audio", "aifc": "AIFF-C audio", "caf": "Core Audio file",
        // archives / disk images
        "zip": "ZIP archive", "tar": "TAR archive", "gz": "GZip archive", "tgz": "GZip archive",
        "rar": "RAR archive", "7z": "7-Zip archive", "dmg": "Disk image", "iso": "Disk image",
        // misc
        "app": "Application", "pkg": "Installer package", "ttf": "Font", "otf": "Font",
    ]

    /// Finder-style kind label from the name alone.
    public static func kind(forName name: String, isDirectory: Bool, isPackage: Bool = false) -> String {
        if isPackage { return Packages.kind(forName: name) ?? "Package" }
        if isDirectory { return "Folder" }
        let ext = ext(of: name)
        if let known = table[ext] { return known }
        return ext.isEmpty ? "Document" : "\(ext.uppercased()) file"
    }
}
