using System.Diagnostics;
using System.Text;

namespace SuperExplorer.Core.Tests;

// w_32 — the text preview's pure rules: which files it claims, how it reads them, the syntax tokenizer, the Markdown model.

public class TextKindsTests
{
    private static TextKind? Kind(string name) => TextKinds.Classify(name, Kinds.ExtensionOf(name));

    [Fact]
    public void SourceFilesAreCodeWithTheirLanguage()
    {
        Assert.Equal(SyntaxLanguage.Swift, Kind("main.swift")?.Language);
        Assert.Equal(SyntaxLanguage.TypeScript, Kind("App.tsx")?.Language);
        Assert.Equal(SyntaxLanguage.JavaScript, Kind("index.mjs")?.Language);
        Assert.Equal(SyntaxLanguage.Python, Kind("setup.py")?.Language);
        Assert.Equal(SyntaxLanguage.Json, Kind("data.json")?.Language);
        Assert.Equal(SyntaxLanguage.Yaml, Kind("ci.yml")?.Language);
        Assert.Equal(SyntaxLanguage.Shell, Kind("backup.sh")?.Language);
        Assert.Equal(SyntaxLanguage.Css, Kind("style.css")?.Language);
        Assert.Equal(SyntaxLanguage.Go, Kind("main.go")?.Language);
        Assert.Equal(SyntaxLanguage.Rust, Kind("lib.rs")?.Language);
        Assert.Equal(SyntaxLanguage.Ruby, Kind("app.rb")?.Language);
        Assert.Equal(SyntaxLanguage.C, Kind("util.h")?.Language);
        Assert.Equal(SyntaxLanguage.CSharp, Kind("Program.cs")?.Language);
        Assert.Equal(SyntaxLanguage.Dockerfile, Kind("Dockerfile")?.Language);
        Assert.Equal(SyntaxLanguage.Makefile, Kind("Makefile")?.Language);
        Assert.Equal(SyntaxLanguage.Shell, Kind(".bashrc")?.Language);
        Assert.Equal("Environment file", Kind(".env.local")?.Label);
        Assert.Equal(TextKindType.Code, Kind("Main.SWIFT")?.Type); // extensions match without case
    }

    [Fact]
    public void WindowsFilesAreClaimedToo()
    {
        Assert.Equal(SyntaxLanguage.Shell, Kind("build.bat")?.Language);
        Assert.Equal("PowerShell script", Kind("setup.ps1")?.Label);
        Assert.Equal(SyntaxLanguage.Xml, Kind("App.csproj")?.Language);
        Assert.Equal(SyntaxLanguage.Xml, Kind("MainWindow.xaml")?.Language);
        Assert.Equal(SyntaxLanguage.Ini, Kind("desktop.ini")?.Language);
        Assert.Equal(SyntaxLanguage.Ini, Kind("tweak.reg")?.Language);
    }

    [Fact]
    public void MarkdownTextAndTheRest()
    {
        Assert.Equal(TextKindType.Markdown, Kind("notes.md")?.Type);
        Assert.Equal(TextKindType.Markdown, Kind("README.markdown")?.Type);
        Assert.Equal(TextKindType.Text, Kind("notes.txt")?.Type);
        Assert.Equal("Log file", Kind("server.log")?.Label);
        Assert.True(Kind("LICENSE")?.Guessed, "no extension: it might be binary, the renderer sniffs");
        Assert.Null(Kind("photo.png"));
        Assert.Null(Kind("movie.mov"));
        Assert.Null(Kind("table.csv")); // the sheet renderer's
        Assert.Null(Kind("logo.svg"));
        Assert.Null(Kind("thing.weird"));
        Assert.Null(TextKinds.Classify("Folder", "", isDirectory: true));
    }

    [Fact]
    public void ScoresSitBetweenTheInfoCardAndTheImage()
    {
        Assert.Equal(15, TextKinds.ScoreOf("a.swift", "swift"));
        Assert.Equal(15, TextKinds.ScoreOf("a.md", "md"));
        Assert.Equal(5, TextKinds.ScoreOf("a.txt", "txt"));
        Assert.Equal(8, TextKinds.ScoreOf("a.html", "html"));
        Assert.Equal(0, TextKinds.ScoreOf("a.png", "png"));
        Assert.True(TextKinds.Score.Code < 20, "the image renderer scores 20");
    }

    [Fact]
    public void AFencedBlockNamesItsLanguage()
    {
        Assert.Equal(SyntaxLanguage.Swift, TextKinds.FromFence("swift"));
        Assert.Equal(SyntaxLanguage.TypeScript, TextKinds.FromFence("ts {1,3}"));
        Assert.Equal(SyntaxLanguage.Shell, TextKinds.FromFence("bash"));
        Assert.Equal(SyntaxLanguage.CSharp, TextKinds.FromFence("csharp"));
        Assert.Null(TextKinds.FromFence("no-such-language"));
        Assert.Null(TextKinds.FromFence(""));
    }

    [Fact]
    public void ThereAre28Languages() => Assert.Equal(28, Enum.GetValues<SyntaxLanguage>().Length);
}

public class TextDecodingTests
{
    private static byte[] Bytes(string s) => Encoding.UTF8.GetBytes(s);

    [Fact]
    public void Utf8IsTheDefaultAndABomIsDropped()
    {
        var plain = TextDecoding.Decode(Bytes("héllo ☕"));
        Assert.Equal("héllo ☕", plain.Text);
        Assert.Equal(TextEncodingKind.Utf8, plain.Encoding);
        var bom = TextDecoding.Decode([0xEF, 0xBB, 0xBF, .. Bytes("héllo")]);
        Assert.Equal("héllo", bom.Text);
        Assert.Equal(TextEncodingKind.Utf8, bom.Encoding);
    }

    [Fact]
    public void Utf16NeedsItsByteOrderMark()
    {
        var le = new byte[] { 0xFF, 0xFE }.Concat(Encoding.Unicode.GetBytes("Grüße ☕\n")).ToArray();
        var be = new byte[] { 0xFE, 0xFF }.Concat(Encoding.BigEndianUnicode.GetBytes("Grüße ☕\n")).ToArray();
        Assert.Equal("Grüße ☕\n", TextDecoding.Decode(le).Text);
        Assert.Equal(TextEncodingKind.Utf16LE, TextDecoding.Decode(le).Encoding);
        Assert.Equal("Grüße ☕\n", TextDecoding.Decode(be).Text);
        Assert.Equal(TextEncodingKind.Utf16BE, TextDecoding.Decode(be).Encoding);
        Assert.False(TextDecoding.LooksBinary(le), "UTF-16 is full of NUL bytes and is text");
        // a read that stopped in the middle of a code unit drops the half unit, keeps the rest
        Assert.Equal("Grüße ☕", TextDecoding.Decode(le[..^1], cutShort: true).Text);
    }

    [Fact]
    public void Latin1IsTheFallbackForBytesThatAreNotUtf8()
    {
        var decoded = TextDecoding.Decode([0x63, 0x61, 0x66, 0xE9, 0x20, 0x93, 0x71, 0x94]); // "café “q”" in Windows Latin-1
        Assert.Equal("café “q”", decoded.Text);
        Assert.Equal(TextEncodingKind.Latin1, decoded.Encoding);
    }

    [Fact]
    public void ACutThroughACharacterDoesNotMakeTheFileLookLikeLatin1()
    {
        var whole = Bytes("a☕b"); // ☕ is three bytes
        var cut = whole[..3]; // "a" + the first two bytes of ☕
        var decoded = TextDecoding.Decode(cut, cutShort: true);
        Assert.Equal("a", decoded.Text);
        Assert.Equal(TextEncodingKind.Utf8, decoded.Encoding);
        Assert.Equal("a☕", TextDecoding.Decode(whole[..4], cutShort: true).Text);
    }

    [Fact]
    public void ANulByteMeansBinary()
    {
        Assert.True(TextDecoding.LooksBinary([0x68, 0x69, 0x00, 0x6B]));
        Assert.True(TextDecoding.LooksBinary([0x4D, 0x5A, 0x90, 0x00, 0x03])); // an .exe
        Assert.False(TextDecoding.LooksBinary(Bytes("plain text\twith\ttabs\r\n")));
        Assert.False(TextDecoding.LooksBinary(Bytes("\u001b[31mred\u001b[0m")), "terminal colours in a log are text");
        Assert.True(TextDecoding.LooksBinary(Enumerable.Repeat((byte)1, 200).ToArray()), "mostly control bytes");
        Assert.False(TextDecoding.LooksBinary([]));
    }

    [Fact]
    public void AnEmptyFileHasItsOwnState()
    {
        Assert.Equal(TextDecoding.Content.Empty, TextDecoding.Build([], 0).Content);
        Assert.Equal(TextDecoding.Content.Text, TextDecoding.Build(Bytes("x"), 1).Content);
    }

    [Fact]
    public void ABinaryFileIsNotDecoded()
    {
        var model = TextDecoding.Build([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00], 10);
        Assert.Equal(TextDecoding.Content.Binary, model.Content);
        Assert.Empty(model.Text);
    }

    [Fact]
    public void LinesAreCountedWhateverTheLineEnding()
    {
        Assert.Equal(["a", "b", "c", "d"], TextDecoding.SplitLines("a\nb\r\nc\rd"));
        Assert.Equal(["a"], TextDecoding.SplitLines("a\n")); // a trailing newline is not another line
        Assert.Equal(["a", ""], TextDecoding.SplitLines("a\n\n"));
        Assert.Empty(TextDecoding.SplitLines(""));
        var model = TextDecoding.Build(Bytes("one\ntwo\nthree\n"), 14);
        Assert.Equal(3, model.LineCount);
        Assert.Equal("one\ntwo\nthree", model.Text);
        Assert.False(model.IsTruncated);
        Assert.Null(TextDecoding.TruncationNote(model));
        Assert.Equal("3", TextDecoding.LinesLabel(model));
    }

    [Fact]
    public void AFileBiggerThanWhatWasReadSaysSoAndDropsTheHalfLine()
    {
        var model = TextDecoding.Build(Bytes("alpha\nbeta\ngam"), 5_000_000);
        Assert.True(model.ByteLimited);
        Assert.Equal("alpha\nbeta", model.Text); // the last line was cut in half by the read
        Assert.Equal("Showing the first 1 MB", TextDecoding.TruncationNote(model));
        Assert.EndsWith("+", TextDecoding.LinesLabel(model));
    }

    [Fact]
    public void TooManyLinesAreCappedWithTheirOwnNote()
    {
        var text = string.Join('\n', Enumerable.Range(0, TextDecoding.MaxLines + 50).Select(i => "l" + i));
        var model = TextDecoding.Build(Bytes(text), Bytes(text).Length);
        Assert.True(model.LineLimited);
        Assert.Equal(TextDecoding.MaxLines, model.ShownLines);
        Assert.False(model.ByteLimited);
        Assert.StartsWith("Showing the first", TextDecoding.TruncationNote(model));
        Assert.Contains("20,000", TextDecoding.TruncationNote(model));
        Assert.Equal(model.LineCount.ToString("N0"), TextDecoding.LinesLabel(model)); // read whole, so the count is exact: no plus
    }

    [Fact]
    public void TheByteCapBeatsTheLineCapInTheNote()
    {
        var text = string.Join('\n', Enumerable.Range(0, TextDecoding.MaxLines + 50).Select(i => "l" + i));
        var model = TextDecoding.Build(Bytes(text), 9_000_000);
        Assert.True(model.ByteLimited && model.LineLimited);
        Assert.Equal("Showing the first 1 MB", TextDecoding.TruncationNote(model));
    }

    [Fact]
    public void AVeryLongLineIsCut()
    {
        var longLine = new string('x', TextDecoding.MaxLineLength + 500);
        var model = TextDecoding.Build(Bytes($"short\n{longLine}\nafter"), longLine.Length + 12);
        Assert.Equal(1, model.LinesCut);
        Assert.Equal(3, model.ShownLines);
        Assert.Equal(TextDecoding.MaxLineLength + 1, model.Lines[1].Length);
        Assert.EndsWith("…", model.Lines[1]);
        Assert.Equal("short", model.Lines[0]);
        Assert.Equal("after", model.Lines[2]);
    }

    [Fact]
    public void ACutNeverSplitsASurrogatePair()
    {
        var line = new string('x', TextDecoding.MaxLineLength - 1) + "\U0001F600" + "tail";
        var model = TextDecoding.Build(Bytes(line), Bytes(line).Length);
        Assert.Equal(1, model.LinesCut);
        Assert.False(char.IsHighSurrogate(model.Lines[0][^2]));
    }

    [Fact]
    public void MarkdownIsCutAtALineBreak()
    {
        var text = string.Join('\n', Enumerable.Repeat(new string('a', 99), 4_000)); // ~400,000 characters
        var cut = TextDecoding.MarkdownPrefix(text)!;
        Assert.True(cut.Length <= TextDecoding.MaxRenderedMarkdown);
        Assert.EndsWith("\n", cut);
        Assert.Null(TextDecoding.MarkdownPrefix("short"));
    }

    [Fact]
    public void TheReaderNeverReadsMoreThanAMegabyteAndSaysWhatItCouldNotRead()
    {
        var folder = Path.Combine(Path.GetTempPath(), "se-w32-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(folder);
        try
        {
            var big = Path.Combine(folder, "big.txt");
            File.WriteAllBytes(big, new byte[TextDecoding.MaxBytes + 123456]);
            var read = TextFileReader.ReadFirst(big);
            Assert.Equal(TextDecoding.MaxBytes, read.Bytes.Length);
            Assert.Equal(TextDecoding.MaxBytes + 123456, read.FileSize);
            Assert.Throws<TextFileReader.ReadException>(() => TextFileReader.ReadFirst(Path.Combine(folder, "missing.txt")));
            Assert.Equal(TextFileReader.Failure.NotARegularFile,
                Assert.Throws<TextFileReader.ReadException>(() => TextFileReader.ReadFirst(folder)).Failure);
            // a file another program has open for writing is still read
            var open = Path.Combine(folder, "open.txt");
            using var writer = new FileStream(open, FileMode.Create, FileAccess.Write, FileShare.ReadWrite);
            writer.Write(Bytes("busy\n"));
            writer.Flush();
            Assert.Equal(5, TextFileReader.ReadFirst(open).Bytes.Length);
        }
        finally { Directory.Delete(folder, true); }
    }

    [Fact]
    public void TheSettingsReadLeniently()
    {
        Assert.False(PreviewTextSettings.FromJson(null).MarkdownSource);
        Assert.False(PreviewTextSettings.FromJson("not json").MarkdownSource);
        Assert.False(PreviewTextSettings.FromJson("{\"markdownMode\": 5}").MarkdownSource);
        Assert.True(PreviewTextSettings.FromJson("{\"markdownMode\": \"source\"}").MarkdownSource);
        Assert.True(PreviewTextSettings.FromJson(new PreviewTextSettings(true).ToJson()).MarkdownSource);
    }
}

public class SyntaxHighlighterTests
{
    private static List<(string Text, SyntaxKind Kind)> Tokens(string code, SyntaxLanguage language) =>
        SyntaxHighlighter.Spans(code, language).Select(s => (code.Substring(s.Location, s.Length), s.Kind)).ToList();

    private static bool Has(List<(string Text, SyntaxKind Kind)> tokens, string text, SyntaxKind kind) =>
        tokens.Any(t => t.Text == text && t.Kind == kind);

    [Fact]
    public void Swift()
    {
        var t = Tokens("import Foundation\n/// A job.\n@MainActor struct Job: Codable {\n    let name: String = \"plan \\(1)\"\n    var keep = 7\n    func run() -> Bool { return true }\n}\n#if DEBUG\n#endif", SyntaxLanguage.Swift);
        Assert.True(Has(t, "import", SyntaxKind.Keyword) && Has(t, "struct", SyntaxKind.Keyword) && Has(t, "let", SyntaxKind.Keyword) && Has(t, "func", SyntaxKind.Keyword));
        Assert.True(Has(t, "/// A job.", SyntaxKind.Comment));
        Assert.True(Has(t, "@MainActor", SyntaxKind.Attribute));
        Assert.True(Has(t, "Job", SyntaxKind.Type) && Has(t, "Foundation", SyntaxKind.Type) && Has(t, "Codable", SyntaxKind.Type));
        Assert.True(Has(t, "String", SyntaxKind.Type) && Has(t, "Bool", SyntaxKind.Type));
        Assert.True(Has(t, "\"plan \\(1)\"", SyntaxKind.String));
        Assert.True(Has(t, "7", SyntaxKind.Number));
        Assert.True(Has(t, "true", SyntaxKind.Literal));
        Assert.True(Has(t, "run", SyntaxKind.Function));
        Assert.True(Has(t, "#if", SyntaxKind.Meta));
    }

    [Fact]
    public void SwiftNestedBlockCommentsAndMultilineStrings()
    {
        var t = Tokens("/* outer /* inner */ still comment */ let a = 1\nlet s = \"\"\"\nline one\nline two\n\"\"\"\nlet b = 2", SyntaxLanguage.Swift);
        Assert.True(Has(t, "/* outer /* inner */ still comment */", SyntaxKind.Comment));
        Assert.True(Has(t, "\"\"\"\nline one\nline two\n\"\"\"", SyntaxKind.String));
        Assert.Equal(3, t.Count(x => x.Kind == SyntaxKind.Keyword)); // three lets and nothing inside the comment or the string
    }

    [Fact]
    public void JavascriptAndTypescript()
    {
        var t = Tokens("const x = async (a) => { return `t ${a}` } // done\nclass Box extends Base { static n = 0x1F; y = null }", SyntaxLanguage.JavaScript);
        Assert.True(Has(t, "const", SyntaxKind.Keyword) && Has(t, "async", SyntaxKind.Keyword) && Has(t, "class", SyntaxKind.Keyword) && Has(t, "extends", SyntaxKind.Keyword));
        Assert.True(Has(t, "`t ${a}`", SyntaxKind.String));
        Assert.True(Has(t, "// done", SyntaxKind.Comment));
        Assert.True(Has(t, "0x1F", SyntaxKind.Number));
        Assert.True(Has(t, "null", SyntaxKind.Literal));
        Assert.True(Has(t, "Box", SyntaxKind.Type));
        var ts = Tokens("interface Job { name: string; keep?: number }", SyntaxLanguage.TypeScript);
        Assert.True(Has(ts, "interface", SyntaxKind.Keyword) && Has(ts, "string", SyntaxKind.Type) && Has(ts, "number", SyntaxKind.Type) && Has(ts, "Job", SyntaxKind.Type));
    }

    [Fact]
    public void Python()
    {
        var t = Tokens("@app.route('/')\ndef plan(names: list[str]) -> None:\n    \"\"\"Doc.\"\"\"\n    # c\n    x = f\"{1}\" if True else 2.5e-3", SyntaxLanguage.Python);
        Assert.True(Has(t, "@app.route", SyntaxKind.Attribute));
        Assert.True(Has(t, "def", SyntaxKind.Keyword) && Has(t, "if", SyntaxKind.Keyword) && Has(t, "else", SyntaxKind.Keyword));
        Assert.True(Has(t, "plan", SyntaxKind.Function));
        Assert.True(Has(t, "\"\"\"Doc.\"\"\"", SyntaxKind.String));
        Assert.True(Has(t, "# c", SyntaxKind.Comment));
        Assert.True(Has(t, "f\"{1}\"", SyntaxKind.String));
        Assert.True(Has(t, "True", SyntaxKind.Literal) && Has(t, "None", SyntaxKind.Literal));
        Assert.True(Has(t, "2.5e-3", SyntaxKind.Number));
    }

    [Fact]
    public void JsonSeparatesKeysFromValues()
    {
        var t = Tokens("{\"name\": \"hap\", \"n\": -12.5, \"ok\": true, \"list\": [null, \"x\"]}", SyntaxLanguage.Json);
        Assert.True(Has(t, "\"name\"", SyntaxKind.Property) && Has(t, "\"n\"", SyntaxKind.Property) && Has(t, "\"list\"", SyntaxKind.Property));
        Assert.True(Has(t, "\"hap\"", SyntaxKind.String) && Has(t, "\"x\"", SyntaxKind.String));
        Assert.True(Has(t, "12.5", SyntaxKind.Number));
        Assert.True(Has(t, "true", SyntaxKind.Literal) && Has(t, "null", SyntaxKind.Literal));
    }

    [Fact]
    public void Yaml()
    {
        var t = Tokens("# c\nname: hap # trailing\nlist:\n  - one\n  - key-2: 'two'\nok: yes\nv: 1.2\nanchor: &a x", SyntaxLanguage.Yaml);
        Assert.True(Has(t, "# c", SyntaxKind.Comment) && Has(t, "# trailing", SyntaxKind.Comment));
        Assert.True(Has(t, "name", SyntaxKind.Property) && Has(t, "list", SyntaxKind.Property) && Has(t, "key-2", SyntaxKind.Property) && Has(t, "ok", SyntaxKind.Property));
        Assert.True(Has(t, "'two'", SyntaxKind.String));
        Assert.True(Has(t, "yes", SyntaxKind.Literal));
        Assert.True(Has(t, "1.2", SyntaxKind.Number));
        Assert.True(Has(t, "&a", SyntaxKind.Variable));
    }

    [Fact]
    public void Shell()
    {
        var t = Tokens("#!/bin/sh\nset -eu\nNAME=\"$USER\"\nif [ -f \"$1\" ]; then echo ${NAME} $(date) # hi\nfi\necho a#b $# $?", SyntaxLanguage.Shell);
        Assert.True(Has(t, "#!/bin/sh", SyntaxKind.Comment));
        Assert.True(Has(t, "if", SyntaxKind.Keyword) && Has(t, "then", SyntaxKind.Keyword) && Has(t, "fi", SyntaxKind.Keyword));
        Assert.True(Has(t, "echo", SyntaxKind.Function));
        Assert.True(Has(t, "${NAME}", SyntaxKind.Variable));
        Assert.True(Has(t, "# hi", SyntaxKind.Comment));
        Assert.DoesNotContain(t, x => x.Text.Contains("a#b") && x.Kind == SyntaxKind.Comment); // a # inside a word is not a comment
        Assert.True(Has(t, "$#", SyntaxKind.Variable) && Has(t, "$?", SyntaxKind.Variable));
    }

    [Fact]
    public void HtmlWithEmbeddedScriptAndStyle()
    {
        var t = Tokens("<!DOCTYPE html>\n<!-- c -->\n<a href=\"/x\" class='k'>Fish &amp; chips</a>\n<script>const a = 1</script>\n<style>p { color: #fff; margin: 0 }</style>", SyntaxLanguage.Html);
        Assert.True(Has(t, "<!DOCTYPE html>", SyntaxKind.Meta));
        Assert.True(Has(t, "<!-- c -->", SyntaxKind.Comment));
        Assert.True(Has(t, "<a", SyntaxKind.Tag) && Has(t, "</a>", SyntaxKind.Tag));
        Assert.True(Has(t, "href", SyntaxKind.Attribute) && Has(t, "class", SyntaxKind.Attribute));
        Assert.True(Has(t, "\"/x\"", SyntaxKind.String) && Has(t, "'k'", SyntaxKind.String));
        Assert.True(Has(t, "&amp;", SyntaxKind.Literal));
        Assert.True(Has(t, "const", SyntaxKind.Keyword), "the script body is JavaScript");
        Assert.True(Has(t, "color", SyntaxKind.Property) && Has(t, "#fff", SyntaxKind.Number), "the style body is CSS");
    }

    [Fact]
    public void Css()
    {
        var t = Tokens("@media (min-width: 600px) { .box > a:hover { color: #1a2b3c; margin: 0 auto !important; width: calc(100% - 2px) } }\n/* c */", SyntaxLanguage.Css);
        Assert.True(Has(t, "@media", SyntaxKind.Keyword));
        Assert.True(Has(t, "min-width", SyntaxKind.Property));
        Assert.True(Has(t, ".box", SyntaxKind.Type));
        Assert.True(Has(t, "a", SyntaxKind.Tag));
        Assert.True(Has(t, ":hover", SyntaxKind.Literal));
        Assert.True(Has(t, "color", SyntaxKind.Property) && Has(t, "margin", SyntaxKind.Property) && Has(t, "width", SyntaxKind.Property));
        Assert.True(Has(t, "#1a2b3c", SyntaxKind.Number));
        Assert.True(Has(t, "calc", SyntaxKind.Function));
        Assert.True(Has(t, "/* c */", SyntaxKind.Comment));
    }

    [Fact]
    public void CAndRustAndGoAndRubyAndCSharp()
    {
        var c = Tokens("#include <stdio.h>\nint main(void) { printf(\"hi\\n\"); return 0; } // x", SyntaxLanguage.C);
        Assert.True(Has(c, "#include", SyntaxKind.Meta) && Has(c, "<stdio.h>", SyntaxKind.String));
        Assert.True(Has(c, "int", SyntaxKind.Type) && Has(c, "return", SyntaxKind.Keyword) && Has(c, "printf", SyntaxKind.Function) && Has(c, "// x", SyntaxKind.Comment));

        var rust = Tokens("#[derive(Debug)]\nfn plan<'a>(s: &'a str) -> Option<char> { let c = 'x'; println!(\"{}\", c); None }", SyntaxLanguage.Rust);
        Assert.True(Has(rust, "#[derive(Debug)]", SyntaxKind.Attribute));
        Assert.True(Has(rust, "fn", SyntaxKind.Keyword) && Has(rust, "plan", SyntaxKind.Function));
        Assert.True(Has(rust, "'x'", SyntaxKind.String));
        Assert.False(Has(rust, "'a", SyntaxKind.String), "a lifetime is not a char literal");
        Assert.True(Has(rust, "println!", SyntaxKind.Function));

        var go = Tokens("package main\nfunc (s *Server) Run() error { return nil }\nvar raw = `a\nb`", SyntaxLanguage.Go);
        Assert.True(Has(go, "package", SyntaxKind.Keyword) && Has(go, "func", SyntaxKind.Keyword) && Has(go, "Run", SyntaxKind.Function) && Has(go, "error", SyntaxKind.Type));
        Assert.True(Has(go, "`a\nb`", SyntaxKind.String));

        var ruby = Tokens("class Job < Base\n  def run(x) = @count += :done\nend # c", SyntaxLanguage.Ruby);
        Assert.True(Has(ruby, "class", SyntaxKind.Keyword) && Has(ruby, "Job", SyntaxKind.Type) && Has(ruby, "run", SyntaxKind.Function));
        Assert.True(Has(ruby, "@count", SyntaxKind.Variable) && Has(ruby, ":done", SyntaxKind.Literal));
        Assert.True(Has(ruby, "# c", SyntaxKind.Comment));

        var cs = Tokens("namespace App;\npublic sealed class Job : IDisposable { private readonly string name = \"x\"; async Task Run() { await Task.Delay(5); } }", SyntaxLanguage.CSharp);
        Assert.True(Has(cs, "namespace", SyntaxKind.Keyword) && Has(cs, "public", SyntaxKind.Keyword) && Has(cs, "class", SyntaxKind.Keyword) && Has(cs, "async", SyntaxKind.Keyword));
        Assert.True(Has(cs, "Job", SyntaxKind.Type) && Has(cs, "string", SyntaxKind.Type) && Has(cs, "\"x\"", SyntaxKind.String));
    }

    [Fact]
    public void MarkdownSource()
    {
        var t = Tokens("# Title\n\n- [ ] item **bold** and `code`\n> quote\n\n```swift\nlet x = 1\n```\n[link](https://a.b) *em*", SyntaxLanguage.Markdown);
        Assert.True(Has(t, "# Title", SyntaxKind.Heading));
        Assert.True(Has(t, "-", SyntaxKind.Keyword));
        Assert.True(Has(t, "**bold**", SyntaxKind.Emphasis) && Has(t, "*em*", SyntaxKind.Emphasis));
        Assert.True(Has(t, "`code`", SyntaxKind.String));
        Assert.True(Has(t, ">", SyntaxKind.Comment));
        Assert.True(Has(t, "[link](https://a.b)", SyntaxKind.Link));
        Assert.True(Has(t, "let", SyntaxKind.Keyword), "a fenced block is coloured as its language");
        Assert.True(Has(t, "```swift", SyntaxKind.Meta));
    }

    [Fact]
    public void Diffs()
    {
        var t = Tokens("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,2 +1,2 @@\n context\n-old\n+new", SyntaxLanguage.Diff);
        Assert.True(Has(t, "-old", SyntaxKind.Deleted) && Has(t, "+new", SyntaxKind.Inserted));
        Assert.True(Has(t, "@@ -1,2 +1,2 @@", SyntaxKind.Keyword));
        Assert.True(Has(t, "--- a/x", SyntaxKind.Meta) && Has(t, "+++ b/x", SyntaxKind.Meta));
    }

    [Fact]
    public void ConfigFilesAndSql()
    {
        var ini = Tokens("# c\n[server]\nport = 8080\nname = \"hap\"", SyntaxLanguage.Ini);
        Assert.True(Has(ini, "[server]", SyntaxKind.Type) && Has(ini, "port", SyntaxKind.Property) && Has(ini, "8080", SyntaxKind.Number) && Has(ini, "\"hap\"", SyntaxKind.String));
        var sql = Tokens("SELECT id, 'a' FROM t WHERE n > 3 -- c", SyntaxLanguage.Sql);
        Assert.True(Has(sql, "SELECT", SyntaxKind.Keyword) && Has(sql, "FROM", SyntaxKind.Keyword) && Has(sql, "'a'", SyntaxKind.String) && Has(sql, "3", SyntaxKind.Number) && Has(sql, "-- c", SyntaxKind.Comment));
        var make = Tokens("CC = cc\nall: main.o\n\t$(CC) -o app $^ # link\n.PHONY: all", SyntaxLanguage.Makefile);
        Assert.True(Has(make, "all", SyntaxKind.Function) && Has(make, "$(CC)", SyntaxKind.Variable) && Has(make, "# link", SyntaxKind.Comment));
    }

    [Fact]
    public void EveryOtherLanguageColoursSomething()
    {
        var samples = new Dictionary<SyntaxLanguage, string>
        {
            [SyntaxLanguage.Lua] = "local x = \"a\" -- c", [SyntaxLanguage.Php] = "<?php echo \"a\"; // c", [SyntaxLanguage.Kotlin] = "fun main() { val s = \"a\" }",
            [SyntaxLanguage.Java] = "public class A { String s = \"a\"; }", [SyntaxLanguage.ObjC] = "@interface A : NSObject\n// c", [SyntaxLanguage.Cpp] = "class A { int x; }; // c",
            [SyntaxLanguage.Xml] = "<?xml version=\"1.0\"?><a b=\"c\"/>", [SyntaxLanguage.Dockerfile] = "FROM alpine\nRUN echo hi",
        };
        foreach (var (language, sample) in samples) Assert.NotEmpty(SyntaxHighlighter.Spans(sample, language));
    }

    [Fact]
    public void PlainAndEmptyHaveNoSpans()
    {
        Assert.Empty(SyntaxHighlighter.Spans("let x = 1", SyntaxLanguage.Plain));
        Assert.Empty(SyntaxHighlighter.Spans("", SyntaxLanguage.Swift));
    }

    [Fact]
    public void SpansAreOrderedDisjointAndInside()
    {
        // every language over a pile of awkward text: no span leaves the text, none overlaps the next, none is empty
        const string hostile = "\"unterminated\n'x' /* open\n<a href=\" `tick \\\n#[ {{ ((( ))) \U0001F600 é ☕ 0x 1e+ .5 ..< @@ $ ${ $( [x](\n```\n";
        foreach (var language in Enum.GetValues<SyntaxLanguage>())
        {
            var text = string.Concat(Enumerable.Repeat(hostile, 7));
            var previousEnd = 0;
            foreach (var span in SyntaxHighlighter.Spans(text, language))
            {
                Assert.True(span.Length > 0 && span.Location >= previousEnd && span.End <= text.Length, language.ToString());
                previousEnd = span.End;
            }
        }
    }

    [Fact]
    public void AHugeFileIsOnlyColouredUpToTheLimit()
    {
        var text = string.Concat(Enumerable.Repeat("let value = \"text\" // comment\n", 20_000)); // ~600 KB
        var spans = SyntaxHighlighter.Spans(text, SyntaxLanguage.Swift);
        Assert.NotEmpty(spans);
        Assert.True(spans[^1].End <= SyntaxHighlighter.Limit);
        Assert.Equal(SyntaxHighlighter.Limit, SyntaxHighlighter.ScannedLength(text));
        Assert.Equal(5, SyntaxHighlighter.ScannedLength("short"));
    }

    /// <summary>
    /// Unclosed quotes, comment openers, tag openers, link and emphasis openers: text a scanner that searches ahead for a closer would
    /// search again and again. Each is scanned at 100,000 characters (half the cap), which takes a linear scanner a few milliseconds;
    /// one that is slow is scanned again at 25,000: four times the text may take four times as long, a quadratic scanner takes sixteen.
    /// </summary>
    [Fact]
    public void PathologicalInputIsLinear()
    {
        // runs of backticks of ever different lengths: no run closes another
        var ticks = new StringBuilder();
        var run = 1;
        while (ticks.Length < 100_000) { ticks.Append('`', run).Append('a'); run = run % 700 + 1; }
        var patterns = new[]
        {
            "\"", "'", "/*", "<a ", "<!--", "<script>", "[a](", "[a]", "[a](b", "`", "``a`", "*a ", "**a ", "_a ", "{a:", "(", "${", "$(", "#[", "\\",
            "a:b;", "<a href=\"", "'''", "r#\"", ticks.ToString(),
        };
        static double Seconds(string pattern, int length, SyntaxLanguage language)
        {
            var text = string.Concat(Enumerable.Repeat(pattern, length / pattern.Length + 1))[..length];
            var watch = Stopwatch.StartNew();
            SyntaxHighlighter.Spans(text, language);
            return watch.Elapsed.TotalSeconds;
        }
        foreach (var language in Enum.GetValues<SyntaxLanguage>().Where(l => l != SyntaxLanguage.Plain))
            foreach (var pattern in patterns)
            {
                // a busy machine can stall one measurement: only a scan that is slow AND grows faster than its text three times over fails
                var superlinear = 0;
                (double Small, double Big) worst = default;
                for (var attempt = 0; attempt < 3; attempt++)
                {
                    var big = Seconds(pattern, 100_000, language);
                    if (big <= 0.2) break;
                    var small = Seconds(pattern, 25_000, language);
                    if (big <= small * 9) break;
                    superlinear++;
                    worst = (small, big);
                }
                Assert.True(superlinear < 3, $"{language} on {pattern[..Math.Min(12, pattern.Length)]}: {worst.Small:F3} s for 25,000 characters, {worst.Big:F3} s for 100,000");
            }
    }

    [Fact]
    public void MarkdownInlineSearchesAreRemembered()
    {
        // a search for a closer that fails is not repeated, and what comes after it is still found
        var t = Tokens("*a **b** *c _d_ __e", SyntaxLanguage.Markdown);
        Assert.True(Has(t, "**b**", SyntaxKind.Emphasis) && Has(t, "_d_", SyntaxKind.Emphasis));
        Assert.DoesNotContain(t, x => x.Text.Contains("*a") || x.Text.Contains("*c") || x.Text.Contains("__e"));
        t = Tokens("[a] [b] [c](https://x.y) [d] [e](z", SyntaxLanguage.Markdown);
        Assert.Equal(["[c](https://x.y)"], t.Where(x => x.Kind == SyntaxKind.Link).Select(x => x.Text));
        t = Tokens("[a](b [c](d) [e](f) [g](", SyntaxLanguage.Markdown);
        Assert.Equal(["[a](b [c](d)", "[e](f)"], t.Where(x => x.Kind == SyntaxKind.Link).Select(x => x.Text));
        t = Tokens("`a ``b`` `c` ```d ``e``", SyntaxLanguage.Markdown);
        Assert.Equal(["`a ``b`` `", "``e``"], t.Where(x => x.Kind == SyntaxKind.String).Select(x => x.Text));
        // a run of backticks too long to be inline code opens nothing and hides nothing after it
        var longRun = new string('`', 40);
        t = Tokens($"x {longRun}a{longRun} `b` *c*", SyntaxLanguage.Markdown); // (at the start of a line they would open a fence)
        Assert.Equal(["`b`"], t.Where(x => x.Kind == SyntaxKind.String).Select(x => x.Text));
        Assert.True(Has(t, "*c*", SyntaxKind.Emphasis));
        // each line starts afresh
        t = Tokens("*a\n*b*\n[c](\n[d](e)", SyntaxLanguage.Markdown);
        Assert.True(Has(t, "*b*", SyntaxKind.Emphasis) && Has(t, "[d](e)", SyntaxKind.Link));
    }
}

public class MarkdownDocumentTests
{
    private static string Text(IEnumerable<MarkdownInline> inlines) => string.Concat(inlines.Select(i => i.Text));

    [Fact]
    public void HeadingsParagraphsAndEmphasis()
    {
        var blocks = MarkdownParser.Parse("# Title\n\nSome **bold**, *italic*, `code` and ~~gone~~.\n\n###### Small");
        Assert.Equal(3, blocks.Count);
        var heading = Assert.IsType<MarkdownBlock.Heading>(blocks[0]);
        var paragraph = Assert.IsType<MarkdownBlock.Paragraph>(blocks[1]);
        var small = Assert.IsType<MarkdownBlock.Heading>(blocks[2]);
        Assert.Equal(1, heading.Level);
        Assert.Equal(6, small.Level);
        Assert.Equal("Title", Text(heading.Inlines));
        Assert.Equal("bold", paragraph.Inlines.First(i => i.Bold).Text);
        Assert.Equal("italic", paragraph.Inlines.First(i => i.Italic).Text);
        Assert.Equal("code", paragraph.Inlines.First(i => i.Code).Text);
        Assert.Equal("gone", paragraph.Inlines.First(i => i.Strike).Text);
    }

    [Fact]
    public void ListsAndTaskLists()
    {
        var blocks = MarkdownParser.Parse("- [ ] Finish design\n- [x] Split view\n- plain\n  - nested\n\n1. one\n2. two");
        Assert.Equal(2, blocks.Count);
        var bullets = Assert.IsType<MarkdownBlock.List>(blocks[0]);
        var numbered = Assert.IsType<MarkdownBlock.List>(blocks[1]);
        Assert.False(bullets.Ordered);
        Assert.Equal(3, bullets.Items.Count);
        Assert.Equal(false, bullets.Items[0].Task);
        Assert.Equal(true, bullets.Items[1].Task);
        Assert.Null(bullets.Items[2].Task);
        Assert.Equal("Finish design", Text(Assert.IsType<MarkdownBlock.Paragraph>(bullets.Items[0].Blocks[0]).Inlines)); // the marker is taken out of the text
        Assert.Equal(2, bullets.Items[2].Blocks.Count); // the item holds its text and a nested list
        Assert.Single(Assert.IsType<MarkdownBlock.List>(bullets.Items[2].Blocks[1]).Items);
        Assert.True(numbered.Ordered);
        Assert.Equal(1, numbered.Start);
        Assert.Equal(2, numbered.Items.Count);
    }

    [Fact]
    public void Tables()
    {
        var blocks = MarkdownParser.Parse("| Key | Action |\n| :-- | --: |\n| Space | Peek |\n| Ctrl+F | Find |");
        var table = Assert.IsType<MarkdownBlock.Table>(Assert.Single(blocks)).Value;
        Assert.Equal(["Key", "Action"], table.Header.Select(Text));
        Assert.Equal(2, table.Rows.Count);
        Assert.Equal(["Space", "Peek"], table.Rows[0].Select(Text));
        Assert.Equal([MarkdownAlignment.Left, MarkdownAlignment.Right], table.Alignments);
        Assert.Equal(2, table.ColumnCount);
    }

    [Fact]
    public void CodeBlocksQuotesAndRules()
    {
        var blocks = MarkdownParser.Parse("```ts\nconst a = 1\nconst b = 2\n```\n\n> quoted\n> text\n\n---\n\n    indented");
        Assert.Equal(4, blocks.Count);
        var fenced = Assert.IsType<MarkdownBlock.Code>(blocks[0]);
        Assert.Equal("ts", fenced.Language);
        Assert.Equal("const a = 1\nconst b = 2", fenced.Text.Replace("\r\n", "\n").TrimEnd('\n'));
        var quote = Assert.IsType<MarkdownBlock.Quote>(blocks[1]);
        Assert.Contains("quoted", Text(Assert.IsType<MarkdownBlock.Paragraph>(quote.Blocks[0]).Inlines));
        Assert.IsType<MarkdownBlock.Rule>(blocks[2]);
        var indented = Assert.IsType<MarkdownBlock.Code>(blocks[3]);
        Assert.Null(indented.Language);
        Assert.Equal("indented", indented.Text.Trim('\n'));
    }

    [Fact]
    public void LinksAndImagesAreDataNotActions()
    {
        var blocks = MarkdownParser.Parse("See [the design](https://example.com/design) and ![alt text](https://example.com/tracker.png).");
        var paragraph = Assert.IsType<MarkdownBlock.Paragraph>(blocks[0]);
        Assert.Equal("https://example.com/design", paragraph.Inlines.First(i => i.Link != null).Link);
        var image = paragraph.Inlines.First(i => i.Image != null);
        Assert.Equal("alt text", image.Text); // an image is its alt text in the preview
        Assert.Equal("https://example.com/tracker.png", image.Image);
    }

    [Fact]
    public void RawHtmlStaysText()
    {
        var blocks = MarkdownParser.Parse("<script>window.__pwned = true</script>\n\nText <b>inline</b> here.");
        Assert.Contains(blocks, b => b is MarkdownBlock.Html h && h.Text.Contains("<script>"));
        // nothing was dropped or executed: the words are still in the document
        var all = string.Concat(blocks.Select(b => b switch
        {
            MarkdownBlock.Paragraph p => Text(p.Inlines),
            MarkdownBlock.Html h => h.Text,
            _ => "",
        }));
        Assert.Contains("window.__pwned", all);
        Assert.Contains("inline", all);
        Assert.Contains("<b>", all);
    }

    [Fact]
    public void EmptyAndBrokenInputNeverCrash()
    {
        Assert.Empty(MarkdownParser.Parse(""));
        MarkdownParser.Parse("\0\u0001[](()](");
        MarkdownParser.Parse(string.Concat(Enumerable.Repeat("> ", 5_000)) + "deep");
        MarkdownParser.Parse(string.Concat(Enumerable.Repeat("- ", 2_000)) + "deep");
        MarkdownParser.Parse(string.Concat(Enumerable.Repeat("|a", 5_000)) + "|\n" + string.Concat(Enumerable.Repeat("|-", 5_000)) + "|");
        MarkdownParser.Parse(string.Concat(Enumerable.Repeat("*a ", 30_000)));
        MarkdownParser.Parse(string.Concat(Enumerable.Repeat("[", 30_000)));
    }

    [Fact]
    public void ADeepQuoteIsFlattenedNotRecursedInto()
    {
        var blocks = MarkdownParser.Parse(string.Concat(Enumerable.Repeat("> ", 200)) + "the words");
        var depth = 0;
        var current = blocks[0];
        while (current is MarkdownBlock.Quote { Blocks: [{ } inner, ..] }) { depth++; current = inner; }
        Assert.True(depth <= MarkdownParser.MaxDepth + 1);
        Assert.Contains("the words", Text(Assert.IsType<MarkdownBlock.Paragraph>(current).Inlines));
    }

    [Fact]
    public void ATableIsDrawnAsATableOnlyWithinItsBudget()
    {
        var budget = new MarkdownTableBudget();
        Assert.Equal(MarkdownTableBudget.Plan.Grid(10), budget.PlanFor(3, 10));
        Assert.Equal(MarkdownTableBudget.MaxCellsPerDocument - 33, budget.CellsLeft);
        Assert.Equal(MarkdownTableBudget.Plan.Grid(0), budget.PlanFor(4, 0)); // a header with no rows is still a table

        budget = new MarkdownTableBudget();
        var fits = MarkdownTableBudget.MaxCellsPerTable / 3 - 1;
        Assert.Equal(MarkdownTableBudget.Plan.Grid(fits), budget.PlanFor(3, 19_000));
        Assert.Equal(MarkdownTableBudget.Plan.Grid(fits), budget.PlanFor(3, fits)); // exactly what fits is not cut
        Assert.Equal(MarkdownTableBudget.Plan.Grid(MarkdownTableBudget.MaxCellsPerTable / MarkdownTableBudget.MaxColumns - 1), budget.PlanFor(MarkdownTableBudget.MaxColumns, 1_000));

        budget = new MarkdownTableBudget();
        Assert.Equal(MarkdownTableBudget.Plan.Text, budget.PlanFor(MarkdownTableBudget.MaxColumns + 1, 2));
        Assert.Equal(MarkdownTableBudget.Plan.Text, budget.PlanFor(200, 50));
        Assert.Equal(MarkdownTableBudget.Plan.Text, budget.PlanFor(0, 5));
        Assert.Equal(MarkdownTableBudget.MaxCellsPerDocument, budget.CellsLeft);

        budget = new MarkdownTableBudget(100);
        Assert.Equal(MarkdownTableBudget.Plan.Grid(9), budget.PlanFor(5, 9)); // 50 cells
        Assert.Equal(MarkdownTableBudget.Plan.Grid(9), budget.PlanFor(5, 20)); // the 50 that are left
        Assert.Equal(0, budget.CellsLeft);
        Assert.Equal(MarkdownTableBudget.Plan.Text, budget.PlanFor(5, 3));
        Assert.Equal(MarkdownTableBudget.Plan.Text, budget.PlanFor(1, 0)); // not even a header fits
        budget = new MarkdownTableBudget(9);
        Assert.Equal(MarkdownTableBudget.Plan.Text, budget.PlanFor(5, 3)); // a header alone is not a table of three rows
        Assert.Equal(9, budget.CellsLeft);

        budget = new MarkdownTableBudget();
        var granted = 0;
        foreach (var (columns, rows) in new[] { (1, 100_000), (24, 100_000), (7, 3), (13, 999), (2, 5_000), (24, 1), (3, 100_000), (5, 100_000), (1, 1), (9, 100_000) })
        {
            var plan = budget.PlanFor(columns, rows);
            if (!plan.IsGrid) continue;
            Assert.True(plan.Rows <= rows && (plan.Rows + 1) * columns <= MarkdownTableBudget.MaxCellsPerTable);
            granted += (plan.Rows + 1) * columns;
        }
        Assert.True(granted <= MarkdownTableBudget.MaxCellsPerDocument);
        Assert.Equal(MarkdownTableBudget.MaxCellsPerDocument, granted + budget.CellsLeft);
    }

    [Fact]
    public void OnlyWebAndMailLinksAreOffered()
    {
        Assert.NotNull(MarkdownLinks.Offered("https://example.com/a?b=c"));
        Assert.NotNull(MarkdownLinks.Offered("HTTP://example.com"));
        Assert.NotNull(MarkdownLinks.Offered("mailto:me@example.com"));
        Assert.Null(MarkdownLinks.Offered("javascript:alert(1)"));
        Assert.Null(MarkdownLinks.Offered("data:text/html,<script>1</script>"));
        Assert.Null(MarkdownLinks.Offered("file:///C:/Windows/win.ini"));
        Assert.Null(MarkdownLinks.Offered("\\\\server\\share\\file.txt"));
        Assert.Null(MarkdownLinks.Offered("./other.md"));
        Assert.Null(MarkdownLinks.Offered("#section"));
        Assert.Null(MarkdownLinks.Offered("hap://anything"));
        Assert.Null(MarkdownLinks.Offered("https://"));
        Assert.Null(MarkdownLinks.Offered(""));
        Assert.Null(MarkdownLinks.Offered("https://a.b/\nsecond"));
    }
}
