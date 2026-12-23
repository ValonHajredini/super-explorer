using System.Runtime.InteropServices;
using System.Text;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop.Radio;

/// <summary>
/// "Remember" (§21.7) on Windows is the Credential Manager: a generic credential (<c>CredWrite</c>, type <c>CRED_TYPE_GENERIC</c>), never a file. The target is
/// <c>SuperExplorer/SuperDrop/Wi-Fi/&lt;ssid&gt;</c>. The password is passed to <c>CredWrite</c> as bytes that are overwritten right after. Never used by a test.
/// </summary>
public sealed class SuperDropCredentialManager : ISuperDropWifiRemember
{
    public string Name => "credential-manager";
    public bool Available => true;
    public const string Prefix = "SuperExplorer/SuperDrop/Wi-Fi/";

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct Credential
    {
        public uint Flags;
        public uint Type;
        public string TargetName;
        public string? Comment;
        public long LastWritten;
        public uint CredentialBlobSize;
        public IntPtr CredentialBlob;
        public uint Persist;
        public uint AttributeCount;
        public IntPtr Attributes;
        public string? TargetAlias;
        public string? UserName;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool CredWriteW(ref Credential credential, uint flags);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool CredDeleteW(string target, uint type, uint flags);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool CredEnumerateW(string? filter, uint flags, out uint count, out IntPtr credentials);
    [DllImport("advapi32.dll")] private static extern void CredFree(IntPtr buffer);

    private const uint TypeGeneric = 1;
    private const uint PersistLocalMachine = 2;

    public bool Save(string ssid, SuperDropWifiSecret password)
    {
        if (ssid.Length == 0 || ssid.Length > 32) return false;
        return password.WithBytes(bytes =>
        {
            var blob = Marshal.AllocHGlobal(Math.Max(1, bytes.Length));
            try
            {
                Marshal.Copy(bytes, 0, blob, bytes.Length);
                var credential = new Credential
                {
                    Type = TypeGeneric, TargetName = Prefix + ssid, UserName = ssid, Persist = PersistLocalMachine,
                    CredentialBlobSize = (uint)bytes.Length, CredentialBlob = blob, Comment = "Wi-Fi password remembered by Super Explorer",
                };
                return CredWriteW(ref credential, 0);
            }
            finally
            {
                for (var i = 0; i < bytes.Length; i++) Marshal.WriteByte(blob, i, 0);
                Marshal.FreeHGlobal(blob);
            }
        });
    }

    public bool Forget(string ssid) => CredDeleteW(Prefix + ssid, TypeGeneric, 0);

    public IReadOnlyList<string> Names()
    {
        if (!CredEnumerateW(Prefix + "*", 0, out var count, out var list)) return [];
        try
        {
            var names = new List<string>();
            for (var i = 0; i < count; i++)
            {
                var pointer = Marshal.ReadIntPtr(list, i * IntPtr.Size);
                var credential = Marshal.PtrToStructure<Credential>(pointer);
                if (credential.TargetName.StartsWith(Prefix, StringComparison.Ordinal)) names.Add(credential.TargetName[Prefix.Length..]);
            }
            names.Sort(StringComparer.Ordinal);
            return names;
        }
        finally { CredFree(list); }
    }
}
