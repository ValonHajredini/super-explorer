using System.Text.Json;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Settings;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>
/// Super Drop (w_44, w_52, w_53): the other computers on a map. A sidebar row and Go ▸ Super Drop open it as the view of a <c>superdrop</c> pane;
/// the service behind it (<see cref="SuperDropService"/>) starts only once it was opened. See "Super Drop" in windows\README.md.
/// </summary>
public sealed class SuperDropFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.Views.Add(new ViewContribution(PaneViewModes.SuperDrop, 91, "Super Drop", pane => { try { return new SuperDropMapView(pane); } catch (Exception e) { pane.Window.Services.Log.Write("superdrop view failed: " + e); throw; } }) { HidesPreviewPane = true });

        // a launch brings Super Drop back by itself, but only for a person who opened it before
        app.Overlays.Add(new OverlayContribution("superdrop.host", 91, window =>
        {
            SuperDropService.For(window.Services).StartIfUsed();
            return null;
        }));

        app.SidebarSections.Add(new SidebarSectionContribution("superdrop", 12, "Nearby", window => Task.FromResult<IReadOnlyList<SidebarItem>>(
        [
            new SidebarItem("superdrop", "Super Drop")
            {
                Glyph = "\uE701", ToolTip = "See the computers around you and send them files",
                IsCurrent = window.Model.ActivePane.IsSuperDrop,
                // the sidebar selects the current row by itself, which "activates" it: it must then do nothing
                Activate = () => window.Model.ActivePane.IsSuperDrop ? Task.CompletedTask : SuperDropActions.OpenAsync(window),
            },
        ]))
        {
            Watch = (window, reload) =>
            {
                void Changed(PaneId _) => reload();
                window.Model.ActivePaneChanged += Changed;
                window.Model.PaneChanged += Changed;
                window.WhenClosed(() => { window.Model.ActivePaneChanged -= Changed; window.Model.PaneChanged -= Changed; });
            },
        });

        // ---- opening, the two forms
        app.Commands.Add(new Command("superdrop.open", 600, "Super Drop", c => { try { return SuperDropActions.OpenAsync(c.Window); } catch (Exception e) { c.Window.Services.Log.Write("superdrop open failed: " + e); throw; } })
        {
            Keys = KeyChord.Parse("ctrl+shift+r"),
            Menu = new MenuPlacement("Go", 30),
        });
        app.Commands.Add(PageCommand("superdrop.show-map", 601, "Show Super Drop as map", SuperDropPage.Map));
        app.Commands.Add(PageCommand("superdrop.show-list", 602, "Show Super Drop as list", SuperDropPage.List));

        // ---- arranging (§17)
        var order = 610;
        foreach (var (id, title, keys, dx, dy) in new (string, string, string, double, double)[]
        {
            ("superdrop.move-left", "Move computer left", "ctrl+shift+left", -1, 0), ("superdrop.move-right", "Move computer right", "ctrl+shift+right", 1, 0),
            ("superdrop.move-up", "Move computer up", "ctrl+shift+up", 0, -1), ("superdrop.move-down", "Move computer down", "ctrl+shift+down", 0, 1),
        })
        {
            var (x, y) = (dx, dy);
            app.Commands.Add(new Command(id, order++, title, c => { SuperDropActions.Move(Service(c), x, y); return Task.CompletedTask; })
            {
                Keys = KeyChord.Parse(keys), When = HasSelection,
                Menu = new MenuPlacement("View", 15, "Super Drop"), MenuHidden = NotOnMap,
            });
        }
        app.Commands.Add(new Command("superdrop.move-closer", 616, "Move computer closer", c => { SuperDropActions.MoveAlongRay(Service(c), true); return Task.CompletedTask; })
        { When = HasSelection, Menu = new MenuPlacement("View", 15, "Super Drop"), MenuHidden = NotOnMap });
        app.Commands.Add(new Command("superdrop.move-farther", 617, "Move computer farther", c => { SuperDropActions.MoveAlongRay(Service(c), false); return Task.CompletedTask; })
        { When = HasSelection, Menu = new MenuPlacement("View", 15, "Super Drop"), MenuHidden = NotOnMap });
        app.Commands.Add(new Command("superdrop.reset-arrangement", 618, "Reset Super Drop arrangement…", c => SuperDropActions.ResetAsync(c.Window))
        { When = c => c.Pane.IsSuperDrop, Menu = new MenuPlacement("View", 15, "Super Drop"), MenuHidden = NotOnMap });
        app.Commands.Add(new Command("superdrop.send-files", 619, "Send files…", c => Selected(c) is { } id ? SuperDropActions.SendAsync(c.Window, Service(c), id) : Task.CompletedTask)
        {
            When = c => c.Pane.IsSuperDrop && SuperDropSeams.SendFiles is not null && Selected(c) is { } id && Service(c).Peer(id) is { CanSend: true },
            Menu = new MenuPlacement("File", 46), MenuHidden = NotOnMap,
        });

        // ---- who can see this PC (§16)
        foreach (var mode in new[] { SuperDropVisibility.Everyone, SuperDropVisibility.Trusted, SuperDropVisibility.Nobody })
        {
            var chosen = mode;
            app.Commands.Add(new Command("superdrop.visibility." + mode.Token(), 620 + (int)mode, mode.ChoiceText(), c =>
            {
                Service(c).SetVisibility(chosen);
                return Task.CompletedTask;
            })
            {
                When = c => Service(c).Started, Checked = c => Service(c).Visibility == chosen,
                Menu = new MenuPlacement("File", 47, "Who can see this PC"), MenuHidden = c => !Service(c).IsInUse,
            });
        }

        // ---- the people on the map (the pairing is the trust lane's; these end a trust or a block)
        app.Commands.Add(new Command("superdrop.map.stop-trusting", 630, "Stop trusting", c => { Service(c).StopTrusting(Selected(c)!); return Task.CompletedTask; })
        { When = c => Selected(c) is { } id && Service(c).Peer(id) is { Trusted: true }, Menu = new MenuPlacement("File", 46), MenuHidden = NotOnMap });
        app.Commands.Add(new Command("superdrop.map.block", 631, "Block computer", c => { Service(c).Block(Selected(c)!); return Task.CompletedTask; })
        { When = c => Selected(c) is { } id && Service(c).Peer(id) is { Blocked: false }, Menu = new MenuPlacement("File", 46), MenuHidden = NotOnMap });
        app.Commands.Add(new Command("superdrop.map.unblock", 632, "Unblock computer", c => { Service(c).Unblock(Selected(c)!); return Task.CompletedTask; })
        { When = c => Selected(c) is { } id && Service(c).Peer(id) is { Blocked: true }, Menu = new MenuPlacement("File", 46), MenuHidden = NotOnMap });

        app.Commands.Add(new Command("superdrop.settings", 640, "Super Drop settings…", c =>
        {
            SettingsWindowHost.Show(c.Window.Services, c.Window.Registry, "superdrop");
            return Task.CompletedTask;
        }));

        SuperDropSettingsSections.Register(app);
        app.TestStates.Add(new TestStateContribution("superdrop", 91, Describe));
        RegisterTestCommands(app);
    }

    private static SuperDropService Service(CommandContext c) => SuperDropService.For(c.Window.Services);
    private static SuperDropId? Selected(CommandContext c) => Service(c).Selected;
    private static bool HasSelection(CommandContext c) => c.Pane.IsSuperDrop && Service(c).Selected is { } id && Service(c).Peer(id) is not null;
    private static bool NotOnMap(CommandContext c) => !c.Pane.IsSuperDrop;

    private static Command PageCommand(string id, int order, string title, SuperDropPage page) =>
        new(id, order, title, c => { Service(c).SetPage(page); return Task.CompletedTask; })
        {
            When = c => c.Pane.IsSuperDrop, Checked = c => Service(c).Settings.Page == page,
            Menu = new MenuPlacement("View", 14), MenuHidden = NotOnMap,
        };

    // ---- the test state (what a test reads instead of guessing from pixels)

    private static object Describe(WindowContext window)
    {
        var service = SuperDropService.For(window.Services);
        var map = SuperDropMapView.For(window);
        var resolution = service.IsInUse ? service.ReceiveResolution : null;
        var trust = service.IsInUse ? service.Trust.Book() : null;
        var state = new
        {
            used = service.IsInUse, started = service.Started, listening = service.Listening, advertising = service.Announcing, browsing = service.Browsing,
            transport = service.TransportName, port = service.Port, problem = service.Problem ?? service.TransportProblem, keyStore = service.KeyStoreName,
            identityCreated = service.IdentityCreated, identityNeedsRepair = service.IdentityNeedsRepair, changes = service.Changes, reannounces = service.Reannounces,
            page = service.Settings.Page.ToString().ToLowerInvariant(), selected = service.Selected?.Text, settled = service.Settled,
            me = service.MyId is { } id ? new
            {
                id = id.Text, shortId = id.Short, name = service.MyName, os = "win", state = SuperDropMapText.VisibilityText(service.VisibilityState),
                address = service.MyAddressText, colour = service.Profile.Colour, profileName = service.Profile.Name,
            } : null,
            visibility = new
            {
                mode = service.Visibility.Token(), isNew = service.VisibilityState.IsNew, pending = service.VisibilityState.IsPending,
                hiddenByPublic = service.VisibilityState.HiddenByPublicNetwork, question = service.VisibilityQuestion, hiddenByMode = service.HiddenByMode,
                networks = service.NetworksText, reads = service.NetworkReads,
            },
            firewall = new { waiting = service.WaitingForFirewallSentence, listened = service.Settings.Listened, sentence = SuperDropMapText.FirewallSentence, read = service.Firewall is not null, enabled = service.Firewall?.Enabled, blocked = service.Firewall?.Blocked, allowed = service.Firewall?.Allowed },
            networkMoves = service.NetworkMoves, wakes = service.Wakes,
            peers = service.Peers.Select(p => new
            {
                id = p.Id.Text, shortId = p.Id.Short, name = p.Name, os = p.Hello.OS.Token, slot = p.Slot,
                placement = p.Placement is { } place ? new { angle = place.Angle, distance = place.Distance } : null,
                road = p.Road?.ToString().ToLowerInvariant(), roadWord = p.Road is { } road ? SuperDropRoads.Word(road) : null,
                trusted = p.Trusted, blocked = p.Blocked, lookalike = p.LookalikeOf, offline = p.Offline, lastSeen = p.LastSeenText,
                incompatible = p.Incompatible?.Subtitle, anotherNetwork = p.AnotherNetwork, reachedThrough = p.ReachedThrough ?? "", subtitle = p.Subtitle, label = p.Label, canSend = p.CanSend,
                whyNot = p.WhyNot, visibility = p.Hello.Visibility.ToString().ToLowerInvariant(), colour = p.Hello.Colour,
                endpoints = service.EndpointsOf(p.Id).Count, at = map?.Describe(p.Id),
            }).ToList(),
            arrange = new { handPlaced = service.HasHandPlaced, resets = service.Resets, shrink = map is null ? 0 : SuperDropMapView.Fin(map.Shrink), centre = map?.Centre is { } c ? new { x = SuperDropMapView.Fin(c.Cx), y = SuperDropMapView.Fin(c.Cy) } : null },
            map = map?.Describe(),
            receiveFolder = resolution is null ? null : new
            {
                folder = resolution.Folder, isChosen = resolution.IsChosen, unusable = resolution.UnusablePath, notice = service.ReceiveNotice,
                choice = service.ReceiveStore.Choice().Path,
            },
            trust = trust is null ? null : new
            {
                trusted = trust.Trusted.Select(e => new { id = e.Id.Text, name = e.Name, acceptWithoutAsking = e.AcceptWithoutAsking }).ToList(),
                blocked = trust.Blocked.Select(e => new { id = e.Id.Text, name = e.Name }).ToList(),
            },
        };
        var merged = new Dictionary<string, object?>();
        foreach (var property in JsonSerializer.SerializeToElement(state).EnumerateObject()) merged[property.Name] = property.Value;
        foreach (var extra in SuperDropSeams.StateExtras.Items)
            foreach (var (name, value) in extra.Provide(window)) merged[name] = value;
        return merged;
    }


    // ---- what a test cannot do without the real network, the real clock or the real mouse

    private static void RegisterTestCommands(AppRegistry app)
    {
        // the networks changed (a test rewrites <user data>\superdrop\e2e-network-id): read them now instead of at the next look
        app.TestCommands.Add(new TestCommandContribution("superdrop.e2e-network-refresh", 91, (window, _) =>
        {
            SuperDropService.For(window.Services).RefreshNetworks();
            return Task.FromResult<object?>("done");
        }));
        // the clock moved on: "Last seen 2 hours ago"
        app.TestCommands.Add(new TestCommandContribution("superdrop.e2e-clock", 92, (window, request) =>
        {
            var service = SuperDropService.For(window.Services);
            var offset = TimeSpan.FromSeconds(request.TryGetProperty("seconds", out var s) ? s.GetDouble() : 0);
            service.Clock = () => DateTimeOffset.UtcNow + offset;
            service.RefreshViews();
            return Task.FromResult<object?>("done");
        }));
        // the PC woke from sleep
        app.TestCommands.Add(new TestCommandContribution("superdrop.e2e-wake", 94, (window, _) =>
        {
            SuperDropService.For(window.Services).PretendWake();
            return Task.FromResult<object?>("done");
        }));
        // the first look at the network is over
        app.TestCommands.Add(new TestCommandContribution("superdrop.e2e-open", 93, async (window, _) =>
        {
            await SuperDropActions.OpenAsync(window);
            return "done";
        }));
    }
}
