import AVFoundation
import AppKit
import SuperExplorerCore
import UniformTypeIdentifiers

/// What the viewer does with the item on show, beyond looking at it (X18): turn it, trash it, share it, hand it to another app, copy it,
/// print it, set it as the desktop picture, find it in its folder. Each is a command (menu line, shortcut, toolbar button) answered by the
/// window (`CommandHandlingWindow`); under e2e nothing leaves the process (no picker, no print panel, no other app, no wallpaper) and the
/// request is recorded for the test state instead.
extension ImageViewerWindowController {
    // MARK: what applies to the item on show

    var currentURL: URL? { sequence?.current }

    /// A picture the canvas drew (not a video, not one only Quick Look can draw, not a message).
    var showsDrawnPicture: Bool { currentKind == .picture && content.presentation == .image && canvas.canRotate }

    var isVideo: Bool { currentKind == .video }

    // MARK: Rotate Left / Right

    /// Turn the picture a quarter turn clockwise (`quarterTurns` 1) or counter-clockwise (−1). It turns on the screen at once; the file
    /// gets the new orientation tag without re-encoding when its format can hold one (JPEG, HEIC, TIFF, PNG), one turn after another,
    /// each one step of the undo history. A format that cannot (GIF, WebP, AVIF, RAW, SVG…) stays turned on the screen only and says so.
    func rotate(quarterTurns: Int) {
        guard showsDrawnPicture, let url = currentURL else { return }
        canvas.setScreenTurns(canvas.screenTurns + quarterTurns)
        pendingStoredTurns[url, default: 0] += 1
        let previous = turnChain
        turnChain = Task { [weak self] in
            await previous?.value
            let result = await Task.detached { ImageOrientationFile.turn(url, quarterTurns: quarterTurns) }.value
            self?.turnFinished(url, quarterTurns, result)
        }
    }

    private func turnFinished(_ url: URL, _ quarterTurns: Int, _ result: PictureTurnResult) {
        pendingStoredTurns[url, default: 1] -= 1
        let settled = (pendingStoredTurns[url] ?? 0) <= 0
        if settled { pendingStoredTurns[url] = nil }
        let isShown = !isClosed && sequence?.current == url
        switch result {
        case .turned(let before, let after):
            turnsWritten += 1
            ViewerRotateUndo.record(ViewerRotateStep(url: url, before: before, after: after, quarterTurns: quarterTurns))
            if isShown, settled { reloadAfterWrite(of: url) }
            loader.forget(url)
        case .screenOnly(let type):
            // only on the screen: it stays so while this picture is in the viewer
            let kind = type.flatMap { UTType($0)?.localizedDescription } ?? String(localized: "picture")
            screenOnlyTurns[url] = (((screenOnlyTurns[url] ?? 0) + quarterTurns) % 4 + 4) % 4
            if isShown { tell(ImageOrientation.screenOnlyMessage(kind: kind)) }
        case .failed(let message):
            // nothing was written: the picture on the screen goes back to what the file holds
            if isShown { canvas.setScreenTurns(canvas.screenTurns - quarterTurns) }
            tell(message)
        case .changedSince:
            break
        }
    }

    /// The file now holds the turn: the picture is drawn from it (the on-screen turn that stood for the write goes with the new pass), and
    /// the folder's own change event for it is not a surprise.
    func reloadAfterWrite(of url: URL) {
        shownStamp = stamp(of: url)
        canvas.reload(dropTurns: true)
        refreshInspector()
    }

    /// An undo or redo wrote this file: if it is on show it is drawn again.
    func fileWasTurned(_ url: URL) {
        loader.forget(url)
        guard !isClosed, sequence?.current == url, showsDrawnPicture || canvas.url == url else { return }
        if (pendingStoredTurns[url] ?? 0) > 0 { return }
        reloadAfterWrite(of: url)
    }

    var canRotate: Bool { showsDrawnPicture }

    // MARK: Move to Trash

    /// Move the item on show to the Trash through the app's own trash (journal, ⌘Z puts it back, the Trash's sound). The next item is shown.
    func trashCurrent() {
        guard let url = currentURL else { return }
        FileOpsRunner.trash([url], on: window) { [weak self] items in
            guard let self, !items.isEmpty else { return }
            removeFromSequence(Set(items.compactMap(\.from?.fileNormalized) + [url]))
        }
    }

    // MARK: Share, Open With, Open in Preview / QuickTime Player

    func shareCurrent() {
        guard let url = currentURL, let window else { return }
        SharePresenter.shared.share([url], from: window, source: "viewer")
    }

    /// The application the "Open in …" button hands the item to: Preview for a picture (Markup, crop, Adjust Color, export), QuickTime Player
    /// for a video (its own trim, export, recording).
    var editorBundleIdentifier: String { isVideo ? "com.apple.QuickTimePlayerX" : "com.apple.Preview" }

    var editorName: String { isVideo ? "QuickTime Player" : "Preview" }

    var editorURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: editorBundleIdentifier) }

    func openInEditor() {
        guard let url = currentURL else { return }
        if let app = editorURL {
            services.opener.open([url], withApplicationAt: app)
        } else {
            services.opener.open(url)
        }
    }

    // MARK: Copy

    /// Edit ▸ Copy: the picture as Preview copies it — the file (so Finder pastes the file) and the image (so an editor pastes the
    /// picture), as it is on the screen, turns included. A video copies the frame on show (and the file).
    func copyCurrent() {
        guard let url = currentURL else { return }
        if isVideo {
            copyVideoFrame(of: url)
            return
        }
        guard showsDrawnPicture else {
            ViewerClipboard.write(url: url, turns: 0, image: nil)  // only the file: nothing is drawn to copy
            return
        }
        // turns still being written settle first, so the copy is exactly what is on screen: the file's turns plus the screen's own
        let pending = turnChain
        Task { [weak self] in
            await pending?.value
            guard let self, !isClosed, currentURL == url else { return }
            ViewerClipboard.write(url: url, turns: canvas.turnsNotInFile, image: nil)
        }
    }

    private func copyVideoFrame(of url: URL) {
        let time = content.video.currentTime
        Task { [weak self] in
            let image = await ViewerVideoFrame.image(of: url, at: time)
            guard self != nil else { return }
            ViewerClipboard.write(url: url, turns: 0, image: image)
        }
    }

    var canCopy: Bool { currentURL != nil }

    // MARK: Print

    /// File ▸ Print… (⌘P): the picture fitted to the page, centred, on the paper's own orientation for its shape.
    func printCurrent() {
        guard showsDrawnPicture, let window, let image = canvas.shownImage, let url = currentURL else { return }
        let operation = ViewerPrint.operation(for: image, title: url.lastPathComponent)
        if services.environment.isE2E {
            printed.append(ViewerPrint.describe(operation, path: url.path))
            return
        }
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    // MARK: Set Desktop Picture

    func setDesktopPicture() {
        guard showsDrawnPicture, let url = currentURL else { return }
        let screen = window?.screen ?? NSScreen.main
        do {
            try services.opener.setDesktopPicture(url, on: screen)
        } catch {
            tell(String(localized: "“\(url.lastPathComponent)” couldn’t be set as the desktop picture."))
        }
    }

    // MARK: Show in Enclosing Folder

    /// Select the item in its folder: in the browser window it was opened from when that one is still there, else in a window of its own.
    func showInEnclosingFolder() {
        guard let url = currentURL else { return }
        let folder = url.parentFolder
        if let model, let paneID, model.pane(paneID) != nil,
            let controller = services.windows.controllers.first(where: { $0.context.model === model })
        {
            model.navigate(paneID, to: folder, select: [url])
            WindowManager.show(controller)
        } else {
            WindowManager.openWindow(at: folder, from: services.windows.focused, select: [url])
        }
        enclosingShown.append(url.path)
    }

    // MARK: words

    /// Say something over the picture for a few seconds (a turn only on the screen, a write that failed).
    func tell(_ text: String) {
        content.notice.show(text)
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.content.notice.hide()
        }
    }

    func clearNotice() {
        noticeTask?.cancel()
        content.notice.hide()
    }
}

// MARK: - the pasteboard

/// What Copy puts on the pasteboard: the file and the picture. The picture is made when something asks for it (a paste), from the
/// file at full size — never a downsized screen bitmap — with the viewer's own turns applied.
enum ViewerClipboard {
    /// What the last copy wrote (the test state).
    static var lastTypes: [String] = []

    @MainActor
    static func write(url: URL, turns: Int, image: CGImage?) {
        let pasteboard = ClipboardState.shared.pasteboard  // the app's own (`SE_PASTEBOARD` under e2e: never the developer's)
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        let provider = ImageProvider(url: url, turns: turns, frame: image)
        provider.retainSelf()
        var types: [NSPasteboard.PasteboardType] = [.tiff, .png]
        // (not when the file carries a turn: a paste that ignores the orientation tag would show it unturned, so only the drawn picture is offered)
        if image == nil, turns == 0, !carriesTurn(url), let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
            types.insert(NSPasteboard.PasteboardType(type.identifier), at: 0)  // the file's own bytes: a JPEG stays a JPEG
        }
        item.setDataProvider(provider, forTypes: types)
        pasteboard.writeObjects([item])
        lastTypes = pasteboard.types?.map(\.rawValue) ?? []
    }

    private static func carriesTurn(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let orientation = properties[kCGImagePropertyOrientation] as? Int
        else { return false }
        return orientation != 1
    }

    /// Hands the data out lazily.
    private final class ImageProvider: NSObject, NSPasteboardItemDataProvider {
        let url: URL
        let turns: Int
        let frame: CGImage?
        private var keeper: ImageProvider?

        init(url: URL, turns: Int, frame: CGImage?) {
            self.url = url
            self.turns = turns
            self.frame = frame
        }

        /// The pasteboard item holds its provider weakly in some paths: keep it until it is asked (or replaced).
        func retainSelf() { keeper = self }

        func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) { keeper = nil }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            if type == .tiff || type == .png {
                guard let bitmap = rendered() else { return }
                let data = type == .tiff ? bitmap.tiffRepresentation : bitmap.representation(using: .png, properties: [:])
                if let data { item.setData(data, forType: type) }
            } else if let data = try? Data(contentsOf: url) {
                item.setData(data, forType: type)
            }
        }

        private func rendered() -> NSBitmapImageRep? {
            let base: CGImage
            if let frame {
                base = frame
            } else {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 16_384,
                ]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
                base = image
            }
            guard turns % 4 != 0 else { return NSBitmapImageRep(cgImage: base) }
            let image = NSImage(cgImage: base, size: NSSize(width: base.width, height: base.height))
            let turned = ImagePreviewViewController.rotated(image, by: ((turns % 4) + 4) % 4 * 90)
            var rect = NSRect(origin: .zero, size: turned.size)
            guard let cg = turned.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
            return NSBitmapImageRep(cgImage: cg)
        }
    }

    /// The image a paste of the current pasteboard would give (the test state: it makes the pasteboard produce it).
    @MainActor
    static func pastedImageSize() -> [String: Any]? {
        guard let image = NSImage(pasteboard: ClipboardState.shared.pasteboard) else { return nil }
        let rep = image.representations.first
        return ["width": rep?.pixelsWide ?? Int(image.size.width), "height": rep?.pixelsHigh ?? Int(image.size.height)]
    }
}

/// A frame of a video as a bitmap (Copy on a paused video).
enum ViewerVideoFrame {
    static func image(of url: URL, at time: CMTime) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: MediaProbe.asset(url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let at = time.isValid && time.isNumeric ? time : .zero
        return try? await generator.image(at: at).image
    }
}
