using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.DefaultFileManager;

/// <summary>
/// What happens at the very start of the process, before the app proper: a launch through our registry entries (the command line
/// carries <c>--folder-handler</c>), and <c>--remove-folder-handler</c> (what an uninstaller runs).
/// </summary>
internal static class FolderHandlerEntry
{
    public const string RemoveArgument = "--remove-folder-handler";

    /// <summary>
    /// Null: carry on with <paramref name="arguments"/> (changed to what to open). A number: the launch is over, exit with it.
    /// </summary>
    public static int? Handle(string[] args, AppEnvironment environment, out string[] arguments)
    {
        arguments = args;
        if (args.Contains(RemoveArgument, StringComparer.OrdinalIgnoreCase)) return Remove(environment);
        if (!args.Contains(FolderHandlerRules.Marker, StringComparer.OrdinalIgnoreCase)) return null;

        var alt = environment.AltDownOverride ?? ExplorerLaunch.IsAltDown();
        var decision = FolderHandlerLaunch.Decide(args, alt);
        switch (decision.Kind)
        {
            case LaunchKind.Explorer:
                return ToExplorer(decision, environment);
            case LaunchKind.OpenHome:
                arguments = [environment.Home];
                return null;
            case LaunchKind.Open:
                arguments = [.. decision.Arguments];
                return null;
            default:
                return null;
        }
    }

    private static int ToExplorer(LaunchDecision decision, AppEnvironment environment)
    {
        try
        {
            if (environment.ExplorerLog is { } log)
            {
                // a test run never starts Explorer: it says what it would have been given
                var folder = Path.GetDirectoryName(log);
                if (!string.IsNullOrEmpty(folder)) Directory.CreateDirectory(folder);
                File.AppendAllText(log, $"{decision.Target ?? ""}\t{decision.Why}{Environment.NewLine}");
            }
            else ExplorerLaunch.OpenInExplorer(decision.Target);
            return 0;
        }
        catch (Exception error) when (error is IOException or System.ComponentModel.Win32Exception or UnauthorizedAccessException)
        {
            return 1; // nothing more can be done: the place did not open
        }
    }

    /// <summary>Removes what the switch wrote — only what is ours — and ends. Exit 0 when nothing of ours is left.</summary>
    private static int Remove(AppEnvironment environment)
    {
        SuperDrop.Helper.SuperDropAppHandOver.RemoveForUninstall(environment); // w_56: the helper's Run value goes, the switch is off, the helper is asked to leave
        try
        {
            var registry = FolderHandlerSetting.CreateRegistry(environment);
            return FolderHandlerRules.Disable(registry).HasAnything ? 1 : 0;
        }
        catch (Exception error) when (error is UnauthorizedAccessException or System.Security.SecurityException or IOException or InvalidOperationException)
        {
            return 1;
        }
    }
}
