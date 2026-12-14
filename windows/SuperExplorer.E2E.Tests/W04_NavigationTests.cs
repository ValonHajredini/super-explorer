using System.Diagnostics;
using System.Windows.Automation;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_04 · Back, forward, up and an address bar you can type in.</summary>
public class W04_NavigationTests
{
    /// <summary>A fixture under the Public folder: the address bar shows the whole path, and a screenshot must name no account.</summary>
    private sealed class PublicFolder : IDisposable
    {
        public string Path { get; } = System.IO.Path.Combine(
            Environment.GetEnvironmentVariable("PUBLIC")!, "se-fixture-nav-" + Guid.NewGuid().ToString("N")[..6]);

        public PublicFolder(params string[] folders)
        {
            foreach (var folder in folders) Directory.CreateDirectory(At(folder));
        }

        public string At(string relative) => System.IO.Path.Combine(Path, relative.Replace('/', '\\'));

        public void Dispose()
        {
            if (Directory.Exists(Path)) Directory.Delete(Path, recursive: true);
        }
    }

    private static AutomationElement Find(SuperExplorerApp app, string id)
    {
        using var process = Process.GetProcessById(app.ProcessId);
        return AutomationElement.FromHandle(process.MainWindowHandle)
            .FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id))
            ?? throw new E2EException($"No element \"{id}\".");
    }

    private static ScrollPattern ListScroll(SuperExplorerApp app)
    {
        var list = Find(app, "list");
        if (list.TryGetCurrentPattern(ScrollPattern.Pattern, out var own)) return (ScrollPattern)own;
        var inner = list.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.IsScrollPatternAvailableProperty, true));
        return (ScrollPattern)inner.GetCurrentPattern(ScrollPattern.Pattern);
    }

    /// <summary>
    /// A menu of this never-activated window now and then closes by itself right after it opened (the person at the PC is
    /// working in another window), so what needs one is tried again.
    /// </summary>
    private static async Task WithPopup(Func<Task> open, string expected, Func<SuperExplorerApp, Task> use, SuperExplorerApp app)
    {
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                await open();
                await app.WaitForElementAsync(expected, TimeSpan.FromSeconds(1));
                await use(app);
                return;
            }
            catch (Exception error) when (attempt < 8 && error is E2EException or ElementNotAvailableException) { }
        }
    }

    private static Task FromGoMenu(SuperExplorerApp app, string command) =>
        WithPopup(() => app.InvokeAsync("menu.go"), "command:" + command, a => a.InvokeAsync("command:" + command), app);

    /// <summary>Opens the field (a click on the crumb of the folder shown, unless it is open) and puts the text in.</summary>
    private static async Task Type(SuperExplorerApp app, string current, string text)
    {
        if (app.Element("pathbar.field") == null) await app.InvokeAsync("crumb:" + current);
        await app.WaitForElementAsync("pathbar.field");
        ((ValuePattern)Find(app, "pathbar.field").GetCurrentPattern(ValuePattern.Pattern)).SetValue(text);
    }

    private static Task<IReadOnlyList<UIElement>> WaitForTitle(SuperExplorerApp app, string folder) =>
        app.WaitUntilAsync($"the folder {folder}", _ => app.WindowTitle == folder + " - Super Explorer");

    private static double Top(IReadOnlyList<UIElement> elements, string id) => elements.WithId(id)!.Bounds.Top;

    private static bool Shows(IReadOnlyList<UIElement> elements, string id) =>
        elements.WithId(id) is { } row && !row.Bounds.IsEmpty;

    [Fact]
    public async Task BackForwardAndUpBringAFolderBackAsItWas()
    {
        using var folder = new PublicFolder([.. Enumerable.Range(0, 120).Select(i => $"Trip/d{i:000}/inside")]);
        var trip = folder.At("Trip");
        string Row(string name) => "entry:" + trip + "\\" + name;

        await SuperExplorerApp.WithAppAsync(trip, async app =>
        {
            await app.WaitUntilAsync("the first rows", e => Shows(e, Row("d000")));
            app.Screenshot("w_04-navigation"); // also: the window has painted
            Assert.False(app.Element("toolbar.go.back")!.IsEnabled);

            // halfway down, select one folder and open another
            ListScroll(app).SetScrollPercent(ScrollPattern.NoScroll, 50);
            var elements = await app.WaitUntilAsync("the middle", e => Shows(e, Row("d060")) && !Shows(e, Row("d000")));
            await app.SelectAsync(Row("d060"));
            await app.WaitUntilAsync("d060 selected", e => e.WithId(Row("d060"))!.IsSelected);
            var top = Top(app.Elements(), Row("d060"));
            var scrolled = ListScroll(app).Current.VerticalScrollPercent;
            await app.InvokeAsync(Row("d062"));
            await WaitForTitle(app, "d062");

            await app.InvokeAsync("toolbar.go.back");
            elements = await app.WaitUntilAsync("Trip as it was left",
                e => Shows(e, Row("d060")) && Math.Abs(Top(e, Row("d060")) - top) < 3);
            Assert.InRange(ListScroll(app).Current.VerticalScrollPercent, scrolled - 2, scrolled + 2);
            Assert.True(elements.WithId(Row("d062"))!.IsSelected); // what was selected when it was left

            // forward, into the folder and then up: the folder we came from is selected
            await app.InvokeAsync("toolbar.go.forward");
            await WaitForTitle(app, "d062");
            await app.InvokeAsync("entry:" + trip + @"\d062\inside");
            await WaitForTitle(app, "inside");
            await app.InvokeAsync("toolbar.go.enclosing");
            await app.WaitUntilAsync("inside selected", e => e.WithId("entry:" + trip + @"\d062\inside") is { IsSelected: true });
            await app.InvokeAsync("toolbar.go.enclosing");
            await app.WaitUntilAsync("d062 selected and in view", e => Shows(e, Row("d062")) && e.WithId(Row("d062"))!.IsSelected);

            // holding Back (here: "expand", as a screen reader does) lists the history, nearest first; a line goes straight there
            await WithPopup(
                () =>
                {
                    ((ExpandCollapsePattern)Find(app, "toolbar.go.back").GetCurrentPattern(ExpandCollapsePattern.Pattern)).Expand();
                    return Task.CompletedTask;
                },
                "history:0",
                async a =>
                {
                    var lines = a.Elements().Where(e => e.Id.StartsWith("history:")).Select(e => e.Name);
                    Assert.Equal(["d062", "inside", "d062", "Trip"], lines);
                    await a.InvokeAsync("history:0");
                },
                app);
            await app.WaitUntilAsync("the first entry", _ => app.WindowTitle.StartsWith("Trip -"));
            await app.WaitUntilAsync("no further back", e => !e.WithId("toolbar.go.back")!.IsEnabled);
        });
    }

    [Fact]
    public async Task ATypedPathGoesExactlyThere()
    {
        using var folder = new PublicFolder("Projects/reports", "Projects/resumes", "Projects/res", "With Space");
        File.WriteAllText(folder.At("Projects/res/notes.txt"), "x");

        await SuperExplorerApp.WithAppAsync(folder.Path, async app =>
        {
            await app.WaitForElementAsync("entry:" + folder.At("Projects"));
            app.Screenshot("w_04-crumbs"); // also: the window has painted

            // Go ▸ Type a path (Ctrl+L) opens the field
            await FromGoMenu(app, "go.edit-path");

            // suggestions come while typing; Enter takes what was typed, not the first of them
            await Type(app, folder.Path, folder.At("Projects/re"));
            var elements = await app.WaitUntilAsync("three folders", e => e.WithId("suggestion:" + folder.At("Projects/resumes")) != null);
            Assert.Equal(3, elements.Count(e => e.Id.StartsWith("suggestion:")));
            app.Screenshot("w_04-typing");
            await Type(app, folder.Path, folder.At("Projects/res"));
            await app.InvokeAsync("pathbar.go");
            await WaitForTitle(app, "res");

            // a path that is not there is a sentence, and nothing moves
            await Type(app, folder.At("Projects/res"), folder.At("nowhere"));
            await app.InvokeAsync("pathbar.go");
            elements = await app.WaitUntilAsync("the sentence", e => e.WithId("pathbar.error") != null);
            Assert.Equal($"“{folder.At("nowhere")}” doesn’t exist.", elements.Text("pathbar.error"));
            Assert.Equal("res - Super Explorer", app.WindowTitle);

            // quotes, a variable, any case: spelled as the disk has it
            await Type(app, folder.At("Projects/res"), $"\"%PUBLIC%\\{Path.GetFileName(folder.Path)}\\with space\"");
            await app.InvokeAsync("pathbar.go");
            await WaitForTitle(app, "With Space");

            // a file URL of a file opens its folder with the file selected
            await Type(app, folder.At("With Space"), new Uri(folder.At("Projects/res/notes.txt")).AbsoluteUri);
            await app.InvokeAsync("pathbar.go");
            await app.WaitUntilAsync("notes.txt selected", e => e.WithId("entry:" + folder.At("Projects/res/notes.txt")) is { IsSelected: true });

            // a crumb goes there
            await app.InvokeAsync("crumb:" + folder.At("Projects"));
            await app.WaitUntilAsync("Projects", e => e.WithId("entry:" + folder.At("Projects/reports")) != null);
            Assert.Equal("Projects - Super Explorer", app.WindowTitle);
        });
    }
}
