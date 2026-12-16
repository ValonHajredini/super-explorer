using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.System;
using Windows.UI.Core;

namespace SuperExplorer.App.Chrome;

/// <summary>Runs the command a shortcut names, before the focused control sees the key. A text field being typed in keeps its keys.</summary>
public static class KeyRouter
{
    /// <summary>The <c>Tag</c> of a control whose keys are its own (a terminal).</summary>
    public const string RawKeys = "raw-keys";

    /// <param name="fileArea">Where the file view is: commands that need the keyboard there ask it.</param>
    public static void Attach(FrameworkElement root, FrameworkElement fileArea, WindowContext window) =>
        Attach(root, fileArea, () => window);

    /// <summary>For something that is not one tab's (the tab strip): <paramref name="current"/> says which tab a key is for.</summary>
    public static void Attach(FrameworkElement root, FrameworkElement fileArea, Func<WindowContext> current)
    {
        root.PreviewKeyDown += (_, args) =>
        {
            var focused = FocusManager.GetFocusedElement(root.XamlRoot) as DependencyObject;
            var typing = focused is TextBox or PasswordBox or RichEditBox;
            if (Chord(args.Key) is not { } chord) return;
            var window = current();
            if (window.ModalOpen) return;
            // a terminal's keys are the shell's; the page hands the app's own few back itself
            if (focused is FrameworkElement { Tag: RawKeys }) return;
            var context = window.CommandContext();
            foreach (var command in window.Registry.Commands.Items)
            {
                if (command.Keys != chord || (typing && !command.KeysWorkInText) || !command.IsEnabled(context)) continue;
                if (command.KeysNeedFileFocus && !IsInside(focused, fileArea)) continue;
                args.Handled = true;
                _ = command.Run(context);
                return;
            }
        };
    }

    private static bool IsInside(DependencyObject? element, DependencyObject ancestor)
    {
        for (var at = element; at != null; at = VisualTreeHelper.GetParent(at))
            if (ReferenceEquals(at, ancestor)) return true;
        return false;
    }

    private static KeyChord? Chord(VirtualKey key)
    {
        var name = key switch
        {
            >= VirtualKey.A and <= VirtualKey.Z => ((char)('a' + (key - VirtualKey.A))).ToString(),
            >= VirtualKey.Number0 and <= VirtualKey.Number9 => ((char)('0' + (key - VirtualKey.Number0))).ToString(),
            >= VirtualKey.F1 and <= VirtualKey.F24 => "f" + (key - VirtualKey.F1 + 1),
            VirtualKey.Enter => "enter",
            VirtualKey.Escape => "escape",
            VirtualKey.Tab => "tab",
            VirtualKey.Space => "space",
            VirtualKey.Delete => "delete",
            VirtualKey.Back => "backspace",
            VirtualKey.Up => "up",
            VirtualKey.Down => "down",
            VirtualKey.Left => "left",
            VirtualKey.Right => "right",
            VirtualKey.Home => "home",
            VirtualKey.End => "end",
            VirtualKey.PageUp => "pageup",
            VirtualKey.PageDown => "pagedown",
            (VirtualKey)0xBF => "/", // the "/?" key (VK_OEM_2)
            (VirtualKey)0xBC => ",", // VK_OEM_COMMA (Settings: Ctrl+,)
            (VirtualKey)0xBB => "=", // VK_OEM_PLUS, the "+" key (Zoom in: Ctrl+=)
            (VirtualKey)0xBD => "-", // VK_OEM_MINUS (Zoom out)
            (VirtualKey)0xC0 => "`", // VK_OEM_3 (Terminal: Ctrl+`)
            _ => null,
        };
        if (name == null) return null;
        var modifiers = KeyModifiers.None;
        if (IsDown(VirtualKey.Control)) modifiers |= KeyModifiers.Ctrl;
        if (IsDown(VirtualKey.Shift)) modifiers |= KeyModifiers.Shift;
        if (IsDown(VirtualKey.Menu)) modifiers |= KeyModifiers.Alt;
        if (IsDown(VirtualKey.LeftWindows) || IsDown(VirtualKey.RightWindows)) modifiers |= KeyModifiers.Win;
        return new KeyChord(name, modifiers);
    }

    private static bool IsDown(VirtualKey key) =>
        InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);
}
