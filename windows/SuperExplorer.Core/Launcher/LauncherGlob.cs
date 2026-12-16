namespace SuperExplorer.Core;

/// <summary>
/// "Show when the folder has …" patterns: <c>*</c> = any run of characters, <c>?</c> = any one character, everything else literal;
/// anchored (the whole name) and case-insensitive (Windows names are). No regular expression: a hostile pattern cannot blow up.
/// </summary>
public static class LauncherGlob
{
    public static bool Matches(string pattern, string name)
    {
        var p = pattern.Trim().ToLowerInvariant();
        return p.Length > 0 && Match(p, name.ToLowerInvariant()); // a blank pattern matches nothing
    }

    /// <summary>Iterative wildcard match with one backtrack point. Both sides already lower-case.</summary>
    private static bool Match(string p, string n)
    {
        int pi = 0, ni = 0, star = -1, mark = 0;
        while (ni < n.Length)
        {
            if (pi < p.Length && p[pi] == '*') { star = pi; mark = ni; pi++; }
            else if (pi < p.Length && (p[pi] == '?' || p[pi] == n[ni])) { pi++; ni++; }
            else if (star >= 0) { pi = star + 1; mark++; ni = mark; }
            else return false;
        }
        while (pi < p.Length && p[pi] == '*') pi++;
        return pi == p.Length;
    }

    public static bool AnyMatch(IEnumerable<string> patterns, IEnumerable<string> names) => Matched(patterns, names).Count > 0;

    /// <summary>
    /// The patterns (as written) that match at least one of <paramref name="names"/> — one pass over the names, each lower-cased once,
    /// and the common shapes (<c>package.json</c>, <c>*.sln</c>, <c>build.gradle*</c>) answered without a character-by-character match,
    /// so a 100,000-file folder costs a few milliseconds off the UI thread. Same answers as <see cref="Matches"/> for every pattern.
    /// </summary>
    public static HashSet<string> Matched(IEnumerable<string> patterns, IEnumerable<string> names)
    {
        var shapes = new List<(string Original, int Kind, string Text)>(); // 0 literal, 1 suffix (*tail), 2 prefix (head*), 3 general
        foreach (var original in patterns.Distinct(StringComparer.Ordinal))
        {
            var t = original.Trim().ToLowerInvariant();
            if (t.Length == 0) continue;
            static bool Wild(char c) => c is '*' or '?';
            if (!t.Any(Wild)) shapes.Add((original, 0, t));
            else if (t[0] == '*' && !t.AsSpan(1).ContainsAny('*', '?')) shapes.Add((original, 1, t[1..]));
            else if (t[^1] == '*' && !t.AsSpan(0, t.Length - 1).ContainsAny('*', '?')) shapes.Add((original, 2, t[..^1]));
            else shapes.Add((original, 3, t));
        }
        var found = new HashSet<string>(StringComparer.Ordinal);
        if (shapes.Count == 0) return found;
        foreach (var name in names)
        {
            var lower = name.ToLowerInvariant();
            shapes.RemoveAll(s =>
            {
                var hit = s.Kind switch
                {
                    0 => lower == s.Text,
                    1 => lower.EndsWith(s.Text, StringComparison.Ordinal),
                    2 => lower.StartsWith(s.Text, StringComparison.Ordinal),
                    _ => Match(s.Text, lower),
                };
                if (hit) found.Add(s.Original);
                return hit;
            });
            if (shapes.Count == 0) break;
        }
        return found;
    }
}
