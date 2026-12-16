namespace SuperExplorer.App.Services;

/// <summary>A plain text log, written only in test mode (<c>&lt;user data&gt;\app.log</c>): a test reads what happened, and a crash reason.</summary>
public sealed class AppLog(string? path)
{
    private readonly object gate = new();

    public void Write(string line)
    {
        if (path == null) return;
        lock (gate)
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                File.AppendAllText(path, line + "\n");
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}
