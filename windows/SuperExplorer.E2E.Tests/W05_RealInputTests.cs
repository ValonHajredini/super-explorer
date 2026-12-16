using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_05 · Selecting with the real mouse and keyboard, and the list keeping selection and scroll while the folder changes behind
/// its back (and after Back).
/// </summary>
public class W05_RealInputTests
{
    private static Task Selected(SuperExplorerApp app, params int[] files) => app.WaitUntilStateAsync(
        $"files {string.Join(", ", files)} selected",
        s => s.Pane.SelectedNames.Order().SequenceEqual(files.Select(i => $"file{i:000}.txt").Order()));

    private static Fixture MakeFiles(int count) =>
        Fixture.Make(Enumerable.Range(1, count).ToDictionary(i => $"file{i:000}.txt", _ => (Fixture.Item)"x"));

    [Fact]
    public async Task ShiftClickShiftArrowsCtrlAAndADraggedRectangle()
    {
        using var fixture = MakeFiles(60);
        string Row(int i) => "entry:" + fixture.At($"file{i:000}.txt");

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var elements = await app.WaitUntilAsync("the files", e => e.WithId(Row(8)) != null);
            await app.WithInputAsync(async () =>
            {
                await app.ClickAsync(Row(2));
                await Selected(app, 2);
                await app.ClickAsync(Row(5), modifiers: "shift");
                await Selected(app, 2, 3, 4, 5);
                // the anchor stays where the plain click was
                await app.ClickAsync(Row(1), modifiers: "shift");
                await Selected(app, 1, 2);
                await app.ClickAsync(Row(7), modifiers: "ctrl");
                await Selected(app, 1, 2, 7);

                await app.ClickAsync(Row(3));
                await app.KeyAsync("shift+down");
                await app.KeyAsync("shift+down");
                await Selected(app, 3, 4, 5);
                await app.KeyAsync("shift+up");
                await Selected(app, 3, 4);

                await app.KeyAsync("ctrl+a");
                await app.WaitUntilStateAsync("all of them", s => s.Pane.SelectionCount == 60);
            });

            // a rectangle from the date column (not a file's icon or name) up and to the left
            var date = elements.WithId("column:date")!.Bounds;
            double x = date.X + date.Width / 2;
            double Y(int i) => elements.WithId(Row(i))!.Bounds is var row ? row.Y + row.Height / 2 : 0;
            await app.WithInputAsync(async () =>
            {
                await app.DragAsync(x, Y(3), x - 120, Y(5));
                await Selected(app, 3, 4, 5);
                await app.DragAsync(x, Y(5), x - 120, Y(6), modifiers: "ctrl");
                await Selected(app, 3, 4, 6);
                await app.DragAsync(x, Y(8), x - 120, Y(7), modifiers: "shift");
                await Selected(app, 3, 4, 6, 7, 8);
            });
        });
    }

    [Fact]
    public async Task AChangeOnDiskKeepsSelectionAndScrollAlsoAfterBack()
    {
        using var fixture = MakeFiles(200);
        fixture.MakeFolder("Sub");
        string Row(int i) => "entry:" + fixture.At($"file{i:000}.txt");

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitUntilAsync("the files", e => e.WithId(Row(1)) != null);
            app.ScrollTo("list", 50);
            var elements = await app.WaitUntilAsync("the middle", e => e.WithId(Row(100)) != null && e.WithId(Row(1)) == null);
            await app.SelectAsync(Row(100));
            app.AddToSelection(Row(102));
            await Selected(app, 100, 102);
            double Top() => app.Element(Row(100))!.Bounds.Top;
            var rowHeight = elements.WithId(Row(100))!.Bounds.Height;
            var top = Top();

            // away and Back: the same rows at the same place, the same two selected
            Assert.True(await app.CommandAsync("go.enclosing"));
            await app.WaitUntilStateAsync("the folder above", s => s.Pane.Path != fixture.Path && s.Pane.LoadState == "loaded");
            Assert.True(await app.CommandAsync("go.back"));
            await app.WaitUntilAsync("back where it was", e => e.WithId(Row(100)) is { IsSelected: true } row && Math.Abs(row.Bounds.Top - top) < 3);
            await Selected(app, 100, 102);

            // made and deleted by someone else; nobody asks for a refresh
            fixture.Write("file000.txt", "new, above everything on screen");
            File.Delete(fixture.At("file001.txt"));
            File.Delete(fixture.At("file002.txt"));
            fixture.Write("zzz.txt", "new, below");
            await app.WaitUntilStateAsync("the folder as it is now", s => s.Pane.VisibleNames is { } names
                && names.Contains("file000.txt") && names.Contains("zzz.txt")
                && !names.Contains("file001.txt") && !names.Contains("file002.txt"));
            await app.WaitUntilAsync("both still selected", e => e.WithId(Row(100)) is { IsSelected: true } && e.WithId(Row(102)) is { IsSelected: true });
            await Selected(app, 100, 102);
            // one row fewer above: the view may move by that much, not more
            Assert.InRange(Top(), top - rowHeight - 3, top + rowHeight + 3);

            // one of the selected files goes: the other stays selected
            File.Delete(fixture.At("file102.txt"));
            await Selected(app, 100);
            await app.WaitUntilAsync("the row gone", e => e.WithId(Row(102)) == null && e.WithId(Row(100)) is { IsSelected: true });
        });
    }
}
