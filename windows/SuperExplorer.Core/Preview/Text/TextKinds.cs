namespace SuperExplorer.Core;

/// <summary>The languages the preview colours (the Mac's 28). <see cref="Plain"/> = no colouring.</summary>
public enum SyntaxLanguage
{
    Plain, Swift, JavaScript, TypeScript, Python, Json, Yaml, Shell, Html, Xml, Css, Markdown,
    C, Cpp, ObjC, Java, Kotlin, CSharp, Go, Rust, Ruby, Php, Lua, Sql, Ini, Diff, Dockerfile, Makefile,
}

public enum TextKindType
{
    /// <summary>Source: syntax colours and line numbers.</summary>
    Code,
    /// <summary>Rendered (headings, lists, tables…) with a Rendered / Source switch.</summary>
    Markdown,
    /// <summary>Plain text: a selectable, scrollable text view.</summary>
    Text,
}

/// <summary>What the preview knows about a text-like file before it reads a byte.</summary>
/// <param name="Label">"C#", "Shell script", "Markdown": the accessibility label and the test state.</param>
/// <param name="Guessed">No extension or an unknown name: it might be binary, so the renderer sniffs before it commits.</param>
public sealed record TextKind(TextKindType Type, SyntaxLanguage Language, string Label, bool Guessed = false);

/// <summary>
/// Which files the text preview claims. Pure: <c>Match</c> of a preview renderer runs on the UI thread at every selection change, so
/// nothing here touches the disk.
/// </summary>
public static class TextKinds
{
    /// <summary>The renderer's scores (the image renderer is 20, the pane's info card is the fallback below everything).</summary>
    public static class Score
    {
        public const int Code = 15;
        public const int Markdown = 15;
        public const int Text = 5;
        /// <summary>Low on purpose: a richer HTML renderer beats it, and until one exists the source is still readable.</summary>
        public const int Html = 8;
    }

    private static readonly (SyntaxLanguage, string) Shell = (SyntaxLanguage.Shell, "Shell script");
    private static readonly (SyntaxLanguage, string) Ruby = (SyntaxLanguage.Ruby, "Ruby");
    private static readonly (SyntaxLanguage, string) Config = (SyntaxLanguage.Ini, "Config");
    private static readonly (SyntaxLanguage, string) Xml = (SyntaxLanguage.Xml, "XML");

    /// <summary>Lower-case extension → language and label.</summary>
    private static readonly Dictionary<string, (SyntaxLanguage Language, string Label)> ByExtension = new()
    {
        ["ts"] = (SyntaxLanguage.TypeScript, "TypeScript"), ["tsx"] = (SyntaxLanguage.TypeScript, "TypeScript React"),
        ["mts"] = (SyntaxLanguage.TypeScript, "TypeScript"), ["cts"] = (SyntaxLanguage.TypeScript, "TypeScript"),
        ["js"] = (SyntaxLanguage.JavaScript, "JavaScript"), ["jsx"] = (SyntaxLanguage.JavaScript, "JavaScript React"),
        ["mjs"] = (SyntaxLanguage.JavaScript, "JavaScript"), ["cjs"] = (SyntaxLanguage.JavaScript, "JavaScript"),
        ["json"] = (SyntaxLanguage.Json, "JSON"), ["jsonc"] = (SyntaxLanguage.Json, "JSON"), ["json5"] = (SyntaxLanguage.Json, "JSON"),
        ["geojson"] = (SyntaxLanguage.Json, "GeoJSON"),
        ["css"] = (SyntaxLanguage.Css, "CSS"), ["scss"] = (SyntaxLanguage.Css, "Sass"), ["sass"] = (SyntaxLanguage.Css, "Sass"),
        ["less"] = (SyntaxLanguage.Css, "Less"),
        ["py"] = (SyntaxLanguage.Python, "Python"), ["pyw"] = (SyntaxLanguage.Python, "Python"), ["pyi"] = (SyntaxLanguage.Python, "Python"),
        ["rb"] = Ruby, ["rake"] = Ruby, ["gemspec"] = Ruby, ["podspec"] = Ruby,
        ["go"] = (SyntaxLanguage.Go, "Go"), ["rs"] = (SyntaxLanguage.Rust, "Rust"), ["java"] = (SyntaxLanguage.Java, "Java"),
        ["scala"] = (SyntaxLanguage.Java, "Scala"), ["groovy"] = (SyntaxLanguage.Java, "Groovy"), ["gradle"] = (SyntaxLanguage.Java, "Gradle"),
        ["kt"] = (SyntaxLanguage.Kotlin, "Kotlin"), ["kts"] = (SyntaxLanguage.Kotlin, "Kotlin"), ["swift"] = (SyntaxLanguage.Swift, "Swift"),
        ["c"] = (SyntaxLanguage.C, "C"), ["h"] = (SyntaxLanguage.C, "C header"),
        ["cpp"] = (SyntaxLanguage.Cpp, "C++"), ["cc"] = (SyntaxLanguage.Cpp, "C++"), ["cxx"] = (SyntaxLanguage.Cpp, "C++"),
        ["hpp"] = (SyntaxLanguage.Cpp, "C++ header"), ["hh"] = (SyntaxLanguage.Cpp, "C++ header"), ["hxx"] = (SyntaxLanguage.Cpp, "C++ header"),
        ["m"] = (SyntaxLanguage.ObjC, "Objective-C"), ["mm"] = (SyntaxLanguage.ObjC, "Objective-C++"),
        ["cs"] = (SyntaxLanguage.CSharp, "C#"), ["dart"] = (SyntaxLanguage.Java, "Dart"),
        ["php"] = (SyntaxLanguage.Php, "PHP"), ["lua"] = (SyntaxLanguage.Lua, "Lua"),
        ["sh"] = Shell, ["zsh"] = Shell, ["bash"] = Shell, ["ksh"] = Shell, ["command"] = Shell,
        ["fish"] = (SyntaxLanguage.Shell, "Fish script"),
        // Windows' own scripts: no tokenizer of their own, the shell scanner's comments, strings and variables read well enough
        ["bat"] = (SyntaxLanguage.Shell, "Batch file"), ["cmd"] = (SyntaxLanguage.Shell, "Batch file"),
        ["ps1"] = (SyntaxLanguage.Shell, "PowerShell script"), ["psm1"] = (SyntaxLanguage.Shell, "PowerShell module"),
        ["psd1"] = (SyntaxLanguage.Shell, "PowerShell data"),
        ["yml"] = (SyntaxLanguage.Yaml, "YAML"), ["yaml"] = (SyntaxLanguage.Yaml, "YAML"),
        ["toml"] = (SyntaxLanguage.Ini, "TOML"), ["ini"] = (SyntaxLanguage.Ini, "INI"), ["conf"] = Config, ["cfg"] = Config,
        ["properties"] = (SyntaxLanguage.Ini, "Properties"), ["inf"] = (SyntaxLanguage.Ini, "Setup information"),
        ["reg"] = (SyntaxLanguage.Ini, "Registry file"),
        ["xml"] = Xml, ["plist"] = (SyntaxLanguage.Xml, "Property list"), ["xsd"] = Xml, ["xsl"] = (SyntaxLanguage.Xml, "XSLT"),
        ["xslt"] = (SyntaxLanguage.Xml, "XSLT"), ["xaml"] = (SyntaxLanguage.Xml, "XAML"), ["csproj"] = (SyntaxLanguage.Xml, "C# project"),
        ["vbproj"] = (SyntaxLanguage.Xml, "VB project"), ["props"] = (SyntaxLanguage.Xml, "MSBuild file"),
        ["targets"] = (SyntaxLanguage.Xml, "MSBuild file"), ["resx"] = (SyntaxLanguage.Xml, "Resources"),
        ["manifest"] = Xml, ["config"] = (SyntaxLanguage.Xml, "Config"), ["xlf"] = Xml, ["nuspec"] = Xml,
        ["sql"] = (SyntaxLanguage.Sql, "SQL"), ["graphql"] = (SyntaxLanguage.Java, "GraphQL"), ["gql"] = (SyntaxLanguage.Java, "GraphQL"),
        ["vue"] = (SyntaxLanguage.Html, "Vue"), ["svelte"] = (SyntaxLanguage.Html, "Svelte"),
        ["diff"] = (SyntaxLanguage.Diff, "Diff"), ["patch"] = (SyntaxLanguage.Diff, "Patch"),
    };

    /// <summary>Whole-name matches (lower-case), for files without a useful extension.</summary>
    private static readonly Dictionary<string, (SyntaxLanguage Language, string Label)> ByName = new()
    {
        ["dockerfile"] = (SyntaxLanguage.Dockerfile, "Dockerfile"), ["makefile"] = (SyntaxLanguage.Makefile, "Makefile"),
        ["gnumakefile"] = (SyntaxLanguage.Makefile, "Makefile"),
        ["gemfile"] = Ruby, ["rakefile"] = Ruby, ["podfile"] = Ruby, ["vagrantfile"] = Ruby, ["brewfile"] = Ruby, ["fastfile"] = Ruby,
        [".gitignore"] = (SyntaxLanguage.Ini, "Git ignore"), [".gitattributes"] = (SyntaxLanguage.Ini, "Git attributes"),
        [".dockerignore"] = (SyntaxLanguage.Ini, "Docker ignore"), [".npmignore"] = (SyntaxLanguage.Ini, "npm ignore"),
        [".editorconfig"] = (SyntaxLanguage.Ini, "EditorConfig"), [".npmrc"] = (SyntaxLanguage.Ini, "npm config"),
        [".zshrc"] = Shell, [".zshenv"] = Shell, [".zprofile"] = Shell, [".zlogin"] = Shell, [".bashrc"] = Shell,
        [".bash_profile"] = Shell, [".profile"] = Shell,
    };

    private static readonly HashSet<string> MarkdownExtensions = ["md", "markdown", "mdown", "mkd", "mkdn", "mdx", "rmd"];
    private static readonly HashSet<string> HtmlExtensions = ["html", "htm", "xhtml"];
    private static readonly Dictionary<string, string> TextExtensions = new()
    {
        ["txt"] = "Plain text", ["text"] = "Plain text", ["log"] = "Log file", ["out"] = "Plain text", ["nfo"] = "Plain text",
    };
    /// <summary>Spreadsheet-like text (the sheet renderer shows these as a table) and picture formats that merely happen to be text.</summary>
    private static readonly HashSet<string> NeverClaimed = ["csv", "tsv", "svg", "rtf", "rtfd", "webarchive"];

    /// <summary>The kind of text file this is, or null when the text preview must not claim it.</summary>
    public static TextKind? Classify(string name, string extension, bool isDirectory = false)
    {
        if (isDirectory) return null;
        var lowerName = name.ToLowerInvariant();
        var ext = extension.TrimStart('.').ToLowerInvariant();
        if (NeverClaimed.Contains(ext)) return null;
        if (MarkdownExtensions.Contains(ext)) return new TextKind(TextKindType.Markdown, SyntaxLanguage.Markdown, "Markdown");
        if (ByName.TryGetValue(lowerName, out var named)) return new TextKind(TextKindType.Code, named.Language, named.Label);
        if (lowerName == ".env" || lowerName.StartsWith(".env.", StringComparison.Ordinal) || ext == "env")
            return new TextKind(TextKindType.Code, SyntaxLanguage.Ini, "Environment file");
        if (lowerName.StartsWith("dockerfile.", StringComparison.Ordinal))
            return new TextKind(TextKindType.Code, SyntaxLanguage.Dockerfile, "Dockerfile");
        if (HtmlExtensions.Contains(ext)) return new TextKind(TextKindType.Code, SyntaxLanguage.Html, "HTML");
        if (ByExtension.TryGetValue(ext, out var known)) return new TextKind(TextKindType.Code, known.Language, known.Label);
        if (TextExtensions.TryGetValue(ext, out var label)) return new TextKind(TextKindType.Text, SyntaxLanguage.Plain, label);
        // No extension at all (LICENSE, README, Procfile…): probably text; the renderer sniffs for binary data before it commits.
        if (ext.Length == 0) return new TextKind(TextKindType.Text, SyntaxLanguage.Plain, "Plain text", Guessed: true);
        return null;
    }

    /// <summary>The score for the renderer contribution: 0 = not a text file.</summary>
    public static int ScoreOf(string name, string extension, bool isDirectory = false) =>
        Classify(name, extension, isDirectory) is not { } kind ? 0
        : kind.Type switch
        {
            TextKindType.Markdown => Score.Markdown,
            TextKindType.Text => Score.Text,
            _ => kind.Language == SyntaxLanguage.Html ? Score.Html : Score.Code,
        };

    /// <summary>The language a fenced code block names (```js, ```sh …); null for one the preview does not colour.</summary>
    public static SyntaxLanguage? FromFence(string info)
    {
        var first = info.Split([' ', '\t', '{', ','], StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? "";
        return first.ToLowerInvariant() switch
        {
            "swift" => SyntaxLanguage.Swift,
            "js" or "javascript" or "jsx" or "mjs" or "node" => SyntaxLanguage.JavaScript,
            "ts" or "typescript" or "tsx" => SyntaxLanguage.TypeScript,
            "py" or "python" or "python3" => SyntaxLanguage.Python,
            "json" or "jsonc" or "json5" => SyntaxLanguage.Json,
            "yaml" or "yml" => SyntaxLanguage.Yaml,
            "sh" or "bash" or "zsh" or "shell" or "console" or "fish" or "bat" or "cmd" or "powershell" or "ps1" or "pwsh" => SyntaxLanguage.Shell,
            "html" or "htm" or "vue" or "svelte" => SyntaxLanguage.Html,
            "xml" or "plist" or "svg" or "xaml" => SyntaxLanguage.Xml,
            "css" or "scss" or "sass" or "less" => SyntaxLanguage.Css,
            "md" or "markdown" => SyntaxLanguage.Markdown,
            "c" or "h" => SyntaxLanguage.C,
            "cpp" or "c++" or "cc" or "hpp" or "cxx" => SyntaxLanguage.Cpp,
            "objc" or "objective-c" or "objectivec" or "m" or "mm" => SyntaxLanguage.ObjC,
            "java" or "scala" or "groovy" => SyntaxLanguage.Java,
            "kotlin" or "kt" => SyntaxLanguage.Kotlin,
            "cs" or "csharp" or "c#" => SyntaxLanguage.CSharp,
            "go" or "golang" => SyntaxLanguage.Go,
            "rust" or "rs" => SyntaxLanguage.Rust,
            "ruby" or "rb" => SyntaxLanguage.Ruby,
            "php" => SyntaxLanguage.Php,
            "lua" => SyntaxLanguage.Lua,
            "sql" => SyntaxLanguage.Sql,
            "toml" or "ini" or "conf" or "properties" => SyntaxLanguage.Ini,
            "diff" or "patch" => SyntaxLanguage.Diff,
            "dockerfile" or "docker" => SyntaxLanguage.Dockerfile,
            "makefile" or "make" => SyntaxLanguage.Makefile,
            _ => null,
        };
    }
}
