namespace SuperExplorer.App.Features.SuperDrop;

public sealed partial class SuperDropService
{
    /// <summary>
    /// The app is leaving with the helper next in line (w_56): the announcement goes first, so the helper's own never meets a record of this process that is about to die.
    /// Only the transport is let go; nothing of the UI is touched (the dispatcher may be gone).
    /// </summary>
    internal Task WithdrawForHandOverAsync() => transport is null ? Task.CompletedTask : transport.DisposeAsync().AsTask();
}
