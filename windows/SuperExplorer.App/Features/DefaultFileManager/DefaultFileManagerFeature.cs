using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Settings;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.DefaultFileManager;

/// <summary>
/// Settings ▸ General ▸ "Open folders in Super Explorer" (off by default): the folder handler. The check box shows what the registry
/// holds when Settings opens and when the app is brought forward; switching it writes (or removes) only our own entries.
/// </summary>
public sealed class DefaultFileManagerFeature : Feature
{
    public const string Footnote =
        "Folders you open from the desktop, a folder shortcut, a program’s “Open folder” and Win+E open in Super Explorer. " +
        "Hold Alt to keep one in Explorer. Places that are not folders on a disk (Control Panel, Recycle Bin, This PC) open in Explorer. " +
        "The desktop itself, the taskbar, Open and Save windows, and “Show in folder” in some programs stay Explorer’s.";

    public override void Register(AppRegistry app)
    {
        app.SettingsSections.Add(new SettingsSectionContribution("default-file-manager", 10, "general", Create));

        app.Commands.Add(new Command("default-file-manager.enable", 90, "Open folders in Super Explorer", context =>
            SetAndTell(context.Window, true)));
        app.Commands.Add(new Command("default-file-manager.disable", 91, "Open folders in Explorer", context =>
            SetAndTell(context.Window, false)));

        app.TestStates.Add(new TestStateContribution("default-file-manager", 10, window =>
        {
            var setting = FolderHandlerSetting.For(window.Services);
            var state = FolderHandlerRules.Read(setting.Registry);
            object Slot(HandlerSlot s) => new { verbIsOurs = s.VerbIsOurs, defaultIsOurs = s.DefaultIsOurs, other = s.Other, hasOurs = s.HasOurs };
            return new
            {
                isOn = state.IsOn,
                folders = Slot(state.Folders),
                drives = Slot(state.Drives),
                winE = Slot(state.WinE),
                other = state.OtherName,
                checkbox = setting.CheckboxOn,
                reads = setting.Reads,
                writes = setting.Writes,
                skipped = setting.LastSkipped,
                error = setting.LastError,
                standIn = setting.UsesFileStandIn,
            };
        }));
    }

    private static async Task SetAndTell(Model.WindowContext window, bool on)
    {
        var result = await FolderHandlerSetting.For(window.Services).SetAsync(on);
        var note = FolderHandlerSetting.Note(result.State, result.Skipped, result.Error);
        if (note.Length > 0) await window.TellAsync("Open folders in Super Explorer", note);
    }

    private static FrameworkElement Create(SettingsContext context)
    {
        var setting = FolderHandlerSetting.For(context.Services);
        var box = new CheckBox { Content = "Open folders in Super Explorer", IsChecked = false };
        AutomationProperties.SetAutomationId(box, "settings.open-folders-here");
        AutomationProperties.SetName(box, "Open folders in Super Explorer");
        var note = new TextBlock
        {
            TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed,
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorPrimaryBrush"],
        };
        AutomationProperties.SetAutomationId(note, "settings.open-folders-here.note");
        var footnote = new TextBlock
        {
            Text = Footnote, TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        };
        AutomationProperties.SetAutomationId(footnote, "settings.open-folders-here.footnote");

        var suppress = false;
        var generation = 0;
        void Show(FolderHandlerState state, string text)
        {
            suppress = true;
            box.IsChecked = state.IsOn;
            suppress = false;
            setting.CheckboxOn = state.IsOn;
            note.Text = text;
            note.Visibility = text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        }

        async void Refresh()
        {
            var mine = ++generation;
            var state = await setting.ReadAsync();
            if (mine == generation) Show(state, FolderHandlerSetting.Note(state, [], null));
        }

        async void Changed(bool on)
        {
            if (suppress) return;
            var mine = ++generation;
            box.IsEnabled = false;
            var (state, skipped, error) = await setting.SetAsync(on);
            box.IsEnabled = true;
            if (mine == generation) Show(state, FolderHandlerSetting.Note(state, skipped, error));
        }

        box.Checked += (_, _) => Changed(true);
        box.Unchecked += (_, _) => Changed(false);
        context.Shown += Refresh; // when Settings opens and whenever the app comes forward: the registry is the truth
        Refresh();

        var stack = new StackPanel { Spacing = 6 };
        stack.Children.Add(box);
        stack.Children.Add(note);
        stack.Children.Add(footnote);
        return stack;
    }
}
