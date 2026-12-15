using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>
/// The part of the current user's registry the folder handler touches: named values of keys (key paths are relative to
/// <c>HKEY_CURRENT_USER</c>, <c>\</c>-separated; the value name <c>""</c> is a key's default value). The real one is
/// <c>SuperExplorer.Shell.HkcuRegistry</c>; tests and every <c>SE_E2E=1</c> run use <see cref="FileRegistryStore"/> or
/// <see cref="MemoryRegistryStore"/>, so no test ever reads or writes the real registry.
/// </summary>
public interface IRegistryStore
{
    bool KeyExists(string key);
    /// <summary>Null when the key or the value is not there.</summary>
    string? GetValue(string key, string name);
    /// <summary>Makes the key (and the keys above it) when needed.</summary>
    void SetValue(string key, string name, string value);
    /// <summary>Nothing happens when it is not there.</summary>
    void DeleteValue(string key, string name);
    /// <summary>Deletes the key only when it has no values and no subkeys; false when it was not deleted (or not there).</summary>
    bool DeleteKeyIfEmpty(string key);
}

/// <summary>The only keys the folder handler may touch: anything else is refused, whichever store is behind it.</summary>
public static class RegistryGuard
{
    public static bool IsAllowed(string key)
    {
        var path = key.Replace('/', '\\').Trim('\\');
        if (path.Contains("..", StringComparison.Ordinal) || path.Contains("\\\\", StringComparison.Ordinal)) return false;
        return FolderHandlerKeys.Roots.Any(root =>
            path.Equals(root, StringComparison.OrdinalIgnoreCase) || path.StartsWith(root + "\\", StringComparison.OrdinalIgnoreCase));
    }

    public static string Check(string key) =>
        IsAllowed(key) ? key.Replace('/', '\\').Trim('\\') : throw new InvalidOperationException($"The registry key \"{key}\" is not one the folder handler may touch.");
}

/// <summary>A registry in memory (unit tests).</summary>
public class MemoryRegistryStore : IRegistryStore
{
    private readonly Dictionary<string, Dictionary<string, string>> keys = new(StringComparer.OrdinalIgnoreCase);

    protected Dictionary<string, Dictionary<string, string>> Keys => keys;
    /// <summary>Every write and delete asked for, in order (a test can say nothing else was touched).</summary>
    public List<string> Log { get; } = [];

    private static string K(string key) => RegistryGuard.Check(key);

    public bool KeyExists(string key) => keys.Keys.Any(k => IsSelfOrBelow(k, K(key)));

    private static bool IsSelfOrBelow(string candidate, string key) =>
        candidate.Equals(key, StringComparison.OrdinalIgnoreCase) || candidate.StartsWith(key + "\\", StringComparison.OrdinalIgnoreCase);

    public string? GetValue(string key, string name) =>
        keys.TryGetValue(K(key), out var values) && values.TryGetValue(name, out var value) ? value : null;

    public void SetValue(string key, string name, string value)
    {
        var path = K(key);
        Log.Add($"set {path} [{name}]");
        // the keys above exist too
        var parts = path.Split('\\');
        for (var i = 1; i < parts.Length; i++)
        {
            var parent = string.Join('\\', parts.Take(i));
            if (RegistryGuard.IsAllowed(parent) && !keys.ContainsKey(parent)) keys[parent] = new(StringComparer.Ordinal);
        }
        if (!keys.TryGetValue(path, out var values)) keys[path] = values = new(StringComparer.Ordinal);
        values[name] = value;
        Saved();
    }

    public void DeleteValue(string key, string name)
    {
        var path = K(key);
        if (keys.TryGetValue(path, out var values) && values.Remove(name))
        {
            Log.Add($"delete {path} [{name}]");
            Saved();
        }
    }

    public bool DeleteKeyIfEmpty(string key)
    {
        var path = K(key);
        if (!keys.TryGetValue(path, out var values) || values.Count > 0) return false;
        if (keys.Keys.Any(k => k.StartsWith(path + "\\", StringComparison.OrdinalIgnoreCase))) return false;
        keys.Remove(path);
        Log.Add($"delete-key {path}");
        Saved();
        return true;
    }

    protected virtual void Saved() { }
}

/// <summary>
/// The stand-in for the registry under <c>SE_E2E=1</c>: a JSON file in the user data folder, read again on every call, so a test can
/// write what Windows or another program would have there and read what the app wrote. Never the real registry.
/// </summary>
public sealed class FileRegistryStore(string file) : IRegistryStore
{
    public string File { get; } = file;
    private readonly object gate = new();

    private sealed class Inner : MemoryRegistryStore
    {
        public Dictionary<string, Dictionary<string, string>> Data => Keys;
        public Action? OnSaved;
        protected override void Saved() => OnSaved?.Invoke();
    }

    private T With<T>(Func<MemoryRegistryStore, T> action)
    {
        lock (gate)
        {
            var inner = new Inner();
            Load(inner);
            inner.OnSaved = () => Save(inner);
            return action(inner);
        }
    }

    private void Load(Inner into)
    {
        try
        {
            if (!System.IO.File.Exists(File)) return;
            var read = JsonSerializer.Deserialize<Dictionary<string, Dictionary<string, string>>>(System.IO.File.ReadAllText(File));
            if (read == null) return;
            foreach (var (key, values) in read)
                if (RegistryGuard.IsAllowed(key)) into.Data[key] = new Dictionary<string, string>(values, StringComparer.Ordinal);
        }
        catch (Exception error) when (error is IOException or JsonException or UnauthorizedAccessException) { into.Data.Clear(); }
    }

    private void Save(Inner from)
    {
        var folder = Path.GetDirectoryName(File);
        if (!string.IsNullOrEmpty(folder)) Directory.CreateDirectory(folder);
        var temporary = File + ".tmp";
        System.IO.File.WriteAllText(temporary, JsonSerializer.Serialize(from.Data));
        System.IO.File.Move(temporary, File, overwrite: true);
    }

    public bool KeyExists(string key) => With(s => s.KeyExists(key));
    public string? GetValue(string key, string name) => With(s => s.GetValue(key, name));
    public void SetValue(string key, string name, string value) => With(s => { s.SetValue(key, name, value); return 0; });
    public void DeleteValue(string key, string name) => With(s => { s.DeleteValue(key, name); return 0; });
    public bool DeleteKeyIfEmpty(string key) => With(s => s.DeleteKeyIfEmpty(key));
}
