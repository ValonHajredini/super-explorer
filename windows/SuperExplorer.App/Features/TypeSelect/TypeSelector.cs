using System.Diagnostics;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.System;
using Windows.UI.Core;

namespace SuperExplorer.App.Features.TypeSelect;

/// <summary>What a view tells the engine: its names, in display order, and how to select one the way the user would.</summary>
/// <param name="Count">How many items the view shows.</param>
/// <param name="Name">The name of item <c>i</c> as it is written in the view.</param>
/// <param name="Version">Changes when the items change (a new listing), so a word's narrowing is never stale.</param>
/// <param name="Select">Selects ONLY that item through the view's own selection path and brings it into view.</param>
public sealed record TypeSelectHost(Func<int> Count, Func<int, string> Name, Func<int> Version, Action<int> Select);

/// <summary>
/// Type to select (Mac X14), the one engine every file view uses: the moment the view has the keyboard, typing a name selects it,
/// and when no name starts with what was typed the nearest one. The rules are Core's (<see cref="TypeSelectSession"/>); this is
/// the glue to the keyboard.
/// <para>
/// A view adds it with ONE line after it is built (the columns view w_36 and the gallery strip w_37 do the same):
/// <c>TypeSelector.Attach(element, window, new TypeSelectHost(() =&gt; items.Count, i =&gt; items[i].Name, () =&gt; version, i =&gt; SelectOnly(i)));</c>
/// It handles <c>PreviewKeyDown</c> and <c>CharacterReceived</c> of <paramref name="element"/>; the control's own type-ahead is
/// never reached for a character because the engine marks it handled.
/// </para>
/// </summary>
public sealed class TypeSelector
{
    private static readonly List<WeakReference<TypeSelector>> All = [];
    private static readonly Stopwatch Clock = Stopwatch.StartNew();

    private readonly TypeSelectSession session = new();
    private readonly FrameworkElement element;
    private readonly WindowContext window;
    private readonly TypeSelectHost host;
    private bool repeating;

    // what the test state says
    internal static int Selections;
    internal static int Ignored;
    internal static string LastWord = "";
    internal static string? LastName;
    internal static int LastIndex = -1;

    private TypeSelector(FrameworkElement element, WindowContext window, TypeSelectHost host)
    {
        this.element = element;
        this.window = window;
        this.host = host;
    }

    private static double Now => Clock.Elapsed.TotalSeconds;

    public static TypeSelector Attach(FrameworkElement element, WindowContext window, TypeSelectHost host)
    {
        var selector = new TypeSelector(element, window, host);
        element.PreviewKeyDown += selector.OnKeyDown;
        element.CharacterReceived += selector.OnCharacter;
        lock (All)
        {
            All.RemoveAll(r => !r.TryGetTarget(out _));
            All.Add(new WeakReference<TypeSelector>(selector));
        }
        return selector;
    }

    /// <summary>
    /// Is a word being typed in this window's file view (a pause has not ended it)? Peek (w_35) asks before it takes a Space:
    /// Space inside a word is part of the name, Space alone is peek.
    /// </summary>
    public static bool TypeSelectInProgress(WindowContext window)
    {
        lock (All)
            foreach (var reference in All)
                if (reference.TryGetTarget(out var selector) && ReferenceEquals(selector.window, window) && selector.session.IsTyping(Now))
                    return true;
        return false;
    }

    /// <summary>For the test state: the word of the view that was typed in last.</summary>
    internal static bool AnyInProgress()
    {
        lock (All)
            foreach (var reference in All)
                if (reference.TryGetTarget(out var selector) && selector.session.IsTyping(Now)) return true;
        return false;
    }

    private static bool IsDown(VirtualKey key) => InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    /// <summary>A name is being edited, or something else owns the typing.</summary>
    private bool TextTakesKeys() =>
        element.XamlRoot != null && FocusManager.GetFocusedElement(element.XamlRoot) is TextBox or PasswordBox or RichEditBox or AutoSuggestBox or ComboBox;

    private void OnKeyDown(object sender, KeyRoutedEventArgs args)
    {
        // a held key reaches CharacterReceived many times: only its first press types (the character follows this event)
        repeating = args.KeyStatus.WasKeyDown;
        if (args.Key != VirtualKey.Space || args.Handled) return;
        if (IsDown(VirtualKey.Control) || IsDown(VirtualKey.Menu) || IsDown(VirtualKey.Shift) || TextTakesKeys()) return;
        // a Space inside a word is a letter of the name (the stock list would toggle the row, and a handled KeyDown types no character)
        if (!session.IsTyping(Now)) return;
        args.Handled = true;
        if (!repeating) Type(" ");
    }

    private void OnCharacter(UIElement sender, CharacterReceivedRoutedEventArgs args)
    {
        if (args.Handled) return;
        if (char.IsControl(args.Character)) return;
        var altGr = IsDown(VirtualKey.Control) && IsDown(VirtualKey.Menu);
        if ((IsDown(VirtualKey.Control) || IsDown(VirtualKey.Menu)) && !altGr) return;
        if (IsDown(VirtualKey.LeftWindows) || IsDown(VirtualKey.RightWindows)) return;
        if (TextTakesKeys()) { Ignored++; return; }
        if (args.Character == ' ' && !session.IsTyping(Now)) return; // peek's
        args.Handled = true; // the control's own type-ahead never sees it
        if (repeating) return;
        Type(args.Character.ToString());
    }

    private void Type(string characters)
    {
        var count = host.Count();
        var index = session.Type(characters, Now, count, host.Name, host.Version());
        LastWord = session.Word;
        if (index is not { } at || at < 0 || at >= count) return;
        Selections++;
        LastIndex = at;
        LastName = host.Name(at);
        host.Select(at);
    }
}
