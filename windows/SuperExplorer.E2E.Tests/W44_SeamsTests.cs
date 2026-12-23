using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_44 · what several-app tests stand on: the slots of a group are taken all at once or not at all, and a group of apps has its own
/// home, user data and variables for each. The slot tests use a folder of their own, so they never take a slot of another test.
/// </summary>
public class W44_SeamsTests
{
    private static string SlotFolder()
    {
        var folder = Path.Combine(Path.GetTempPath(), "se-slot-test-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(folder);
        return folder;
    }

    private static readonly TimeSpan Short = TimeSpan.FromSeconds(1);

    [Fact]
    public async Task AGroupTakesAllItsSlotsOrNoneAndNeverKeepsAPartWhileWaiting()
    {
        var folder = SlotFolder();
        try
        {
            var holder = await SlotLock.AcquireManyAsync(2, slots: 4, folder: folder);
            // 3 of 4 are wanted, 2 are free: it must fail having kept nothing
            await Assert.ThrowsAsync<E2EException>(() => SlotLock.AcquireManyAsync(3, slots: 4, wait: Short, folder: folder));
            var free = await SlotLock.AcquireManyAsync(2, slots: 4, wait: Short, folder: folder);
            Assert.Equal(2, free.Count); // the two it did not keep are still free
            foreach (var slot in free) slot.Dispose();
            foreach (var slot in holder) slot.Dispose();
            var all = await SlotLock.AcquireManyAsync(4, slots: 4, wait: Short, folder: folder);
            Assert.Equal([0, 1, 2, 3], all.Select(s => s.Slot).Order());
            foreach (var slot in all) slot.Dispose();
        }
        finally { Directory.Delete(folder, true); }
    }

    [Fact]
    public async Task TwoGroupsThatTogetherNeedMoreThanThereIsTakeTurnsInsteadOfStickingTogether()
    {
        var folder = SlotFolder();
        try
        {
            // 3 + 3 of 4: whoever holds partial slots while waiting would block the other for ever
            var a = SlotLock.AcquireManyAsync(3, slots: 4, wait: TimeSpan.FromSeconds(20), folder: folder);
            var b = SlotLock.AcquireManyAsync(3, slots: 4, wait: TimeSpan.FromSeconds(20), folder: folder);
            var first = await Task.WhenAny(a, b);
            Assert.Equal(3, (await first).Count);
            Assert.False((first == a ? b : a).IsCompleted); // the other is waiting, holding nothing
            foreach (var slot in await first) slot.Dispose();
            var second = await (first == a ? b : a);
            Assert.Equal(3, second.Count);
            foreach (var slot in second) slot.Dispose();
        }
        finally { Directory.Delete(folder, true); }
    }

    [Fact]
    public async Task MoreAppsThanTheMachineAllowsIsRefusedAtOnce() =>
        await Assert.ThrowsAsync<E2EException>(() => SlotLock.AcquireManyAsync(5, slots: 4, wait: Short, folder: Path.GetTempPath()));

    [Fact]
    public async Task SeveralAppsRunTogetherEachWithItsOwnHomeUserDataAndVariables()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["A/a.txt"] = "a", ["B/b.txt"] = "b" });
        await SuperExplorerApp.WithAppsAsync(
        [
            // extra variables are for one app each (what an app does with them is its lane's to prove)
            new AppLaunch(fixture.At("A"), Env: new Dictionary<string, string> { ["SE_SUPERDROP_NAME"] = "First PC" }),
            new AppLaunch(fixture.At("B"), Env: new Dictionary<string, string> { ["SE_SUPERDROP_NAME"] = "Second PC" }),
        ], async group =>
        {
            Assert.Equal(2, group.Count);
            Assert.NotEqual(group[0].ProcessId, group[1].ProcessId);
            Assert.NotEqual(group[0].UserData, group[1].UserData);
            Assert.NotEqual(group[0].Home, group[1].Home);
            var first = await group[0].StateAsync();
            var second = await group[1].StateAsync();
            Assert.Equal(fixture.At("A"), first.Pane.Path);
            Assert.Equal(fixture.At("B"), second.Pane.Path);
        });
    }
}
