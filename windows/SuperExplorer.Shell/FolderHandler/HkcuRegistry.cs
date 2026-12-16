using Microsoft.Win32;
using SuperExplorer.Core;

namespace SuperExplorer.Shell;

/// <summary>
/// The real registry (<c>HKEY_CURRENT_USER</c>), for a normal run of the app only. It refuses every key outside the folder handler's
/// three roots (<see cref="RegistryGuard"/>). Nothing builds it under <c>SE_E2E=1</c> or in a test.
/// </summary>
public sealed class HkcuRegistry : IRegistryStore
{
    public bool KeyExists(string key)
    {
        using var opened = Registry.CurrentUser.OpenSubKey(RegistryGuard.Check(key));
        return opened != null;
    }

    public string? GetValue(string key, string name)
    {
        using var opened = Registry.CurrentUser.OpenSubKey(RegistryGuard.Check(key));
        return opened?.GetValue(name, null, RegistryValueOptions.DoNotExpandEnvironmentNames) as string;
    }

    public void SetValue(string key, string name, string value)
    {
        using var opened = Registry.CurrentUser.CreateSubKey(RegistryGuard.Check(key));
        opened.SetValue(name, value, RegistryValueKind.String);
    }

    public void DeleteValue(string key, string name)
    {
        using var opened = Registry.CurrentUser.OpenSubKey(RegistryGuard.Check(key), writable: true);
        opened?.DeleteValue(name, throwOnMissingValue: false);
    }

    public bool DeleteKeyIfEmpty(string key)
    {
        var path = RegistryGuard.Check(key);
        using (var opened = Registry.CurrentUser.OpenSubKey(path))
        {
            if (opened == null || opened.ValueCount > 0 || opened.SubKeyCount > 0) return false;
        }
        try { Registry.CurrentUser.DeleteSubKey(path, throwOnMissingSubKey: false); }
        catch (InvalidOperationException) { return false; } // it gained a subkey in between
        return true;
    }
}
