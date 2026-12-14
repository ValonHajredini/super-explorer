namespace SuperExplorer.Core;

/// <summary>
/// Everything behind typing a path: what typing, ↓ ↑, Tab, → and Enter mean. Every question and every Enter carries a ticket and
/// the text it was for; a suggestion counts only when the user moved onto it (↓ / ↑), accepted it (Tab / →) or clicked it, on a
/// list computed for that very text; an answer for an older text or question is dropped, and the newest Enter wins. The disk work
/// and the delay are handed in (the app runs them off the UI thread; tests answer late on purpose). Use from one thread.
/// </summary>
public sealed class PathEntryModel(
    Func<string, Task<PathInput.Resolution>> resolve,
    Func<string, Task<IReadOnlyList<string>>> suggest,
    Func<CancellationToken, Task>? debounce = null)
{
    /// <summary>What is in the field right now (a change notification can be a keystroke behind).</summary>
    public Func<string> LiveText { get; set; } = () => "";
    /// <summary>Put this text into the field with the caret at its end (a completion).</summary>
    public Action<string> SetText { get; set; } = _ => { };
    /// <summary><see cref="List"/> or <see cref="Highlight"/> changed.</summary>
    public Action ListChanged { get; set; } = () => { };
    /// <summary>A sentence to show (null = none).</summary>
    public Action<string?> Error { get; set; } = _ => { };
    /// <summary>Enter (or a click) led somewhere.</summary>
    public Action<PathInput.Resolution> Resolved { get; set; } = _ => { };

    public PathFieldRules.SuggestionList? List { get; private set; }
    public int Highlight { get; private set; } = -1;

    private string seen = "";
    private int askTicket;
    private string? asking;
    private readonly List<int> moves = [];
    private bool enterWaits;
    private int goTicket;
    private CancellationTokenSource? wait;

    /// <summary>The field opens with this text in it.</summary>
    public void Reset(string text)
    {
        Cancel();
        seen = text;
        SetList(null);
        Error(null);
    }

    /// <summary>The field closed: an answer that comes back now finds nobody to act for.</summary>
    public void Cancel()
    {
        DropQuestion();
        goTicket++;
    }

    private void DropQuestion()
    {
        wait?.Cancel();
        askTicket++;
        asking = null;
        moves.Clear();
        enterWaits = false;
    }

    /// <summary>The text may have changed. A notification for text already known (our own completion) changes nothing.</summary>
    public void TextChanged()
    {
        var text = LiveText();
        if (text == seen) return;
        seen = text;
        Error(null);
        if (Highlight != -1)
        {
            Highlight = -1; // that row belonged to the previous text: Enter no longer goes there, so it must not look as if it did
            ListChanged();
        }
        moves.Clear();
        enterWaits = false;
        goTicket++; // an Enter for the older text must not navigate under a newer one
        _ = SuggestAsync(text, immediate: false);
    }

    /// <summary>↓ (1) / ↑ (-1). True when the key was taken.</summary>
    public bool Arrow(int direction)
    {
        var text = LiveText();
        if (PathFieldRules.Answers(List, text) && List!.Items.Count > 0)
        {
            Highlight = PathFieldRules.MoveHighlight(Highlight, List.Items.Count, direction);
            ListChanged();
            return true;
        }
        if (asking != text) return false;
        PathFieldRules.QueueMove(moves, direction); // the list is on its way: replayed on arrival
        return true;
    }

    /// <summary>Tab, or → with the caret at the end. True when the key was taken.</summary>
    public bool Complete()
    {
        var text = LiveText();
        if (PathFieldRules.CompletionTarget(List, Highlight, text) is { } target)
        {
            Complete(target);
            return true;
        }
        if (asking != text) return false;
        _ = CompleteTypedAsync(text);
        return true;
    }

    /// <summary>Enter goes where the text in the field says right now.</summary>
    public void Enter()
    {
        TextChanged(); // the notification for the last keystroke may not have arrived yet
        var text = LiveText();
        if (PathFieldRules.PickedSuggestion(List, Highlight, text) is { } picked) _ = GoAsync(picked);
        else if (asking == text && moves.Count > 0)
        {
            enterWaits = true; // ↓ landed on a list still coming: Enter follows it, never an older list
            _ = SuggestAsync(text, immediate: true);
        }
        else _ = GoAsync(text);
    }

    /// <summary>A click on a suggestion is a pick (hovering never is).</summary>
    public void Pick(string folder) => _ = GoAsync(folder);

    private async Task GoAsync(string input)
    {
        DropQuestion(); // its answer must not land behind an error or after we left
        var mine = ++goTicket;
        var result = await resolve(input);
        if (mine != goTicket) return; // typed on, a newer Enter, or the field closed
        if (result is PathInput.Failure failure)
        {
            SetList(null);
            Error(failure.Message);
        }
        else Resolved(result);
    }

    private async Task SuggestAsync(string input, bool immediate)
    {
        wait?.Cancel();
        var mine = ++askTicket;
        if (string.IsNullOrWhiteSpace(input))
        {
            asking = null;
            moves.Clear();
            SetList(null);
            return;
        }
        asking = input;
        if (!immediate && debounce != null)
        {
            wait = new CancellationTokenSource();
            try { await debounce(wait.Token); }
            catch (OperationCanceledException) { return; }
            if (mine != askTicket) return;
        }
        var items = await suggest(input);
        if (mine != askTicket || LiveText() != input) return; // the latest text wins
        asking = null;
        var row = PathFieldRules.ReplayMoves(items.Count, moves);
        moves.Clear();
        SetList(new PathFieldRules.SuggestionList(input, items), row);
        if (!enterWaits) return;
        enterWaits = false;
        await GoAsync(row >= 0 ? items[row] : input);
    }

    /// <summary>Tab before the list for this text arrived: ask now, complete the row the arrows point at.</summary>
    private async Task CompleteTypedAsync(string input)
    {
        wait?.Cancel();
        var mine = ++askTicket;
        asking = input;
        var items = await suggest(input);
        if (mine != askTicket || LiveText() != input) return;
        asking = null;
        var row = PathFieldRules.ReplayMoves(items.Count, moves);
        moves.Clear();
        if (items.Count == 0) SetList(new PathFieldRules.SuggestionList(input, items));
        else Complete(items[Math.Max(row, 0)]);
    }

    /// <summary>The folder and a backslash go into the field, and its subfolders are offered at once.</summary>
    private void Complete(string folder)
    {
        var next = PathInput.Completion(folder);
        seen = next;
        SetText(next);
        Error(null);
        SetList(null);
        moves.Clear();
        goTicket++;
        _ = SuggestAsync(next, immediate: true);
    }

    private void SetList(PathFieldRules.SuggestionList? list, int highlight = -1)
    {
        List = list;
        Highlight = highlight;
        ListChanged();
    }
}
