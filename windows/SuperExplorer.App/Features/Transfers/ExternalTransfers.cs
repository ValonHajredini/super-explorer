using Microsoft.UI.Xaml;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Transfers;

/// <summary>A button of an external row (Show, Try again, Remove…): its words and what it does.</summary>
public sealed record ExternalAction(string Label, Action Run);

/// <summary>
/// What an external row says. Everything is the owner's: the center only draws it. <see cref="Fraction"/> null = no honest
/// percentage (the bar is indeterminate); <see cref="Waiting"/> = the bar rests with <see cref="Line"/> saying why.
/// </summary>
public sealed record ExternalState(string Title)
{
    public string Line { get; init; } = "";
    public string Current { get; init; } = "";
    public double? Fraction { get; init; }
    public bool Waiting { get; init; }
    public IReadOnlyList<ExternalAction> Actions { get; init; } = [];
}

public enum ExternalPhase
{
    /// <summary>Something is going on: a bar, and Cancel when the owner gave a way to.</summary>
    Running,
    /// <summary>It is over or on hold (Declined, Paused, names changed): the row stays until the owner dismisses it.</summary>
    Stays,
}

/// <summary>
/// A row of the transfers list that is not a copy on this disk (Super Drop's network transfers). It is outside
/// <see cref="TransferLanes"/>, shown at once, never cancelled by the app closing (<see cref="TransferCenter.AddPauseHook"/> is
/// asked instead: a pause, not a failure) and may stay after it is over. All on the UI thread.
/// </summary>
public sealed class ExternalTransfer
{
    private readonly TransferCenter center;
    private readonly Action? cancel;

    internal ExternalTransfer(TransferCenter center, int id, string key, ExternalState state, Action? cancel, long weight)
    {
        (this.center, Id, Key, State, this.cancel, Weight) = (center, id, key, state, cancel, weight);
    }

    public int Id { get; }
    /// <summary>The owner's name for it (a transfer's id); one row per key.</summary>
    public string Key { get; }
    public ExternalState State { get; private set; }
    public ExternalPhase Phase { get; private set; } = ExternalPhase.Running;
    public bool IsDismissed { get; private set; }
    /// <summary>The weight of the row in the ring's fraction (its size in bytes, or 1).</summary>
    public long Weight { get; }
    public bool IsCancelling { get; private set; }
    public bool CanCancel => cancel != null && Phase == ExternalPhase.Running && !IsCancelling;

    /// <summary>The row says something else.</summary>
    public void Update(ExternalState state)
    {
        if (IsDismissed) return;
        State = state;
        center.ExternalChanged();
    }

    /// <summary>It is over, or on hold: the row stays, without Cancel, until <see cref="Dismiss"/>.</summary>
    public void Stay(ExternalState state)
    {
        if (IsDismissed) return;
        (State, Phase, IsCancelling) = (state, ExternalPhase.Stays, false);
        center.ExternalChanged();
    }

    /// <summary>The row goes.</summary>
    public void Dismiss()
    {
        if (IsDismissed) return;
        IsDismissed = true;
        center.Remove(this);
    }

    /// <summary>The user pressed Cancel: the owner is told once; the row says "Cancelling…" until it ends or stays.</summary>
    internal void RequestCancel()
    {
        if (!CanCancel) return;
        IsCancelling = true;
        center.ExternalChanged();
        cancel!();
    }
}

/// <summary>A question at the top of the transfers list. It makes the toolbar button appear, with a question look when nothing else is going on.</summary>
public sealed record TransferQuestion(string Key, Func<FrameworkElement> Make, int Version);
