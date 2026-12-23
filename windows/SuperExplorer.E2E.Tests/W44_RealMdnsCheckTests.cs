using System.Diagnostics;
using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_44 · opt-in (<c>SE_REAL_MDNS=1</c>): the REAL Super Drop composition (system DNS-SD, real probes) for two throwaway identities in two processes of the app's own executable
/// (<c>--superdrop-real-check</c>), each named "Super Drop test", listening on loopback only, for about 9 seconds. Nothing connects to anything, no firewall rule is touched, no
/// window opens, and both processes have ended when it returns. Without the variable it does nothing (a real network is not a place a routine run goes to).
/// </summary>
public class W44_RealMdnsCheckTests
{
    private static Process Start(string userData, int seconds)
    {
        var start = new ProcessStartInfo(AppLocator.AppPath()) { UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true };
        start.ArgumentList.Add("--superdrop-real-check");
        start.ArgumentList.Add(userData);
        start.ArgumentList.Add(seconds.ToString());
        start.Environment["SE_REAL_MDNS"] = "1";
        return Process.Start(start)!;
    }

    [Fact]
    public async Task TwoRealServicesFindEachOtherOverTheSystemsDnsSd()
    {
        if (Environment.GetEnvironmentVariable("SE_REAL_MDNS") != "1") return;
        using var one = Fixture.Make(prefix: "se-userdata");
        using var two = Fixture.Make(prefix: "se-userdata");
        var first = Start(one.Path, 9);
        var second = Start(two.Path, 9);
        try
        {
            var exited = Task.WhenAll(first.WaitForExitAsync(), second.WaitForExitAsync());
            Assert.True(await Task.WhenAny(exited, Task.Delay(TimeSpan.FromSeconds(30))) == exited, "the checks must end by themselves");
            foreach (var (process, folder) in new[] { (first, one.Path), (second, two.Path) })
            {
                Assert.Equal(0, process.ExitCode);
                using var result = JsonDocument.Parse(File.ReadAllText(Path.Combine(folder, "real-check.json")));
                var r = result.RootElement;
                File.AppendAllText(Path.Combine(Path.GetTempPath(), "se-real-mdns-report.txt"), r.ToString() + "\n");
                Assert.True(r.GetProperty("Announcing").GetBoolean(), r.ToString());
                Assert.True(r.GetProperty("Browsing").GetBoolean(), r.ToString());
                Assert.Equal("SuperDropDnsSdTransport", r.GetProperty("TransportKind").GetString());
                Assert.True(r.GetProperty("ListenerLoopbackOnly").GetBoolean());
                // two processes of ONE PC: the system answers a same-host service mostly on its virtual interfaces (which are no road), so "found as a computer" (counted, not
                // required) happens in about one run of five; what is required is that the system's DNS-SD heard the other process's registration (itself plus the other = 2 services)
                Assert.Contains("distinctServices=2", r.GetProperty("Events").GetString());
                Assert.True(r.GetProperty("Seconds").GetDouble() <= 10.5);
            }
        }
        finally
        {
            foreach (var process in new[] { first, second }) if (!process.HasExited) process.Kill(); // only the two this test started
        }
    }
}
