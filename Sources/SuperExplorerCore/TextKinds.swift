import Foundation
import UniformTypeIdentifiers

// Which files the text preview claims and how it reads them (Hap's `textKinds.ts`). Pure: `match` of a preview renderer runs on
// the main thread for every selection change, so nothing here touches the disk.

/// The languages the preview colours. `plain` = no colouring.
public enum SyntaxLanguage: String, Sendable, CaseIterable {
    case plain, swift, javascript, typescript, python, json, yaml, shell, html, xml, css, markdown
    case c, cpp, objc, java, kotlin, csharp, go, rust, ruby, php, lua, sql, ini, diff, dockerfile, makefile
}

public enum TextKindType: String, Sendable {
    /// Source: syntax colours and line numbers.
    case code
    /// Rendered (headings, lists, tables…) with a Rendered / Source switch.
    case markdown
    /// Plain text: a selectable, scrollable text view.
    case text
}

/// What the preview knows about a text-like file before it reads a byte.
public struct TextKind: Equatable, Sendable {
    public var type: TextKindType
    public var language: SyntaxLanguage
    /// "Swift", "Shell script", "Markdown" — the accessibility label and the test state; the pane's own subtitle says the system's kind.
    public var label: String
    /// An extension-less or unknown-name file: it might be binary, so the renderer sniffs before it commits to showing text.
    public var guessed: Bool

    public init(type: TextKindType, language: SyntaxLanguage, label: String, guessed: Bool = false) {
        self.type = type
        self.language = language
        self.label = label
        self.guessed = guessed
    }
}

public enum TextKinds {
    /// The renderer's scores (the image renderer is 20, the info card is the fallback below everything). HTML is claimed low on
    /// purpose: a richer HTML renderer (P4's web view) beats it, and until one exists the source is still readable.
    public enum Score {
        public static let code = 15
        public static let markdown = 15
        public static let text = 5
        public static let html = 8
    }

    private typealias Entry = (SyntaxLanguage, String)
    private static let shell: Entry = (.shell, "Shell script")
    private static let ruby: Entry = (.ruby, "Ruby")
    private static let ini: Entry = (.ini, "Config")

    /// Lowercase extension → language and label.
    private static let codeByExtension: [String: Entry] = [
        "ts": (.typescript, "TypeScript"), "tsx": (.typescript, "TypeScript React"), "mts": (.typescript, "TypeScript"),
        "cts": (.typescript, "TypeScript"),
        "js": (.javascript, "JavaScript"), "jsx": (.javascript, "JavaScript React"), "mjs": (.javascript, "JavaScript"),
        "cjs": (.javascript, "JavaScript"),
        "json": (.json, "JSON"), "jsonc": (.json, "JSON"), "json5": (.json, "JSON"), "geojson": (.json, "GeoJSON"),
        "css": (.css, "CSS"), "scss": (.css, "Sass"), "sass": (.css, "Sass"), "less": (.css, "Less"),
        "py": (.python, "Python"), "pyw": (.python, "Python"), "pyi": (.python, "Python"),
        "rb": ruby, "rake": ruby, "gemspec": ruby, "podspec": ruby,
        "go": (.go, "Go"), "rs": (.rust, "Rust"), "java": (.java, "Java"), "scala": (.java, "Scala"), "groovy": (.java, "Groovy"),
        "gradle": (.java, "Gradle"), "kt": (.kotlin, "Kotlin"), "kts": (.kotlin, "Kotlin"), "swift": (.swift, "Swift"),
        "c": (.c, "C"), "h": (.c, "C header"), "cpp": (.cpp, "C++"), "cc": (.cpp, "C++"), "cxx": (.cpp, "C++"),
        "hpp": (.cpp, "C++ header"), "hh": (.cpp, "C++ header"), "hxx": (.cpp, "C++ header"),
        "m": (.objc, "Objective-C"), "mm": (.objc, "Objective-C++"), "cs": (.csharp, "C#"), "dart": (.java, "Dart"),
        "php": (.php, "PHP"), "lua": (.lua, "Lua"),
        "sh": shell, "zsh": shell, "bash": shell, "ksh": shell, "fish": (.shell, "Fish script"), "command": shell,
        "yml": (.yaml, "YAML"), "yaml": (.yaml, "YAML"),
        "toml": (.ini, "TOML"), "ini": (.ini, "INI"), "conf": ini, "cfg": ini, "properties": (.ini, "Properties"),
        "xml": (.xml, "XML"), "plist": (.xml, "Property list"), "xsd": (.xml, "XML"), "xsl": (.xml, "XSLT"), "xslt": (.xml, "XSLT"),
        "storyboard": (.xml, "Storyboard"), "xib": (.xml, "Interface Builder"), "entitlements": (.xml, "Property list"),
        "sql": (.sql, "SQL"), "graphql": (.java, "GraphQL"), "gql": (.java, "GraphQL"),
        "vue": (.html, "Vue"), "svelte": (.html, "Svelte"),
        "diff": (.diff, "Diff"), "patch": (.diff, "Patch"),
    ]

    /// Whole-name matches (lowercase), for files without a useful extension.
    private static let codeByName: [String: Entry] = [
        "dockerfile": (.dockerfile, "Dockerfile"), "makefile": (.makefile, "Makefile"), "gnumakefile": (.makefile, "Makefile"),
        "gemfile": ruby, "rakefile": ruby, "podfile": ruby, "vagrantfile": ruby, "brewfile": ruby, "fastfile": ruby,
        ".gitignore": (.ini, "Git ignore"), ".gitattributes": (.ini, "Git attributes"), ".dockerignore": (.ini, "Docker ignore"),
        ".npmignore": (.ini, "npm ignore"), ".editorconfig": (.ini, "EditorConfig"), ".npmrc": (.ini, "npm config"),
        ".zshrc": shell, ".zshenv": shell, ".zprofile": shell, ".zlogin": shell, ".bashrc": shell, ".bash_profile": shell,
        ".profile": shell,
    ]

    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdx", "rmd"]
    private static let htmlExtensions: Set<String> = ["html", "htm", "xhtml"]
    private static let textExtensions: [String: String] = ["txt": "Plain text", "text": "Plain text", "log": "Log file", "out": "Plain text", "nfo": "Plain text"]
    /// Spreadsheet-like text (P5 shows these as a table) and picture formats that merely happen to be text.
    private static let neverClaimed: Set<String> = ["csv", "tsv", "svg", "rtf", "rtfd", "webarchive"]

    /// The kind of text file this is, or `nil` when the text preview must not claim it. `contentType` is the system's type
    /// identifier (a listing always carries one) and only matters for extensions the tables above do not know.
    public static func classify(name: String, ext: String, contentType: String? = nil, isDirectory: Bool = false) -> TextKind? {
        if isDirectory { return nil }
        let lowerName = name.lowercased()
        let lowerExt = ext.lowercased()
        if neverClaimed.contains(lowerExt) { return nil }
        if markdownExtensions.contains(lowerExt) { return TextKind(type: .markdown, language: .markdown, label: "Markdown") }
        if let entry = codeByName[lowerName] { return TextKind(type: .code, language: entry.0, label: entry.1) }
        if lowerName == ".env" || lowerName.hasPrefix(".env.") || lowerExt == "env" {
            return TextKind(type: .code, language: .ini, label: "Environment file")
        }
        if lowerName.hasPrefix("dockerfile.") { return TextKind(type: .code, language: .dockerfile, label: "Dockerfile") }
        if htmlExtensions.contains(lowerExt) { return TextKind(type: .code, language: .html, label: "HTML") }
        if let entry = codeByExtension[lowerExt] { return TextKind(type: .code, language: entry.0, label: entry.1) }
        if let label = textExtensions[lowerExt] { return TextKind(type: .text, language: .plain, label: label) }

        // No extension at all (LICENSE, README, Procfile, a script called `deploy`…): probably text — the renderer sniffs for
        // binary data before it commits.
        if lowerExt.isEmpty { return TextKind(type: .text, language: .plain, label: "Plain text", guessed: true) }

        // An extension the tables do not know: believe the system's type when it says source code or plain text.
        if let id = contentType, let type = UTType(id) {
            if type.conforms(to: .sourceCode) { return TextKind(type: .code, language: .plain, label: "Source code") }
            if type.conforms(to: .plainText) || type.conforms(to: .json) { return TextKind(type: .text, language: .plain, label: "Plain text") }
        }
        return nil
    }

    /// The score for `previewRenderers`: 0 = not a text file.
    public static func score(name: String, ext: String, contentType: String? = nil, isDirectory: Bool = false) -> Int {
        guard let kind = classify(name: name, ext: ext, contentType: contentType, isDirectory: isDirectory) else { return 0 }
        switch kind.type {
        case .markdown: return Score.markdown
        case .text: return Score.text
        case .code: return kind.language == .html ? Score.html : Score.code
        }
    }
}
