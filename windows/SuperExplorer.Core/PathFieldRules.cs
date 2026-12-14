namespace SuperExplorer.Core;

/// <summary>
/// The rules that keep "Enter goes exactly where you typed" true. Suggestions come back later than the keystroke that asked and in
/// any order, so the field never trusts "the list on screen": it asks whether that list answers the text in it right now.
/// </summary>
public static class PathFieldRules
{
    /// <summary>A suggestion list together with the exact text it was computed for.</summary>
    public sealed record SuggestionList(string Text, IReadOnlyList<string> Items);

    /// <summary>True when the list was computed for <paramref name="text"/>: the only kind Tab / → / Enter may act on.</summary>
    public static bool Answers(SuggestionList? list, string text) => list != null && list.Text == text;

    /// <summary>The folder Enter goes to instead of the typed text: only a row the user moved onto, on a list for that text.</summary>
    public static string? PickedSuggestion(SuggestionList? list, int highlight, string text) =>
        Answers(list, text) && highlight >= 0 && highlight < list!.Items.Count ? list.Items[highlight] : null;

    /// <summary>What Tab / → complete: the highlighted row, else the first, of a list that answers the text.</summary>
    public static string? CompletionTarget(SuggestionList? list, int highlight, string text)
    {
        if (!Answers(list, text)) return null;
        var row = Math.Max(highlight, 0);
        return row < list!.Items.Count ? list.Items[row] : null;
    }

    /// <summary>The next highlighted row for ↑ / ↓ (wraps; -1 = nothing highlighted yet).</summary>
    public static int MoveHighlight(int current, int count, int direction)
    {
        if (count <= 0) return -1;
        if (direction > 0) return current < 0 || current >= count - 1 ? 0 : current + 1;
        return current <= 0 ? count - 1 : current - 1;
    }

    /// <summary>The row ↓ / ↑ presses land on, replayed from nothing highlighted.</summary>
    public static int ReplayMoves(int count, IEnumerable<int> moves) =>
        moves.Aggregate(-1, (row, direction) => MoveHighlight(row, count, direction));

    /// <summary>A held ↓ / ↑ while an answer is very late queues no more than this.</summary>
    public const int MaxQueuedMoves = 64;

    public static void QueueMove(List<int> moves, int direction)
    {
        if (moves.Count < MaxQueuedMoves) moves.Add(direction > 0 ? 1 : -1);
    }
}
