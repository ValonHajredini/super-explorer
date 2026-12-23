using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_10 · Progress and Cancel. The copy is slowed by <c>SE_COPY_THROTTLE_MS</c> so that a few megabytes take seconds. Fixtures
/// only; the clipboard is the app's private file.
/// </summary>
public class W10_TransfersTests
{
    private const int Size = 4 << 20;
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(60);

    /// <summary>Per 256 KiB: a 4 MiB file takes 16 times as long.</summary>
    private static Dictionary<string, string> Throttle(int milliseconds) => new() { ["SE_COPY_THROTTLE_MS"] = milliseconds.ToString() };

    private static Fixture Files() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["From/a.bin"] = Fixture.Bytes(Size), ["From/bb.bin"] = Fixture.Bytes(Size), ["From/ccc.bin"] = Fixture.Bytes(Size),
        ["To"] = Fixture.Dir, ["Other/o.bin"] = Fixture.Bytes(Size),
    });

    private static List<JsonElement> Running(AppState state) =>
        state.Feature("transfers").GetProperty("running").EnumerateArray().ToList();

    private static string Text(JsonElement row, string name) => row.GetProperty(name).GetString()!;
    private static long BytesDone(JsonElement row) => row.GetProperty("bytesDone").GetInt64();
    private static bool Flag(JsonElement row, string name) => row.GetProperty(name).GetBoolean();

    private static List<List<string>> Copied(AppState state) =>
        state.Feature("fileops").GetProperty("journal").EnumerateArray().Where(e => e.GetProperty("op").GetString() == "Copy")
            .Select(e => e.GetProperty("items").EnumerateArray()
                .Select(i => Path.GetFileName(i.GetProperty("from").GetString()!)).ToList())
            .ToList();

    private static List<string> Names(string folder) =>
        Directory.GetFileSystemEntries(folder).Select(p => Path.GetFileName(p)).Order().ToList();

    private static async Task Paste(SuperExplorerApp app, params string[] paths)
    {
        File.WriteAllText(Path.Combine(app.UserData, "clipboard.json"), JsonSerializer.Serialize(new { paths, cut = false }));
        Assert.True(await app.CommandAsync("edit.paste"), "edit.paste did not run");
    }

    private static Task<AppState> Over(SuperExplorerApp app) =>
        app.WaitUntilStateAsync("every transfer over", s => Running(s).Count == 0
            && s.Feature("fileops").GetProperty("busy").GetInt32() == 0, Long);

    [Fact]
    public async Task ARunningCopyShowsItsRingItsRowAndTheTaskbarAndAQuickOneDoesNot()
    {
        using var fixture = Files();
        fixture.Write("Small/s.txt", "s");
        await SuperExplorerApp.WithAppAsync(fixture.At("To"), async app =>
        {
            await Paste(app, fixture.At("Small/s.txt"));
            var state = await Over(app);
            Assert.Equal(0, state.Feature("transfers").GetProperty("shown").GetInt32());
            Assert.False((await app.MenuAsync(["View", "Show transfers"], perform: false)).Enabled);

            await Paste(app, fixture.At("From/a.bin"), fixture.At("From/bb.bin"), fixture.At("From/ccc.bin"));
            state = await app.WaitUntilStateAsync("a time left",
                s => Running(s) is [var r] && Text(r, "line").EndsWith(" left"), Long);
            var row = Running(state)[0];
            Assert.Equal("Copying 3 items to “To”", Text(row, "title"));
            Assert.Matches(@"^[\d.,]+ (KB|MB) of 12[.,]0 MB — .+ left$", Text(row, "line"));
            Assert.Contains(Text(row, "current"), new[] { "a.bin", "bb.bin", "ccc.bin" });
            Assert.True(row.GetProperty("visibleAfterMs").GetDouble() >= 400);
            var ring = state.Feature("transfers").GetProperty("ring");
            Assert.True(ring.GetProperty("visible").GetBoolean());
            Assert.False(ring.GetProperty("open").GetBoolean()); // it never opens by itself
            Assert.InRange(ring.GetProperty("value").GetDouble(), 0.01, 0.99);
            var taskbar = state.Feature("transfers").GetProperty("taskbar");
            Assert.Equal(("Normal", 0), (taskbar.GetProperty("state").GetString(), taskbar.GetProperty("result").GetInt32()));

            await app.WaitForElementAsync("toolbar.transfers");
            Assert.True(await app.CommandAsync("transfers.show"));
            var elements = await app.WaitUntilAsync("the list", e => e.WithId("transfers.cancel:0") != null);
            Assert.Equal("Copying 3 items to “To”", elements.Text("transfers.title:0"));
            Assert.Contains(" of ", elements.Text("transfers.line:0"));
            Assert.EndsWith(".bin", elements.Text("transfers.current:0"));
            app.Screenshot("w_10-transfers");

            state = await Over(app);
            Assert.Equal(["a.bin", "bb.bin", "ccc.bin", "s.txt"], Names(fixture.At("To")));
            Assert.False(state.Feature("transfers").GetProperty("ring").GetProperty("visible").GetBoolean());
            Assert.Equal("None", state.Feature("transfers").GetProperty("taskbar").GetProperty("state").GetString());
            await app.WaitUntilAsync("the ring and the list gone",
                e => e.WithId("toolbar.transfers") == null && e.WithId("transfers.title:0") == null);
        }, env: Throttle(250));
    }

    private static Task<JsonElement> External(SuperExplorerApp app, string op, string key, Dictionary<string, object?>? more = null)
    {
        var request = new Dictionary<string, object?> { ["op"] = op, ["key"] = key };
        foreach (var (name, value) in more ?? []) request[name] = value;
        return app.SendAsync("transfers.e2e-external", request);
    }

    private static JsonElement Feature(AppState state) => state.Feature("transfers");

    /// <summary>The list with this element in it. A flyout light-dismisses when the window loses focus (anything else using this PC): opened again if it went.</summary>
    private static async Task<IReadOnlyList<UIElement>> Listed(SuperExplorerApp app, string id)
    {
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(15);
        while (DateTime.UtcNow < deadline)
        {
            if (app.Element(id) == null) await app.CommandAsync("transfers.show");
            else return app.Elements();
            await Task.Delay(250);
        }
        throw new TimeoutException($"{id} is not in the transfers list");
    }

    [Fact]
    public async Task AnExternalRowIsShownAtOnceCancelsThroughItsOwnerAndMayStayUntilDismissed()
    {
        using var fixture = Files();
        await SuperExplorerApp.WithAppAsync(fixture.At("To"), async app =>
        {
            await External(app, "begin", "t1", new() { ["title"] = "Sending 3 items to “Office PC”", ["line"] = "1.00 MB of 4.00 MB — 2.00 MB/s", ["current"] = "a.bin", ["fraction"] = 0.25 });
            var state = await app.WaitUntilStateAsync("the row", s => Feature(s).GetProperty("external").GetArrayLength() == 1);
            var row = Feature(state).GetProperty("external")[0];
            Assert.Equal("Running", Text(row, "phase"));
            Assert.True(Flag(row, "cancellable"));
            Assert.Empty(Running(state)); // not a copy on this disk: outside the lanes
            Assert.Equal(0.25, Feature(state).GetProperty("ringFraction").GetDouble(), 3);
            Assert.True(Feature(state).GetProperty("ring").GetProperty("visible").GetBoolean());
            Assert.Equal("None", Feature(state).GetProperty("taskbar").GetProperty("state").GetString());
            await app.WaitForElementAsync("toolbar.transfers");
            var elements = await Listed(app, "transfers.cancel:0");
            Assert.Equal("Sending 3 items to “Office PC”", elements.Text("transfers.title:0"));
            Assert.Equal("1.00 MB of 4.00 MB — 2.00 MB/s", elements.Text("transfers.line:0"));
            app.Screenshot("w_44-external-row");

            await Listed(app, "transfers.cancel:0");
            await app.InvokeAsync("transfers.cancel:0");
            state = await app.WaitUntilStateAsync("the owner was told",
                s => Feature(s).GetProperty("log").EnumerateArray().Any(l => l.GetString() == "cancel:t1"));
            Assert.Equal("Cancelling…", Text(Feature(state).GetProperty("external")[0], "line"));

            // it ends in a state that stays, with buttons
            await External(app, "stay", "t1", new() { ["title"] = "Declined by Office PC", ["line"] = "Nothing was sent.", ["actions"] = new[] { "Try again", "Remove" } });
            state = await app.WaitUntilStateAsync("it stays", s => Text(Feature(s).GetProperty("external")[0], "phase") == "Stays");
            Assert.False(Flag(Feature(state).GetProperty("external")[0], "cancellable"));
            Assert.Equal(JsonValueKind.Null, Feature(state).GetProperty("ringFraction").ValueKind); // nothing runs
            await Listed(app, "transfers.action:0:Try again");
            await app.InvokeAsync("transfers.action:0:Try again");
            await app.WaitUntilStateAsync("the button ran", s => Feature(s).GetProperty("log").EnumerateArray().Any(l => l.GetString() == "action:t1:Try again"));
            Assert.Equal(1, Feature(await app.StateAsync()).GetProperty("external").GetArrayLength()); // it did not go by itself
            await Listed(app, "transfers.action:0:Remove");
            await app.InvokeAsync("transfers.action:0:Remove");
            await app.WaitUntilStateAsync("dismissed", s => Feature(s).GetProperty("external").GetArrayLength() == 0);
            await app.WaitUntilAsync("the ring gone", e => e.WithId("toolbar.transfers") == null);
        });
    }

    [Fact]
    public async Task AQuestionMakesTheButtonAppearWithAQuestionLookAndIsNotPausedAwayByClosing()
    {
        using var fixture = Files();
        await SuperExplorerApp.WithAppAsync(fixture.At("To"), async app =>
        {
            await External(app, "pause-hook", "x");
            await External(app, "question", "q1", new() { ["title"] = "Maya’s PC wants to send you a file" });
            var state = await app.WaitUntilStateAsync("the question", s => Feature(s).GetProperty("questions").GetArrayLength() == 1);
            var ring = Feature(state).GetProperty("ring");
            Assert.True(ring.GetProperty("visible").GetBoolean());
            Assert.True(ring.GetProperty("question").GetBoolean());
            var elements = await Listed(app, "transfers.question:q1");
            Assert.Equal("Maya’s PC wants to send you a file", elements.WithId("transfers.question:q1")!.Name);

            // a row beside it: the ring is a ring again, the question stays on top
            await External(app, "begin", "t2", new() { ["title"] = "Receiving", ["fraction"] = 0.5 });
            state = await app.WaitUntilStateAsync("both", s => Feature(s).GetProperty("external").GetArrayLength() == 1);
            Assert.False(Feature(state).GetProperty("ring").GetProperty("question").GetBoolean());

            await External(app, "question-remove", "q1");
            await External(app, "dismiss", "t2");
            await app.WaitUntilAsync("nothing left", e => e.WithId("toolbar.transfers") == null);
        });
    }

    [Fact]
    public async Task CancelLeavesNoHalfWrittenFileAndKeepsTheFinishedOnes()
    {
        using var fixture = Files();
        await SuperExplorerApp.WithAppAsync(fixture.At("To"), async app =>
        {
            await Paste(app, fixture.At("From/a.bin"), fixture.At("From/bb.bin"), fixture.At("From/ccc.bin"));
            await app.WaitUntilStateAsync("the ring", s => Running(s) is [var r] && Flag(r, "visible"), Long);
            await app.InvokeAsync("toolbar.transfers"); // the ring itself opens the list
            await app.WaitUntilStateAsync("part of the second file",
                s => Running(s) is [var r] && Text(r, "current") == "bb.bin" && BytesDone(r) > Size + Size / 4, Long);
            // a flyout light-dismisses when the window loses focus (anything else using this PC): open it again if it went
            var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(8);
            while (app.Element("transfers.cancel:0") == null && DateTime.UtcNow < deadline)
            {
                await app.CommandAsync("transfers.show");
                await Task.Delay(250);
            }
            await app.InvokeAsync("transfers.cancel:0");

            var state = await Over(app);
            Assert.Equal(["a.bin"], Names(fixture.At("To")));
            Assert.Equal(Size, new FileInfo(fixture.At("To/a.bin")).Length);
            Assert.Equal([["a.bin"]], Copied(state));
            Assert.Equal(["a.bin", "bb.bin", "ccc.bin"], Names(fixture.At("From")));
            Assert.Null(app.Element("dialog")); // a cancel is not a failure
        }, env: Throttle(250));
    }

    [Fact]
    public async Task TheSameFolderTakesTurnsAndAnUnrelatedOneRunsBesideIt()
    {
        using var fixture = Files();
        await SuperExplorerApp.WithAppAsync(fixture.At("To"), async app =>
        {
            await Paste(app, fixture.At("From/a.bin"), fixture.At("From/bb.bin"));
            await app.WaitUntilStateAsync("the first runs", s => Running(s) is [var r] && BytesDone(r) > 0, Long);
            await Paste(app, fixture.At("From/ccc.bin")); // into the same folder

            Assert.True(await app.CommandAsync("go.enclosing"));
            await app.WaitForElementAsync("entry:" + fixture.At("Other"));
            await app.SelectAsync("entry:" + fixture.At("Other"));
            Assert.True(await app.CommandAsync("file.open"));
            await app.WaitForElementAsync("entry:" + fixture.At("Other/o.bin"));
            await app.SelectAsync("entry:" + fixture.At("Other/o.bin"));
            await app.WaitUntilStateAsync("o.bin selected", s => s.Pane.SelectedNames.SequenceEqual(["o.bin"]));
            Assert.True(await app.CommandAsync("file.duplicate"));

            var state = await app.WaitUntilStateAsync("two running, one waiting",
                s => Running(s) is [var a, var b, var c] && BytesDone(a) > 0 && BytesDone(c) > 0
                    && Flag(b, "visible") && Flag(c, "visible"), Long);
            var rows = Running(state);
            Assert.False(Flag(rows[0], "waiting"));
            Assert.True(Flag(rows[1], "waiting"));
            Assert.Equal("Waiting for another transfer to finish…", Text(rows[1], "line"));
            Assert.Equal(0, BytesDone(rows[1]));
            Assert.False(Flag(rows[2], "waiting"));
            Assert.Equal("Duplicating 1 item", Text(rows[2], "title"));
            Assert.False(File.Exists(fixture.At("To/ccc.bin")));

            state = await Over(app);
            Assert.Equal([["a.bin", "bb.bin"], ["ccc.bin"]], Copied(state));
            Assert.Equal(["a.bin", "bb.bin", "ccc.bin"], Names(fixture.At("To")));
            Assert.Equal(2, Names(fixture.At("Other")).Count);
        }, env: Throttle(250));
    }

    [Fact]
    public async Task ClosingTheAppCancelsCleanlyFirst()
    {
        using var fixture = Files();
        // the settings folder is the test's, to read the log after the app has gone
        using var userData = Fixture.Make(prefix: "se-userdata");
        await using var app = await SuperExplorerApp.LaunchAsync(fixture.At("To"), userData: userData.Path, env: Throttle(250));
        await Paste(app, fixture.At("From/a.bin"), fixture.At("From/bb.bin"), fixture.At("From/ccc.bin"));
        await app.WaitUntilStateAsync("part of the second file",
            s => Running(s) is [var r] && Text(r, "current") == "bb.bin" && BytesDone(r) > Size + Size / 4, Long);

        await app.SendAsync("quit");

        // left alone the copy would take another six seconds; a cancelled one is gone at once
        Assert.True(await app.WaitForExitAsync(TimeSpan.FromSeconds(4)), "still running." + app.LogTail());
        Assert.Equal(0, app.ExitCode);
        Assert.Contains(app.LogLines(), l => l.Contains("cancelled: the app is closing"));
        Assert.Equal(["a.bin"], Names(fixture.At("To")));
        Assert.Equal(Size, new FileInfo(fixture.At("To/a.bin")).Length);
        Assert.Equal(["a.bin", "bb.bin", "ccc.bin"], Names(fixture.At("From")));
    }
}
