using System.Runtime.InteropServices;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using SuperExplorer.App.Features.OpenFromOutside;
using SuperExplorer.Core;
using SuperExplorer.Shell.ContextMenu;

namespace SuperExplorer.App;

/// <summary>The app, or (with <see cref="MenuHost.Argument"/>) the helper that hosts the Windows right-click menu.</summary>
public static class Program
{
    [DllImport("Microsoft.ui.xaml.dll")]
    private static extern void XamlCheckProcessRequirements();

    /// <summary>The environment, read once (a release build clears the SE_* variables as it reads them).</summary>
    internal static AppEnvironment? Environment { get; private set; }

    [STAThread]
    private static int Main(string[] args)
    {
        if (args.Contains(MenuHost.Argument)) return MenuHost.Run(args);
#if SE_TEST_SEAMS
        const bool testSeams = true;
#else
        const bool testSeams = false;
#endif
        Environment = AppEnvironment.FromProcess(testSeams);
        // the tray helper of Super Drop (w_56): the same executable, no window and no WinUI, decided before anything of the app starts
        if (args.Contains(SuperExplorer.Core.SuperDrop.SuperDropHelperRun.Argument)) return Features.SuperDrop.Helper.SuperDropHelperHost.Run(Environment);
        // "Retry as administrator": an elevated copy of its own (its own user data and instance), showing one folder
        if (ElevatedLaunch.TryParse(args) is { } elevatedFolder)
        {
            Environment = ElevatedLaunch.For(Environment, elevatedFolder);
            args = [];
        }
        // a launch through the folder handler's registry entries (or its removal) is decided before anything else starts
        if (Features.DefaultFileManager.FolderHandlerEntry.Handle(args, Environment, out var handed) is { } done) return done;
        args = handed;
        // one app per user data folder: a later launch hands its folders to the running one and ends
        var hand = new HandOver(args, System.Environment.CurrentDirectory);
        var key = InstanceKey.For(Environment.UserData);
        // the installer's way of asking the running app to end (it has no other way to a window that may be busy): see QuitRequest
        if (args.Contains(QuitRequest.Argument)) return QuitRequest.Run(key);
        if (SingleInstance.TryBecomePrimary(key) is not { } instance)
            return SingleInstance.Send(key, hand, TimeSpan.FromSeconds(15)) ? 0 : 1;
        instance.Listen(message => { if (QuitRequest.IsQuit(message)) OutsideRequests.Shared.RequestQuit(); else OutsideRequests.Shared.Receive(message); });
        OutsideRequests.Shared.Receive(hand); // this launch's own folders wait for the saved windows like any other
        Features.SuperDrop.Helper.SuperDropAppHandOver.Begin(Environment); // app.lock, the Run value, the helper (w_56)
        XamlCheckProcessRequirements();
        WinRT.ComWrappersSupport.InitializeComWrappers();
        Application.Start(parameters =>
        {
            SynchronizationContext.SetSynchronizationContext(
                new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            _ = new App();
        });
        Features.SuperDrop.Helper.SuperDropAppHandOver.End(); // the locks go, and the helper takes over when the switch is on
        return 0;
    }
}
