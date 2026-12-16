namespace SuperExplorer.Core;

// A small, safe syntax tokenizer for the preview. No dependency and no regular expression to backtrack: one left-to-right pass over
// the UTF-16 text, every loop advances by at least one character, no pattern is ever retried, and a file is scanned only up to
// SyntaxHighlighter.Limit, so the cost is linear in a bounded size whatever the content. The result is a list of coloured spans in
// UTF-16 offsets (what a .NET string indexes by); the app maps a kind to a system colour. Spans never overlap and come in order;
// text that is in no span is plain.

public enum SyntaxKind : byte
{
    Keyword, Type, String, Number, Comment, Function, Attribute, Literal, Property, Tag, Variable,
    /// <summary>Markdown source: a heading line, a link, bold / emphasis; diffs: an added / removed line; Meta = directives, doctypes, hunk headers.</summary>
    Heading, Link, Emphasis, Inserted, Deleted, Meta,
}

public readonly record struct HighlightSpan(SyntaxKind Kind, int Location, int Length)
{
    public int End => Location + Length;
}

public static class SyntaxHighlighter
{
    /// <summary>Colours are computed for the first 200,000 characters of a file (about 200 KB of source); the rest stays plain.</summary>
    public const int Limit = 200_000;

    /// <summary>How much of <paramref name="text"/> <see cref="Spans"/> looks at.</summary>
    public static int ScannedLength(string text, int limit = Limit) => Math.Min(text.Length, limit);

    /// <summary>The coloured spans of <paramref name="text"/> written in <paramref name="language"/>.</summary>
    public static List<HighlightSpan> Spans(string text, SyntaxLanguage language, int limit = Limit)
    {
        if (language == SyntaxLanguage.Plain || text.Length == 0) return [];
        var length = ScannedLength(text, limit);
        // a surrogate pair is never cut in half by the limit
        if (length < text.Length && char.IsHighSurrogate(text[length - 1])) length--;
        var tokenizer = new Tokenizer(text, length);
        tokenizer.Run(language, 0, length);
        return tokenizer.Spans;
    }
}

internal sealed partial class Tokenizer
{
    private readonly string u;
    public readonly List<HighlightSpan> Spans = [];

    public Tokenizer(string text, int length)
    {
        u = length == text.Length ? text : text[..length];
    }

    // character helpers
    internal const char Tab = '\t', Lf = '\n', Cr = '\r', Space = ' ';

    internal static bool IsDigit(char c) => c is >= '0' and <= '9';
    internal static bool IsLetter(char c) => c is >= 'A' and <= 'Z' or >= 'a' and <= 'z';
    internal static bool IsUpper(char c) => c is >= 'A' and <= 'Z';
    internal static bool IsLower(char c) => c is >= 'a' and <= 'z';
    internal static bool IsNewline(char c) => c == Lf || c == Cr;
    internal static bool IsBlank(char c) => c == Space || c == Tab;
    internal static bool IsHex(char c) => IsDigit(c) || c is >= 'A' and <= 'F' or >= 'a' and <= 'f';
    /// <summary>Anything outside ASCII counts as part of a word (accented letters, CJK…).</summary>
    internal static bool IsWordStart(char c) => IsLetter(c) || c == '_' || c > 0x7F;
    internal static bool IsWordPart(char c) => IsWordStart(c) || IsDigit(c);

    private void Add(SyntaxKind kind, int from, int to)
    {
        if (to <= from) return;
        // adjacent spans of one kind become one (fewer runs for the view)
        if (Spans.Count > 0 && Spans[^1] is { } last && last.Kind == kind && last.End == from)
            Spans[^1] = last with { Length = last.Length + (to - from) };
        else Spans.Add(new HighlightSpan(kind, from, to - from));
    }

    private bool HasPrefix(string p, int i, int end) =>
        p.Length > 0 && i + p.Length <= end && string.CompareOrdinal(u, i, p, 0, p.Length) == 0;

    /// <summary>The index of the end of the line <paramref name="i"/> is on (the newline itself is not included).</summary>
    private int LineEnd(int i, int end)
    {
        var j = i;
        while (j < end && !IsNewline(u[j])) j++;
        return j;
    }

    private string Word(int from, int to) => u.Substring(from, to - from);

    /// <summary>Dispatches to the scanner of <paramref name="language"/> over [from, to).</summary>
    public void Run(SyntaxLanguage language, int from, int to)
    {
        switch (language)
        {
            case SyntaxLanguage.Plain: return;
            case SyntaxLanguage.Html:
            case SyntaxLanguage.Xml: Markup(from, to, language); break;
            case SyntaxLanguage.Css: Css(from, to); break;
            case SyntaxLanguage.Markdown: Markdown(from, to); break;
            case SyntaxLanguage.Diff: Diff(from, to); break;
            default:
                if (LanguageSpec.For(language) is { } spec) Generic(from, to, spec);
                break;
        }
    }

    // MARK: generic (C-like and script languages)

    private void Generic(int from, int end, LanguageSpec spec)
    {
        var i = from;
        var lineHasContent = false;
        SyntaxKind? pending = null; // the next identifier is the name of a declaration (func / class …)
        while (i < end)
        {
            var c = u[i];
            if (IsNewline(c)) { lineHasContent = false; i++; continue; }
            if (IsBlank(c)) { i++; continue; }
            var atLineStart = !lineHasContent;
            lineHasContent = true;

            // comments
            if (spec.StartsLineComment(this, i, end, atLineStart))
            {
                var e = LineEnd(i, end);
                Add(SyntaxKind.Comment, i, e);
                i = e;
                continue;
            }
            BlockComment? block = null;
            foreach (var candidate in spec.BlockComments) if (HasPrefix(candidate.Open, i, end)) { block = candidate; break; }
            if (block != null)
            {
                var e = SkipBlock(i + block.Open.Length, end, block.Open, block.Close, block.Nests);
                Add(SyntaxKind.Comment, i, e);
                i = e;
                continue;
            }

            // strings
            StringRule? rule = null;
            foreach (var candidate in spec.Strings) if (HasPrefix(candidate.Open, i, end) && spec.OpensString(candidate, this, i, end)) { rule = candidate; break; }
            if (rule != null)
            {
                var e = SkipString(i + rule.Open.Length, end, rule);
                var kind = rule.Kind;
                if (spec.StringKeys && kind == SyntaxKind.String && NextSignificantIsColon(e, end)) kind = SyntaxKind.Property;
                Add(kind, i, e);
                i = e;
                pending = null;
                continue;
            }

            // numbers
            if (IsDigit(c) || (c == '.' && i + 1 < end && IsDigit(u[i + 1]) && (i == from || !IsWordPart(u[i - 1]))))
            {
                var e = SkipNumber(i, end);
                Add(SyntaxKind.Number, i, e);
                i = e;
                pending = null;
                continue;
            }

            // prefixed names: @attribute, $variable, #directive, :symbol
            if (spec.Prefixed(this, i, end, atLineStart) is { } handled)
            {
                Add(handled.Kind, i, handled.End);
                i = handled.End;
                pending = null;
                // `#include <stdio.h>`: the header's name is a string
                if (spec.IncludeAngles && handled.Kind == SyntaxKind.Meta)
                {
                    var j = i;
                    while (j < end && IsBlank(u[j])) j++;
                    if (j < end && u[j] == '<')
                    {
                        var k = j + 1;
                        while (k < end && u[k] != '>' && !IsNewline(u[k])) k++;
                        if (k < end && u[k] == '>')
                        {
                            Add(SyntaxKind.String, j, k + 1);
                            i = k + 1;
                        }
                    }
                }
                continue;
            }

            // words
            if (IsWordStart(c) || spec.IdentifiersMayStartWith.Contains(c))
            {
                var e = i + 1;
                while (e < end && (IsWordPart(u[e]) || spec.IdentifierExtras.Contains(u[e]))) e++;
                // a YAML key ends before its colon; a trailing "-" or "." is not part of a word
                while (e > i + 1 && spec.IdentifierExtras.Contains(u[e - 1]) && (u[e - 1] == '.' || u[e - 1] == '-')) e--;
                // a string prefix (Python's f"…", r"…", b"…")
                if (spec.StringPrefixes && e - i <= 2 && e < end && (u[e] == '"' || u[e] == '\'') && spec.IsStringPrefix(Word(i, e)))
                {
                    var quote = u[e];
                    StringRule? prefixed = null;
                    foreach (var candidate in spec.Strings) if (HasPrefix(candidate.Open, e, end) && candidate.Open[0] == quote) { prefixed = candidate; break; }
                    if (prefixed != null)
                    {
                        var stop = SkipString(e + prefixed.Open.Length, end, prefixed);
                        Add(SyntaxKind.String, i, stop);
                        i = stop;
                        continue;
                    }
                }
                ClassifyWord(i, e, end, spec, atLineStart, ref pending);
                i = e;
                continue;
            }

            // anything else (operators, brackets): plain
            if (spec.SectionHeaders && atLineStart && c == '[') // [section] in an INI / TOML file
            {
                var e = LineEnd(i, end);
                var close = e;
                while (close > i && u[close - 1] != ']') close--;
                if (close > i + 1)
                {
                    Add(SyntaxKind.Type, i, close);
                    i = close;
                    continue;
                }
            }
            pending = null;
            i++;
        }
    }

    private void ClassifyWord(int from, int to, int end, LanguageSpec spec, bool atLineStart, ref SyntaxKind? pending)
    {
        var length = to - from;
        // a key (`name:` in YAML, `name =` in INI, a Makefile target)
        if (spec.KeyColon && FollowedByKeyColon(to, end)) { Add(SyntaxKind.Property, from, to); pending = null; return; }
        if (spec.KeyEquals && atLineStart && FollowedByEquals(to, end)) { Add(SyntaxKind.Property, from, to); pending = null; return; }
        if (spec.TargetColon && atLineStart && FollowedByTargetColon(to, end)) { Add(SyntaxKind.Function, from, to); pending = null; return; }

        var text = "";
        if (length <= 24)
        {
            text = Word(from, to);
            if (spec.CaseInsensitive) text = text.ToLowerInvariant();
        }
        var lineStartOnly = spec.KeywordsOnlyAtLineStart && !atLineStart;
        if (text.Length > 0)
        {
            if (!lineStartOnly && spec.Keywords.Contains(text))
            {
                Add(SyntaxKind.Keyword, from, to);
                pending = spec.DeclaresType.Contains(text) ? SyntaxKind.Type : spec.DeclaresFunction.Contains(text) ? SyntaxKind.Function : null;
                return;
            }
            if (spec.Literals.Contains(text)) { Add(SyntaxKind.Literal, from, to); pending = null; return; }
            if (spec.Types.Contains(text)) { Add(SyntaxKind.Type, from, to); pending = null; return; }
            if (spec.Functions.Contains(text)) { Add(SyntaxKind.Function, from, to); pending = null; return; }
        }
        if (pending is { } declared)
        {
            Add(declared, from, to);
            pending = null;
            return;
        }
        pending = null;
        // Rust style: `println!(…)`
        if (spec.Macros && to < end && u[to] == '!' && to + 1 < end && (u[to + 1] == '(' || u[to + 1] == '[' || u[to + 1] == '{'))
        {
            Add(SyntaxKind.Function, from, to + 1);
            return;
        }
        // a call: a name directly followed by "("
        var j = to;
        while (j < end && IsBlank(u[j])) j++;
        if (j < end && u[j] == '(')
        {
            Add(spec.CapitalizedAreTypes && IsUpper(u[from]) ? SyntaxKind.Type : SyntaxKind.Function, from, to);
            return;
        }
        // Capitalised names are types in the languages that follow that convention (not SHOUTING_CONSTANTS)
        if (spec.CapitalizedAreTypes && IsUpper(u[from]))
        {
            var hasLower = false;
            for (var k = from; k < to; k++) if (IsLower(u[k])) { hasLower = true; break; }
            if (hasLower) Add(SyntaxKind.Type, from, to);
        }
    }

    private bool FollowedByKeyColon(int i, int end)
    {
        if (i >= end || u[i] != ':') return false;
        return i + 1 >= end || IsBlank(u[i + 1]) || IsNewline(u[i + 1]);
    }

    private bool FollowedByEquals(int i, int end)
    {
        var j = i;
        while (j < end && IsBlank(u[j])) j++;
        return j < end && u[j] == '=';
    }

    /// <summary>`name:` at the start of a Makefile line, but not `name := value`.</summary>
    private bool FollowedByTargetColon(int i, int end)
    {
        var j = i;
        while (j < end && IsBlank(u[j])) j++;
        if (j >= end || u[j] != ':') return false;
        return !(j + 1 < end && u[j + 1] == '=');
    }

    private bool NextSignificantIsColon(int i, int end)
    {
        var j = i;
        while (j < end && IsBlank(u[j])) j++;
        return j < end && u[j] == ':';
    }

    // MARK: skipping

    /// <summary>The index after a block comment whose opener ends at <paramref name="from"/>.</summary>
    private int SkipBlock(int from, int end, string open, string close, bool nests)
    {
        var i = from;
        var depth = 1;
        while (i < end)
        {
            if (HasPrefix(close, i, end))
            {
                depth--;
                i += close.Length;
                if (depth == 0) return i;
            }
            else if (nests && HasPrefix(open, i, end))
            {
                depth++;
                i += open.Length;
            }
            else i++;
        }
        return end;
    }

    /// <summary>The index after a string whose opener ends at <paramref name="from"/>. A single-line string ends at the end of its line, closed or not.</summary>
    private int SkipString(int from, int end, StringRule rule)
    {
        var i = from;
        while (i < end)
        {
            var c = u[i];
            if (rule.Escape is { } escape && c == escape) { i += 2; continue; }
            if (HasPrefix(rule.Close, i, end)) return i + rule.Close.Length;
            if (!rule.Multiline && IsNewline(c)) return i;
            i++;
        }
        return Math.Min(i, end);
    }

    /// <summary>0x1F, 3.14, 1_000, 0b1010, 2e-5, 10px (a number and its suffix are one word); `1..&lt;5` stays two numbers and a range.</summary>
    private int SkipNumber(int from, int end)
    {
        var i = from;
        var isHex = u[i] == '0' && i + 1 < end && (u[i + 1] == 'x' || u[i + 1] == 'X');
        while (i < end)
        {
            var c = u[i];
            if (IsDigit(c) || c == '_' || IsLetter(c)) i++;
            else if (c == '.' && i + 1 < end && IsDigit(u[i + 1])) i++;
            else if ((c == '+' || c == '-') && !isHex && i > from && (u[i - 1] == 'e' || u[i - 1] == 'E')) i++;
            else if (c == '%' && i > from && IsDigit(u[i - 1])) { i++; break; } // 50%
            else break;
        }
        return Math.Max(i, from + 1);
    }
}

// MARK: - language descriptions

internal sealed class StringRule
{
    public readonly string Open, Close;
    public readonly char? Escape;
    public readonly bool Multiline;
    public SyntaxKind Kind = SyntaxKind.String;

    public StringRule(string open, string? close = null, char? escape = '\\', bool multiline = false)
    {
        Open = open;
        Close = close ?? open;
        Escape = escape;
        Multiline = multiline;
    }
}

internal sealed class BlockComment(string open, string close, bool nests = false)
{
    public readonly string Open = open, Close = close;
    public readonly bool Nests = nests;
}

internal sealed partial class LanguageSpec
{
    public List<string> LineComments = [];
    /// <summary>`#` in a shell script or a YAML file only starts a comment after a blank (or at the start of the line): `$#`, `a#b`, `#fff`.</summary>
    public bool CommentNeedsBlankBefore;
    /// <summary>INI / TOML: `#` and `;` count at the start of a line only.</summary>
    public bool CommentOnlyAtLineStart;
    public List<BlockComment> BlockComments = [];
    public List<StringRule> Strings = [];
    /// <summary>A string rule that is a character literal and not a lifetime (Rust: `'a'` is a char, `'a` a lifetime).</summary>
    public bool RustChars;
    public bool StringKeys, StringPrefixes;
    public HashSet<string> Keywords = [], Types = [], Functions = [], Literals = [], DeclaresType = [], DeclaresFunction = [];
    public bool CaseInsensitive, KeywordsOnlyAtLineStart, CapitalizedAreTypes, Macros, KeyColon, KeyEquals, SectionHeaders, TargetColon;
    /// <summary>A character that starts a name besides a letter (`$` in JavaScript), and characters that may be inside one (`-` and `.` in YAML).</summary>
    public HashSet<char> IdentifiersMayStartWith = [], IdentifierExtras = [];
    /// <summary>`@name`, `$name`, `:name` … → the kind of the span.</summary>
    public Dictionary<char, SyntaxKind> Prefixes = [];
    /// <summary>`#include`, `#if`: a directive. DirectiveAnywhere = Swift's `#if` at any place, else only the first word of a line.</summary>
    public bool Directive, DirectiveAnywhere;
    /// <summary>Rust's `#[derive(Debug)]`.</summary>
    public bool AttributeBrackets;
    /// <summary>`$(…)` and `${…}`: the whole expression is one variable (Makefile), or just `${…}` (shell: the `$(` command is plain code inside).</summary>
    public bool VariableParens, VariableBraces;
    public bool IncludeAngles;

    public LanguageSpec Copy()
    {
        var copy = (LanguageSpec)MemberwiseClone();
        copy.LineComments = [.. LineComments];
        copy.BlockComments = [.. BlockComments];
        copy.Strings = [.. Strings];
        copy.Keywords = [.. Keywords];
        copy.Types = [.. Types];
        copy.Functions = [.. Functions];
        copy.Literals = [.. Literals];
        copy.DeclaresType = [.. DeclaresType];
        copy.DeclaresFunction = [.. DeclaresFunction];
        copy.IdentifiersMayStartWith = [.. IdentifiersMayStartWith];
        copy.IdentifierExtras = [.. IdentifierExtras];
        copy.Prefixes = new Dictionary<char, SyntaxKind>(Prefixes);
        return copy;
    }

    public bool IsStringPrefix(string word)
    {
        foreach (var c in word.ToLowerInvariant()) if ("rbfu".IndexOf(c) < 0) return false;
        return true;
    }

    internal bool StartsLineComment(Tokenizer t, int i, int end, bool atLineStart)
    {
        foreach (var prefix in LineComments)
        {
            if (!t.HasPrefixAt(prefix, i, end)) continue;
            if (CommentOnlyAtLineStart && !atLineStart) continue;
            if (CommentNeedsBlankBefore && i > 0)
            {
                var before = t.At(i - 1);
                if (!Tokenizer.IsBlank(before) && !Tokenizer.IsNewline(before) && ";&|(".IndexOf(before) < 0) continue;
            }
            return true;
        }
        return false;
    }

    internal bool OpensString(StringRule rule, Tokenizer t, int i, int end)
    {
        if (!RustChars || rule.Open != "'") return true;
        // 'x' or '\n' or '\u{1F600}' is a char; 'a (no closing quote right behind) is a lifetime
        if (i + 2 < end && t.At(i + 1) != '\\' && t.At(i + 2) == '\'') return true;
        if (i + 3 < end && t.At(i + 1) == '\\')
        {
            var j = i + 2;
            while (j < end && j < i + 12 && t.At(j) != '\'' && !Tokenizer.IsNewline(t.At(j))) j++;
            return j < end && t.At(j) == '\'';
        }
        return false;
    }

    /// <summary>A name that starts with a prefix character, as one span.</summary>
    internal (SyntaxKind Kind, int End)? Prefixed(Tokenizer t, int i, int end, bool atLineStart)
    {
        var c = t.At(i);
        if (Directive && c == '#')
        {
            // Rust attributes: #[derive(Debug)] and #![allow(…)]
            if (AttributeBrackets && i + 1 < end && (t.At(i + 1) == '[' || (t.At(i + 1) == '!' && i + 2 < end && t.At(i + 2) == '[')))
            {
                var depth = 0;
                var j = i + 1;
                var limit = Math.Min(end, i + 300);
                while (j < limit && !Tokenizer.IsNewline(t.At(j)))
                {
                    if (t.At(j) == '[') depth++;
                    else if (t.At(j) == ']') { depth--; if (depth == 0) return (SyntaxKind.Attribute, j + 1); }
                    j++;
                }
                return (SyntaxKind.Attribute, j);
            }
            if ((atLineStart || DirectiveAnywhere) && i + 1 < end && Tokenizer.IsLetter(t.At(i + 1)))
            {
                var j = i + 1;
                while (j < end && Tokenizer.IsWordPart(t.At(j))) j++;
                return (SyntaxKind.Meta, j);
            }
        }
        if ((VariableBraces || VariableParens) && c == '$' && i + 1 < end)
        {
            var next = t.At(i + 1);
            if (next == '{')
            {
                var j = i + 2;
                while (j < end && t.At(j) != '}' && !Tokenizer.IsNewline(t.At(j))) j++;
                return (SyntaxKind.Variable, Math.Min(end, j + 1));
            }
            if (next == '(' && VariableParens)
            {
                var j = i + 2;
                var depth = 1;
                while (j < end && !Tokenizer.IsNewline(t.At(j)))
                {
                    if (t.At(j) == '(') depth++;
                    else if (t.At(j) == ')') { depth--; if (depth == 0) break; }
                    j++;
                }
                return (SyntaxKind.Variable, Math.Min(end, j + 1));
            }
            if (next == '(') return (SyntaxKind.Variable, i + 2); // shell `$(`: the command inside is scanned as code
            if (Tokenizer.IsWordStart(next))
            {
                var j = i + 1;
                while (j < end && Tokenizer.IsWordPart(t.At(j))) j++;
                return (SyntaxKind.Variable, j);
            }
            if (Tokenizer.IsDigit(next) || "?$!@#*-".IndexOf(next) >= 0) return (SyntaxKind.Variable, i + 2);
        }
        if (!Prefixes.TryGetValue(c, out var kind) || i + 1 >= end) return null;
        // Ruby's :symbol is not Foo::Bar or a ? b :c
        if (c == ':' && i > 0 && (t.At(i - 1) == ':' || Tokenizer.IsWordPart(t.At(i - 1)))) return null;
        if (!(Tokenizer.IsWordStart(t.At(i + 1)) || (c == '@' && t.At(i + 1) == '@'))) return null;
        var k = i + 1;
        if (t.At(k) == '@') k++;
        while (k < end && (Tokenizer.IsWordPart(t.At(k))
            || (kind == SyntaxKind.Attribute && t.At(k) == '.' && k + 1 < end && Tokenizer.IsWordStart(t.At(k + 1))))) k++;
        return (kind, k);
    }
}

internal sealed partial class Tokenizer
{
    internal char At(int i) => u[i];
    internal bool HasPrefixAt(string p, int i, int end) => HasPrefix(p, i, end);
}
