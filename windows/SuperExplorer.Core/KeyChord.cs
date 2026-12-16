namespace SuperExplorer.Core;

[Flags]
public enum KeyModifiers { None = 0, Ctrl = 1, Shift = 2, Alt = 4, Win = 8 }

/// <summary>
/// A keyboard shortcut as commands, menus and the test driver spell it: <c>"ctrl+h"</c>, <c>"alt+up"</c>, <c>"ctrl+shift+n"</c>,
/// <c>"enter"</c>. <see cref="Key"/> is a lower-case key name: a letter, digit or punctuation character as it is, or one of
/// <c>up down left right enter escape tab space delete backspace home end pageup pagedown f1…f24</c>.
/// </summary>
public readonly record struct KeyChord(string Key, KeyModifiers Modifiers = KeyModifiers.None)
{
    private static readonly HashSet<string> Named =
    [
        "up", "down", "left", "right", "enter", "escape", "tab", "space", "delete", "backspace", "home", "end", "pageup", "pagedown",
    ];

    /// <summary><c>"ctrl+shift+n"</c> → Ctrl + Shift + N. Modifier names: ctrl/control, shift, alt, win. <c>"ctrl++"</c> is Ctrl and the plus key.</summary>
    public static KeyChord? Parse(string? spec)
    {
        var lower = (spec ?? "").Trim().ToLowerInvariant();
        if (lower.Length == 0) return null;
        var tokens = lower.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToList();
        string keyName;
        if (lower.EndsWith('+')) keyName = "+";
        else
        {
            keyName = tokens[^1];
            tokens.RemoveAt(tokens.Count - 1);
        }
        var modifiers = KeyModifiers.None;
        foreach (var token in tokens)
        {
            switch (token)
            {
                case "ctrl" or "control": modifiers |= KeyModifiers.Ctrl; break;
                case "shift": modifiers |= KeyModifiers.Shift; break;
                case "alt": modifiers |= KeyModifiers.Alt; break;
                case "win" or "windows": modifiers |= KeyModifiers.Win; break;
                default: return null;
            }
        }
        var key = KeyName(keyName);
        return key == null ? null : new KeyChord(key, modifiers);
    }

    /// <summary>The canonical name of a key, or null when there is no such key ("return" and "esc" are aliases).</summary>
    public static string? KeyName(string name)
    {
        var lower = name.ToLowerInvariant();
        switch (lower)
        {
            case "return": return "enter";
            case "esc": return "escape";
            case "del": return "delete";
        }
        if (Named.Contains(lower)) return lower;
        if (lower.Length >= 2 && lower[0] == 'f' && int.TryParse(lower.AsSpan(1), out var n) && n is >= 1 and <= 24) return lower;
        return lower.Length == 1 && !char.IsWhiteSpace(lower[0]) ? lower : null;
    }

    /// <summary>"Ctrl+Shift+N", "Alt+Up", "Enter" — the way Windows writes a shortcut beside a menu line.</summary>
    public override string ToString()
    {
        var parts = new List<string>();
        if (Modifiers.HasFlag(KeyModifiers.Ctrl)) parts.Add("Ctrl");
        if (Modifiers.HasFlag(KeyModifiers.Alt)) parts.Add("Alt");
        if (Modifiers.HasFlag(KeyModifiers.Shift)) parts.Add("Shift");
        if (Modifiers.HasFlag(KeyModifiers.Win)) parts.Add("Win");
        parts.Add(Key switch
        {
            "pageup" => "Page Up",
            "pagedown" => "Page Down",
            "escape" => "Esc",
            _ => char.ToUpperInvariant(Key[0]) + Key[1..],
        });
        return string.Join('+', parts);
    }
}
