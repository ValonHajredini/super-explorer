namespace SuperExplorer.Core;

/// <summary>The "12 items" under a folder in the icon view: what a listing shows of it (hidden and system files never count).</summary>
public static class FolderItemCounter
{
    private static readonly EnumerationOptions Options = new()
    {
        AttributesToSkip = FileAttributes.Hidden | FileAttributes.System,
        IgnoreInaccessible = false,
        ReturnSpecialDirectories = false,
    };

    /// <summary>Null when the folder cannot be read (no permission, gone): the tile then says nothing, never "0 items".</summary>
    public static int? Count(string folder)
    {
        try
        {
            return new DirectoryInfo(PathUtil.ForApi(folder)).EnumerateFileSystemInfos("*", Options).Count();
        }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
        catch (System.Security.SecurityException) { return null; }
        catch (ArgumentException) { return null; }
    }
}
