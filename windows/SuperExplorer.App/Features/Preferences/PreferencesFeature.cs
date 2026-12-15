using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Settings;
using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Preferences;

/// <summary>
/// The choices of Settings (K2 on the Mac): where new windows and tabs open, the view they start in, hidden files, file extensions,
/// "Start at sign-in" (General page) and which sidebar sections show (Sidebar page). The values are <see cref="AppPreferences"/>
/// in <see cref="PreferencesStore"/>; what each one does is done where the thing lives (the window manager, the views, the sidebar).
/// </summary>
public sealed class PreferencesFeature : Feature
{
    /// <summary>The sidebar sections that can be switched off (Favorites is always there).</summary>
    public static readonly (string Id, string Title)[] SwitchableSections =
        [("sidebar.cloud", "Cloud"), ("sidebar.this-pc", "This PC"), ("sidebar.network", "Network")];

    public override void Register(AppRegistry app)
    {
        app.SettingsPages.Add(new SettingsPageContribution("sidebar", 20, "Sidebar"));
        app.SettingsSections.Add(new SettingsSectionContribution("preferences.new-windows", 20, "general", PreferencesSections.NewWindows));
        app.SettingsSections.Add(new SettingsSectionContribution("preferences.default-view", 30, "general",
            context => PreferencesSections.DefaultView(context, app)));
        app.SettingsSections.Add(new SettingsSectionContribution("preferences.files", 40, "general", PreferencesSections.Files));
        app.SettingsSections.Add(new SettingsSectionContribution("preferences.startup", 50, "general", PreferencesSections.Startup));
        app.SettingsSections.Add(new SettingsSectionContribution("preferences.sidebar", 10, "sidebar", PreferencesSections.Sidebar));

        app.TestStates.Add(new TestStateContribution("preferences", 20, window =>
        {
            var p = window.Services.Preferences.Current;
            var startup = window.Services.Startup;
            return new
            {
                newWindows = p.NewWindows.ToString().ToLowerInvariant(),
                folder = p.Folder,
                defaultView = p.DefaultView,
                showHidden = p.ShowHidden,
                showExtensions = p.ShowExtensions,
                hiddenSections = p.HiddenSections,
                writes = window.Services.Preferences.Writes,
                lastNotice = window.Services.Preferences.LastNotice,
                startup = new
                {
                    enabled = startup.IsEnabled(),
                    standIn = startup is FileStartupRegistration,
                    command = (startup as FileStartupRegistration)?.Read(),
                },
            };
        }));
    }
}
