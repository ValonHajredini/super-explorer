using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Text;

namespace SuperExplorer.Core.SuperDrop;

public enum SuperDropAddressKind { IPv4, IPv6, Name }

/// <summary>An address a person types to reach a computer the network did not show (§19.4).</summary>
public sealed record SuperDropTypedAddress(string Host, int Port, SuperDropAddressKind Kind)
{
    /// <summary>The one port a computer tries first (§19.3). An address typed without a port means this one.</summary>
    public const int DefaultPort = 45871;
    public const int MaxNameBytes = 253, MaxTextBytes = 300;

    /// <summary>The text shown and stored: the port only when it is not the default; an IPv6 address in brackets.</summary>
    public string Text
    {
        get
        {
            var shown = Kind == SuperDropAddressKind.IPv6 ? $"[{Host}]" : Host;
            return Port == DefaultPort ? shown : $"{shown}:{Port}";
        }
    }

    /// <summary>The same, always with the port (for a log line).</summary>
    public string FullText => (Kind == SuperDropAddressKind.IPv6 ? $"[{Host}]" : Host) + ":" + Port.ToString(CultureInfo.InvariantCulture);

    /// <summary>Reads what a person typed. Null = "That isn't an address."</summary>
    public static SuperDropTypedAddress? Parse(string? typed)
    {
        if (typed is null) return null;
        var text = typed.Trim();
        if (text.Length == 0 || Encoding.UTF8.GetByteCount(text) > MaxTextBytes) return null;
        if (text.Any(c => c < 0x21 || c >= 0x7F)) return null;
        if (text.StartsWith('['))
        {
            var close = text.IndexOf(']');
            if (close < 0) return null;
            var inside = text[1..close];
            var rest = text[(close + 1)..];
            if (!IsIPv6(inside)) return null;
            var port = DefaultPort;
            if (rest.Length > 0)
            {
                if (!rest.StartsWith(':') || ParsePort(rest[1..]) is not { } p) return null;
                port = p;
            }
            return new(inside, port, SuperDropAddressKind.IPv6);
        }
        // an IPv6 address must be in brackets: with two or more ':' and no bracket a trailing group could be a port
        var colons = text.Count(c => c == ':');
        if (colons > 1) return null;
        var host = text;
        var portNumber = DefaultPort;
        if (colons == 1)
        {
            var parts = text.Split(':', 2);
            if (ParsePort(parts[1]) is not { } p) return null;
            host = parts[0];
            portNumber = p;
        }
        if (host.Length == 0) return null;
        return Classify(host) is { } kind ? new(host, portNumber, kind) : null;
    }

    private static int? ParsePort(string text)
    {
        if (text.Length is 0 or > 5 || !text.All(c => c is >= '0' and <= '9')) return null;
        var value = int.Parse(text, CultureInfo.InvariantCulture);
        return value is >= 1 and <= 65535 ? value : null;
    }

    private static bool IsIPv6(string text)
    {
        var address = text;
        var percent = text.IndexOf('%');
        if (percent >= 0)
        {
            var zone = text[(percent + 1)..];
            if (zone.Length is 0 or > 32 || !zone.All(c => char.IsAsciiLetterOrDigit(c) || c is '.' or '_' or '-')) return false;
            address = text[..percent];
        }
        if (address.Length == 0 || !address.Contains(':') || address.Contains('%')) return false;
        return IPAddress.TryParse(address, out var ip) && ip.AddressFamily == AddressFamily.InterNetworkV6;
    }

    private static bool IsIPv4(string text)
    {
        var parts = text.Split('.');
        if (parts.Length != 4) return false;
        foreach (var part in parts)
        {
            if (part.Length is 0 or > 3 || !part.All(c => c is >= '0' and <= '9')) return false;
            if (part.Length > 1 && part[0] == '0') return false; // inet_pton refuses leading zeros
            if (int.Parse(part, CultureInfo.InvariantCulture) > 255) return false;
        }
        return true;
    }

    private static SuperDropAddressKind? Classify(string host)
    {
        if (host.All(c => c is >= '0' and <= '9' or '.')) return IsIPv4(host) ? SuperDropAddressKind.IPv4 : null; // a name never looks like one
        return IsHostName(host) ? SuperDropAddressKind.Name : null;
    }

    /// <summary>ASCII letters, digits, '-' and '.'; labels of 1…63 bytes that neither start nor end with '-'; at most 253 bytes; no leading or trailing dot.</summary>
    public static bool IsHostName(string host)
    {
        if (host.Length > MaxNameBytes) return false;
        foreach (var label in host.Split('.'))
        {
            if (label.Length is < 1 or > 63 || label.StartsWith('-') || label.EndsWith('-')) return false;
            if (!label.All(c => char.IsAsciiLetterOrDigit(c) || c == '-')) return false;
        }
        return true;
    }
}

/// <summary>The words for what can go wrong when an address is typed (§19.4).</summary>
public static class SuperDropConnectText
{
    public const string NotAnAddress = "That isn’t an address.";
    public const string AddedByAddress = "Added by address";
    public static string NothingAnswered(string address) => $"Nothing answered at {address}.";
    public static string NotSuperDrop(string address) => $"{address} answered, but it isn’t Super Drop.";
    public static string TlsFailed(string address) => $"The secure connection to {address} failed.";
    public static string NotTaken(string address) => $"The computer at {address} didn’t take the connection.";
    public static string Incompatible(string address) => $"The computer at {address} uses a version of Super Drop that this one can’t talk to.";
    public static string NotNeeded(string name) => $"{name} is already on the map.";
}

/// <summary>
/// Which of this computer's own addresses are shown as "Address:" in its block (§19.4). The host reads the adapters and hands them over (on Windows only
/// Ethernet and Wi-Fi adapters, never loopback or tunnels): only addresses another computer can use, ordered by adapter name, each once.
/// </summary>
public static class SuperDropLocalAddresses
{
    public static IReadOnlyList<string> Choose(IEnumerable<(string Name, string Address)> adapters, Func<string, bool>? isReachableAdapter = null)
    {
        var seen = new HashSet<string>();
        var result = new List<string>();
        foreach (var item in adapters.OrderBy(a => a.Name, StringComparer.Ordinal).ThenBy(a => a.Address, StringComparer.Ordinal))
        {
            if (isReachableAdapter is not null && !isReachableAdapter(item.Name)) continue;
            if (SuperDropTypedAddress.Parse(item.Address) is not { Kind: SuperDropAddressKind.IPv4 }) continue;
            var o = item.Address.Split('.').Select(int.Parse).ToArray();
            if (o[0] == 127 || o[0] == 0 || o[0] >= 224 || (o[0] == 169 && o[1] == 254)) continue;
            if (seen.Add(item.Address)) result.Add(item.Address);
        }
        return result;
    }

    /// <summary>The text of the "Address:" line: each address with <c>:port</c> only when the port is not the default, several joined by ", ".</summary>
    public static string? Text(IReadOnlyList<string> addresses, int port) =>
        addresses.Count == 0 ? null : string.Join(", ", addresses.Select(a => new SuperDropTypedAddress(a, port, SuperDropAddressKind.IPv4).Text));
}
