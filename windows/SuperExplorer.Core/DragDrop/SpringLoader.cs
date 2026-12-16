namespace SuperExplorer.Core;

/// <summary>
/// A drag resting on a folder opens it. Pure: the caller says what the drag is over and what time it is. The folder opens once per
/// rest; moving to another folder (or off every folder) starts the wait again.
/// </summary>
public sealed class SpringLoader(TimeSpan delay)
{
    private string? over;
    private DateTime since;
    private bool opened;

    public TimeSpan Delay { get; } = delay;

    /// <summary>The folder the drag rests on now (null: none). True when it has rested long enough and is to open.</summary>
    public bool Over(string? folder, DateTime now)
    {
        if (!string.Equals(folder, over, StringComparison.OrdinalIgnoreCase))
        {
            over = folder;
            since = now;
            opened = false;
            return false;
        }
        if (folder == null || opened || now - since < Delay) return false;
        opened = true;
        return true;
    }

    public string? Current => over;

    public void Reset() => over = null;
}
