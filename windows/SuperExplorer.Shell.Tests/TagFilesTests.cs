using SuperExplorer.Core;

namespace SuperExplorer.Shell.Tests;

/// <summary>The real NTFS alternate data stream, on a throwaway folder under the temp folder (NTFS on the build machine).</summary>
public class TagFilesTests
{
    private static readonly FileTag Red = new("Red", TagColor.Red);
    private static readonly FileTag Urgent = new("Urgent", TagColor.Orange);

    [Fact]
    public void ATagWrittenToAFileIsReadBackAndTheFileIsUntouched()
    {
        using var temp = new TempFolder();
        var path = temp.File("report.txt", "hello");
        var modified = File.GetLastWriteTimeUtc(path);
        var files = new TagFiles();
        Assert.Equal(TagRead.None.Status, files.Read(path).Status);
        Assert.Empty(files.Read(path).Tags);

        Assert.Equal(TagWriteStatus.Done, files.Write(path, [Red, Urgent, new FileTag("日本語")]));
        Assert.Equal([Red, Urgent, new FileTag("日本語")], files.Read(path).Tags);
        Assert.Equal("hello", File.ReadAllText(path)); // the content is the file's own
        Assert.Equal(5, new FileInfo(path).Length);
        Assert.Equal(modified, File.GetLastWriteTimeUtc(path)); // and so is its modified date
        Assert.Equal(TagWriteStatus.Done, files.Write(path, [])); // taking the tags off keeps it too
        Assert.Equal(modified, File.GetLastWriteTimeUtc(path));
    }

    [Fact]
    public void AFolderCanBeTaggedToo()
    {
        using var temp = new TempFolder();
        var folder = temp.Folder("Alpha");
        var modified = Directory.GetLastWriteTimeUtc(folder);
        var files = new TagFiles();
        Assert.Equal(TagWriteStatus.Done, files.Write(folder, [Urgent]));
        Assert.Equal(modified, Directory.GetLastWriteTimeUtc(folder));
        Assert.Equal([Urgent], files.Read(folder).Tags);
        Assert.Equal(TagWriteStatus.Done, files.Write(folder, [])); // the stream is removed
        Assert.Empty(files.Read(folder).Tags);
    }

    [Fact]
    public void TheStreamTravelsWithAMoveAndACopyOnTheSameDrive()
    {
        using var temp = new TempFolder();
        var path = temp.File("a.txt");
        var files = new TagFiles();
        files.Write(path, [Red]);
        var copy = temp.At("copy.txt");
        File.Copy(path, copy);
        Assert.Equal([Red], files.Read(copy).Tags);
        var moved = temp.At("moved.txt");
        File.Move(path, moved);
        Assert.Equal([Red], files.Read(moved).Tags);
    }

    [Fact]
    public void TheNameMayNeedTheLongPathFormAndStillWorks()
    {
        using var temp = new TempFolder();
        var path = temp.At("name with dots...");
        File.WriteAllText(PathUtil.Extended(path), "x"); // only the long form keeps the dots
        var files = new TagFiles();
        Assert.Equal(TagWriteStatus.Done, files.Write(path, [Red]));
        Assert.Equal([Red], files.Read(path).Tags);
    }

    [Fact]
    public void AMissingFileIsMissingAndAReadOnlyFileSaysSo()
    {
        using var temp = new TempFolder();
        var files = new TagFiles();
        Assert.Equal(TagReadStatus.Missing, files.Read(temp.At("nope.txt")).Status);
        Assert.Equal(TagWriteStatus.Missing, files.Write(temp.At("nope.txt"), [Red]));
        var path = temp.File("ro.txt");
        File.SetAttributes(path, FileAttributes.ReadOnly);
        try
        {
            var status = files.Write(path, [Red]);
            // Windows may let a stream be added to a read-only file; if it refuses, the answer is the plain "read-only"
            Assert.True(status is TagWriteStatus.Done or TagWriteStatus.ReadOnly, status.ToString());
        }
        finally { File.SetAttributes(path, FileAttributes.Normal); }
    }

    [Fact]
    public void AStreamThatIsNotOursIsNeverRewrittenByTheWriter()
    {
        using var temp = new TempFolder();
        var path = temp.File("a.txt");
        File.WriteAllBytes(path + ":" + TagCodec.StreamName, [0xFF, 0xFE, 0x00, 0xC3, 0x28]);
        var files = new TagFiles();
        Assert.Equal(TagReadStatus.Unreadable, files.Read(path).Status);
        var result = TagWriter.Apply(files, new TagEditOp.Add(Red), [path], StandardTags.ColorOf);
        Assert.Empty(result.Changes);
        Assert.Equal(TagFailureKind.Unreadable, result.Failures.Single().Kind);
    }

    [Fact]
    public void ADriveThatKeepsNoStreamsIsSaidSoInWords()
    {
        // an exFAT / FAT drive cannot be mounted by a test without administrator rights: the check is injected, and
        // what the real drive check answers for a FAT volume is only covered by TagSupport.ForFileSystem
        using var temp = new TempFolder();
        var path = temp.File("a.txt");
        var files = new TagFiles { SupportOverride = _ => false };
        Assert.Equal(TagReadStatus.UnsupportedDrive, files.Read(path).Status);
        Assert.Equal(TagWriteStatus.UnsupportedDrive, files.Write(path, [Red]));
        var result = TagWriter.Apply(files, new TagEditOp.Add(Red), [path], StandardTags.ColorOf);
        var failure = Assert.Single(result.Failures);
        Assert.Equal(TagFailureKind.UnsupportedDrive, failure.Kind);
        Assert.Contains("can’t keep tags", TagWording.Message([failure]).Detail);
        Assert.False(File.Exists(path + ":" + TagCodec.StreamName));
    }

    [Fact]
    public void TheVolumeIsDescribedAndNtfsKeepsTags()
    {
        using var temp = new TempFolder();
        var volume = new TagFiles().VolumeOf(temp.File("a.txt"));
        Assert.Equal(PathUtil.RootOf(temp.Path), volume.Root);
        Assert.False(string.IsNullOrEmpty(volume.FileSystem));
        Assert.Equal(TagSupport.ForFileSystem(volume.FileSystem) ?? true, volume.KeepsTags);
    }
}
