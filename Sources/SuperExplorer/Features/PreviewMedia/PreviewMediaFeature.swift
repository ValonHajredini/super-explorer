import AppKit
import SuperExplorerCore

/// Video and audio in the preview pane (P6): an `AVPlayerView` with inline controls, a poster frame, and for audio a card with the
/// cover, title, artist and album. Plugs into `previewRenderers` / `previewInfoRows` like the image renderer; see the
/// "Video and audio (P6)" part of CLAUDE.md.
final class PreviewMediaFeature: Feature {
    override class func register(in app: AppRegistry) {
        // The renderer. A video / audio type scores 18: under the image renderer (20; a type that is both is the picture), over text (15).
        app.previewRenderers.add(
            PreviewRendererContribution(
                id: "preview.media", order: 40,
                match: { entry in
                    !entry.isDirectoryOnDisk && PreviewMediaKinds.kind(contentType: entry.contentTypeIdentifier, ext: entry.ext, size: entry.size) != nil ? 18 : 0
                },
                make: { entry in MediaPreviewViewController(entry: entry) }))

        // The rows under the title. Each one appears when the file has been read and has that fact; they sit between Modified and Where.
        func facts(_ entry: FileEntry) -> MediaFacts? {
            guard PreviewMediaKinds.kind(contentType: entry.contentTypeIdentifier, ext: entry.ext, size: entry.size) != nil else { return nil }
            return MediaFactsStore.shared.result(for: entry)?.facts
        }
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.duration", order: 22, label: String(localized: "Duration")) { entry in
                facts(entry)?.duration.map { .text(PreviewMediaFormat.duration($0)) }
            })
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.dimensions", order: 24, label: String(localized: "Dimensions")) { entry in
                guard let facts = facts(entry), facts.hasVideo, let width = facts.width, let height = facts.height else { return nil }
                return .text(PreviewMediaFormat.dimensions(width: width, height: height))
            })
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.framerate", order: 26, label: String(localized: "Frame Rate")) { entry in
                guard let facts = facts(entry), facts.hasVideo, let rate = facts.frameRate else { return nil }
                return .text(PreviewMediaFormat.frameRate(rate))
            })
        app.previewInfoRows.add(
            PreviewInfoRowContribution(id: "preview.row.codecs", order: 28, label: String(localized: "Codecs")) { entry in
                facts(entry).flatMap { PreviewMediaFormat.codecs($0.codecs) }.map { .text($0) }
            })

        // View ▸ Play / Pause (⌘↩) — the pane's player without a mouse. Space is Quick Look's while the keyboard is in the file list,
        // exactly as in Finder; the player's own Space (it has the keyboard once clicked) needs no command.
        func controller(_ ctx: CommandContext) -> MediaPreviewViewController? {
            guard let pane = PreviewPanes.pane(for: ctx.window), pane.isShowing else { return nil }
            return pane.state.renderer as? MediaPreviewViewController
        }
        app.commands.add(
            Command(
                id: "preview.media.play-pause", order: 50, title: String(localized: "Play"), keys: KeyChord("cmd+return"), menu: .view(20, order: 5),
                symbol: "play.fill",
                when: { controller($0)?.canTogglePlayback == true },
                menuTitle: { ctx in controller(ctx)?.isPlaying == true ? String(localized: "Pause") : String(localized: "Play") },
                run: { controller($0)?.togglePlayback() }))

        // View ▸ Sound on Hover: opt-in (Hap's E4.5). A video in the pane is silent until the pointer is over it.
        app.commands.add(
            Command(
                id: "preview.media.sound-on-hover", order: 51, title: String(localized: "Sound on Hover"), menu: .view(20, order: 6),
                checked: { _ in MediaPreferences.shared.soundOnHover },
                run: { _ in MediaPreferences.shared.setSoundOnHover(!MediaPreferences.shared.soundOnHover) }))

        app.testState.add(
            TestStateContribution(id: "preview-media") {
                [
                    "soundOnHover": MediaPreferences.shared.soundOnHover,
                    "silenced": MediaPlayback.silenced,
                    "live": MediaPlayback.live.count,
                    "playing": MediaPlayback.playingCount,
                    "probing": MediaFactsStore.shared.loading,
                    "probe": {
                        let stats = MediaProbe.stats
                        return [
                            "requests": stats.requests, "probed": stats.probed, "cancelled": stats.cancelled, "inFlight": stats.inFlight,
                            "peakInFlight": stats.peakInFlight,
                        ]
                    }(),
                    "players": MediaPlayback.live.map { c in
                        [
                            "playing": c.isPlaying, "windowVisible": c.view.window?.isVisible ?? false,
                            "occlusionVisible": c.view.window?.occlusionState.contains(.visible) ?? false,
                            "selectedTab": c.view.window?.tabGroup?.selectedWindow === c.view.window,
                            "tabs": c.view.window?.tabGroup?.windows.count ?? 0, "hidden": c.view.isHiddenOrHasHiddenAncestor,
                            "title": c.entry.name,
                        ] as [String: Any]
                    },
                    "residentMB": ProcessMemory.footprintMB,
                ] as [String: Any]
            })

        if AppServices.shared.environment.isE2E { registerTestSeams(in: app) }
    }

    /// Only under `SE_E2E=1`: a synthetic mouse move never reaches a tracking area, and an e2e app is never really hidden or
    /// closed by a user. These do what the user's pointer / the app's Hide / the window's close box would.
    private static func registerTestSeams(in app: AppRegistry) {
        func controller(_ ctx: CommandContext) -> MediaPreviewViewController? {
            PreviewPanes.pane(for: ctx.window)?.state.renderer as? MediaPreviewViewController
        }
        app.commands.add(
            Command(id: "preview.media.test.hover-in", order: 920, title: "The pointer enters the player", run: { controller($0)?.simulateHover(true) }))
        app.commands.add(
            Command(id: "preview.media.test.hover-out", order: 921, title: "The pointer leaves the player", run: { controller($0)?.simulateHover(false) }))
        // Hide (⌘H): the notification every player listens to — an accessory app that was never active does not post it by itself
        app.commands.add(
            Command(
                id: "preview.media.test.app-hide", order: 922, title: "The app hides",
                run: { _ in NotificationCenter.default.post(name: NSApplication.willHideNotification, object: NSApp) }))
    }
}
