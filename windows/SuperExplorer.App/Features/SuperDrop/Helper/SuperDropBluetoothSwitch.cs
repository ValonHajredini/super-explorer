using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop.Helper;

/// <summary>
/// The one thing the background lane needs to know of the near lane's Bluetooth centre: is its switch on? Agreed through the file the centre keeps
/// (<c>settings\superdrop-bluetooth.json</c>, <c>{"enabled": true}</c>, off by default), never through a type of theirs. A damaged or absent file is off.
/// </summary>
internal static class SuperDropBluetoothSwitch
{
    public const string Name = "superdrop-bluetooth";

    public static bool IsOn(ISuperDropJsonFiles files)
    {
        try
        {
            if (files.Read(Name) is not { Length: > 0 } text) return false;
            using var document = JsonDocument.Parse(text);
            return document.RootElement.ValueKind == JsonValueKind.Object
                && document.RootElement.TryGetProperty("enabled", out var on) && on.ValueKind == JsonValueKind.True;
        }
        catch (JsonException) { return false; }
    }
}
