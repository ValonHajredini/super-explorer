using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using SuperExplorer.App.Features.SuperDrop.Helper;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop.Helper;

namespace SuperExplorer.App.E2E;

/// <summary>
/// The helper's test seam (only under <c>SE_E2E=1</c>, and not compiled into a release build): JSON lines on a named pipe only the current user can open, as the app's
/// driver does. <c>ping</c>, <c>state</c>, <c>menu</c> (the tray's lines), <c>press</c> (a line, without the modal menu), <c>pretend-updated</c>, <c>look</c>, <c>quit</c>
/// and whatever w_59 adds through <see cref="SuperDropHelperController.TestCommand"/>. Never listens for a real person.
/// </summary>
internal static class SuperDropHelperPipe
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    public static void Start(string name, SuperDropHelperController controller, SuperDropTrayIcon tray)
    {
        NamedPipeServerStream pipe;
        try
        {
            var me = WindowsIdentity.GetCurrent().User!;
            var security = new PipeSecurity();
            security.SetOwner(me);
            security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid, null), PipeAccessRights.FullControl, AccessControlType.Deny));
            security.AddAccessRule(new PipeAccessRule(me, PipeAccessRights.FullControl, AccessControlType.Allow));
            pipe = NamedPipeServerStreamAcl.Create(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous, 0, 0, security);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException) { return; } // no seam; the helper still works
        _ = Task.Run(() => ServeAsync(pipe, controller, tray));
    }

    private static async Task ServeAsync(NamedPipeServerStream pipe, SuperDropHelperController controller, SuperDropTrayIcon tray)
    {
        var utf8 = new UTF8Encoding(false);
        while (true)
        {
            try
            {
                await pipe.WaitForConnectionAsync();
                using var reader = new StreamReader(pipe, utf8, false, 4096, leaveOpen: true);
                using var writer = new StreamWriter(pipe, utf8, 4096, leaveOpen: true) { NewLine = "\n" };
                while (await reader.ReadLineAsync() is { } line)
                {
                    await writer.WriteLineAsync(Handle(line, controller, tray));
                    await writer.FlushAsync();
                }
            }
            catch (IOException) { }
            try { pipe.Disconnect(); } catch (InvalidOperationException) { }
        }
    }

    private static string Handle(string line, SuperDropHelperController controller, SuperDropTrayIcon tray)
    {
        object? id = null;
        try
        {
            using var document = JsonDocument.Parse(line);
            var request = document.RootElement.Clone();
            if (request.TryGetProperty("id", out var given)) id = given.Clone();
            var command = request.GetProperty("cmd").GetString()!;
            object? result = command switch
            {
                "ping" => "pong",
                "state" => controller.State(),
                "menu" => tray.Menu.Select(l => new { id = l.Id, text = l.Text, enabled = l.Enabled, kind = l.Kind.ToString().ToLowerInvariant() }).ToList(),
                "press" => Press(request, tray),
                "pretend-updated" => Do(controller.PretendUpdated),
                "look" => Do(controller.LookNow),
                "quit" => Do(controller.Stop),
                _ => controller.TestCommand(command, request) ?? throw new InvalidOperationException($"unknown command \"{command}\""),
            };
            return JsonSerializer.Serialize(new { id, ok = true, result }, Json);
        }
        catch (Exception error) { return JsonSerializer.Serialize(new { id, ok = false, error = error.Message }, Json); }
    }

    private static object Do(Action action) { action(); return "done"; }

    private static object Press(JsonElement request, SuperDropTrayIcon tray)
    {
        tray.Press(request.GetProperty("line").GetString()!);
        return "done";
    }
}
