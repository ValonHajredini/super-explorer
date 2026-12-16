namespace SuperExplorer.Core;

// The scanners of the languages that are not "keywords, strings and comments": markup (HTML / XML), CSS, Markdown source and diffs.
// Same rules as the generic scanner: one pass, every loop advances, nothing is retried.

internal sealed partial class Tokenizer
{
    // MARK: HTML and XML

    private void Markup(int from, int end, SyntaxLanguage language)
    {
        var i = from;
        while (i < end)
        {
            var c = u[i];
            if (c == '&') // &amp; &#169;
            {
                var j = i + 1;
                while (j < end && j < i + 10 && (IsWordPart(u[j]) || u[j] == '#')) j++;
                if (j < end && u[j] == ';' && j > i + 1) { Add(SyntaxKind.Literal, i, j + 1); i = j + 1; }
                else i++;
                continue;
            }
            if (c != '<') { i++; continue; }
            if (HasPrefix("<!--", i, end))
            {
                var e = Find("-->", i + 4, end) is { } at ? at + 3 : end;
                Add(SyntaxKind.Comment, i, e);
                i = e;
                continue;
            }
            if (HasPrefix("<![CDATA[", i, end))
            {
                var e = Find("]]>", i + 9, end) is { } at ? at + 3 : end;
                Add(SyntaxKind.String, i, e);
                i = e;
                continue;
            }
            if (i + 1 >= end) break;
            var next = u[i + 1];
            if (next == '?' || next == '!') // <?xml … ?>   <!DOCTYPE html>
            {
                var j = i + 2;
                while (j < end && u[j] != '>') j++;
                var e = Math.Min(end, j + 1);
                Add(SyntaxKind.Meta, i, e);
                i = e;
                continue;
            }
            if (!(IsLetter(next) || (next == '/' && i + 2 < end && IsLetter(u[i + 2])))) { i++; continue; }
            // a tag: `<name` or `</name`, its attributes, then `>` or `/>`
            var closing = next == '/';
            var nameStart = i + (closing ? 2 : 1);
            var nameEnd = nameStart;
            while (nameEnd < end && (IsWordPart(u[nameEnd]) || u[nameEnd] == '-' || u[nameEnd] == ':' || u[nameEnd] == '.')) nameEnd++;
            Add(SyntaxKind.Tag, i, nameEnd);
            var name = Word(nameStart, nameEnd).ToLowerInvariant();
            var k = nameEnd;
            var selfClosing = false;
            while (k < end)
            {
                var d = u[k];
                if (d == '>') { Add(SyntaxKind.Tag, k, k + 1); k++; break; }
                if (d == '/' && k + 1 < end && u[k + 1] == '>') { selfClosing = true; Add(SyntaxKind.Tag, k, k + 2); k += 2; break; }
                if (d == '"' || d == '\'')
                {
                    var q = k + 1;
                    while (q < end && u[q] != d) q++;
                    var e = Math.Min(end, q + 1);
                    Add(SyntaxKind.String, k, e);
                    k = e;
                    continue;
                }
                if (IsWordStart(d) || d == '@' || d == ':')
                {
                    var q = k + 1;
                    while (q < end && (IsWordPart(u[q]) || u[q] == '-' || u[q] == ':' || u[q] == '.')) q++;
                    Add(SyntaxKind.Attribute, k, q);
                    k = q;
                    continue;
                }
                k++;
            }
            i = k;
            // a script or a style element: its body is JavaScript or CSS, up to the closing tag
            if (language == SyntaxLanguage.Html && !closing && !selfClosing && (name == "script" || name == "style"))
            {
                var bodyEnd = FindIgnoreCase("</" + name, i, end) ?? end;
                if (name == "script") Generic(i, bodyEnd, LanguageSpec.For(SyntaxLanguage.JavaScript) ?? new LanguageSpec());
                else Css(i, bodyEnd);
                i = bodyEnd;
            }
        }
    }

    private int? Find(string needle, int from, int end)
    {
        if (needle.Length == 0 || from >= end) return null;
        var i = from;
        while (i + needle.Length <= end)
        {
            if (u[i] == needle[0] && HasPrefix(needle, i, end)) return i;
            i++;
        }
        return null;
    }

    private int? FindIgnoreCase(string needle, int from, int end)
    {
        if (needle.Length == 0 || from >= end) return null;
        static char Lower(char c) => IsUpper(c) ? (char)(c + 32) : c;
        var i = from;
        while (i + needle.Length <= end)
        {
            var matches = true;
            for (var k = 0; k < needle.Length; k++) if (Lower(u[i + k]) != Lower(needle[k])) { matches = false; break; }
            if (matches) return i;
            i++;
        }
        return null;
    }

    // MARK: CSS (and Sass / Less)

    private void Css(int from, int end)
    {
        var i = from;
        var depth = 0;
        var parens = 0;
        var inValue = false;
        while (i < end)
        {
            var c = u[i];
            if (IsNewline(c) || IsBlank(c)) { i++; continue; }
            if (HasPrefix("/*", i, end))
            {
                var e = Find("*/", i + 2, end) is { } at ? at + 2 : end;
                Add(SyntaxKind.Comment, i, e);
                i = e;
                continue;
            }
            if (c == '/' && i + 1 < end && u[i + 1] == '/' && !inValue) // Sass / Less line comment
            {
                var e = LineEnd(i, end);
                Add(SyntaxKind.Comment, i, e);
                i = e;
                continue;
            }
            if (c == '"' || c == '\'')
            {
                var q = i + 1;
                while (q < end && u[q] != c && !IsNewline(u[q]))
                {
                    if (u[q] == '\\') q++;
                    q++;
                }
                var e = Math.Min(end, q + 1);
                Add(SyntaxKind.String, i, e);
                i = e;
                continue;
            }
            switch (c)
            {
                case '{': depth++; inValue = false; i++; continue;
                case '}': depth = Math.Max(0, depth - 1); inValue = false; i++; continue;
                case ';': inValue = false; i++; continue;
                case '(': parens++; i++; continue;
                case ')': parens = Math.Max(0, parens - 1); i++; continue;
            }
            if (c == '@') // @media, @import, @include
            {
                var j = i + 1;
                while (j < end && (IsWordPart(u[j]) || u[j] == '-')) j++;
                Add(SyntaxKind.Keyword, i, j);
                i = j;
                continue;
            }
            if (c == '$') // Sass $variable
            {
                var j = i + 1;
                while (j < end && (IsWordPart(u[j]) || u[j] == '-')) j++;
                Add(SyntaxKind.Variable, i, j);
                i = j;
                continue;
            }
            if (inValue)
            {
                if (IsDigit(c) || (c == '.' && i + 1 < end && IsDigit(u[i + 1])))
                {
                    var e = SkipNumber(i, end);
                    Add(SyntaxKind.Number, i, e);
                    i = e;
                }
                else if (c == '#') // #1a2b3c
                {
                    var j = i + 1;
                    while (j < end && IsHex(u[j])) j++;
                    Add(SyntaxKind.Number, i, j);
                    i = Math.Max(j, i + 1);
                }
                else if (c == '!') // !important
                {
                    var j = i + 1;
                    while (j < end && IsBlank(u[j])) j++;
                    if (HasPrefix("important", j, end)) { Add(SyntaxKind.Keyword, i, j + 9); i = j + 9; }
                    else i++;
                }
                else if (IsWordStart(c) || c == '-')
                {
                    var j = i + 1;
                    while (j < end && (IsWordPart(u[j]) || u[j] == '-')) j++;
                    if (j < end && u[j] == '(') Add(SyntaxKind.Function, i, j);
                    else if (c == '-' && i + 1 < end && u[i + 1] == '-') Add(SyntaxKind.Variable, i, j);
                    i = j;
                }
                else i++;
                continue;
            }
            // selectors and property names
            if (c == '.' || c == '#' || c == ':' || c == '&' || IsWordStart(c) || c == '-')
            {
                var prefix = c;
                var j = i + 1;
                if (c == ':' && j < end && u[j] == ':') j++;
                if (c == '&') { i++; continue; }
                while (j < end && (IsWordPart(u[j]) || u[j] == '-')) j++;
                if (j == i + 1 && (prefix == '.' || prefix == '#' || prefix == ':')) { i++; continue; }
                // `name:` followed by a value that ends in `;` or `}` is a declaration; `a:hover {` is a selector
                var k = j;
                while (k < end && IsBlank(u[k])) k++;
                if ((depth > 0 || parens > 0) && prefix != '.' && prefix != '#' && prefix != ':' && k < end && u[k] == ':'
                    && (parens > 0 || DeclarationFollows(k + 1, end)))
                {
                    Add(u[i] == '-' && i + 1 < end && u[i + 1] == '-' ? SyntaxKind.Variable : SyntaxKind.Property, i, j);
                    i = k + 1;
                    if (parens == 0) inValue = true;
                    continue;
                }
                Add(prefix switch { '.' => SyntaxKind.Type, '#' => SyntaxKind.Attribute, ':' => SyntaxKind.Literal, _ => SyntaxKind.Tag }, i, j);
                i = j;
                continue;
            }
            i++;
        }
    }

    /// <summary>After `name:`: is a value coming (ends in `;` or `}`) rather than a selector's block (`{`)? Looks at most 300 characters ahead.</summary>
    private bool DeclarationFollows(int from, int end)
    {
        var j = from;
        var limit = Math.Min(end, from + 300);
        while (j < limit)
        {
            switch (u[j])
            {
                case '{': return false;
                case ';': case '}': return true;
                default: j++; break;
            }
        }
        return true;
    }

    // MARK: Markdown source

    private void Markdown(int from, int end)
    {
        var i = from;
        (char Marker, int Count, SyntaxLanguage? Language, int Body)? fence = null;
        while (i < end)
        {
            var le = LineEnd(i, end);
            var next = le;
            if (next < end && u[next] == Cr) next++;
            if (next < end && u[next] == Lf) next++;
            var j = i;
            while (j < le && IsBlank(u[j])) j++;
            var indent = j - i;

            if (fence is { } open)
            {
                var k = j;
                while (k < le && u[k] == open.Marker) k++;
                var rest = k;
                while (rest < le && IsBlank(u[rest])) rest++;
                if (indent < 4 && k - j >= open.Count && rest == le)
                {
                    HighlightFence(open.Language, open.Body, i);
                    Add(SyntaxKind.Meta, j, le);
                    fence = null;
                }
                i = next;
                continue;
            }
            if (indent < 4 && j < le && (u[j] == '`' || u[j] == '~'))
            {
                var k = j;
                while (k < le && u[k] == u[j]) k++;
                if (k - j >= 3)
                {
                    fence = (u[j], k - j, TextKinds.FromFence(Word(k, le)), next);
                    Add(SyntaxKind.Meta, j, le);
                    i = next;
                    continue;
                }
            }
            if (indent < 4 && j < le)
            {
                var c = u[j];
                if (c == '#') // # Heading
                {
                    var k = j;
                    while (k < le && u[k] == '#') k++;
                    if (k - j <= 6 && (k == le || IsBlank(u[k])))
                    {
                        Add(SyntaxKind.Heading, j, le);
                        i = next;
                        continue;
                    }
                }
                if (c == '-' || c == '*' || c == '_' || c == '=') // --- *** ___ (a rule) or a bullet
                {
                    var k = j;
                    var count = 0;
                    while (k < le && (u[k] == c || IsBlank(u[k]))) { if (u[k] == c) count++; k++; }
                    if (k == le && count >= 3 && c != '=') { Add(SyntaxKind.Meta, j, le); i = next; continue; }
                    if (c == '=' && k == le && count >= 1) { Add(SyntaxKind.Meta, j, le); i = next; continue; } // a setext underline
                }
                var body = j;
                if (c == '>') // > quote
                {
                    Add(SyntaxKind.Comment, j, j + 1);
                    body = j + 1;
                }
                else if ((c == '-' || c == '*' || c == '+') && j + 1 < le && IsBlank(u[j + 1])) // - item
                {
                    Add(SyntaxKind.Keyword, j, j + 1);
                    body = j + 1;
                }
                else if (IsDigit(c)) // 1. item
                {
                    var k = j;
                    while (k < le && IsDigit(u[k])) k++;
                    if (k < le && k - j <= 9 && (u[k] == '.' || u[k] == ')') && k + 1 < le && IsBlank(u[k + 1]))
                    {
                        Add(SyntaxKind.Keyword, j, k + 1);
                        body = k + 1;
                    }
                }
                Inline(body, le);
            }
            i = next;
        }
        if (fence is { } still) HighlightFence(still.Language, still.Body, end);
    }

    /// <summary>The body of a fenced block: coloured as its language when the fence names one we know, else as a string.</summary>
    private void HighlightFence(SyntaxLanguage? language, int from, int to)
    {
        if (to <= from) return;
        if (language is { } known && known != SyntaxLanguage.Markdown) Run(known, from, to);
        else Add(SyntaxKind.String, from, to);
    }

    /// <summary>
    /// The longest run of backticks that can open inline code. (A longer run opens nothing: with no bound, a line made of runs of
    /// ever different lengths would be searched once per length.)
    /// </summary>
    internal const int MaxCodeTicks = 16;

    /// <summary>
    /// `code`, [links](url), **strong**, *emphasis* and &lt;tags&gt; inside one line. Linear in the line's length: every search for a
    /// closer either consumes what it searched (the closer was found) or is remembered, so the rest of the line is never searched
    /// twice for the same thing. A closer is defined by where it is alone (a `]`, a `)`, a run of exactly n backticks or stars), never
    /// by where the search started, which is what makes the memory valid.
    /// </summary>
    private void Inline(int from, int to)
    {
        var i = from;
        // the first `]` at or after the last place it was looked for from, and the same for `)` (`to` = there is none)
        var closeBracket = from - 1;
        var closeParen = from - 1;
        // run lengths (bit n) of backticks, stars and underscores that have no closer in the rest of the line
        uint deadTicks = 0;
        uint deadStars = 0, deadUnderscores = 0;
        while (i < to)
        {
            var c = u[i];
            switch (c)
            {
                case '`': // `code` — closed by a run of backticks as long as the opening one
                {
                    var n = 0;
                    while (i + n < to && u[i + n] == '`') n++;
                    if (n > MaxCodeTicks || (deadTicks & (1u << n)) != 0) { i += n; continue; }
                    var j = i + n;
                    int? closed = null;
                    while (j < to)
                    {
                        if (u[j] == '`')
                        {
                            var m = 0;
                            while (j + m < to && u[j + m] == '`') m++;
                            if (m == n) { closed = j + m; break; }
                            j += m;
                        }
                        else j++;
                    }
                    if (closed is { } end) { Add(SyntaxKind.String, i, end); i = end; }
                    else { deadTicks |= 1u << n; i += n; }
                    break;
                }
                case '[': // [text](url)
                {
                    if (closeBracket <= i)
                    {
                        var j = i + 1;
                        while (j < to && u[j] != ']') j++;
                        closeBracket = j;
                    }
                    var close = closeBracket;
                    if (close + 1 < to && u[close + 1] == '(')
                    {
                        if (closeParen < close + 2)
                        {
                            var k = close + 2;
                            while (k < to && u[k] != ')') k++;
                            closeParen = k;
                        }
                        var paren = closeParen;
                        if (paren < to)
                        {
                            Add(SyntaxKind.Link, i, paren + 1);
                            i = paren + 1;
                            continue;
                        }
                    }
                    i++;
                    break;
                }
                case '*':
                case '_': // **strong**, *emphasis*, __strong__, _emphasis_
                {
                    var n = 0;
                    while (i + n < to && u[i + n] == c) n++;
                    var intraWord = c == '_' && i > from && IsWordPart(u[i - 1]);
                    var dead = c == '*' ? deadStars : deadUnderscores;
                    if (n <= 3 && (dead & (1u << n)) == 0 && !intraWord && i + n < to && !IsBlank(u[i + n]))
                    {
                        var j = i + n;
                        int? closed = null;
                        while (j < to)
                        {
                            if (u[j] == c)
                            {
                                var m = 0;
                                while (j + m < to && u[j + m] == c) m++;
                                if (m == n && !IsBlank(u[j - 1])) { closed = j + m; break; }
                                j += m;
                            }
                            else j++;
                        }
                        if (closed is { } end) { Add(SyntaxKind.Emphasis, i, end); i = end; continue; }
                        if (c == '*') deadStars |= 1u << n; else deadUnderscores |= 1u << n;
                    }
                    i += Math.Max(n, 1);
                    break;
                }
                case '<': // <a href…> / <https://…>
                {
                    var j = i + 1;
                    while (j < to && u[j] != '>' && u[j] != '<') j++;
                    if (j < to && u[j] == '>' && j > i + 1 && (IsLetter(u[i + 1]) || u[i + 1] == '/' || u[i + 1] == '!'))
                    {
                        Add(SyntaxKind.Tag, i, j + 1);
                        i = j + 1;
                    }
                    else i++;
                    break;
                }
                default: i++; break;
            }
        }
    }

    // MARK: diffs

    private void Diff(int from, int end)
    {
        var i = from;
        while (i < end)
        {
            var le = LineEnd(i, end);
            if (le > i)
            {
                var c = u[i];
                var line = Word(i, Math.Min(le, i + 12));
                if (line.StartsWith("+++", StringComparison.Ordinal) || line.StartsWith("---", StringComparison.Ordinal)
                    || line.StartsWith("diff ", StringComparison.Ordinal) || line.StartsWith("index ", StringComparison.Ordinal)
                    || line.StartsWith("new file", StringComparison.Ordinal) || line.StartsWith("deleted file", StringComparison.Ordinal)
                    || line.StartsWith("similarity", StringComparison.Ordinal) || line.StartsWith("rename ", StringComparison.Ordinal))
                    Add(SyntaxKind.Meta, i, le);
                else if (c == '@' && le > i + 1 && u[i + 1] == '@') Add(SyntaxKind.Keyword, i, le);
                else if (c == '+') Add(SyntaxKind.Inserted, i, le);
                else if (c == '-') Add(SyntaxKind.Deleted, i, le);
            }
            var next = le;
            if (next < end && u[next] == Cr) next++;
            if (next < end && u[next] == Lf) next++;
            i = Math.Max(next, i + 1);
        }
    }
}
