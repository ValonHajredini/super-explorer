namespace SuperExplorer.Core;

/// <summary>The words of archives: why an extraction was refused, in a sentence.</summary>
public static class ArchiveText
{
    /// <summary>The second line of the alert when an extraction did not happen.</summary>
    public static string Sentence(ZipException error)
    {
        var name = Short(error.Entry);
        return error.Kind switch
        {
            ZipErrorKind.NotAZip => "It isn’t a ZIP archive, or it is damaged.",
            ZipErrorKind.Damaged => error.Entry.Length > 0
                ? $"The archive is damaged: “{name}” {error.Detail}."
                : $"The archive is damaged: {Short(error.Detail)}.",
            ZipErrorKind.Encrypted => $"“{name}” is password-protected, which can’t be extracted here.",
            ZipErrorKind.UnsupportedMethod => $"“{name}” is packed in a way that can’t be extracted here.",
            ZipErrorKind.BadName => $"“{name}” has a name Windows can’t use, so nothing was extracted.",
            ZipErrorKind.Unsafe => error.Reason switch
            {
                ZipUnsafeReason.LinkPointsOut => $"“{name}” is a link to “{Short(error.Detail)}”, outside the extracted folder, so nothing was extracted.",
                ZipUnsafeReason.WritesThroughLink => $"“{name}” would be written through a link, so nothing was extracted.",
                _ => $"“{name}” would be written outside the folder it is extracted into, so nothing was extracted.",
            },
            ZipErrorKind.MultiPart => "The archive is split into several files, which can’t be extracted.",
            ZipErrorKind.TooManyEntries => "The archive holds too many items.",
            ZipErrorKind.NotEnoughSpace =>
                $"It needs {TransferText.Size(error.Needed)} and the disk has {TransferText.Size(Math.Max(0, error.Available))} free.",
            ZipErrorKind.Unreadable => $"The archive can’t be read ({error.Detail}).",
            _ => $"“{name}” couldn’t be written: {error.Detail}.",
        };
    }

    /// <summary>Names and link targets come from the archive and can be very long: an alert shows the start and the end.</summary>
    public static string Short(string text) => text.Length > 120 ? $"{text[..60]}…{text[^50..]}" : text;
}
