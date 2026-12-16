using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Windowing;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage;
using Windows.Storage.Streams;

namespace SuperExplorer.App.Features.PreviewMedia;

/// <summary>
/// A video or a sound in the pane (w_36). Video: the poster frame (a tenth of the way in) under the player's own transport controls;
/// audio: a card with the cover art and the tags above a compact player. Nothing autoplays and a new file always starts paused at
/// 0:00; playback ends the moment its audience goes — another selection or a hidden pane (the pane lets go of this renderer), another
/// tab, a minimised window (a short watch while it plays) — and only one player sounds at a time. Under test mode the player is
/// muted with volume 0, whatever anything else asks. The file is probed off the UI thread (<see cref="MediaLoading"/>).
/// </summary>
internal sealed class MediaRenderer : IPreviewRenderer
{
    private readonly WindowContext window;
    private readonly Grid root = new();
    private readonly Grid stage = new();
    private readonly MediaPlayerElement playerElement = new();
    private readonly StackPanel card = new();
    private readonly Image cover = new();
    private readonly TextBlock coverPlaceholder = new(), titleText = new(), artistText = new(), albumText = new(), message = new();
    private readonly bool silenced;
    private FileEntry entry;
    private CancellationTokenSource loading = new();
    private MediaPlayer? player;
    private MediaSource? source;
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? watch;
    private MediaFacts? facts;
    private PreviewMediaKind kind;
    private string phase = "loading";
    private string? messageText;
    private bool hasPoster, hasCover, disposed, ended;
    private int starts, stopsByWatch;
    private string? lastStop;

    public MediaRenderer(WindowContext window, FileEntry entry)
    {
        this.window = window;
        this.entry = entry;
        kind = PreviewMediaKinds.Kind(entry.Extension, entry.Size) ?? PreviewMediaKind.Video;
        silenced = PreviewMediaRules.IsSilent(window.Services.Environment.IsE2E);
        MediaLoading.RendererMade();
        MediaPlayback.Register(this);

        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        AutomationProperties.SetAutomationId(root, "preview.media");

        // the stage: the video's player, or the audio card with its compact player under it
        playerElement.AreTransportControlsEnabled = true;
        playerElement.AutoPlay = false;
        playerElement.Stretch = Stretch.Uniform;
        playerElement.HorizontalAlignment = HorizontalAlignment.Stretch;
        playerElement.VerticalAlignment = VerticalAlignment.Stretch;
        AutomationProperties.SetAutomationId(playerElement, "preview.media.player");
        AutomationProperties.SetName(playerElement, "Media player for " + entry.Name);

        cover.Width = cover.Height = 128;
        cover.Stretch = Stretch.UniformToFill;
        cover.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(cover, "preview.media.cover");
        AutomationProperties.SetName(cover, "Cover art");
        coverPlaceholder.Text = "\uE8D6"; // MusicNote-ish glyph from Segoe Fluent Icons
        coverPlaceholder.FontFamily = new FontFamily("Segoe Fluent Icons");
        coverPlaceholder.FontSize = 56;
        coverPlaceholder.Opacity = 0.5;
        coverPlaceholder.HorizontalAlignment = HorizontalAlignment.Center;
        coverPlaceholder.Margin = new Thickness(0, 24, 0, 24);
        AutomationProperties.SetAccessibilityView(coverPlaceholder, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);

        foreach (var (text, id, size, weight) in new[]
        {
            (titleText, "preview.media.title", 15.0, Microsoft.UI.Text.FontWeights.SemiBold),
            (artistText, "preview.media.artist", 13.0, Microsoft.UI.Text.FontWeights.Normal),
            (albumText, "preview.media.album", 12.0, Microsoft.UI.Text.FontWeights.Normal),
        })
        {
            text.FontSize = size;
            text.FontWeight = weight;
            text.TextAlignment = TextAlignment.Center;
            text.TextWrapping = TextWrapping.Wrap;
            text.TextTrimming = TextTrimming.CharacterEllipsis;
            text.MaxLines = 2;
            text.Visibility = Visibility.Collapsed;
            AutomationProperties.SetAutomationId(text, id);
        }
        artistText.Opacity = albumText.Opacity = 0.7;
        card.Spacing = 4;
        card.HorizontalAlignment = HorizontalAlignment.Center;
        card.VerticalAlignment = VerticalAlignment.Center;
        card.Margin = new Thickness(8);
        card.Visibility = Visibility.Collapsed;
        card.Children.Add(cover);
        card.Children.Add(coverPlaceholder);
        card.Children.Add(titleText);
        card.Children.Add(artistText);
        card.Children.Add(albumText);

        playerElement.Visibility = Visibility.Collapsed;
        stage.Children.Add(playerElement);
        stage.Children.Add(card);
        root.Children.Add(stage);

        message.TextWrapping = TextWrapping.Wrap;
        message.TextAlignment = TextAlignment.Center;
        message.HorizontalAlignment = HorizontalAlignment.Center;
        message.VerticalAlignment = VerticalAlignment.Center;
        message.Margin = new Thickness(16);
        message.Opacity = 0.7;
        message.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(message, "preview.message");
        root.Children.Add(message);

        Load();
    }

    public FrameworkElement Element => root;
    public FileEntry Entry => entry;

    // MARK: loading

    private void Load()
    {
        loading.Cancel();
        loading = new CancellationTokenSource();
        var token = loading.Token;
        var asked = entry;
        phase = "loading";
        _ = RunAsync();

        async Task RunAsync()
        {
            try
            {
                var probed = await MediaLoading.ProbeAsync(asked, token);
                if (token.IsCancellationRequested || disposed) return;
                await Show(probed, token);
            }
            catch (OperationCanceledException) { }
            catch (Exception) when (token.IsCancellationRequested || disposed) { }
            catch (Exception) { Fail(PreviewMediaRules.Message(MediaOutcome.Unplayable, kind)!); }
        }
    }

    private async Task Show(MediaProbed probed, CancellationToken token)
    {
        facts = probed.Facts;
        PreviewHub.InvalidateRows();
        if (facts.Outcome != MediaOutcome.Playable)
        {
            Fail(PreviewMediaRules.Message(facts.Outcome, kind)!);
            return;
        }
        kind = facts.HasVideo ? PreviewMediaKind.Video : PreviewMediaKind.Audio;

        // the player first: a file Windows cannot open is a sentence, not a blank
        StorageFile file;
        try { file = await StorageFile.GetFileFromPathAsync(entry.Path); }
        catch (Exception) { Fail(PreviewMediaRules.Message(MediaOutcome.Unplayable, kind)!); return; }
        if (token.IsCancellationRequested || disposed) return;
        ReleasePlayer();
        source = MediaSource.CreateFromStorageFile(file);
        player = new MediaPlayer { AutoPlay = false, RealTimePlayback = false, Source = source };
        EnforceSilence();
        player.VolumeChanged += (_, _) => RunOnUi(EnforceSilence);
        player.IsMutedChanged += (_, _) => RunOnUi(EnforceSilence);
        player.PlaybackSession.PlaybackStateChanged += (s, _) => RunOnUi(() => OnState(s.PlaybackState));
        player.MediaEnded += (_, _) => RunOnUi(() => { ended = true; Stopped("ended"); });
        player.MediaFailed += (_, _) => RunOnUi(() =>
        {
            if (!disposed) Fail(PreviewMediaRules.Message(MediaOutcome.Unplayable, kind)!);
        });

        message.Visibility = Visibility.Collapsed;
        messageText = null;
        if (kind == PreviewMediaKind.Video)
        {
            card.Visibility = Visibility.Collapsed;
            playerElement.Visibility = Visibility.Visible;
            if (probed.Poster is { Length: > 0 } poster) playerElement.PosterSource = await Picture(poster);
            hasPoster = playerElement.PosterSource != null;
        }
        else
        {
            // audio: the card, with the player's own compact bar under it
            playerElement.Visibility = Visibility.Visible;
            playerElement.VerticalAlignment = VerticalAlignment.Bottom;
            playerElement.Height = 64;
            if (playerElement.TransportControls is MediaTransportControls controls) controls.IsCompact = true;
            titleText.Text = facts.Title ?? "";
            titleText.Visibility = facts.Title != null ? Visibility.Visible : Visibility.Collapsed;
            artistText.Text = facts.Artist ?? "";
            artistText.Visibility = facts.Artist != null ? Visibility.Visible : Visibility.Collapsed;
            albumText.Text = facts.Album ?? "";
            albumText.Visibility = facts.Album != null ? Visibility.Visible : Visibility.Collapsed;
            if (probed.Cover is { Length: > 0 } art && await Picture(art) is { } image)
            {
                cover.Source = image;
                cover.Visibility = Visibility.Visible;
                coverPlaceholder.Visibility = Visibility.Collapsed;
                hasCover = true;
            }
            card.Visibility = Visibility.Visible;
        }
        if (token.IsCancellationRequested || disposed) return;
        playerElement.SetMediaPlayer(player);
        EnforceSilence();
        phase = "ready";
    }

    private static async Task<BitmapImage?> Picture(byte[] bytes)
    {
        try
        {
            using var memory = new InMemoryRandomAccessStream();
            using (var writer = new DataWriter(memory.GetOutputStreamAt(0)))
            {
                writer.WriteBytes(bytes);
                await writer.StoreAsync();
                writer.DetachStream();
            }
            memory.Seek(0);
            var image = new BitmapImage();
            await image.SetSourceAsync(memory);
            return image;
        }
        catch (Exception) { return null; }
    }

    private void Fail(string sentence)
    {
        phase = "failed";
        messageText = sentence;
        ReleasePlayer();
        playerElement.Visibility = Visibility.Collapsed;
        card.Visibility = Visibility.Collapsed;
        message.Text = sentence;
        message.Visibility = Visibility.Visible;
    }

    // MARK: playing

    public bool CanPlay => phase == "ready" && player != null;
    public bool IsPlaying => player?.PlaybackSession.PlaybackState == MediaPlaybackState.Playing;

    public void TogglePlay()
    {
        if (!CanPlay || player == null) return;
        if (IsPlaying) Pause("user");
        else
        {
            EnforceSilence();
            MediaPlayback.WillPlay(this);
            if (ended) { player.PlaybackSession.Position = TimeSpan.Zero; ended = false; }
            player.Play();
        }
    }

    /// <summary>Pauses; <paramref name="why"/> is kept for the test state ("selection", "tab", "minimised", "other player"…).</summary>
    public void Pause(string why)
    {
        if (player == null) return;
        var was = IsPlaying;
        try { player.Pause(); } catch (Exception) { }
        if (was) lastStop = why;
    }

    private void OnState(MediaPlaybackState state)
    {
        if (disposed) return;
        if (state == MediaPlaybackState.Playing)
        {
            starts++;
            MediaPlayback.WillPlay(this); // a player started by its own button also silences the others
            StartWatch();
        }
        else
        {
            StopWatch();
        }
    }

    private void Stopped(string why) { lastStop = why; StopWatch(); }

    private void EnforceSilence()
    {
        if (player == null || !silenced) return;
        if (!player.IsMuted) player.IsMuted = true;
        if (player.Volume != 0) player.Volume = 0;
    }

    private void StartWatch()
    {
        if (watch != null) { watch.Start(); return; }
        watch = root.DispatcherQueue.CreateTimer();
        watch.Interval = TimeSpan.FromMilliseconds(250);
        watch.IsRepeating = true;
        watch.Tick += (_, _) =>
        {
            if (disposed || !IsPlaying) { watch?.Stop(); return; }
            if (AudienceGone() is { } why)
            {
                stopsByWatch++;
                Pause(why);
            }
        };
        watch.Start();
    }

    private void StopWatch() => watch?.Stop();

    /// <summary>Why nobody can see the player any more (null = somebody can): its tab is not the showing one, or the window is minimised.</summary>
    private string? AudienceGone()
    {
        if (!root.IsLoaded) return "away";
        for (DependencyObject? d = root; d != null; d = VisualTreeHelper.GetParent(d))
            if (d is UIElement { Visibility: not Visibility.Visible }) return "tab";
        if (window.Host is { } host)
        {
            if (host.AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } || !host.AppWindow.IsVisible) return "minimised";
        }
        return null;
    }

    /// <summary>Called by the window's code (a minimise, a tab switch) so the stop does not wait for the watch.</summary>
    public void AudienceChanged()
    {
        if (!disposed && IsPlaying && AudienceGone() is { } why) { stopsByWatch++; Pause(why); }
    }

    private void RunOnUi(Action action)
    {
        if (disposed) return;
        if (root.DispatcherQueue.HasThreadAccess) action();
        else root.DispatcherQueue.TryEnqueue(() => { if (!disposed) action(); });
    }

    // MARK: lifetime

    public bool Update(FileEntry changed)
    {
        // rewritten while shown: probe again and start over paused (a stale position into a different file means nothing)
        entry = changed;
        Pause("changed");
        hasPoster = hasCover = ended = false;
        cover.Source = null;
        playerElement.PosterSource = null;
        Load();
        return true;
    }

    private void ReleasePlayer()
    {
        StopWatch();
        var old = player;
        var oldSource = source;
        player = null;
        source = null;
        if (old == null) return;
        try { old.Pause(); } catch (Exception) { }
        try { playerElement.SetMediaPlayer(null); } catch (Exception) { }
        try { old.Source = null; } catch (Exception) { }
        old.Dispose();
        oldSource?.Dispose();
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        loading.Cancel();
        MediaPlayback.Unregister(this);
        MediaLoading.RendererLet();
        watch?.Stop();
        ReleasePlayer();
    }

    public object? TestState => new
    {
        phase,
        presentation = messageText != null ? "message" : kind == PreviewMediaKind.Video ? "video" : "audio",
        playing = !disposed && IsPlaying,
        state = player?.PlaybackSession.PlaybackState.ToString().ToLowerInvariant(),
        position = player == null ? 0 : Math.Round(player.PlaybackSession.Position.TotalSeconds, 2),
        starts, ended, lastStop, stopsByWatch,
        muted = player?.IsMuted, volume = player == null ? (double?)null : Math.Round(player.Volume, 2), silenced,
        autoPlay = player?.AutoPlay,
        posterVisible = hasPoster, hasCover,
        message = messageText,
        title = facts?.Title, artist = facts?.Artist, album = facts?.Album,
        duration = facts?.Duration, durationText = facts?.Duration is { } d ? PreviewMediaFormat.Duration(d) : null,
        dimensions = facts is { Width: { } w, Height: { } h } ? PreviewMediaFormat.Dimensions(w, h) : null,
        frameRate = facts?.FrameRate is { } f ? PreviewMediaFormat.FrameRate(f) : null,
        codecs = facts == null ? null : PreviewMediaFormat.Codecs(facts.Codecs),
        playerSize = new { width = Math.Round(playerElement.ActualWidth, 1), height = Math.Round(playerElement.ActualHeight, 1) },
        paneWidth = Math.Round(root.ActualWidth, 1),
        outcome = facts?.Outcome.ToString().ToLowerInvariant(),
    };
}

/// <summary>The live players of the app: one sounds at a time, and a test can ask how many are playing.</summary>
internal static class MediaPlayback
{
    private static readonly List<WeakReference<MediaRenderer>> Renderers = [];

    public static void Register(MediaRenderer renderer) => Renderers.Add(new WeakReference<MediaRenderer>(renderer));

    public static void Unregister(MediaRenderer renderer) =>
        Renderers.RemoveAll(r => !r.TryGetTarget(out var target) || ReferenceEquals(target, renderer));

    public static IEnumerable<MediaRenderer> Live => Renderers.Select(r => r.TryGetTarget(out var t) ? t : null).Where(t => t != null)!;

    /// <summary>A player is about to sound: every other one stops.</summary>
    public static void WillPlay(MediaRenderer starting)
    {
        foreach (var other in Live.ToList())
            if (!ReferenceEquals(other, starting) && other.IsPlaying) other.Pause("other player");
    }

    public static int PlayingCount => Live.Count(r => r.IsPlaying);
}
