using SuperExplorer.Core;

namespace SuperExplorer.App.Services;

/// <summary>
/// The app's one copy of the Settings choices (<see cref="AppPreferences"/>): read once at launch, written at every change.
/// All on the UI thread. What a setting does is done by the code that owns the thing it changes, by listening to <see cref="Changed"/>.
/// </summary>
public sealed class PreferencesStore
{
    private readonly string path;

    public PreferencesStore(string userData)
    {
        path = SettingsFile.PathFor(userData, AppPreferences.FileName);
        Current = AppPreferences.FromJson(SettingsFile.Read(path));
        NameDisplay.ShowExtensions = Current.ShowExtensions;
    }

    /// <summary>The <c>IsOff</c> of a sidebar section the user can switch off in Settings.</summary>
    public static Func<AppServices, bool> SectionOff(string id) => services => !services.Preferences.Current.ShowsSection(id);

    public AppPreferences Current { get; private set; }
    /// <summary>The choices changed: the old ones, then the new.</summary>
    public event Action<AppPreferences, AppPreferences>? Changed;
    /// <summary>The way names are written changed: the views write them again.</summary>
    public static event Action? NamesChanged;
    /// <summary>How often the file was written (the test state).</summary>
    public int Writes { get; private set; }
    /// <summary>The last sentence said about a choice that could not be kept (the test state).</summary>
    public string? LastNotice { get; set; }

    public void Update(Func<AppPreferences, AppPreferences> change)
    {
        var old = Current;
        var next = change(old);
        if (next.ToJson() == old.ToJson()) return;
        Current = next;
        Writes++;
        SettingsFile.Write(path, next.ToJson());
        NameDisplay.ShowExtensions = next.ShowExtensions;
        if (old.ShowExtensions != next.ShowExtensions) NamesChanged?.Invoke();
        Changed?.Invoke(old, next);
    }
}
