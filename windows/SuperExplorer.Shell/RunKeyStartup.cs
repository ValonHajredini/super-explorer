using Microsoft.Win32;
using SuperExplorer.Core;

namespace SuperExplorer.Shell;

/// <summary>
/// "Start at sign-in" in the real current-user "Run" key. Built only by a normal run of the app: never under <c>SE_E2E=1</c>, never in a
/// test (a file stands in, <see cref="FileStartupRegistration"/>). It touches one value, ours, and removes it only while it is ours.
/// </summary>
public sealed class RunKeyStartup : IStartupRegistration
{
    private const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string ValueName = "Super Explorer";

    public bool IsEnabled()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(Key);
            return key?.GetValue(ValueName) is string { Length: > 0 };
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException) { return false; }
    }

    public string? Set(bool on, string command)
    {
        try
        {
            if (on)
            {
                using var key = Registry.CurrentUser.CreateSubKey(Key);
                key.SetValue(ValueName, command, RegistryValueKind.String);
            }
            else
            {
                using var key = Registry.CurrentUser.OpenSubKey(Key, writable: true);
                key?.DeleteValue(ValueName, throwOnMissingValue: false);
            }
            return null;
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException)
        {
            return "The startup entry could not be changed: " + e.Message;
        }
    }
}
