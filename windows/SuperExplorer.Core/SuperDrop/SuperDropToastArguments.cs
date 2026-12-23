using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>What a pressed toast means. Pure: the app decides what to do with it.</summary>
public enum SuperDropToastKind { Ignore, OpenMap, Answer, Cancel, Show }

public sealed record SuperDropToastDecision(SuperDropToastKind Kind, string TransferId = "", SuperDropAnswer Answer = SuperDropAnswer.Decline, string Path = "");

/// <summary>
/// The arguments of a Super Drop toast and the rules for trusting them. A toast outlives the run that posted it, and anything that can reach this
/// app's activation could carry arguments, so <b>Accept, Decline and Cancel count only with the random value of this run</b> (<c>run</c>); a stale or foreign
/// one only opens the map. <b>Show</b> needs no value but only opens files that are in this PC's own Super Drop history.
/// <para>UNPROVEN (never run against a real notification): that Windows delivers exactly the arguments the toast was built with, in both the running
/// (<c>NotificationInvoked</c>) and the cold-start (<c>GetActivatedEventArgs</c>) case; the hand-over line between two copies of the app.</para>
/// </summary>
public static class SuperDropToastArguments
{
    public const string HandOverMarker = "----SuperDropToast:";

    public static SuperDropToastDecision Decide(IReadOnlyDictionary<string, string> arguments, string runToken, Func<string, bool> isInOwnHistory)
    {
        var action = arguments.GetValueOrDefault("action", "");
        var id = arguments.GetValueOrDefault("transferID", "");
        var ours = runToken.Length > 0 && string.Equals(arguments.GetValueOrDefault("run", ""), runToken, StringComparison.Ordinal);
        switch (action)
        {
            case SuperDropNotificationCategory.Accept or SuperDropNotificationCategory.Decline:
                return ours && id.Length > 0
                    ? new(SuperDropToastKind.Answer, id, action == SuperDropNotificationCategory.Accept ? SuperDropAnswer.Accept : SuperDropAnswer.Decline)
                    : new(SuperDropToastKind.OpenMap);
            case SuperDropNotificationCategory.Cancel:
                return ours && id.Length > 0 ? new(SuperDropToastKind.Cancel, id) : new(SuperDropToastKind.OpenMap);
            default:
                var path = arguments.GetValueOrDefault("path", "");
                if (path.Length > 0) return isInOwnHistory(path) ? new(SuperDropToastKind.Show, Path: path) : new(SuperDropToastKind.OpenMap);
                return new(SuperDropToastKind.OpenMap);
        }
    }

    /// <summary>One argument for the hand-over between two copies (a command line has no place for a dictionary).</summary>
    public static string Encode(IReadOnlyDictionary<string, string> arguments) => HandOverMarker + JsonSerializer.Serialize(arguments);

    public static IReadOnlyDictionary<string, string>? Decode(IEnumerable<string> commandLine)
    {
        foreach (var part in commandLine)
        {
            if (!part.StartsWith(HandOverMarker, StringComparison.Ordinal)) continue;
            try { return JsonSerializer.Deserialize<Dictionary<string, string>>(part[HandOverMarker.Length..]); }
            catch (JsonException) { return null; }
        }
        return null;
    }
}
