using System.Security.AccessControl;
using System.Security.Principal;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop.Radio;

/// <summary>
/// The files of the Bluetooth part that must be this user's alone (§20.3, §22.3–§22.4): written atomically with an access list of the current user only, and read only when
/// they are what they claim to be (a regular file, no reparse point, owned by this user, within the limit). The Mac's equivalent is mode 0600 in a 0700 folder.
/// </summary>
public static class SuperDropRadioFiles
{
    /// <summary>Write <paramref name="data"/> to <paramref name="path"/> so that a reader sees the old file or the new one, never half. Only the current user may read or change it.</summary>
    public static void WriteOwnerOnly(string path, byte[] data)
    {
        var folder = Path.GetDirectoryName(path)!;
        Directory.CreateDirectory(folder);
        TrySecure(new DirectoryInfo(folder));
        var temporary = path + "." + Environment.ProcessId + ".tmp";
        try
        {
            File.WriteAllBytes(temporary, data);
            TrySecure(new FileInfo(temporary));
            File.Move(temporary, path, true);
        }
        finally { try { if (File.Exists(temporary)) File.Delete(temporary); } catch (IOException) { } }
    }

    private static void TrySecure(FileSystemInfo info)
    {
        try
        {
            var me = WindowsIdentity.GetCurrent().User!;
            if (info is FileInfo file)
            {
                var security = new FileSecurity();
                security.SetOwner(me);
                security.SetAccessRuleProtection(true, false);
                security.AddAccessRule(new FileSystemAccessRule(me, FileSystemRights.FullControl, AccessControlType.Allow));
                file.SetAccessControl(security);
            }
            else if (info is DirectoryInfo dir)
            {
                var security = new DirectorySecurity();
                security.SetOwner(me);
                security.SetAccessRuleProtection(true, false);
                security.AddAccessRule(new FileSystemAccessRule(me, FileSystemRights.FullControl, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
                dir.SetAccessControl(security);
            }
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or PlatformNotSupportedException or InvalidOperationException) { /* a volume without access lists: the folder is the user's profile anyway */ }
    }

    /// <summary>
    /// The bytes of the file, or null when it is missing, a link (a reparse point), not a regular file, owned by somebody else or larger than <paramref name="maxBytes"/>.
    /// A damaged file is the caller's to parse; this only says whether it may be trusted to be this user's.
    /// </summary>
    public static byte[]? ReadOwned(string path, long maxBytes)
    {
        try
        {
            var info = new FileInfo(path);
            if (!info.Exists || (info.Attributes & (FileAttributes.ReparsePoint | FileAttributes.Directory | FileAttributes.Device)) != 0 || info.Length > maxBytes) return null;
            var owner = info.GetAccessControl().GetOwner(typeof(SecurityIdentifier));
            var me = WindowsIdentity.GetCurrent().User;
            if (owner is null || me is null || !owner.Equals(me)) return null;
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            if (stream.Length > maxBytes) return null;
            var bytes = new byte[stream.Length];
            stream.ReadExactly(bytes);
            return bytes;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidOperationException or PlatformNotSupportedException) { return null; }
    }
}

/// <summary>The signal key file (<c>signal.json</c>, §20.3.2), owner-only, replaced atomically. The login helper must never be given this path (§20.3.1).</summary>
public sealed class SuperDropSignalFile(string path) : ISuperDropSignalFile
{
    public byte[]? Read() => SuperDropRadioFiles.ReadOwned(path, 4 * 1024 * 1024);
    public void Write(byte[] data) => SuperDropRadioFiles.WriteOwnerOnly(path, data);
}
