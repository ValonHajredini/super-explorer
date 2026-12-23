using System.Globalization;

namespace SuperExplorer.Core;

/// <summary>What a transfer is, for its wording.</summary>
public enum TransferKind { Copy, Move, Duplicate, Compress, Extract }

/// <summary>The words and numbers of a transfer row: its title, the bar's fraction, the line under it, the time left.</summary>
public static class TransferText
{
    /// <summary>A transfer that is over sooner than this never shows (it would only flicker).</summary>
    public static readonly TimeSpan ShowAfter = TimeSpan.FromSeconds(0.4);
    /// <summary>No "time left" until a transfer has run this long: the first seconds say nothing.</summary>
    public static readonly TimeSpan TimeLeftAfter = TimeSpan.FromSeconds(1.5);

    public const string Waiting = "Waiting for another transfer to finish…";

    public static string Title(TransferKind kind, int items, string destinationName, CultureInfo? culture = null)
    {
        var count = Formatting.ItemCount(items, culture);
        return kind switch
        {
            TransferKind.Copy => $"Copying {count} to “{destinationName}”",
            TransferKind.Move => $"Moving {count} to “{destinationName}”",
            TransferKind.Compress => $"Compressing {count}",
            TransferKind.Extract => $"Extracting {count} to “{destinationName}”",
            _ => $"Duplicating {count}",
        };
    }

    /// <summary>
    /// How far along it is, 0 to 1, or null when that is not known: no total yet, or more written than was counted. A tree of
    /// empty files has no bytes to go by; its items are the measure.
    /// </summary>
    public static double? Fraction(TransferSnapshot s)
    {
        if (s.BytesTotal is { } total and > 0) return s.BytesDone > total ? null : (double)s.BytesDone / total;
        return s.ItemsTotal is { } items and > 0 ? Math.Min(1, (double)s.ItemsDone / items) : null;
    }

    /// <summary>"a few seconds left" · "about 35 sec left" · "about 2 min left" · "about 3 hr left".</summary>
    public static string TimeLeft(double seconds)
    {
        if (seconds < 10) return "a few seconds left";
        if (seconds < 55) return $"about {(int)Math.Round(seconds / 5, MidpointRounding.AwayFromZero) * 5} sec left";
        if (seconds < 5400) return $"about {Math.Max(1, (int)Math.Round(seconds / 60, MidpointRounding.AwayFromZero))} min left";
        return $"about {(int)Math.Round(seconds / 3600, MidpointRounding.AwayFromZero)} hr left";
    }

    /// <summary>"1.20 GB of 4.80 GB — about 2 min left"; without a total only what has been done.</summary>
    public static string ProgressLine(TransferSnapshot s, TransferKind kind, string? timeLeft, CultureInfo? culture = null)
    {
        if (s.IsWaiting) return Waiting;
        if (s.BytesTotal is not { } total || total <= 0 || s.BytesDone > total)
        {
            if (s.BytesDone == 0) return "Preparing…";
            return Size(s.BytesDone, culture) + (kind switch
            {
                TransferKind.Move => " moved",
                TransferKind.Compress => " compressed",
                TransferKind.Extract => " extracted",
                _ => " copied",
            });
        }
        var line = $"{Size(s.BytesDone, culture)} of {Size(total, culture)}";
        return timeLeft == null ? line : $"{line} — {timeLeft}";
    }

    /// <summary>"12.0 MB/s": the speed of a transfer that has bytes to go by.</summary>
    public static string Speed(double bytesPerSecond, CultureInfo? culture = null) =>
        Size((long)Math.Max(0, bytesPerSecond), culture) + "/s";

    /// <summary>
    /// The line of a transfer that is not a copy on this disk (Super Drop's): "1.20 GB of 4.80 GB — 12.0 MB/s — about 2 min left".
    /// Every part but the first is left out when it is not known; without a total only what has been done; nothing done, "Preparing…".
    /// </summary>
    public static string ProgressLine(long done, long? total, double? bytesPerSecond, string? timeLeft, CultureInfo? culture = null)
    {
        if (total is not { } all || all <= 0 || done > all)
            return done <= 0 ? "Preparing…" : Size(done, culture) + (bytesPerSecond is > 0 ? " — " + Speed(bytesPerSecond.Value, culture) : "");
        var parts = new List<string> { $"{Size(done, culture)} of {Size(all, culture)}" };
        if (bytesPerSecond is > 0) parts.Add(Speed(bytesPerSecond.Value, culture));
        if (timeLeft != null) parts.Add(timeLeft);
        return string.Join(" — ", parts);
    }

    /// <summary>
    /// How far along several transfers are together, weighted by their size (a transfer of unknown size counts one byte): null as
    /// soon as any of them has no honest fraction, or when there are none.
    /// </summary>
    public static double? Overall(IEnumerable<(double? Fraction, long Weight)> parts)
    {
        double done = 0, total = 0;
        var any = false;
        foreach (var (fraction, weight) in parts)
        {
            if (fraction is not { } value) return null;
            var w = Math.Max(1, weight);
            (done, total, any) = (done + w * Math.Clamp(value, 0, 1), total + w, true);
        }
        return any ? done / total : null;
    }

    /// <summary>A size as Explorer's progress window writes it: whole KB under a megabyte, then three figures.</summary>
    public static string Size(long bytes, CultureInfo? culture = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        if (bytes < 1024 * 1024) return (Math.Max(0, bytes) / 1024).ToString("N0", culture) + " KB";
        var value = bytes / (1024.0 * 1024);
        var unit = "MB";
        foreach (var next in (string[])["GB", "TB"])
        {
            if (value < 1000) break;
            (value, unit) = (value / 1024, next);
        }
        return value.ToString(value < 10 ? "N2" : value < 100 ? "N1" : "N0", culture) + " " + unit;
    }
}

/// <summary>
/// A smoothed speed, for "about 2 min left": an exponential moving average of the speed between two looks, whose weight grows with
/// the time between them, so a burst of quick looks never outweighs a slow stretch.
/// </summary>
public sealed class TransferRate
{
    private const double TimeConstant = 4;
    private double? lastTime;
    private long lastBytes;

    /// <summary>0 = no estimate yet.</summary>
    public double BytesPerSecond { get; private set; }

    public void Add(long bytes, double seconds)
    {
        if (lastTime is not { } last) (lastTime, lastBytes) = (seconds, bytes);
        else if (seconds > last)
        {
            var elapsed = seconds - last;
            var instant = Math.Max(0, bytes - lastBytes) / elapsed;
            BytesPerSecond = BytesPerSecond == 0
                ? instant
                : BytesPerSecond + (1 - Math.Exp(-elapsed / TimeConstant)) * (instant - BytesPerSecond);
            (lastTime, lastBytes) = (seconds, bytes);
        }
    }

    public double? SecondsLeft(long remaining) => BytesPerSecond > 0 && remaining > 0 ? remaining / BytesPerSecond : null;
}
