using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Services;

namespace SuperExplorer.App.Features.Settings;

/// <summary>What a Settings section is handed: the app's services, and when the window was shown or came forward.</summary>
public sealed class SettingsContext(AppServices services, AppRegistry registry)
{
    public AppServices Services { get; } = services;
    public AppRegistry Registry { get; } = registry;

    /// <summary>The window opened, or came forward again (the app was activated): read what may have changed outside, again.</summary>
    public event Action? Shown;

    internal void RaiseShown() => Shown?.Invoke();
}
