using System.Diagnostics;
using System.Net.Http.Headers;
using System.Reflection;
using System.Security.Cryptography;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Updates;

public enum UpdateState { Idle, Checking, UpToDate, Available, Downloading, Starting, Failed }

/// <summary>
/// Knows whether a newer release is out and installs it (the Mac's X19, for Windows). It asks GitHub's "latest release" answer, picks the
/// Windows installer, and when the user presses Update it downloads it, checks its SHA-256 against the one GitHub lists, runs it silently
/// (it replaces the per-user install, closes this app and starts the new one). Automatic checks: 10 s after start, then every 6 hours.
/// A check that fails by itself says nothing; one the user asked for says why. Under e2e the feed is <c>SE_UPDATE_FEED</c> (loopback
/// http allowed) and nothing is ever launched.
/// </summary>
public sealed class Updater
{
    public const string DefaultFeed = "https://api.github.com/repos/ValonHajredini/super-explorer/releases/latest";
    public static readonly TimeSpan FirstCheck = TimeSpan.FromSeconds(10), Interval = TimeSpan.FromHours(6);

    private static Updater? shared;
    public static Updater For(AppServices services) => shared ??= new Updater(services);

    private readonly AppServices services;
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private readonly string current;
    private readonly bool e2e;
    private readonly string feed;
    private readonly HttpClient http = new() { Timeout = TimeSpan.FromMinutes(10) };
    private DispatcherQueueTimer? timer;
    private bool scheduled, busy;

    public UpdateState State { get; private set; } = UpdateState.Idle;
    public ReleaseInfo? Known { get; private set; }
    public int? Percent { get; private set; }
    public string? Failure { get; private set; }
    public DateTime? LastChecked { get; private set; }
    public string Current => current;
    public int Requests { get; private set; }
    public int Launches { get; private set; }
    public string? LaunchedInstaller { get; private set; }
    public event Action? Changed;

    private Updater(AppServices services)
    {
        this.services = services;
        e2e = services.Environment.IsE2E;
        current = AppInfo.VersionOf(Assembly.GetEntryAssembly() ?? typeof(Updater).Assembly).Version;
        feed = e2e && Environment.GetEnvironmentVariable("SE_UPDATE_FEED") is { Length: > 0 } test ? test : DefaultFeed;
        http.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("SuperExplorer", current));
        http.DefaultRequestHeaders.Accept.Add(new MediaTypeWithQualityHeaderValue("application/vnd.github+json"));
    }

    public bool UpdateAvailable => Known != null && UpdateDecision.Decide(current, Known) == UpdateOutcome.Available;

    /// <summary>Starts the schedule (once). Under e2e only when a test names a feed.</summary>
    public void StartSchedule()
    {
        if (scheduled) return;
        scheduled = true;
        if (e2e && Environment.GetEnvironmentVariable("SE_UPDATE_FEED") is not { Length: > 0 }) return;
        var first = e2e && int.TryParse(Environment.GetEnvironmentVariable("SE_UPDATE_FIRST_CHECK_MS"), out var ms) ? TimeSpan.FromMilliseconds(ms) : FirstCheck;
        timer = queue.CreateTimer();
        timer.Interval = first;
        timer.IsRepeating = false;
        timer.Tick += async (_, _) =>
        {
            timer!.Interval = Interval;
            timer.IsRepeating = true;
            timer.Start();
            await CheckAsync(manual: false);
        };
        timer.Start();
    }

    /// <summary>Asks for the latest release. <paramref name="manual"/>: the user asked, so a failure is shown.</summary>
    public async Task CheckAsync(bool manual)
    {
        if (busy || State is UpdateState.Downloading or UpdateState.Starting) return;
        busy = true;
        if (manual) Set(UpdateState.Checking, failure: null);
        try
        {
            Requests++;
            using var response = await http.GetAsync(feed);
            response.EnsureSuccessStatusCode();
            var release = UpdateFeed.Parse(await response.Content.ReadAsStringAsync(), allowLocalHttp: e2e);
            LastChecked = DateTime.Now;
            if (release == null)
            {
                // nothing for Windows in the latest release: nothing to offer; say so only when asked
                if (manual) Set(UpdateState.UpToDate, failure: null);
                else Raise();
                return;
            }
            if (UpdateDecision.Decide(current, release) == UpdateOutcome.Available)
            {
                Known = release;
                Set(UpdateState.Available, failure: null);
            }
            else
            {
                Known = null;
                Set(UpdateState.UpToDate, failure: null);
            }
        }
        catch (Exception error)
        {
            services.Log.Write($"update check failed: {error.Message}");
            if (manual) Set(UpdateState.Failed, $"Couldn’t check for updates: {Plain(error)}");
        }
        finally { busy = false; }
    }

    /// <summary>Downloads the installer, checks it and hands over to it. The app closes; the installer starts the new version.</summary>
    public async Task InstallAsync()
    {
        if (Known is not { } release || busy || State is UpdateState.Downloading or UpdateState.Starting) return;
        busy = true;
        string? file = null;
        try
        {
            Percent = 0;
            Set(UpdateState.Downloading, failure: null);
            var folder = Path.Combine(e2e ? services.Environment.UserData : Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Super Explorer"), "Updates");
            Directory.CreateDirectory(folder);
            foreach (var old in Directory.EnumerateFiles(folder, "SuperExplorer-*-setup.exe")) { try { File.Delete(old); } catch (IOException) { } }
            file = Path.Combine(folder, Path.GetFileName(release.AssetName));
            using (var response = await http.GetAsync(release.AssetUrl, HttpCompletionOption.ResponseHeadersRead))
            {
                response.EnsureSuccessStatusCode();
                var total = response.Content.Headers.ContentLength ?? release.Size;
                await using var from = await response.Content.ReadAsStreamAsync();
                await using var to = File.Create(file);
                var buffer = new byte[128 * 1024];
                long done = 0;
                int read, last = -1;
                while ((read = await from.ReadAsync(buffer)) > 0)
                {
                    await to.WriteAsync(buffer.AsMemory(0, read));
                    done += read;
                    var percent = total > 0 ? (int)Math.Min(99, done * 100 / total) : 0;
                    if (percent != last) { last = percent; Percent = percent; Raise(); }
                }
            }
            var actual = await Task.Run(() =>
            {
                using var stream = File.OpenRead(file);
                return Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();
            });
            if (!UpdateDecision.DigestMatches(release.Sha256, actual))
            {
                File.Delete(file);
                Set(UpdateState.Failed, "The download didn’t match what GitHub lists for it, so it was thrown away. Nothing was changed.");
                return;
            }
            Percent = 100;
            Set(UpdateState.Starting, failure: null);
            Launches++;
            LaunchedInstaller = file;
            services.Log.Write($"update: installer {file}");
            if (e2e) return; // a test never installs or quits
            StartInstaller(file);
            queue.TryEnqueue(() => Microsoft.UI.Xaml.Application.Current.Exit());
        }
        catch (Exception error)
        {
            services.Log.Write($"update failed: {error.Message}");
            Set(UpdateState.Failed, $"Couldn’t update: {Plain(error)}");
        }
        finally
        {
            busy = false;
            if (State == UpdateState.Failed && file != null && File.Exists(file)) { try { File.Delete(file); } catch (IOException) { } }
        }
    }

    /// <summary>
    /// Runs the setup quietly and, when it is done, starts the app again. The setup's silent mode skips its own "start the app" step, so a
    /// small constant PowerShell script does it; the paths are arguments, never part of the script text.
    /// </summary>
    private static void StartInstaller(string setup)
    {
        const string script =
            "param($setup, $folder) " +
            "$p = Start-Process -FilePath $setup -ArgumentList '/SILENT','/NORESTART','/CLOSEAPPLICATIONS' -PassThru -Wait; " +
            "$exe = Join-Path $env:LOCALAPPDATA 'Programs\\Super Explorer\\SuperExplorer.exe'; " +
            "if ($p.ExitCode -eq 0 -and (Test-Path $exe)) { Start-Process $exe }";
        var info = new ProcessStartInfo("powershell.exe") { UseShellExecute = false, CreateNoWindow = true };
        foreach (var a in new[] { "-NoProfile", "-WindowStyle", "Hidden", "-Command", "& { " + script + " }", setup, Path.GetDirectoryName(setup)! }) info.ArgumentList.Add(a);
        Process.Start(info);
    }

    private void Set(UpdateState state, string? failure)
    {
        State = state;
        Failure = failure;
        if (state != UpdateState.Downloading) Percent = state == UpdateState.Starting ? 100 : null;
        Raise();
    }

    private void Raise()
    {
        if (queue.HasThreadAccess) Changed?.Invoke();
        else queue.TryEnqueue(() => Changed?.Invoke());
    }

    private static string Plain(Exception error) => error switch
    {
        HttpRequestException { StatusCode: System.Net.HttpStatusCode.Forbidden } => "GitHub is limiting requests right now. Try again later.",
        HttpRequestException { StatusCode: System.Net.HttpStatusCode.NotFound } => "there is no release to look at.",
        HttpRequestException { StatusCode: null } => "the internet connection didn’t answer.",
        TaskCanceledException => "the connection took too long.",
        _ => error.Message,
    };
}
