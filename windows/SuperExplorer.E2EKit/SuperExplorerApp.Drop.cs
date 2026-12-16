using System.Windows;
using System.Windows.Automation;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.WindowsAndMessaging;

namespace SuperExplorer.E2EKit;

/// <summary>A drag of files from another program, as from an Explorer window, and UI Automation's collapse.</summary>
public sealed partial class SuperExplorerApp
{
    /// <summary>Closes what <see cref="ExpandAsync"/> opens.</summary>
    public async Task CollapseAsync(string id)
    {
        await WaitForElementAsync(id);
        Pattern<ExpandCollapsePattern>(id, ExpandCollapsePattern.Pattern).Collapse();
    }

    /// <summary>
    /// Drags inside the app from one point to another and lets go once the target has answered: a XAML drop target answers a
    /// drag over it asynchronously, and a release before the answer is a drag called off.
    /// </summary>
    public Task DragAndDropAsync(double fromX, double fromY, double toX, double toY) => WithInputAsync(async () =>
    {
        System.Drawing.Point from = ToScreen(fromX, fromY), to = ToScreen(toX, toY);
        RealInput.MoveTo(from);
        Guard(from);
        await Task.Delay(100);
        RealInput.UsePhysicalPixels();
        RealInput.Button(MouseButton.Left, down: true);
        try
        {
            await Task.Delay(100);
            for (var i = 1; i <= 12; i++)
            {
                RealInput.UsePhysicalPixels();
                RealInput.MoveTo(new System.Drawing.Point(from.X + (to.X - from.X) * i / 12, from.Y + (to.Y - from.Y) * i / 12));
                await Task.Delay(40);
            }
            await WiggleAsync(to);
        }
        finally
        {
            RealInput.UsePhysicalPixels();
            RealInput.Button(MouseButton.Left, down: false);
        }
        await SettleAsync();
    });

    private static async Task WiggleAsync(System.Drawing.Point at)
    {
        for (var i = 0; i < 6; i++)
        {
            await Task.Delay(50);
            RealInput.UsePhysicalPixels();
            RealInput.MoveTo(new System.Drawing.Point(at.X + i % 2, at.Y));
        }
    }

    /// <summary>
    /// A real OLE drag of <paramref name="paths"/> (the data Explorer drags) onto the element, dropped <paramref name="down"/> of the way down it (a third by default). The
    /// source is a small window of the TEST process, shown over the app for the length of the drag. Answers what the source was
    /// told ("Link", "Copy", "None"…).
    /// </summary>
    public async Task<string> DropFilesAsync(IReadOnlyList<string> paths, string ontoId, double down = 1.0 / 3)
    {
        var target = (await WaitForElementAsync(ontoId)).Bounds;
        var effect = "";
        await WithInputAsync(async () =>
        {
            var to = ToScreen(target.X + target.Width / 2, target.Y + target.Height * down);
            PInvoke.GetWindowRect((HWND)window, out var frame);
            // in the app's lower right corner, well away from the sidebar
            var from = new System.Drawing.Point(frame.right - 120, frame.bottom - 120);
            var shown = new TaskCompletionSource<(Window Window, nint Handle)>();
            var dropped = new TaskCompletionSource<string>();
            var thread = new Thread(() =>
            {
                var source = new Window
                {
                    WindowStyle = WindowStyle.None, ResizeMode = ResizeMode.NoResize, ShowInTaskbar = false, Topmost = true,
                    ShowActivated = false, Width = 40, Height = 40, Background = Brushes.DarkOrange,
                };
                source.PreviewMouseLeftButtonDown += (_, _) =>
                {
                    var data = new DataObject(DataFormats.FileDrop, paths.ToArray());
                    var result = DragDrop.DoDragDrop(source, data, DragDropEffects.Copy | DragDropEffects.Move | DragDropEffects.Link);
                    dropped.TrySetResult(result.ToString());
                };
                source.Loaded += (_, _) => shown.TrySetResult((source, new WindowInteropHelper(source).Handle));
                source.Closed += (_, _) => Dispatcher.CurrentDispatcher.InvokeShutdown();
                source.Show();
                Dispatcher.Run();
            }) { IsBackground = true };
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
            var (sourceWindow, handle) = await shown.Task.WaitAsync(TimeSpan.FromSeconds(10));
            try
            {
                // placed only now: WPF puts the window where it likes while showing it
                await Task.Delay(150);
                RealInput.UsePhysicalPixels();
                PInvoke.SetWindowPos((HWND)handle, (HWND)(nint)(-1), from.X - 30, from.Y - 30, 60, 60, SET_WINDOW_POS_FLAGS.SWP_NOACTIVATE);
                await Task.Delay(100);
                RealInput.MoveTo(from);
                if (!RealInput.Owns(Environment.ProcessId, from)) throw new E2EException("The drag source is covered.");
                RealInput.Button(MouseButton.Left, down: true);
                try
                {
                    await Task.Delay(150);
                    for (var i = 1; i <= 12; i++)
                    {
                        RealInput.UsePhysicalPixels();
                        RealInput.MoveTo(new System.Drawing.Point(from.X + (to.X - from.X) * i / 12, from.Y + (to.Y - from.Y) * i / 12));
                        await Task.Delay(40);
                    }
                    await WiggleAsync(to);
                    RealInput.UsePhysicalPixels();
                    // the drag's own caption and picture are windows of the source, this process: they are not "another program"
                    if (!RealInput.Owns(Environment.ProcessId, to)) Guard(to);
                }
                catch
                {
                    RealInput.KeyEvent(RealInput.Key("escape"), down: true); // call the drag off before letting go
                    RealInput.KeyEvent(RealInput.Key("escape"), down: false);
                    throw;
                }
                finally
                {
                    RealInput.UsePhysicalPixels();
                    RealInput.Button(MouseButton.Left, down: false);
                }
                effect = await dropped.Task.WaitAsync(TimeSpan.FromSeconds(10));
                await SettleAsync();
            }
            finally { _ = sourceWindow.Dispatcher.BeginInvoke(sourceWindow.Close); }
        });
        return effect;
    }
}
