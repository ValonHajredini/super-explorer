using System.Globalization;

namespace SuperExplorer.Core;

// The pure rules of the video / audio preview (w_36, the Mac's P6): which files are media, what the probe of one found, the words of
// the info rows and of the failure messages, the poster frame's time. Nothing here needs Windows media types, so the unit tests run
// without an app; the player and the probe are in the app's Features/PreviewMedia.

/// <summary>What the preview shows a file as. A video with no picture (an .mp4 holding only sound) is shown as audio once it has been read.</summary>
public enum PreviewMediaKind { Video, Audio }

public static class PreviewMediaKinds
{
    public static readonly IReadOnlySet<string> VideoExtensions = new HashSet<string>(StringComparer.Ordinal)
    {
        "mp4", "m4v", "mov", "qt", "mkv", "webm", "avi", "mpg", "mpeg", "mpe", "m2v", "mts", "m2ts", "3gp", "3g2", "flv", "wmv", "asf", "ogv",
    };

    public static readonly IReadOnlySet<string> AudioExtensions = new HashSet<string>(StringComparer.Ordinal)
    {
        "mp3", "m4a", "m4b", "m4r", "aac", "wav", "wave", "aif", "aiff", "aifc", "caf", "flac", "ogg", "oga", "opus", "amr", "ac3", "mid",
        "midi", "wma", "au", "snd", "mka",
    };

    /// <summary>.ts is a TypeScript file far more often than an MPEG-2 transport stream: the text preview keeps it.</summary>
    public static readonly IReadOnlySet<string> NotMediaExtensions = new HashSet<string>(StringComparer.Ordinal) { "ts", "tsx" };

    /// <summary>.mts is both a camcorder's AVCHD clip and a TypeScript module; a second of AVCHD is over a megabyte, a source file far under.</summary>
    public const long SmallestCamcorderClip = 1_000_000;

    /// <summary>Null = not something this preview plays. <paramref name="extension"/> with or without the dot, any case.</summary>
    public static PreviewMediaKind? Kind(string? extension, long? size = null)
    {
        var ext = (extension ?? "").TrimStart('.').ToLowerInvariant();
        if (NotMediaExtensions.Contains(ext)) return null;
        if (ext == "mts" && size is { } bytes && bytes < SmallestCamcorderClip) return null;
        if (AudioExtensions.Contains(ext)) return PreviewMediaKind.Audio;
        if (VideoExtensions.Contains(ext)) return PreviewMediaKind.Video;
        return null;
    }
}

/// <summary>Whether Windows can play what a file holds.</summary>
public enum MediaOutcome { Playable, Protected, Unplayable }

/// <summary>What the probe of a file found: the facts the info rows, the card and the player are made from.</summary>
public sealed record MediaFacts(MediaOutcome Outcome)
{
    /// <summary>A video track: the picture decides whether the pane shows the player or the audio card.</summary>
    public bool HasVideo { get; init; }
    /// <summary>Seconds; null for a stream of unknown length.</summary>
    public double? Duration { get; init; }
    /// <summary>The size as it is shown (a clip shot upright is not 1080 × 1920 turned on its side).</summary>
    public int? Width { get; init; }
    public int? Height { get; init; }
    public double? FrameRate { get; init; }
    /// <summary>Codec names in track order: ["H.264", "AAC"].</summary>
    public IReadOnlyList<string> Codecs { get; init; } = [];
    public string? Title { get; init; }
    public string? Artist { get; init; }
    public string? Album { get; init; }

    /// <summary>The facts of a file that could not be read at all.</summary>
    public static readonly MediaFacts Unplayable = new(MediaOutcome.Unplayable);
}

public static class PreviewMediaRules
{
    /// <summary>The one outcome of what the probe answered: protected content wins (it says why), then "playable with something to play".</summary>
    public static MediaOutcome Outcome(bool isPlayable, bool hasProtectedContent, bool hasTracks)
    {
        if (hasProtectedContent) return MediaOutcome.Protected;
        return isPlayable && hasTracks ? MediaOutcome.Playable : MediaOutcome.Unplayable;
    }

    /// <summary>The plain words shown instead of a player; null for a file that plays.</summary>
    public static string? Message(MediaOutcome outcome, PreviewMediaKind kind) => (outcome, kind) switch
    {
        (MediaOutcome.Playable, _) => null,
        (MediaOutcome.Unplayable, PreviewMediaKind.Video) => "This video can’t be played. It may be damaged or in a format Windows does not support.",
        (MediaOutcome.Unplayable, _) => "This audio can’t be played. It may be damaged or in a format Windows does not support.",
        (MediaOutcome.Protected, PreviewMediaKind.Video) => "This video is copy-protected (DRM) and can’t be played here.",
        _ => "This audio is copy-protected (DRM) and can’t be played here.",
    };

    /// <summary>The moment the poster frame is taken: a tenth of the way in (a first frame is often black), at most one second in. Unknown length → the first frame.</summary>
    public static double PosterTime(double? duration) =>
        duration is { } d && double.IsFinite(d) && d > 0 ? Math.Min(d * 0.1, 1) : 0;

    /// <summary>The size of the poster as decoded, in pixels: more than the pane will ever show.</summary>
    public const int PosterMaxPixels = 640;

    /// <summary>The pixel size an embedded cover is shrunk to (the card shows it 128 wide).</summary>
    public const int ArtworkMaxPixels = 400;

    /// <summary>A tag, trimmed; null when it is blank (the pane's own heading already names the file).</summary>
    public static string? Clean(string? text) => string.IsNullOrWhiteSpace(text) ? null : text.Trim();

    /// <summary>Test mode never makes a sound, whatever the user chose.</summary>
    public static bool IsSilent(bool testMode) => testMode;
}

public static class PreviewMediaFormat
{
    /// <summary>"2:34", "0:02", "1:02:03": whole seconds, rounded to the nearest (a 1.97 s clip is "0:02").</summary>
    public static string Duration(double seconds)
    {
        var total = (long)Math.Max(0, Math.Round(seconds, MidpointRounding.AwayFromZero));
        var h = total / 3600;
        var m = total % 3600 / 60;
        var s = total % 60;
        return h > 0
            ? string.Create(CultureInfo.InvariantCulture, $"{h}:{m:00}:{s:00}")
            : string.Create(CultureInfo.InvariantCulture, $"{m}:{s:00}");
    }

    /// <summary>"1920 × 1080".</summary>
    public static string Dimensions(int width, int height) => ImageZoom.Dimensions(width, height);

    /// <summary>"60 fps", "29.97 fps": a whole number as it is, else at most two decimals.</summary>
    public static string FrameRate(double fps)
    {
        var rounded = Math.Round(fps * 100, MidpointRounding.AwayFromZero) / 100;
        var text = rounded == Math.Round(rounded)
            ? ((long)rounded).ToString(CultureInfo.InvariantCulture)
            : rounded.ToString("0.##", CultureInfo.InvariantCulture);
        return text + " fps";
    }

    /// <summary>A track's natural size turned by its rotation in degrees (a phone clip is stored 1920 × 1080 and turned a quarter): the size it is shown at.</summary>
    public static (int Width, int Height) DisplaySize(int width, int height, int rotationDegrees)
    {
        var turned = Math.Abs(rotationDegrees % 180) == 90;
        return turned ? (height, width) : (width, height);
    }

    /// <summary>The name of a codec from the subtype Windows reports ("H264" → "H.264"); an unknown one is shown as it is, upper-case.</summary>
    public static string CodecName(string? subtype)
    {
        var key = (subtype ?? "").Trim();
        return key.ToUpperInvariant() switch
        {
            "H264" or "H264ES" or "AVC1" => "H.264",
            "HEVC" or "HEVCES" or "H265" or "HVC1" => "HEVC",
            "AV01" or "AV1" => "AV1",
            "VP90" or "VP09" => "VP9",
            "VP80" => "VP8",
            "MP4V" or "MPG4" => "MPEG-4",
            "MPEG2" or "MPG2" or "M2V1" => "MPEG-2",
            "MPEG1" or "MP1V" => "MPEG-1",
            "WMV1" or "WMV2" or "WMV3" or "WVC1" or "WMVA" => "WMV",
            "MJPG" or "JPEG" => "Motion JPEG",
            "H263" or "S263" => "H.263",
            "DVC" or "DVSD" or "DV25" or "DV50" => "DV",
            "AAC" or "MP4A" or "AACL" => "AAC",
            "MP3" or "MPEGLAYER3" => "MP3",
            "MP2" or "MPEG" => "MPEG audio",
            "PCM" or "FLOAT" or "LPCM" => "PCM",
            "ALAC" => "Apple Lossless",
            "FLAC" => "FLAC",
            "AC3" or "AC-3" => "AC-3",
            "EAC3" or "EC-3" => "E-AC-3",
            "OPUS" => "Opus",
            "VORBIS" => "Vorbis",
            "WMA8" or "WMA9" or "WMA10" or "WMAV2" or "WMA2" => "WMA",
            "AMR" or "SAMR" => "AMR",
            _ => key.ToUpperInvariant(),
        };
    }

    /// <summary>"H.264, AAC" (no repeats, track order); null when there are none.</summary>
    public static string? Codecs(IEnumerable<string> names)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var unique = names.Where(n => !string.IsNullOrEmpty(n) && seen.Add(n)).ToList();
        return unique.Count == 0 ? null : string.Join(", ", unique);
    }
}
