namespace SuperExplorer.App.Features.SuperDrop.Helper;

// w_59 (NB15) hangs here: the Bluetooth watch, the signal window and the cache of what the helper saw. w_56 leaves these three places empty.
internal sealed partial class SuperDropHelperController
{
    partial void LookAtWhatTheWatchNeeds(bool switchOn, bool appRunning) { }
    partial void FinishWatch() { }
    private partial object? WatchState() => null;
    private partial object? TestCommandOfTheWatch(string command, System.Text.Json.JsonElement request) => null;
}
