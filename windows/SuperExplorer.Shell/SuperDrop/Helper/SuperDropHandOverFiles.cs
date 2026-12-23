using System.Text.Json;
using Microsoft.Win32;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop.Helper;

/// <summary>
/// One lock file of the hand-over (§16.8 / NB3b): held by keeping it open with no sharing. Windows closes the handle when the process ends, however it ends, so a crash
/// never leaves a lock behind. <see cref="TryLock"/> never waits.
/// </summary>
public sealed class SuperDropLockFile(string path) : IDisposable
{
    private FileStream? held;
    public string Path { get; } = path;
    public bool IsHeld => held is not null;

    /// <summary>Takes the lock without waiting. True = held now (also when this object already holds it).</summary>
    public bool TryLock()
    {
        if (held is not null) return true;
        try
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path)!);
            held = new FileStream(Path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None, 1, FileOptions.None);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    /// <summary>Takes the lock, trying every 10 ms for up to <paramref name="seconds"/> (the helper looks at <c>app.lock</c> for an instant; the app must not fail on that).</summary>
    public bool Lock(double seconds)
    {
        var until = DateTime.UtcNow.AddSeconds(seconds);
        while (true)
        {
            if (TryLock()) return true;
            if (DateTime.UtcNow >= until) return false;
            Thread.Sleep(10);
        }
    }

    public void Unlock()
    {
        var file = held;
        held = null;
        file?.Dispose();
    }

    /// <summary>
    /// Is somebody else holding it right now? Takes it and lets it go at once when nobody does, so looking never changes who holds it. A look that meets another
    /// look (both open it for an instant) tries once more before it says yes.
    /// </summary>
    public bool IsHeldByAnother()
    {
        if (held is not null) return false;
        for (var attempt = 0; attempt < 2; attempt++)
        {
            using var probe = new SuperDropLockFile(Path);
            if (probe.TryLock()) return false;
            if (attempt == 0) Thread.Sleep(15);
        }
        return true;
    }

    public void Dispose() => Unlock();
}

/// <summary>The three lock files of one user data folder, <c>&lt;user data&gt;\superdrop\</c>.</summary>
public sealed class SuperDropLocks(string userData)
{
    public string Folder { get; } = System.IO.Path.Combine(userData, "superdrop");
    /// <summary>Held by the app for as long as it runs. The helper looks at it twice a second: if it can take it, no app is running and the helper is the one that answers.</summary>
    public SuperDropLockFile App() => new(System.IO.Path.Combine(Folder, SuperDropHandOverNames.AppLock));
    /// <summary>Held by whoever announces this PC. One that wants to start waits for it; one that goes quiet stops its transport FIRST and lets go AFTER.</summary>
    public SuperDropLockFile Announcing() => new(System.IO.Path.Combine(Folder, SuperDropHandOverNames.AnnouncingLock));
    /// <summary>Held by the helper for its whole life: a second helper leaves at once.</summary>
    public SuperDropLockFile Helper() => new(System.IO.Path.Combine(Folder, SuperDropHandOverNames.HelperLock));
}

/// <summary>"Look now": a named event the app sets when it opens, quits or the switch changes. A hint only: the helper decides from the locks and the settings file.</summary>
public static class SuperDropHandOverSignal
{
    /// <summary>Sets the event (made when it is not there yet).</summary>
    public static void Post(string userData)
    {
        try
        {
            using var signal = new EventWaitHandle(false, EventResetMode.AutoReset, SuperDropHandOverNames.Signal(userData));
            signal.Set();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or WaitHandleCannotBeOpenedException) { }
    }

    /// <summary>The helper's end: waits for a post or for <paramref name="timeout"/>, whichever is first.</summary>
    public static EventWaitHandle Listen(string userData) => new(false, EventResetMode.AutoReset, SuperDropHandOverNames.Signal(userData));
}

/// <summary>Where the helper's Run value is: the real current-user key, or (always under <c>SE_E2E=1</c> and in every test) a file.</summary>
public interface ISuperDropHelperRunValue
{
    /// <summary>The command the value holds; null = there is none.</summary>
    string? Read();
    /// <summary>Sets the value (a command) or removes it (null). Null when done, else a sentence.</summary>
    string? Write(string? command);
    string Kind { get; }
}

/// <summary>The real thing: one value of its own in the current user's <c>Run</c> key. It touches that value and no other.</summary>
public sealed class SuperDropRunKeyValue : ISuperDropHelperRunValue
{
    private const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run";
    public string Kind => "registry";

    public string? Read()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(Key);
            return key?.GetValue(SuperDropHelperRun.ValueName) as string is { Length: > 0 } text ? text : null;
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException) { return null; }
    }

    public string? Write(string? command)
    {
        try
        {
            if (command is not null)
            {
                using var key = Registry.CurrentUser.CreateSubKey(Key);
                key.SetValue(SuperDropHelperRun.ValueName, command, RegistryValueKind.String);
            }
            else
            {
                using var key = Registry.CurrentUser.OpenSubKey(Key, writable: true);
                key?.DeleteValue(SuperDropHelperRun.ValueName, throwOnMissingValue: false);
            }
            return null;
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException)
        {
            return "Windows would not let Super Drop start at sign-in: " + e.Message;
        }
    }
}

/// <summary>The stand-in: <c>&lt;user data&gt;\superdrop\e2e-helper-run.json</c>, read and written by the app and by the helper. Nothing real is ever registered.</summary>
public sealed class SuperDropFileRunValue(string userData) : ISuperDropHelperRunValue
{
    private readonly string file = System.IO.Path.Combine(userData, "superdrop", "e2e-helper-run.json");
    public string Kind => "file";
    public string File => file;
    /// <summary>A test sets this to make the next write fail (Windows refusing), once.</summary>
    public string FailMarker => file + ".fail";

    public string? Read()
    {
        try
        {
            if (!System.IO.File.Exists(file)) return null;
            using var document = JsonDocument.Parse(System.IO.File.ReadAllText(file));
            return document.RootElement.TryGetProperty("command", out var c) && c.GetString() is { Length: > 0 } text ? text : null;
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return null; }
    }

    public string? Write(string? command)
    {
        try
        {
            if (System.IO.File.Exists(FailMarker)) { System.IO.File.Delete(FailMarker); return "Windows would not let Super Drop start at sign-in."; }
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(file)!);
            if (command is not null) System.IO.File.WriteAllText(file, JsonSerializer.Serialize(new { command }));
            else System.IO.File.Delete(file);
            return null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return "The startup entry could not be changed: " + e.Message; }
    }
}
