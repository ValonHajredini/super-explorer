using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.TypeSelect;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Peek;

/// <summary>
/// Peek at a file with Space (w_37, the Mac's Quick Look, Q1): Windows has no Quick Look, so the app brings its own large window.
/// Space opens the selection large (nothing selected = the folder the pane shows) and Space or Esc closes it; the arrows keep moving
/// the selection in the file view and the window follows it. See "Peek (w_37)" in windows\README.md.
/// </summary>
public sealed class PeekFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.Overlays.Add(new OverlayContribution("peek.host", 46, window => window.ContentArea == null ? null : new PeekPanel(window).Element));

        // View ▸ Peek (Ctrl+Space, PowerToys Peek's key): opens or closes it from anywhere in the window
        app.Commands.Add(new Command("peek.toggle", 110, "Peek", context =>
        {
            if (PeekPanel.For(context.Window) is { } peek) peek.Toggle();
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("ctrl+space"),
            Menu = new MenuPlacement("View", 9),
            Checked = context => PeekPanel.For(context.Window)?.IsOpen == true,
            When = context => PeekPanel.For(context.Window) != null,
        });

        // Space alone: the key Explorer's list gives to nobody. It is peek's unless a word is being typed (the Space is part of the name)
        // or a text box is edited; the key router only offers it while the keyboard is in the file view.
        app.Commands.Add(new Command("peek.space", 111, "Peek (Space)", context =>
        {
            if (PeekPanel.For(context.Window) is { } peek) peek.Toggle();
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("space"),
            KeysNeedFileFocus = true,
            When = context => PeekPanel.For(context.Window) != null
                && PeekRules.SpaceOpens(TypeSelector.TypeSelectInProgress(context.Window), TextIsEdited(context.Window), keyboardInFileView: true),
        });

        // Esc closes it, wherever the keyboard is, unless a name or a search is being typed (its Esc is the box's)
        app.Commands.Add(new Command("peek.close", 28, "Close peek", context =>
        {
            PeekPanel.For(context.Window)?.Close();
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("escape"),
            KeysWorkInText = true,
            When = context => PeekRules.EscapeCloses(PeekPanel.For(context.Window)?.IsOpen == true, TextIsEdited(context.Window)),
        });

        app.TestStates.Add(new TestStateContribution("peek", 66, window =>
            PeekPanel.For(window)?.Describe() ?? new { open = false }));
    }

    /// <summary>A text box that takes typing has the keyboard (rename, path, search, a dialog's field).</summary>
    internal static bool TextIsEdited(WindowContext window)
    {
        if (window.Root?.XamlRoot is not { } root) return false;
        return FocusManager.GetFocusedElement(root) switch
        {
            TextBox { IsReadOnly: false } => true,
            PasswordBox or AutoSuggestBox or ComboBox { IsEditable: true } => true,
            RichEditBox { IsReadOnly: false } => true,
            _ => false,
        };
    }
}
