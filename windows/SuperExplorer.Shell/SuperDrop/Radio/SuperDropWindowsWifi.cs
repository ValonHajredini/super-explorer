using System.Runtime.InteropServices;
using System.Security;
using System.Text;
using SuperExplorer.Core.SuperDrop;
using Windows.Devices.Enumeration;

namespace SuperExplorer.Shell.SuperDrop.Radio;

/// <summary>
/// §21.8 on Windows, through <c>wlanapi.dll</c> (P/Invoke by hand, so the shared native-method list is not touched). <b>Reading</b> the current connection is safe
/// (<c>WlanQueryInterface</c>, <c>wlan_intf_opcode_current_connection</c>); <b>joining</b> (<c>WlanSetProfile</c> + <c>WlanConnect</c>) changes the PC's real Wi-Fi and is
/// <b>never run by a test or by hand during development</b>: the e2e seam and every test use <see cref="SuperDropFolderWifi"/>.
/// </summary>
public sealed class SuperDropWindowsWifi : ISuperDropWifiPlatform
{
    public string Name => "wlanapi";

    // wlanapi

    private const uint ClientVersion = 2;
    private const int CurrentConnection = 7;   // wlan_intf_opcode_current_connection
    private const int StateConnected = 1;      // wlan_interface_state_connected
    private const uint ProfileUser = 2;        // WLAN_PROFILE_USER

    [DllImport("wlanapi.dll")] private static extern uint WlanOpenHandle(uint clientVersion, IntPtr reserved, out uint negotiated, out IntPtr handle);
    [DllImport("wlanapi.dll")] private static extern uint WlanCloseHandle(IntPtr handle, IntPtr reserved);
    [DllImport("wlanapi.dll")] private static extern uint WlanEnumInterfaces(IntPtr handle, IntPtr reserved, out IntPtr list);
    [DllImport("wlanapi.dll")] private static extern uint WlanQueryInterface(IntPtr handle, ref Guid interfaceGuid, int opcode, IntPtr reserved, out uint size, out IntPtr data, IntPtr type);
    [DllImport("wlanapi.dll")] private static extern void WlanFreeMemory(IntPtr memory);
    [DllImport("wlanapi.dll", CharSet = CharSet.Unicode)]
    private static extern uint WlanSetProfile(IntPtr handle, ref Guid interfaceGuid, uint flags, string profileXml, string? allUserProfileSecurity, [MarshalAs(UnmanagedType.Bool)] bool overwrite, IntPtr reserved, out uint reason);
    [DllImport("wlanapi.dll", CharSet = CharSet.Unicode)]
    private static extern uint WlanDeleteProfile(IntPtr handle, ref Guid interfaceGuid, string profileName, IntPtr reserved);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WlanConnectionParameters
    {
        public int ConnectionMode;   // wlan_connection_mode_profile = 0
        [MarshalAs(UnmanagedType.LPWStr)] public string Profile;
        public IntPtr Ssid;
        public IntPtr DesiredBssidList;
        public int BssType;          // dot11_BSS_type_any = 3
        public uint Flags;
    }

    [DllImport("wlanapi.dll")] private static extern uint WlanConnect(IntPtr handle, ref Guid interfaceGuid, ref WlanConnectionParameters parameters, IntPtr reserved);

    private readonly struct Connection
    {
        public Connection(string? ssid, uint auth, uint cipher, bool connected) { Ssid = ssid; Auth = auth; Cipher = cipher; Connected = connected; }
        public string? Ssid { get; }
        public uint Auth { get; }
        public uint Cipher { get; }
        public bool Connected { get; }
    }

    // Offsets in WLAN_CONNECTION_ATTRIBUTES: isState 0, connectionMode 4, profile name [256 wchar] 8, association attributes at 520
    // (ssid length 520, ssid bytes 524..555, bssType 556, bssid 560, phyType 568, phyIndex 572, quality 576, rx 580, tx 584), security attributes at 588
    // (securityEnabled 588, oneX 592, auth algorithm 596, cipher algorithm 600).
    private static Connection? ReadCurrent(IntPtr client, Guid interfaceGuid)
    {
        if (WlanQueryInterface(client, ref interfaceGuid, CurrentConnection, IntPtr.Zero, out var size, out var data, IntPtr.Zero) != 0) return null;
        try
        {
            if (size < 604) return null;
            if (Marshal.ReadInt32(data, 0) != StateConnected) return new Connection(null, 0, 0, false);
            var length = (int)Math.Min(32u, (uint)Marshal.ReadInt32(data, 520));
            var ssid = new byte[length];
            Marshal.Copy(data + 524, ssid, 0, length);
            return new Connection(Encoding.UTF8.GetString(ssid), (uint)Marshal.ReadInt32(data, 596), (uint)Marshal.ReadInt32(data, 600), true);
        }
        finally { WlanFreeMemory(data); }
    }

    private static IEnumerable<Guid> Interfaces(IntPtr client)
    {
        if (WlanEnumInterfaces(client, IntPtr.Zero, out var list) != 0) yield break;
        try
        {
            // WLAN_INTERFACE_INFO_LIST: dwNumberOfItems, dwIndex, then items of 532 bytes (guid 16, description [256 wchar] 512, state 4)
            var count = Marshal.ReadInt32(list, 0);
            for (var i = 0; i < count; i++)
            {
                var bytes = new byte[16];
                Marshal.Copy(list + 8 + i * 532, bytes, 0, 16);
                yield return new Guid(bytes);
            }
        }
        finally { WlanFreeMemory(list); }
    }

    // location

    public SuperDropLocationState LocationState
    {
        get
        {
            try
            {
                return DeviceAccessInformation.CreateFromDeviceClass(DeviceClass.Location).CurrentStatus switch
                {
                    DeviceAccessStatus.Allowed => SuperDropLocationState.Allowed,
                    DeviceAccessStatus.Unspecified => SuperDropLocationState.NotDetermined,
                    _ => SuperDropLocationState.Denied,
                };
            }
            catch (Exception) { return SuperDropLocationState.NotDetermined; }
        }
    }

    /// <summary>Raises Windows' Location question when it was never answered (only when the person pressed Continue).</summary>
    public async Task<SuperDropLocationState> RequestLocationAsync()
    {
        if (LocationState != SuperDropLocationState.NotDetermined) return LocationState;
        try { await Windows.Devices.Geolocation.Geolocator.RequestAccessAsync(); }
        catch (Exception) { }
        return LocationState;
    }

    /// <summary>
    /// The network this PC is on: the kind always (from the connection's authentication and cipher), the name only when Windows hands it over (it may need Location in some builds).
    /// Read only. The name is null when there is no Wi-Fi connection.
    /// </summary>
    public SuperDropCurrentWifi? Current()
    {
        if (WlanOpenHandle(ClientVersion, IntPtr.Zero, out _, out var client) != 0) return null;
        try
        {
            foreach (var guid in Interfaces(client))
                if (ReadCurrent(client, guid) is { Connected: true } c)
                    return new SuperDropCurrentWifi(string.IsNullOrEmpty(c.Ssid) ? null : c.Ssid, SuperDropWifiKinds.ClassifyDot11(c.Auth, c.Cipher));
            return null;
        }
        finally { WlanCloseHandle(client, IntPtr.Zero); }
    }

    // joining (never run by a test)

    /// <summary>The profile of §21.8: the user's own list, a pass phrase in the clear for the one call (<c>protected=false</c>); Windows keeps it, protected, in its own store afterwards.</summary>
    internal static string ProfileXml(string ssid, SuperDropWifiSecurity security, string? password)
    {
        var name = SecurityElement.Escape(ssid);
        var hex = Convert.ToHexString(Encoding.UTF8.GetBytes(ssid));
        var auth = security == SuperDropWifiSecurity.Open
            ? "<authEncryption><authentication>open</authentication><encryption>none</encryption><useOneX>false</useOneX></authEncryption>"
            : "<authEncryption><authentication>WPA2PSK</authentication><encryption>AES</encryption><useOneX>false</useOneX></authEncryption>" +
              $"<sharedKey><keyType>passPhrase</keyType><protected>false</protected><keyMaterial>{SecurityElement.Escape(password ?? "")}</keyMaterial></sharedKey>";
        return "<?xml version=\"1.0\"?><WLANProfile xmlns=\"http://www.microsoft.com/networking/WLAN/profile/v1\">" +
               $"<name>{name}</name><SSIDConfig><SSID><hex>{hex}</hex><name>{name}</name></SSID></SSIDConfig><connectionType>ESS</connectionType><connectionMode>manual</connectionMode>" +
               $"<MSM><security>{auth}</security></MSM></WLANProfile>";
    }

    /// <summary>
    /// Join <paramref name="ssid"/>: set the profile, connect, and wait up to 20 s for the connection. <b>Changes the real Wi-Fi.</b> Refused under <c>SE_E2E=1</c>
    /// (the stand-in is used there). The failures are told from what Windows shows afterwards; the exact reason codes are a hand check (unverified).
    /// </summary>
    public async Task<SuperDropWifiJoinFailure?> JoinAsync(string ssid, SuperDropWifiSecurity security, SuperDropWifiSecret password)
    {
        if (Environment.GetEnvironmentVariable("SE_E2E") == "1") throw new InvalidOperationException("The real Wi-Fi is never joined under SE_E2E.");
        return await Task.Run(() =>
        {
            if (WlanOpenHandle(ClientVersion, IntPtr.Zero, out _, out var client) != 0) return (SuperDropWifiJoinFailure?)SuperDropWifiJoinFailure.Failed;
            try
            {
                var guid = Interfaces(client).FirstOrDefault();
                if (guid == Guid.Empty) return SuperDropWifiJoinFailure.Failed;
                var xml = security == SuperDropWifiSecurity.Open ? ProfileXml(ssid, security, null) : password.WithText(p => ProfileXml(ssid, security, p));
                if (WlanSetProfile(client, ref guid, ProfileUser, xml, null, true, IntPtr.Zero, out _) != 0) return SuperDropWifiJoinFailure.Failed;
                xml = "";
                var parameters = new WlanConnectionParameters { ConnectionMode = 0, Profile = ssid, BssType = 3 };
                if (WlanConnect(client, ref guid, ref parameters, IntPtr.Zero) != 0) { WlanDeleteProfile(client, ref guid, ssid, IntPtr.Zero); return SuperDropWifiJoinFailure.Failed; }
                var until = DateTime.UtcNow.AddSeconds(20);
                while (DateTime.UtcNow < until)
                {
                    if (ReadCurrent(client, guid) is { Connected: true } c && c.Ssid == ssid) return null;
                    Thread.Sleep(500);
                }
                // not connected: the profile that did not work is not kept
                WlanDeleteProfile(client, ref guid, ssid, IntPtr.Zero);
                return security == SuperDropWifiSecurity.Personal ? SuperDropWifiJoinFailure.WrongPassword : SuperDropWifiJoinFailure.NotFound;
            }
            finally { WlanCloseHandle(client, IntPtr.Zero); }
        });
    }
}
