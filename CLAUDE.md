# Super Explorer — native file explorer for macOS

Super Explorer is the native (Swift, SwiftUI + AppKit) successor of **Hap**, the Electron file explorer, now
only in the **archived** private GitLab repo `ValonHajredini/hap-file-explorer` (read-only; the local copy was removed on
2026-12-17 — `glab repo clone ValonHajredini/hap-file-explorer /private/tmp/hap` to read it). Hap is the
**specification**: every story in `docs/plan/slices.md` names the Hap story it ports — read that story in Hap's
`docs/plan/slices.md`, its code and its e2e spec for the behaviour, copy and edge cases, then build it the native
way (where macOS gives something for free — Quick Look, NSWorkspace, Finder tags, real drag images, PDFKit, AVKit,
window tabs — use it). **Port the logic and the UX, never the code**: never translate Hap's TypeScript line by line;
read it for behaviour, copy, edge cases and the decisions already taken, then design the Swift solution natively.

**Look and feel: native macOS with Liquid Glass (the owner's call).** Super Explorer looks like a current first-party
macOS app: the system's Liquid Glass toolbar and floating sidebar, `.glassEffect` / `GlassEffectContainer` /
`NSGlassEffectView` for custom floating surfaces, `.buttonStyle(.glass)`, system semantic colours and the user's accent
colour, SF Symbols, the system font and standard control sizes. The design in `docs/design/` (one `*.dc.html` per
artboard; `FEATURES.txt` maps features to artboards) gives **layout, content, hierarchy and copy**, not the visual
style: never a hand-picked colour where a system colour exists. Respect Reduce Transparency / Increase Contrast.

**Native first — it must blend in with macOS (the owner's top rule, above Hap and the artboards).** When in doubt, do
what Finder does on this macOS. Stock controls, never custom-drawn chrome: `NSToolbar` (unified, customisable),
source-list sidebar, `NSTableView` `.inset` list with the system selection highlight, `NSPathControl`, native window
tabs, `NSAlert`/sheets, `NSSharingServicePicker`, Quick Look, `NSWorkspace` icons. The standard Apple menu bar (App /
File / Edit / View / Go / Window / Help, system-managed Window and Help menus, Services) with **Finder's shortcuts
wherever Finder has one**; standard responder-chain actions (`copy:`, `paste:`, `undo:`…); state restoration (our own session file with frames and full screen, see "Windows, tabs and the session");
full screen / Stage Manager / tiling; system font at standard sizes, sentence-case labels, strings through
`String(localized:)`; no custom animation beyond what the controls do; the user's accent/highlight colours, Reduce
Transparency, Increase Contrast and Reduce Motion honoured. A Hap feature macOS has no control for (launcher bar,
groups, Drop Stack) is built from stock controls so it looks like it shipped with the OS.

Every story is a **vertical slice**: a user can do something new in the running app when it is done.

## Stack

- **Swift 6** toolchain (Xcode 27), **Swift Package Manager** — no `.xcodeproj` (no pbxproj merge conflicts;
  new files are picked up by folder).
- **AppKit app lifecycle** (`NSApplicationDelegate`, windows are `NSWindowController`s) hosting **SwiftUI** views;
  **AppKit controls** where Finder-grade behaviour or performance needs them (NSTableView/NSOutlineView for the
  list, NSCollectionView for icons, NSBrowser-like columns, drag and drop, the menu bar).
- **macOS 15+ deployment target** (X23: `platforms: [.macOS(.v15)]` in `Package.swift`, `LSMinimumSystemVersion` 15.0), built with
  the macOS 27 SDK. **The linker stamps the SDK version into the binary, and macOS runs an app linked against an older SDK in
  compatibility mode — no Liquid Glass at all.** SwiftPM stamps the deployment target as the SDK too (`.macOS(.v15)` alone gave `sdk 15.0`),
  so `Package.swift` passes `-platform_version macos 15.0 26.0` to the linker: `minos` 15.0 (opens on macOS 15) and `sdk` 26.0 (macOS 26+
  draws Liquid Glass). Keep it at 26.0: that is what the app was stamped and tested with, and stamping 27.x switches macOS 27 to
  behaviours nothing was built for (measured: the column view's click on a selected row stopped updating the selection model, and
  selectable `Text` with an accessibility label overflowed SwiftUI's stack). Check with `otool -l "dist/Super Explorer.app/Contents/MacOS/SuperExplorer" | grep -A5 LC_BUILD_VERSION` —
  `minos` 15.0 and `sdk` 26.0 or newer; `scripts/verify-dmg.sh` checks both.
- **Two looks, one code base (X23).** Anything that exists only on macOS 26 (Liquid Glass: `NSGlassEffectView`, `.glassEffect`,
  `NSSplitViewItemAccessoryViewController`, `scrollEdgeEffectStyle`, `safeAreaBar`, `.extraLarge` controls,
  `automaticallyAdjustsSafeAreaInsets`) goes behind `#available(macOS 26, *)` with a stock macOS 15 fallback — never an imitation of
  glass. The compiler enforces it (the deployment target is 15): a new 26-only call does not build until it is guarded. The shared pieces:
  `Shell/BottomBars.swift` (`BottomBarViewController` + `BottomBars.makeContentItem`: the status bar, path bars and the viewer's filmstrip —
  the system's bottom accessory on 26, a row under the content on 15), `Shell/GlassSurfaceView.swift` (`GlassSurfaceView`: glass on 26,
  `NSVisualEffectView .popover` on 15; `.glassCapsule()` for SwiftUI) and `TagStorage.write` (macOS 15 writes tags through
  `NSURL.setResourceValue(forKey: .tagNamesKey)`, the setter on `URLResourceValues.tagNames` is 26+). A story that touches chrome is
  looked at on macOS 26+ here; the macOS 15 path is proven by the compiler and the shared code, and by hand on a macOS 15 Mac when there is one.
- No third-party dependency without a strong reason (say why in the commit).

## Look and feel: Liquid Glass, native first — the APIs and the checklist

The two paragraphs at the top are the rule; this is how to follow it. **Use the system's APIs and let the system draw —
never imitate glass** (no blurred `NSVisualEffectView` fakes, no hand-drawn capsules, no `CALayer` shadows).
Look the names up in the SDK, don't guess: `SDK=$(xcrun --show-sdk-path)`, then
`grep -n "macos(26" $SDK/System/Library/Frameworks/AppKit.framework/Headers/NSGlassEffectView.h` and
`grep -n "glassEffect\|GlassEffectContainer\|backgroundExtensionEffect\|GlassButtonStyle" $SDK/System/Library/Frameworks/SwiftUI.framework/Modules/SwiftUI.swiftmodule/arm64e-apple-macos.swiftinterface`.

**What you get for free from stock controls on this OS** (so just use them):

| You write | The system draws |
|---|---|
| `NSToolbar` on a `.fullSizeContentView` window with `toolbarStyle = .unified` | the glass toolbar; bordered items sit in glass capsules, an `NSToolbarItemGroup` (`.expanded`, `.momentary` / `.selectOne`) becomes one segmented capsule; `isNavigational` for back / forward; the title is the window title |
| `NSSplitViewItem(sidebarWithViewController:)` in an `NSSplitViewController`, content item with `automaticallyAdjustsSafeAreaInsets = true` | the system sidebar (glass material), content running under it, `toggleSidebar:` (⌃⌘S) and collapse for free |
| `NSSplitViewItem.addBottomAlignedAccessoryViewController(_:)` / `addTopAlignedAccessoryViewController(_:)` (`NSSplitViewItemAccessoryViewController`) | a bar pinned to the content's edge with the system's scroll-edge effect behind it — **this is the status bar**; `preferredScrollEdgeEffectStyle = .soft` / `.hard` (**macOS 26.1+**: wrap in `if #available(macOS 26.1, *)`) |
| `NSTableView` with `style = .inset` | Finder's list: system row height, header, selection highlight (accent when active, grey when not), rounded selection |
| SwiftUI `List` + `.listStyle(.sidebar)`, `Label(_, systemImage:)` rows | a source list whose icon size follows System Settings ▸ Appearance ▸ Sidebar icon size |
| `NSTitlebarAccessoryViewController`, `NSSplitViewItem` accessories | titlebar-integrated accessory bars |
| `NSBackgroundExtensionView` (AppKit) / `.backgroundExtensionEffect()` (SwiftUI) | content (an image, a preview) extended under the sidebar / toolbar instead of cut off |

**For a custom floating surface** (a Drop Stack card, a floating inspector, an overlay control — and only those):

- SwiftUI: `view.glassEffect(.regular, in: .rect(cornerRadius: 12))` (`.clear` for media backdrops, `.interactive()` for
  something the user presses, `.tint(_:)`), several of them inside one `GlassEffectContainer(spacing:)` (merges nearby glass,
  one render pass), `.glassEffectID(_:in:)` + `@Namespace` for morphing, `.buttonStyle(.glass)` / `.buttonStyle(.glassProminent)`.
- AppKit: `NSGlassEffectView` (`contentView`, `cornerRadius`, `tintColor`, `style` = `.regular` / `.clear`, `effectIsInteractive`
  on 27) and `NSGlassEffectContainerView` (`contentView`, `spacing`) — put the content in `contentView`, never add subviews to the glass.
- Glass floats **above** content (controls, bars, cards). Never glass-fill a list, a table or a whole window; never stack glass on glass
  (use the container); keep text on glass at the system's label colours. Reduce Transparency / Increase Contrast / Reduce Motion
  are honoured by these APIs — do not special-case them and do not paint over the effect with an opaque colour.

**Screenshots.** Glass and vibrancy cannot be rendered into an off-screen bitmap (`cacheDisplay`), so `app.screenshot(…)` defaults to
the **compositor capture** (`screencapture -l <window number>`, the window as the system draws it, glass included; an app may always
capture its own windows). The driver falls back to the in-process render (flat, no glass) if that fails, says so in the answer,
and the e2e screenshot tests fail on a fallback unless `SE_ALLOW_FLAT_SCREENSHOTS=1`. A story's screenshot must therefore come from
a machine with a display. **A capture never hangs** (FLK): `screencapture` can hang for good while the display sleeps or the session is
locked (a full gate once stood still 3.5 h on it), so every place that runs it — the driver's screenshot and the sheet picture
(`E2EDriver+Screenshot` / `+SheetCapture`), the Quick Look panel capture, the context-menu probe — goes through
`WindowCapture.run(windowNumber:to:)` (`Sources/SuperExplorer/E2E/WindowCapture.swift`). It waits at most 15 s on the main thread (run
loop pumped, like `waitUntilExit`), ends a helper that is still running **by its own pid** (`BoundedProcess`, Core: SIGTERM, SIGKILL after
2 s — never by name or pattern) and returns a `CaptureFailure` that says "did not finish within 15 s and was ended" plus the display
state ("the display is asleep", "the screen is locked", "awake and unlocked"). The screenshot does not ask a hanging capture
again, stops its tries after 25 s and falls back to the in-process picture with that note, so a driver request ends far inside the
client's 60 s answer timeout; on a sleeping or locked display the screenshot tests accept the flat picture through
`Display.flatScreenshotsAllowed` and `.needsAwakeDisplay` skips the rest, as before. New code that runs a helper which could wait on
the screen or the network uses `BoundedProcess.run`, never a bare `waitUntilExit()`. Test seams (only with `SE_E2E=1`, below):
`SE_SCREENCAPTURE_PATH` / `SE_SCREENCAPTURE_TIMEOUT_MS`; `FLK_ScreenshotHangTests` stands in a capture that sleeps for ever. What the system draws on its own sidebar can differ by macOS release (on 27.2 Font Book's sidebar and
ours look the same: a full-height glass column) — compare with a first-party app before "fixing" a native control.

### Native first — checklist (tick every line for your story)

- [ ] Every control is a stock one (`NSToolbar` item, `NSTableView`, `NSOutlineView`, `NSPathControl`, `NSSearchField`,
      `NSSegmentedControl`, SwiftUI `Toggle` / `Picker` / `Form`) — nothing custom-drawn where a control exists. Where the design shows
      something macOS has no control for, build it from stock controls (and glass, above).
- [ ] Colours are system semantic colours (`labelColor`, `secondaryLabelColor`, `separatorColor`, `controlAccentColor`,
      `selectedContentBackgroundColor`…; SwiftUI `.primary` / `.secondary` / `.tint`). No hex, no `Token` where a system colour exists.
- [ ] Glyphs are SF Symbols (`NSImage(systemSymbolName:)`, `Image(systemName:)`, `SidebarItem(symbol:)`); file and folder pictures are
      `NSWorkspace` icons. Text uses the system font at standard sizes (13 pt body, `.subheadline` / 11 pt secondary), sentence-case labels.
- [ ] Every user-visible string goes through `String(localized:)` (or a SwiftUI `Text("…")` literal, which localises itself); numbers,
      dates and sizes come from the system's formatters (`ByteCountFormatter`, `Date.FormatStyle`), never hand-built.
- [ ] The menu bar is complete and standard: the story adds a `Command` with a `menu:` placement for everything the user can do, with
      **Finder's shortcut where Finder has one**; Edit items are responder-chain selectors; Window / Help are the system-managed menus.
- [ ] Dialogs are `NSAlert` / sheets, not custom windows; Quick Look, the share sheet, `NSWorkspace` open, the Trash and system sounds are
      the system's. No custom animation beyond what the controls do.
- [ ] Windows behave like Finder's: they come back after a relaunch from the session file (`Core/Session.swift` — add what your feature
      needs to remember to the pane / tab snapshot there; AppKit's own restoration is off), native tabs (`tabbingIdentifier`, one window
      controller per tab), full screen / Stage Manager / tiling.
- [ ] Accessibility: every interactive element has an identifier (tests) and a label (VoiceOver); keyboard reachable.
- [ ] Looks right with Reduce Transparency and Increase Contrast on, in light and dark, with a non-blue accent colour.

## Commands

| What | Command |
|---|---|
| Build (debug) | `make build` (`CONFIG=release make build` for an optimised build) |
| Unit tests | `make test` — `swift test --skip E2ETests`: the Swift Testing suites in `Tests/CoreTests`, no app, ~0.02 s |
| App bundle | `make app` → `dist/Super Explorer.app` (Info.plist, `Resources/icon.icns`, ad-hoc `codesign -s -`, verified) |
| Run | `make run` (= `make app` + `open`) |
| Release build | `make release` → `dist/release/Super Explorer.app` (optimised, ad-hoc signed, stamped as an installed app that ignores every `SE_*` variable) — **see "Release builds, the DMG and About (R2)"** |
| Disk image | `make dmg` → `dist/Super Explorer-<version>.dmg` (the app + an Applications link; `scripts/make-dmg.sh` refuses a build not stamped `SEDistributionBuild`, H4); `make verify-dmg` (= `scripts/verify-dmg.sh`) mounts it read-only, checks it and unmounts |
| E2E | `make e2e` (= `make app` + `swift test --filter E2ETests`; the suite launches the **bundle**, so build it first) |
| One e2e test | after a `make app`: `swift test --filter E2ETests/<TestName>` |
| Clean | `make clean` (removes `.build` and `dist`) |
| Format | none yet — keep to the style of the file you edit; never reformat files you did not author |

Notes: there is **no `.xcodeproj`** — `Package.swift` is the project, new files are picked up by folder. One `.build`
per worktree (the Mac is short on disk — never copy it between worktrees). The e2e suite needs a logged-in GUI session
(it opens real windows) but **no macOS permission**: no Accessibility, no Screen Recording (see "Test driver").
**Locked or sleeping screen (night runs):** the compositor cannot capture and the Quick Look panel never shows. A test that needs either carries the `.needsAwakeDisplay` trait (`Tests/E2ETests/DisplayTraits.swift`; it is reported as skipped, never passed), and a screenshot test that insists on a compositor picture accepts a flat one only when `Display.flatScreenshotsAllowed` (E2EKit `Display`). Re-run those on an unlocked Mac before trusting the look. E2EKit launches every app with argument-domain overrides for the window state AppKit keeps in the shared defaults domain (`-NSWindowTabbingShoudShowTabBarKey-app.superexplorer.browser NO`, `-ApplePersistenceIgnoreState YES`, and `-AppleWindowTabbingMode manual` so "Prefer tabs when opening documents" never turns a test's ⌘N into a tab; a test that is ABOUT such a setting overrides it for its launch with an `env` key that starts with a dash — `env: ["-AppleWindowTabbingMode": "always"]` is an argument-domain default, not an environment variable): a test must not toggle View ▸ Show Tab Bar — AppKit writes it to the REAL defaults domain, argument-domain override or not — show the tab bar in a test with a second tab instead. At most **4 e2e apps run at once on the whole machine** (`/private/tmp/se-e2e-slot-{0..3}.lock`, `flock`; `SE_E2E_SLOTS=<1-8>` overrides; a test waits up to 45 min for a slot, `SE_E2E_SLOT_WAIT=<seconds>` overrides — several worktrees run the whole suite at once): E2EKit takes
a slot before launching and waits for one, so several agents may run `make e2e` side by side without stalling the Mac.

### Environment variables the app honours

`SE_START_PATH` … `SE_E2E_SOCKET` are parsed in `SuperExplorerCore/AppEnvironment.swift` (pure, unit-tested; `AppServices.shared.environment`); use the same names in dev and in tests.
**An installed app ignores all of them** (`make release` / `make dmg` mark the bundle `SEDistributionBuild`, and `main.swift` drops every `SE_*` variable before anything reads the environment — see "Release builds, the DMG and About (R2)").

| Variable | Effect |
|---|---|
| `SE_START_PATH` | folder the first tab opens (default: the home folder) |
| `SE_USER_DATA` | overrides the settings folder (default `~/Library/Application Support/Super Explorer`) — isolates settings in tests |
| `SE_HOME` | what Favorites and `~` mean (default: the real home) — e2e points it at a fixture so no real folder is ever shown |
| `SE_APPEARANCE` | `light` or `dark` pins the appearance; unset = follow macOS. The e2e client pins it so a dark Mac never turns screenshots dark |
| `SE_E2E=1` | test mode: the driver starts, the app is an `.accessory` (no Dock icon, no focus stealing), reports itself active, accessibility is switched on (the session lands in `SE_USER_DATA`, so a test starts from `SE_START_PATH` unless it hands the same user-data folder to a second launch) |
| `SE_WATCH_START_DELAY_MS` | **only with `SE_E2E=1`**: a newly watched folder's FSEvents stream starts this many ms late, so a test can make the "blind until live" gap deterministic |
| `SE_E2E_CONFIRM_QUIT=1` | **only with `SE_E2E=1`**: quitting asks about a busy terminal, as for the user (TM2); without it e2e's quit is never held back |
| `SE_TRASH_DIR` | **only with `SE_E2E=1`**: "Move to Trash" moves items into this folder instead of the real Trash (default under e2e: `<SE_USER_DATA>/Trash`), so a test never touches the developer's Trash |
| `SE_GETINFO_MASK_NAMES=1` | **only with `SE_E2E=1`**: Get Info's Sharing & Permissions shows the owner as "demo" and the group as "staff" instead of the account that runs the test, so a screenshot never carries the developer's user name |
| `SE_COPY_THROTTLE_MS` | **only with `SE_E2E=1`**: a copy or move pauses this many ms after every 256 KiB it writes, and never clones, so a test can watch, cancel and quit a copy of a few megabytes (TR1) |
| `SE_APPLICATIONS_DIR` | **only with `SE_E2E=1`**: where an app opened from a disk image is installed (default under e2e: `<SE_USER_DATA>/Applications`), so a test never installs into the developer's `/Applications` (X15) |
| `SE_GATEKEEPER_ACCEPTS` | **only with `SE_E2E=1`**: bundle identifiers (comma-separated) that stand in for Gatekeeper's yes when an app is installed from a disk image — a fixture cannot be notarized. The signature seal is still checked for real; unset = `spctl` answers (H2) |
| `SE_PASTEBOARD` | **only with `SE_E2E=1`**: the name of the pasteboard ⌘C / ⌘X / ⌘V use instead of the general one (default under e2e: one named after the run folder of the socket). The test process opens the same name (`NSPasteboard(name:)`) to play Finder: write file URLs for the app to paste, read what it copied |
| `SE_VOLUMES_DIR` | **only with `SE_E2E=1`**: Locations lists this folder's contents as the mounted volumes (a symlink to `/` names the boot volume, every other folder is an ejectable drive) instead of the real ones, so a test never shows the developer's drives; making / removing a folder there is plugging a drive in / out (`Features/Volumes`). E2EKit points every launch at an **empty** fixture folder (= only this Mac, named "Macintosh HD"; no link to `/` is left in a temp folder), so no test or screenshot ever shows the developer's real drives; pass `env: ["SE_VOLUMES_DIR": …]` to add some |
| `SE_LAUNCHER_DEFAULTS` | **only with `SE_E2E=1`**: the launcher bar's default apps are these candidate ids (comma-separated, `LauncherDefaults.candidates`) instead of every ranked app installed on this Mac. **E2EKit sets `terminal` for every launch**, so no screenshot shows the developer's own apps; a test about the real detection passes `env: ["SE_LAUNCHER_DEFAULTS": "installed"]` |
| `SE_NEW_TABS` | **only with `SE_E2E=1`**: where ⌘T and "+" open (`desktop`, `current`, `home`, `windows`), whatever the settings say. **E2EKit sets `windows` for every launch**, so a new tab stays in the test's folder; a test about the real default (the Desktop) or the setting passes `env: ["SE_NEW_TABS": ""]` (TB4) |
| `SE_SCREENCAPTURE_PATH` / `SE_SCREENCAPTURE_TIMEOUT_MS` | **only with `SE_E2E=1`**: the program the app runs where it would run `/usr/sbin/screencapture`, and how long (ms, default 15000) it waits for one capture before ending it by its pid (`WindowCapture`, FLK). A test stands in a program that records its pid and sleeps for ever to prove the app does not wait for it; `AppEnvironment.screencaptureExecutable` / `.screencaptureTimeoutSeconds` |
| `SE_SPOTLIGHT_ROOT` | **only with `SE_E2E=1`**: "This Mac" searches this folder with the folder walk instead of asking Spotlight (a fixture under `/private/tmp` is not indexed and the real index would show the developer's files); its hits report their absolute place like Spotlight's do. Unset = the real `NSMetadataQuery` (S1). The Finder tags (T1) use it the same way: the sidebar's tags in use and "files tagged X" walk this folder (`TagWalk`) instead of asking Spotlight. |
| `SE_SUGGEST_DELAY_MS` | **only with `SE_E2E=1`**: Go to Folder and the path bar's field hold every folder-suggestion answer back this long (a busy machine, a slow disk), so a test can prove Enter never takes a late, older answer (Q2.12) |
| `SE_E2E_SOCKET` | path of the Unix socket the driver listens on. Its folder must belong to the user and be mode `0700` — the app refuses anything else and exits (E2EKit makes `/private/tmp/se-e2e-run-<id>/driver.sock`, the app's log is `app.log` beside it) |
| `SE_E2E_PARENT_PID` | e2e only: the test process; the app exits by itself when that process is gone, so a crashed suite leaks no app |
| `SE_THUMBNAIL_DELAY_MS` | **only with `SE_E2E=1`**: every Quick Look thumbnail request waits this long first, so a test can scroll away while requests are still queued and watch them leave the queue (V1) |
| `SE_ICON_BENCH_SPEED` | **only with `SE_E2E=1`**: points per second of the icon view's scripted benchmark scroll (`icon-view.bench-scroll`, default 4000) |
| `SE_GALLERY_DELAY_MS` | **only with `SE_E2E=1`**: every big-preview request of the gallery view waits this long (cancellably) before it decodes, so a test can step on while requests are still queued and watch them be cancelled (V3) |
| `SE_PREVIEW_DELAY_MS` | **only with `SE_E2E=1`**: every picture the preview pane's image renderer decodes — and every file its text renderer loads (P2) — waits this long (cancellably) once it has its slot, so a test can arrow on faster than pictures decode and watch the stepped-past ones be cancelled (P1) |
| `SE_SLIDESHOW_INTERVAL_MS` | **only with `SE_E2E=1`**: the viewer's slideshow waits this many ms per picture instead of 3 s (X18) |
| `SE_PREVIEW_PROBE=1` | **only with `SE_E2E=1`**: registers a probe `previewRenderers` contribution for `*.seprobe` files — a plain `NSViewController` that asks for 2,000 points of width and counts itself (`features.preview-probe`: `made` / `loaded` / `live`), so a test can pin what every renderer relies on (`P1_PreviewPaneTests.aRendererIsAGuest`) |
| `SE_SHEET_DELAY_MS` | **only with `SE_E2E=1`**: every spreadsheet the preview pane opens (and every sheet it reads) waits this long (cancellably) once it has its slot, so a test can arrow on faster than workbooks parse and watch the stepped-past ones be cancelled (P5) |
| `SE_HTML_WALLS_OFF` | **only with `SE_E2E=1`**: comma-separated walls of the HTML preview to take away — `csp` (the Content-Security-Policy header), `rules` (the content rule list), `proxy` (the black-hole proxy), `input` (clicks and keys reach the page), `lockdown` (the preference switches and the guard script: WebRTC, sound, permissions) — so a test can prove each remaining wall holds alone (P4). The scheme handler's folder rule and the navigation delegate have no switch |
| `SE_HTML_PROXY_PORT` | **only with `SE_E2E=1`**: the loopback port the HTML preview's black-hole proxy points at, instead of the app's own never-listening one, so a test can listen there and hear the web view try it (P4) |
| `SE_GALLERY_BENCH_SPEED` | **only with `SE_E2E=1`**: points per second of the gallery strip's scripted benchmark scroll (`gallery.bench-scroll`, default 4000; the 5,000-image test uses 20000 because the strip is 390,000 pt long) |
| `SE_SPRING_DELAY_MS` | **only with `SE_E2E=1`**: how long a drag rests on a folder before it springs open (default: the system's setting, `com.apple.springing.delay`, else 0.5 s) — D1 |
| `SE_DRAG_IMAGE_DIR` | **only with `SE_E2E=1`**: every drag the app starts writes its drag image (all dragging items, laid out as they are) as a PNG into this folder, and the log says what pieces it is made of — D1 |
| `SE_FAKE_EPERM` | **only with `SE_E2E=1`**: these folders (`:`-separated, and everything inside them) fail to list with the `EPERM` macOS gives an app the user has not allowed into Documents / Desktop… — a test cannot make the real privacy prompt say no (R1) |
| `SE_VANISHED_SETTLE_MS` | **only with `SE_E2E=1`**: how long a folder that lists as gone is left alone before its pane steps away (default 600; a long value freezes the "no longer exists" state for a screenshot) — R1 |
| `SE_E2E_OPEN_ON_LAUNCH` | **only with `SE_E2E=1`**: a JSON array of paths handed to `application(_:open:)` while the app is still launching, before the session is back — what an `open-file` that starts the app does (R1) |
| `SE_UPDATE_FEED` | **only with `SE_E2E=1`**: the release feed the updater asks instead of the Info.plist's `SEUpdateFeedURL` (GitHub's `releases/latest`); `http://127.0.0.1:<port>/…` is accepted ONLY under e2e (a plain-http address that is not this machine is refused everywhere). The e2e serves a release JSON and a disk image on loopback (`E2EKit.LoopbackServer`) (X19) |
| `SE_UPDATE_FIRST_CHECK_MS` / `SE_UPDATE_INTERVAL_MS` | **only with `SE_E2E=1`**: the first automatic update check comes this many ms after launch (default 10 s) and the following ones this many ms apart (default 6 h). Under e2e automatic checks run only when `SE_UPDATE_FEED` is set (X19) |
| `SE_FIRST_RUN` | **only with `SE_E2E=1`**: the first-run rule (ON1) applies under e2e too, so Welcome shows for fresh user data and a user with a session or preferences gets its "existing user" record. Without it an e2e run never shows Welcome by itself and writes no welcome record (every other test starts with fresh user data) |
| `SE_SUPERDROP_NETWORK_DIR` | **only with `SE_E2E=1`**: Super Drop (NB1) announces and finds computers through this shared folder (one file per computer: the hello's TXT bytes, a port, the pid) instead of Bonjour, so a test never raises the Local Network question (`SuperDropDirectoryTransport`) |
| `SE_SUPERDROP_HARDWARE_ID` | **only with `SE_E2E=1`**: what the key store takes as this machine's hardware identity (default `IOPlatformUUID`); two launches that share one identity file and differ here are a clone (a new key) |
| `SE_SUPERDROP_ANSWER_TIMEOUT_MS` | **only with `SE_E2E=1`**: how long a Super Drop question waits for an answer before it goes away and the line closes (default 120 s), so a test sees "No answer" (NB2) |
| `SE_SUPERDROP_FREE_BYTES` | **only with `SE_E2E=1`**: the free space Super Drop thinks Downloads has, so a test sees the "not enough space" card without filling a disk (NB2) |
| `SE_SUPERDROP_MAX_FILE_BYTES` | **only with `SE_E2E=1`**: the most bytes ONE file may have on the volume Downloads is on, instead of asking the volume (`volumeMaximumFileSizeKey`: 4 GiB − 1 on FAT32), so a test sees "can’t store files over 4 GB" without a FAT disk (NB5) |
| `SE_SUPERDROP_RECEIVER_RULES` | **only with `SE_E2E=1`**: `windows` makes this Mac receive by Windows' name rules (rule book §11) instead of the Mac's, so a test sees the names a Windows computer would change and the report on both sides; `mac` / unset = the Mac's (NB5) |
| `SE_SUPERDROP_HOSTILE_SENDER` | **only with `SE_E2E=1`**: this app sends as a sender that means harm: every item carries a setuid / setgid / sticky and group-writable mode and the sender's own `com.apple.quarantine` / `com.apple.macl` attributes, so a test sees the receiver apply none of it (NB5b). `SE_SUPERDROP_RECEIVER_RULES=windows` also keeps the Mac-only data in ONE attribute `app.superexplorer.superdrop.mac` and sends back only that |
| `SE_SUPERDROP_NOTIFICATIONS` | **only with `SE_E2E=1`**: what the stand-in for the system's notifications says about this app's permission — `allowed` (default), `denied` or `notDetermined` (NB3). Under e2e nothing is ever posted to the real Notification Center and the real permission is never asked for (`SuperDropFakeNotifier`) |
| `SE_SUPERDROP_NAME` | **only with `SE_E2E=1`**: the computer name Super Drop announces, so several apps on one Mac look like several computers |
| `SE_E2E_REAL_BONJOUR` | **only with `SE_E2E=1`**: Super Drop uses the real Network.framework Bonjour (it may raise the Local Network question); without it and without `SE_SUPERDROP_NETWORK_DIR` an e2e app uses no network at all (`silent`) |
| `SE_SUPERDROP_CONTACT_LIMIT_MS` | **only with `SE_E2E=1`**: how long a paused Super Drop transfer waits for its other computer before both sides say "No contact with NAME for 24 hours" (default 24 h), so a test sees the question in seconds (NB6) |
| `SE_SUPERDROP_NETWORK_ID` | **only with `SE_E2E=1`**: the name of the network this Mac is on, for Super Drop's per-network visibility (NB9); a test changes it at run time by writing `<SE_USER_DATA>/superdrop/e2e-network-id` (the file wins; an empty file = a network that cannot be fingerprinted) and running `superdrop.test.network-refresh`. Neither set = the default network, where everyone sees this computer, so NB1–NB8 are unchanged |
| `SE_SUPERDROP_LINES` | **only with `SE_E2E=1`**: the most lines this computer takes for ONE transfer when it receives (1-4); `1` makes it an old-style peer that says nothing of lines (NB8) |
| `SE_SUPERDROP_ROADS` | **only with `SE_E2E=1`**: the roads this computer declares in the directory transport, comma-separated (`cable`, `wifi`, `other`), each a TLS listener of its own; the sender's map shows the best one (NB8) |
| `SE_SUPERDROP_ROAD_THROTTLE_MS` | **only with `SE_E2E=1`**: on the SENDER, a pause after every piece on a line, by the kind of road it runs on (`wifi=40,cable=2`), so a slow road next to a quick one is deterministic (NB8) |
| `SE_SUPERDROP_PAIRING_MS` | **only with `SE_E2E=1`**: how long a Super Drop pairing (the code two people compare) may take before nothing is trusted and both say it timed out (default 2 minutes), so a test sees the timeout (NB7) |
| `SE_SUPERDROP_BT_DUTY_MS` | **only with `SE_E2E=1`**: the login helper's Bluetooth duty cycle as `burst:period` in milliseconds (default `2000:30000`: listen 2 s in every 30 s), so a test sees a burst in a second or two (NB15) |
| `SE_SUPERDROP_DISCOVERY_DELAY_MS` | **only with `SE_E2E=1`**: the app's own discovery answers this many ms late after launch, so a test can look at the map (and NB11's right-click list) while only the helper's cache has spoken (NB15) |
| `SE_SUPERDROP_PROTOCOLS` | **only with `SE_E2E=1`**: the protocol numbers this computer speaks, comma-separated (default `1`), announced in the TXT record (`v`, `vmin`) and the hello, so a test makes an older or newer computer (NB12) |
| `SE_SUPERDROP_APP_VERSION` | **only with `SE_E2E=1`**: the app version Super Drop announces (`av`) instead of the bundle's, so a test names "Super Explorer 0.9.0" (NB12) |
| `SE_SUPERDROP_DEFAULT_PORT` | **only with `SE_E2E=1`**: the port the directory transport tries to listen on first (any other when taken) in place of 45871, so two test apps on one Mac can check the default-then-fallback rule without owning the real port (NB12) |
| `SE_SUPERDROP_BLUETOOTH_DIR` | **only with `SE_E2E=1`**: the stand-in Bluetooth radio (NB13, `SuperDropFolderRadio`): computers advertise their token as a file in this shared folder and listen by reading it; with it unset an e2e app has no radio at all, and the real CoreBluetooth radio is never created under e2e |
| `SE_SUPERDROP_BLUETOOTH_AT` | **only with `SE_E2E=1`**: where this computer stands in the stand-in room, `x,y` in metres; the stand-in turns the distance to each speaker into a deterministic RSSI with a little noise (NB13) |
| `SE_SUPERDROP_BLUETOOTH_STATE` | **only with `SE_E2E=1`**: what the stand-in says about the radio: `poweredOn` (default), `poweredOff`, `unauthorized`, `unsupported`, so a test sees the one-line problem and its button (NB13) |
| `SE_SUPERDROP_BLUETOOTH_RANGE` | **only with `SE_E2E=1`**: how far (metres) the stand-in room's radio reaches (Core `SuperDropStandInAir.inRange`): two computers farther apart than this do not hear each other, so a test makes A hear B, B hear C and A not hear C (NB16). Unset = no limit (NB13–NB15 unchanged) |
| `SE_SUPERDROP_PASSON_ADDRESSES` | **only with `SE_E2E=1`**: what a passed-on question carries as the sender's addresses: `none` (no network road for the answer: the "no network" sentence on both sides) or `loopback` (this Mac's loopback, so two test apps on one Mac can connect for the transfer). Unset = the real LAN IPv4s (NB16) |
| `SE_SUPERDROP_WIFI_DIR` | **only with `SE_E2E=1`**: the stand-in Wi-Fi (NB14, `SuperDropFolderWifi`): `networks/<ssid>.json` = `{ssid, security, password, netDir, networkID}` are the networks in the air; a join checks the password and moves the joiner's directory transport to that network's folder (`SuperDropService.e2eMoveNetwork`); this Mac's own Wi-Fi (name, security, Location answer) is `<SE_USER_DATA>/superdrop/e2e-wifi.json`. With it unset an e2e app has no Wi-Fi platform and CoreWLAN is never touched |
| `SE_SUPERDROP_SHARE_HANDSHAKE_MS` | **only with `SE_E2E=1`**: how long a Wi-Fi share channel (NB14) may take to finish its signed handshake before it is cut off, on either side (default 10 s), so a test sees a silent central dropped |

E2EKit (the test side) also reads `SE_APP_PATH` (bundle to launch; default `dist/Super Explorer.app` of the repo that
holds the test source) and `SE_REPO_ROOT` (where `docs/screenshots/` is; default found from `#filePath`).

## Architecture — extension points (read before writing code)

The app is built so parallel work never edits the same central file. **Add a feature by adding files in your own
folder `Sources/SuperExplorer/Features/<Name>/`; the app discovers it at launch** (there is no list to edit) and
the feature contributes to typed **contribution points** on the `AppRegistry`. The shell (window, sidebar, toolbar,
pane, status bar, menu bar) only *renders* what is registered. Central files (`App/*`, `Shell/*`, `Model/*`,
`Services/*`, `AppDelegate.swift`, `Package.swift`, the `E2E/` driver, `E2EKit`) belong to the foundation: touch them
only when your story truly needs a new seam, keep the edit minimal and additive, and say so in your report.

```
Package.swift                         targets: SuperExplorerCore, SuperExplorer, E2EKit, CoreTests, E2ETests
Makefile  VERSION  scripts/  Resources/{Info.plist,icon.icns}
Sources/
  SuperExplorerCore/                  Foundation-only library — NO AppKit/SwiftUI. All logic that can be pure lives here
    Session  WindowPlacement          the saved session (windows → tabs → panes, JSON) and where a window goes on today's displays (N2)
    FileEntry  Packages  Kinds        the entry value type; Hap's package-extension list and kind table, ported
    Formatting  PathUtil  Sorting     formatSize/formatDate/itemCount; path helpers; FinderOrder (Finder-order sort)
    BrowserState                      tabs → panes → {path, history, selection, viewMode, sort, showHidden}; navigation rules
    NavigationHistory  ScrollRestoration   what a history entry remembers (selection, scroll), the Back / Forward menus' lines;
                                      the view's half of "Back brings the folder back where it was left"
    PathInput  PathFieldRules  SwipeNavigation   Go to Folder / path bar field: clean / resolve / suggest typed paths, the "Enter goes exactly
                                      where you typed" tickets; swipe and mouse-button directions
    DirectoryLister                   lists one folder (off the main thread); packages are files; hidden flag set, not dropped
    SettingsStore  AppEnvironment     JSON per namespace; the SE_* variables
    Favorites  ColorTokens            sidebar favorites spec; Hap's colour tokens, light + dark (for colours macOS lacks only)
    FileOps/                          FileNaming, FileOperations (paste, duplicate, new, rename, trash), CopyEngine, failures in words,
                                      ClipboardPlan, journal value types — F1
    IconGrid  NameFitting  Thumbnails  grid metrics + settings, two-line middle-cut names, ⇧ ranges / arrow moves; thumbnail buckets / keys / policy
    LIFOGate  FolderItemCount  FolderViewMemory   the thumbnail queue (newest first, cancellable); "N items"; the per-folder view choice
    PreviewPane  ImageZoom            the preview pane's rules: width, visibility, renderer scoring, info-row merge, copy; image fit / zoom steps
  SuperExplorer/                      the app (executable target; `.defaultIsolation(MainActor.self)`: all code is @MainActor
    main.swift  AppDelegate.swift       unless marked `nonisolated`)
    App/                              the extension machinery: Feature, AppRegistry, Contributions, Command, MenuBuilder,
                                      KeyRouter, CommandDispatcher, ContextMenuBuilder, WindowContext, ObservationLoop
    Model/                            BrowserModel (@Observable wrapper over BrowserState), PaneEntries (a pane's listing)
    Services/                         DirectoryStore + DirectoryWatcher (FSEvents), IconProvider, OpenService, FileJournal, AppServices
    Shell/                            BrowserWindowController, MainSplitViewController, SidebarView, ToolbarController,
                                      ContentViewController, PaneAreaViewController, PaneViewController, StatusBarView
    Theme/                            Tokens (Hap colour tokens as dynamic colours — only for what macOS has no colour for), Metrics
    Features/<Name>/                  ONE FOLDER PER FEATURE (yours): Favorites, IconView, StatusBar, ListView, Navigation,
                                      Preview, PreviewImage, ShowHidden, Thumbnails, ViewSwitch, Clipboard, FileOps, Tabs, Windows …
    E2E/                              the in-process test driver (only started under SE_E2E=1)
  E2EKit/                             client library for tests: launch, drive, wait, screenshot, fixtures, slot locks
Tests/
  CoreTests/                          Swift Testing, pure logic (`make test`)
  E2ETests/                           drives the real bundle through E2EKit (`make e2e`); depends on E2EKit ONLY
docs/screenshots/                     what the e2e specs save (fixture names only)
```

Rule of thumb for where code goes: **pure and testable without a window → `SuperExplorerCore`** (with a CoreTests
suite); **anything that needs AppKit/SwiftUI → your feature folder**.

### A feature

```swift
// Sources/SuperExplorer/Features/StatusBar/StatusBarFeature.swift
final class StatusBarFeature: Feature {                       // subclass of `Feature` (an NSObject) = discovered
    override class func register(in app: AppRegistry) {       // runs once at launch, before the first window
        app.statusItems.add(StatusItemContribution(id: "status.item-count", order: 10, region: .left) { ctx in
            AnyView(StatusItemCountView(context: ctx))        // ctx: WindowContext
        })
    }
}
```

`FeatureLoader` (`App/Feature.swift`) lists the classes of the app's own executable and keeps the `Feature`
subclasses, sorted by name, so registration order is deterministic (`state.app.featureClasses` shows them).
It costs about 1 ms at launch (measured: 44 classes, 6 features) and asks the runtime for the image by the name the runtime
itself uses (`class_getImageName(Feature.self)`) — not `Bundle.main.executablePath`, which differs when the app is started
through a symlink (`swift run`, `.build/debug/…`) and then found no feature at all.
Every contribution has a **unique `id`** (`ContributionList.add` asserts in debug builds and ignores the second one in
release — two features picking the same id is a bug; prefix ids with your feature: `launcher.bar`, `search.scope`) and an `order` (lower first; ties keep registration order).

### Contribution points (`app.<name>.add(…)`; types in `App/Contributions.swift` and `App/Command.swift`)

| Point | Contribution | Where it shows up |
|---|---|---|
| `sidebarSections` | `SidebarSectionContribution { id, order, title?, placement: .list/.bottom, content: .items { ctx in [SidebarItem] } / .view { ctx in AnyView }, reorder?, dropURLs?, emptyHint? }` | the native sidebar (source-list rows: `SidebarItem(symbol: "house")` — an SF Symbol, or `icon:` for a bitmap). `.items` is evaluated inside the SwiftUI body, so reading an `@Observable` there keeps it live. A `SidebarItem` with a `url` navigates the active pane there and is highlighted while the pane is exactly there; `activate` runs instead (tags, groups). A section with a `title` collapses (Finder's "Hide" / "Show" on hover, remembered). More on a row: `symbol` (SF Symbol, scaled by System Settings' sidebar icon size — prefer it to `icon`), `isDimmed`, `help`, `accessory` (a trailing button: eject), `menu` (right-click). `reorder` / `dropURLs` make a section's rows draggable / a place folders can be dropped between rows. Convention for `order`: Favorites 10, Groups 20, Locations 30, Tags 40 (a Drop Stack card sits above Favorites, order < 10); `.bottom` = pinned (disk card 10; drawn in a `safeAreaBar`, so the system ends the list's rows above it with its own scroll edge when the sidebar is longer than the window — a card at the top, like the Drop Stack, makes that the usual case). **See "Sidebar" below** |
| `toolbarItems` | `ToolbarItemContribution { id, order, placement: .navigation/.trailing/.inspector, label, make: (ctx) -> NSToolbarItem, refresh? }` | the unified toolbar. An item or group sub-item whose `itemIdentifier` is a **command id** is enabled/disabled from that command's `when`; `refresh` (re-run when the model it reads changes) updates selection state (the view switch). Command items set `autovalidates = false` — the controller owns enabled state. `.inspector` items sit at the far right, over the inspector (after a tracking separator) |
| `statusItems` | `StatusItemContribution { id, order, region: .left/.center/.right, view: (ctx) -> AnyView }` | the status bar's three regions — a bottom accessory of the content split item, so the system draws its edge |
| `bottomBars` | `BottomBarContribution { id, order, make: (WindowContext) -> NSSplitViewItemAccessoryViewController }` | a bottom accessory of the content area, added **before** the status bar so it sits just **above** it (the path bar, where Finder has it: path bar, then the status bar at the window's bottom edge). The controller shows / hides itself with `isHidden` and then takes no room |
| `views` | `ViewContribution { id = PaneState.viewMode ("list","icon","column"), order, label, symbol, factory: (PaneContext) -> NSViewController, hidesPreviewPane, isHidden }` — register with **`app.addView(…)`** | a pane shows the view whose id is its `viewMode`; the toolbar's view switch lists them. A contribution with `factory: nil` is a dimmed *placeholder* (ViewSwitch registers icon/column that way); `addView` lets a real view with the same id replace it **whichever registers first** (features register in class-name order, so `ColumnViewFeature` runs before `ViewSwitchFeature`'s placeholder). `hidesPreviewPane: true` (set by the column view, which previews the selection in its own last column) means the preview pane must not show while that view is the active pane's view — the preview-pane story reads it; the ⇧⌘P state is kept for the other views |
| `paneOverrides` | `{ id, order, when: (PaneState) -> Bool, make: (PaneContext) -> NSViewController, matches?: (PaneContext) -> Bool }` | replaces a pane's view (search results, the unreadable-folder empty state). First match wins; `when` is a pure function of the pane state, `matches` may read anything observable through the context (the pane's `paneEntries.loadState`) — the pane re-evaluates both inside its `ObservationLoop` |
| `paneTops` | `{ id, order, make: (PaneContext) -> NSView }` | a strip above the view inside a pane (groups strip). `PaneViewController` pins it to the pane's width and turns its autoresizing constraints off: an `NSStackView` does not do that for a strip that is hidden when it is added, and the "Open here" bar then took the whole pane after Super Drop (SDF) |
| `entryFilters` | `{ id, order, filter: (PaneState) -> (([FileEntry]) -> [FileEntry])? }` | narrows what list views show (groups hide the folders they hold); `nil` = no filter. Applied in `PaneEntries`, before the sort |
| `previewRenderers` | `{ id, order, match: (FileEntry) -> Int, make: (FileEntry) -> NSViewController }` | the preview pane for a single selection; highest score wins (the earlier `order` on a tie), 0 = no; nobody claims it → the pane's own info card. See "The preview pane" below |
| `previewInfoRows` | `PreviewInfoRowContribution { id, order, label, priority, value: (FileEntry) -> .text / .folder(URL) / .tags([PreviewTagDot]) / nil }` | a row of the list under the preview's title ("Created", "Tags"…); the same `label` collapses to the highest `priority` that has a value (FS1 replaces the placeholder "Size  --" of a folder, T1 the baseline Tags row) |
| `previewSections` | `PreviewSectionContribution { id, order, when?(FileEntry), view: (WindowContext, FileEntry) -> AnyView }` | a block under the rows and above the buttons for the entry the pane describes — the seam for LB1's "Apps for this folder · Set apps for a folder…" (`when: { $0.isDirectory }`) |
| `previewActions` | `PreviewActionContribution { id, order, placement: .button/.more/.header, title, symbol?, when?, menu?, run }` | the action bar (`.button`; with `menu` it drops a menu: Open With), lines of its More… menu (`.more`), small icon buttons at the right of the pane's title, never over the content (`.header`: Open Full Size). Order: Open 10 · Open With 20 · Add to Drop Stack 30 (DS1) · Copy Path 40 · Show in Finder 50 |
| `inspectors` | `InspectorContribution { id, order, make: (WindowContext) -> NSViewController }` | a pane docked at the window's right edge as a native `NSSplitViewItem(inspectorWithViewController:)`; adopt `InspectorHosting` to get the item (`attached(to:in:)`). Only the preview pane uses it |
| `contextMenuItems` | `ContextMenuContribution { id, order, group, title: (ctx) -> String, when?, checked?, accelerator?, run }` | the native context menu (`ContextMenuBuilder`, delegated at the list). Same `group` = adjacent, groups separated by a divider. Group numbers (Finder-like, short): `open` 1–5 · `new` 10 (background menu only) · `file` 20–24 (Get Info, Rename, Duplicate, Compress, Share…) · `clipboard` 30–34 · `extras` 40–44 · `tags` 60 · `trash` 90 (always last). Put an item in the group it belongs to rather than inventing one |
| `commands` | `Command { id, order, title, keys: KeyChord?, extraKeys, menu: MenuPlacement?, symbol, when?, checked?, menuTitle?, menuHidden?, runWithoutWindow?, run }` | **the menu bar is built from the commands** (`MenuBuilder`): `menu: .go(group, order:)` etc. puts one in File / Edit / View / Go / Window with its `keys` as key equivalent, validated through `when`, checkmark through `checked`. A command without `menu` is run by the **KeyRouter** (`SuperExplorerApplication.sendEvent`) when its `keys` / `extraKeys` match (⌘↓ means Open and, since F1, Return means Rename — the first enabled command in `order` wins, and `file.rename` has `order: 50`; neither is a menu line). Toolbar buttons, the test driver (`command {id}`) and the future palette run the same command. `menuTitle` / `menuHidden` change the menu line with the window it acts on (⌘W reads "Close Tab" while there are tabs, "Close Window" otherwise; ⇧⌘W shows only with tabs — a hidden line has no key equivalent, so such a command also lists its chord in `extraKeys`); `runWithoutWindow` keeps a command enabled with no window open (File ▸ New Window) |
| `contextMenuItems` | `ContextMenuContribution { id, order, group, title: (ctx) -> String, when?, checked?, accelerator?, run, symbol?, enabled?, alternateOf?, lines? }` | the native context menu (`ContextMenuBuilder`, one shared path for every view — see "The right-click menu (C1)"). Same `group` = adjacent, groups separated by a divider. Group numbers = Finder's blocks (`ContextMenuGroup` in Core): `open` 1 (Open 1, Open With ▸ 2, Open in New Tab 3 / Window 4 — the tabs feature's —, Show Package Contents 5) · **`trash` 6 (Move to Trash — Finder puts it right under the open block, NOT last)** · `new` 10 (background menu only) · `file` 20 (Get Info 1, Rename 2, Compress 3, Duplicate 4, Make Alias 5, Show Original 5 — registered after Make Alias —, Quick Look 6) · `clipboard` 30 (Copy, Cut, Paste, Share) · `extras` 40–44 · `view` 50 (background menu: as Icons / List / Columns, Sort By ▸, Show View Options) · `tags` 60 — and after the last block the Services, which AppKit appends itself (never a contribution). Put an item in the group it belongs to rather than inventing one. `lines` = a submenu / several lines / a native `NSMenuItem`; `alternateOf: "<id>"` = the ⌥ alternate of that item (shown in its place while Option is held) |
| `settingsPanes` | `SettingsPaneContribution { id, order, title, symbol, view: () -> AnyView, willShow? }` | one toolbar tab of the Settings window (App menu ▸ Settings…, ⌘,); `willShow` runs each time the window is shown. General (10) and Sidebar (30) are `Features/Settings`; see "Settings (K2)" |
| `paneGestures` | `PaneGestureContribution { id, order, wantsScrollEvents(axis), scrollWheel(PaneContext, NSEvent) -> Bool, swipe(PaneContext, NSEvent) -> Bool }` | a trackpad gesture the pane's view did not use itself reaches the pane (`PaneViewController`), which offers it to these in order. Navigation's swipe between pages is the one so far (two-finger via `trackSwipeEvent`, which respects the user's trackpad setting; a `swipe(with:)` event is normally taken before any view sees it — see "The mouse's Back / Forward buttons (MS1)") |
| `folderActions` | `FolderActionContribution { id, order, title: (URL) -> String, when?(URL, WindowContext), run(URL, WindowContext) }` | a line of a **folder's** menu — what a path-bar crumb's right-click offers (`FolderMenuBuilder.menu(for:in:)`; a sidebar row or folder tile can reuse it). Open (10), Open in New Tab (20), Open in New Window (30) — N2's `WindowManager` —, a divider, Copy Path (90): orders below `FolderActionContribution.openBlockEnd` (50) are the open block |
| `overlays` | `{ id, order, make: (WindowContext) -> NSViewController }` | sheets / modals / Quick Look over the window; each manages its own visibility |
| `titleBarItems` | `TitleBarItemContribution { id, order, make: (WindowContext) -> NSView }` | views at the **right end of the title bar's tab row** (`TabStripView.trailingItems`, left to right in `order`); every window's strip makes its own instance, tabs shrink to leave room, the rest of the row still drags the window. A view that has nothing to say sets `isHidden` (it then takes no room) and sets `superview?.needsLayout = true` when its size changes. The update capsule (X19) is the one so far |
| `testState` | `{ id, order, provide: () -> Any }` | what the feature adds to the driver's `state` answer under `features.<id>` (JSON-compatible values only). Give every feature with visible state one, so its e2e asserts on state, not only on pixels |

**Edit ▸ Cut / Copy / Paste for files are commands too.** Those menu lines are responder-chain actions (`cut:` `copy:`
`paste:`): a text field that is being edited answers them natively. When a file view has the keyboard, nothing in the
chain does, and the action reaches the window controller (`Shell/BrowserWindowController+EditCommands.swift`), which runs
the command `edit.cut` / `edit.copy` / `edit.paste`. So the clipboard feature registers those three ids **without `menu:`
and without `keys`** (the Edit menu already has the lines and ⌘X ⌘C ⌘V) and they work in the list, the icon grid and the
columns alike — no view implements `copy:`. A line is dimmed while its command is missing or its `when` says no.

```swift
app.commands.add(Command(id: "edit.copy", title: "Copy", when: { !$0.selection.isEmpty }, run: { Clipboard.copy($0.selection) }))
```

The **KeyRouter only routes keys of a browser window that has no sheet** (and never during a modal session or while a
text field is edited): Return in an alert, a sheet, Settings or an open panel belongs to that window, not to "Open".

`KeyChord("cmd+shift+.")` parses the spec the menus and the driver share (`cmd`/`command`, `shift`, `opt`/`alt`,
`ctrl`; keys: a character, or `up down left right return enter escape tab space delete`).

Commands that exist now (ids are stable — tests use them): `go.back` ⌘[, `go.forward` ⌘], `go.enclosing` ⌘↑,
`file.open` ⌘O (+ ⌘↓; its Return / Enter fallbacks are shadowed by `file.rename` while anything is selected), `go.home` ⇧⌘H, `go.desktop` ⇧⌘D, `go.documents` ⇧⌘O, `go.downloads` ⌥⌘L,
`go.applications` ⇧⌘A, `go.to-folder` ⇧⌘G (Finder's sheet), `go.edit-path` ⌘L (the path bar becomes a text field in place; the sheet when the bar is hidden), `view.toggle-hidden` ⇧⌘., `view.toggle-path-bar` ⌥⌘P. FS1 added `view.show-folder-sizes` ⌥⌘S (View ▸ Show Folder Sizes). N2 added `tab.new` ⌘T, `tab.close` ⌘W, `tab.next` ⌃Tab / ⇧⌘], `tab.previous` ⌃⇧Tab / ⇧⌘[,
`window.new` ⌘N, `window.close` ⇧⌘W, `file.open-in-new-tab`, `file.open-in-new-window`. F1 added `file.new-folder` ⇧⌘N, `file.new-text-file` ⌥⌘N, `file.new-markdown-file`, `file.rename`
(**Return / Enter**, no key equivalent — Finder's: Return renames, ⌘O / ⌘↓ open), `file.duplicate` ⌘D, `file.trash` ⌘⌫, `edit.copy` / `edit.cut` / `edit.paste` (no `menu`, no `keys`: reached
through the Edit menu's standard items, see above) and `file.move-here` ⌥⌘V. SB1 added `favorites.add` ⌃⌘T (File ▸ Add to Sidebar), `favorites.remove` and `volumes.eject` ⌘E
(File ▸ Eject). P1 added `preview.toggle` ⇧⌘P (View ▸ Show / Hide Preview, titled with `menuTitle`), `preview.zoom-in` ⌘+, `preview.zoom-out` ⌘−, `preview.zoom-fit` ⌘9 and `preview.zoom-actual` ⌘0 (they act on the preview pane's image; while the X17 viewer is key they act on the viewer). X17 added `imageviewer.previous` / `next` / `first` / `last` (Go ▸ Previous / Next / First / Last Item, viewer only) and `imageviewer.filmstrip` (View ▸ Show / Hide Filmstrip, viewer only). ST1 added `view.toggle-status-bar` ⌘/ (View ▸ Hide / Show Status Bar). V1 added `view.as-icons` ⌘1, `view.icons-bigger` / `view.icons-smaller` and `icon-view.sort.*` (icon view only; the header's sort pull-down). V3 added `view.as-gallery` ⌘4 (View ▸ as Gallery). V2 added `view.as-columns` ⌘3. (`state.app.commands` lists every registered id). S1 added `search.focus` ⌘F (Edit ▸ Find), `search.cancel` Esc (only while searching), `search.scope.subfolders|folder|mac` (Edit), `search.skip-heavy` and `search.reveal` ⌘R (File ▸ Show in Enclosing Folder; also first in the right-click menu of a hit). G1 added `groups.new` ⌃⌘G (File ▸ New Group with Selection; also in the right-click menu). C1 added `file.show-package-contents`, `file.show-original` ⌘R, `file.make-alias` ⌃⌘A and `edit.copy-pathname` ⌥⌘C (the ⌥ alternate of Edit ▸ Copy). P2 added `preview.text.toggle-markdown` (View ▸ Show Markdown Source / Show Rendered Markdown) and `preview.text.find` (find in the previewed text; no menu line and no key). I2 added `file.share` (File ▸ Share…) and `file.compress` (File ▸ Compress “name” / Compress 3 Items).

**A real view and the view switch's placeholder:** features register in class-name order, so a real `views` contribution may arrive
before `ViewSwitchFeature`'s dimmed placeholder with the same id (`IconViewFeature` < `ViewSwitchFeature`). `AppRegistry.addView`
therefore ignores a placeholder when a real view with that id already exists.
**A sheet is modal for its window:** while a window has an attached sheet no command with a menu line or a shortcut runs for it (`CommandDispatcher.isEnabled`; driver-only commands such as an alert's button presses still do, and so does an app-wide command that needs no window — one with `runWithoutWindow`, File ▸ New Window — as in every document app) — the menu dims and ⌘↑ typed into Go to Folder's field leaves the folder alone. The KeyRouter never routes a key of a window with a sheet anyway, so Q1's `quicklook.escape` behind a sheet is the sheet's Esc.

### The context objects

- `WindowContext` — one window: `model` (BrowserModel), `registry`, `services`, `window`. Contributions that
  build views/items get it.
- `PaneContext` — `window` + a `paneID`: what a *view* works for (`pane` is the live `PaneState`).
- `CommandContext` — `window` + `paneID`: what a *command / context-menu item* runs against: `pane`, `path`
  (the pane's folder), `selection: [FileEntry]` (the entries the pane shows that are selected, in display order),
  `model`, `registry`, `services`. `ctx.model.navigate(ctx.paneID, to: url)` works.
  Get one with `windowContext.commandContext(paneID:)` (default: the active pane).

### Model: tabs → panes

`BrowserModel` (`Model/`, `@Observable`) is a thin wrapper over the pure `BrowserState` (Core; the navigation rules
and their unit tests live there). One model per window: `tabs[] → panes[] → PaneState { path, history +
historyIndex, selection [URL], anchor, viewMode, sort, showHidden }`. Actions (all take a `PaneID`):
`navigate(_, to:, select:, replace:)` (to the current folder adds no history), `goBack / goForward / goUp`
(**`goUp` leaves the folder you came from selected**), `setSelection(_, _, anchor:)`, `setViewMode`, `setSort`,
`setShowHidden`, `activatePane`. **A tab is a native window tab, i.e. a window controller with its own `BrowserModel`** (N2):
the model's `state` holds exactly one `TabState` — the panes of that tab (its `layout` and `split` sizes: see "Split panes") — and `BrowserModel.openTab`
/ `BrowserState.openTab` are not used by the shell (new tabs are new controllers, see "Windows, tabs and the session").
Selection is a list of normalised file URLs (`PathUtil.normalize`), not row indexes.

- **History remembers how a folder was left (N1).** `PaneState.historyMemory` runs parallel to `history`: the selection (and
  anchor) of every entry is saved as the pane leaves it, so **Back / Forward bring a folder back with its selection**
  (`go(to:)`, the Back / Forward buttons' menus, jumps straight to an entry); a new entry, a `replace` and the oldest entries past
  `PaneState.historyLimit` (200) take their memory with them. **Scroll position** goes through a view seam: a pane view that scrolls
  conforms to `ScrollStateful` (`saveScrollState() -> ScrollState?`; `Shell/PaneViewController.swift`) — `BrowserModel` asks it just
  before the pane leaves a folder and keeps the answer in the entry (`PaneState.rememberedScroll`). On the way back the view feeds
  its updates to a `ScrollRestoration` (Core): `folderChanged(to:remembered:viewMode:)` then `settle(rowsAreIn:)` hands back **once**
  `.state(saved)` (scroll back) or `.top` (a fresh folder — or Up — starts at the top and then shows the selection); while
  `isPending` the view must not scroll the selection into view itself. **A view that makes room for another one in the same folder leaves its place there too** (X28,
  `BrowserModel.viewMakesRoom`: the user chose another view, a search shows its results), so the folder comes back exactly as it was; and a remembered place counts only while
  the same items are selected (`rememberedScroll`): the memory of an entry Back once brought used to send a list that was made anew much later to the place of that time. A view is
  filled in `viewDidLoad`, before it has a size: it applies its first scroll when it has room, and once more a turn later (`waitingScroll` in the list and the icon view).
  **A folder that gets another name, or is away for a moment, keeps its place as well** (X28, `BrowserModel.staysWhereItIs`: asked before a pane follows a move, and when a listing that showed files fails). `ListViewController` and `IconViewController` both do it — copy either for the
  column view (a view that cannot honour another view's anchor ignores a `ScrollState` whose `viewMode` is not its own; the icon grid
  lays itself out before it reads a tile's frame: `layoutSubtreeIfNeeded()` after `reloadData()`).
- **Observe, don't poll.** SwiftUI reads the model directly. AppKit code follows it with `ObservationLoop` (a
  `withObservationTracking` re-armed on the next main-actor turn): `loop = ObservationLoop { [weak self] in self?.update() }` —
  the closure runs now and again whenever an `@Observable` property it **read** changes, so read what you need inside it and
  push it into the AppKit view there. Keep the loop in a property of its owner (capture the owner weakly) and `cancel()` it on teardown.
  **A loop must never change what it reads, nor two loops what the other one reads (X28)**: they keep each other going for as long as the app
  runs. The "Open here" bars did (one shared cache of 64 folders: a bar's read pushed another bar's folder out, whose bar read it again…) — a
  core for days and 40 GB. So a cache that views follow must forget WITHOUT anything a view reads changing (`LauncherFits`: an object of its own
  per folder, held by who shows it), and a write is skipped when the value is the same (`activatePane`). `ObservationLoop` (Core, `Observing/`)
  counts its runs by the place in the code that made it (`features.loops` = `{runs: {"SuperExplorer/ListViewController.swift:178": 12}, total,
  slowed}`); `X28_QuietTests` brings the app into a day's work and asserts that NOTHING runs for five seconds — a new store or cache that views
  follow is covered by it as soon as the test's fixture uses it. As a last resort `LoopFuse` (Core) slows a place that has taken 20 % of the main
  thread for two whole minutes down to 3 % and writes it to the log (category `updates`); it is a fuse, not a fix.
- **A pane's entries** are `model.paneEntries(paneID)` (`PaneEntries`): `entries` (filtered by `entryFilters` and
  `showHidden`, **Finder-sorted** by `pane.sort`), `loadState` (`.loading / .loaded / .message(text, code)`). A list view
  reads `entries` and pushes the user's selection back with `setSelection` (NSTableView's
  `selectionIndexesForProposedSelection` does it synchronously, so the model is never a tick behind).
  **The selection never names a row the pane does not show:** selected paths that vanish from disk are pruned by the next
  fresh listing, and an entry the pane stops showing (hidden files turned off, an `entryFilters` filter) leaves the selection
  at once. A selected path the listing does not have *yet* (`navigate(select:)`, Up, a file just created) is kept until a
  fresh listing decides. `PaneEntries.display(raw, for: pane)` is the same hidden → filters → sort pipeline for a view that
  lists other folders than the pane's own (parent columns).
- **Sorting** (`FinderOrder.sorted(_, by: SortSpec, foldersFirst: false)`): `localizedStandardCompare`, so
  "file2" < "file10", case/diacritics-insensitive, **folders mixed with files** (Finder's default; Hap's too).
  Packages sort with the files. A size `nil` (a folder) sorts first ascending.
- **Packages are files (Hap's Q2.1).** A directory with a package extension (`.app`, `.xcodeproj`, `.bundle`… — the list
  in `Packages.swift`, by extension only) is listed `isDirectory: false, isPackage: true`, opens with NSWorkspace,
  counts and sorts with the files, is never entered. Use `entry.isDirectoryOnDisk` where the question is "is this a
  directory on disk?". Hidden = dot-files (flag `isHidden`); the list hides them unless `showHidden`.

### Directory service (`Services/`)

`AppServices.shared.directories` (`DirectoryStore`) hands out one **`DirectoryListing`** per folder (LRU of 40;
stale-while-revalidate: a revisited folder shows its old entries at once and re-lists in the background).
After a file operation `directories.refresh(folder)` lists a shown / cached folder again at once (FSEvents would say so
~150 ms later anyway); `directories.cached(folder)` is the listing if there is one, never a new one.
**An entry's URL is always `<the folder as the pane names it>/<name>`** (`entry.url.parentFolder == pane.path`): Foundation
lists a folder reached through a symlink with resolved paths (`/tmp/x` → `/private/tmp/x/…`, a linked `~/Projects`), and
then a pane's rows, selection and `entry:` identifiers named another path than the pane — `DirectoryLister` puts the
asked-for folder back, and listings are cached by that path (two panes at `/tmp/x` and `/private/tmp/x` have a listing
each and share ONE FSEvents stream, which goes by real path).
A pane subscribes (`listing.subscribe { … }` → cancel on unbind; **`subscribe` lists the folder again — a listener that only follows a folder a pane already shows passes `refreshing: false`**, or every such listener reloads the pane's tiles and asks Quick Look for every thumbnail twice: T1's tags did, `followingTagsDoesNotRelist` and V1's thumbnail request count caught it. A listener of a folder that MAY be on screen — the preview pane's folder card counts the folder you are in, or a selected subfolder nobody shows — passes `refreshing: !listing.isKeptCurrent`: `isKeptCurrent` = the folder is watched and a listing started under that watch, so the pane's listing and watch are shared and only a folder nobody keeps current is listed for the listener; `P1_PreviewPaneTests.theFolderCardSharesThePanesListing`); the **ref-counted FSEvents watcher**
(`DirectoryWatcher`, per-folder stream, 150 ms latency, file-level events, events filtered to the folder's direct
children, `WatchRoot`) runs while someone is subscribed, so an external create / rename / delete shows within ~0.5 s
(measured 0.06 s). Two things bit us — both have tests: FSEvents reports **`realpath`** (`/private/tmp/x`), so the
watcher must compare real paths (`URL.realPath` = POSIX `realpath`; `resolvingSymlinksInPath()` strips `/private`
again!), and a brand-new stream is blind until it is live, so a listing re-checks the folder's `stat` mtime once ~0.5 s after
its first listing and lists again if it moved (`DirectoryVerify`, Core; Hap's `directoryVerify`). The check uses `stat(2)`,
not `URL.resourceValues` — a `URL` object caches what it read, so the second ask would return the first answer.
`SE_WATCH_START_DELAY_MS` (e2e only) starts each stream that late so a test can change a folder while it is blind. Never rely on `URL.standardizedFileURL` either — it rewrites `/private/tmp` to `/tmp`; use
`PathUtil.normalize` / `URL.fileNormalized`.
Listing runs off the main thread (`@concurrent DirectoryLister.list`).
**Big folders:** the list is a view-based `NSTableView`, which only creates the rows on screen; a list view that may show
thousands of entries must stay windowed — never build a view per entry.

### File operations, clipboard and the journal (F1)

`SuperExplorerCore/FileOps/` is pure and unit-tested on real files (`FileOperationsTests`): `FileNaming` (paste "name 2", duplicate "name copy" /
"name copy 2", "untitled folder", Finder's illegal names — `/` and `:` —, the "change the extension?" question), `FileOperations`
(`paste` copy / move, `duplicate`, `newFolder`, `newFile`, `rename`, `trash` — blocking functions that return **values**, never throw at the caller),
`CopyEngine`, `FileOpFailure` + `FileOpMessages` (failures in plain words), `ClipboardPlan` (cut → move, Finder-compatible).
**Never overwrites, by construction**: a name is taken by an atomic system call (`renamex_np(RENAME_EXCL)`, `mkdir`, `open(O_EXCL)` → `EEXIST` → next
number), a copy is made under a hidden `.se-copy-<operation id>-…` folder inside the destination and renamed onto the first free name (so nothing half-written
shows; an `entryFilters` contribution keeps that folder out of every list, hidden files shown or not). The working folder is removed whatever happens; if the app
dies first, the `StagingLedger` (`<userData>/staging.json`: one entry per operation, written before the first working folder exists) knows of it and the next launch
removes exactly that folder (`sweepLeftovers`, off the main thread; never another live process's). A move across disks is copy → `isCompleteCopy` → delete; any doubt
keeps the original. The app side runs them OFF the main thread (`FileOpsRunner`), records the result in the journal, selects the new items (Finder does) and shows
failures as `NSAlert` sheets (`FileOpAlerts`: "You can’t paste “Alpha” here because a folder can’t contain itself." / "“a.txt” couldn’t be moved to the Trash." + why).

- **Copies keep everything Finder keeps — measured (2026-12), not assumed.** `FileManager.copyItem` on this macOS is `copyfile(3)` with `COPYFILE_ALL`: it keeps
  data, Finder tags (`com.apple.metadata:_kMDItemUserTags`) and every other xattr, resource forks, quarantine, ACLs, the hidden flag, creation + modification
  dates, permissions, links as links, and on APFS a copy is a `clonefile` (300 MB in 0.2 ms, no extra space). So there is no `copyfile` code: `CopyEngine.copy`
  is one call to it — **and it is the only place bytes are copied** (TR1 made it `copyfile(3)` itself with a status callback — still `COPYFILE_ALL`, so everything below
  holds — to count bytes and cancel; see "Transfers (TR1)"). Proven with real xattrs, a tag, a
  fork, flags, an ACL and old dates in `FileOperationsTests` and, through the app, in `F1_FileOpsTests.copiesKeepWhatFinderKeeps`.
  A copy that carries a lock (`uchg`, a read-only folder) lifts it for the final rename and puts it back; an ACL that denies delete makes the rename refuse, so that
  one copy goes straight to the name instead.
- **`FileJournal` (`Services/FileJournal.swift`, `AppServices.shared.journal`) is the seam for Wave 2.** Every operation that moves, copies, renames, creates or
  trashes files ends with `journal.record(op, items: [JournalItem(from:, to:)])` (ops: `copy move rename duplicate newFolder newFile trash`; a trash item's `to` is
  where the Trash put it — what a put-back needs) and the journal posts ONE `FileJournal.didRecord` notification (`note.journalEntry`). U1 (undo) builds on the
  entries and records its own replays with `isReplay: true`; "follow moved folders" rebases paths for `.move` / `.rename`; TR1 (transfers) records through the same call, once per finished paste / duplicate. **A new
  file operation in the app must call `record`.** In memory, last 200 entries; the test driver shows them in `features.fileops.journal`.
- **What an operation brings is selected by `Arrivals` (X28, `Features/FileOps/Arrivals.swift`), and only while the user has picked nothing else.** Make one in the same turn as the
  user's action, `await arrivals.select(landed, in: folder, pane: ctx.paneID)` after the work (`pane: nil` = every pane that shows the folder: a drop). A big copy takes minutes: when it
  was over the selection jumped to the copies, and a ⌘⌫ meant for the file picked meanwhile hit them; a click on another file — one way to finish a name — was undone by the very
  rename it had ended. `BrowserModel.picks(in:)` counts what the USER selected; whatever selects or lets go on its own passes `setSelection(…, byUser: false)`. Never over a search
  or a tag's list (the pane would select what it does not show). A new operation uses it, never `ListingWaiter` + `setSelection`.
- **The clipboard is the system pasteboard** (`ClipboardState`): ⌘C writes file URLs (one pasteboard item each, what Finder writes and reads), ⌘V reads whatever file
  URLs are there — from Finder too. ⌘X writes the same and marks the items cut (`CutMark` + the pasteboard's `changeCount`): they are drawn faded until a ⌘V moves them;
  a ⌘C in another app in between turns that ⌘V into a plain copy and clears the mark. ⌥⌘V (Edit ▸ Move Item Here) moves what ⌘C copied. After a move the stale URLs
  leave the pasteboard. **Dimming seam:** a row / tile asks `ClipboardState.shared.isCut(url)` and repaints on `ClipboardState.cutMarksDidChange` (the list does it as a **row style**,
  `clipboard.cut` in `ListViewFeature`, so a cut and any other row style share one mechanism — see "The list view"; the icon view's tiles use `ClipboardState.cutAlpha` directly).
- **Edit ▸ Cut / Copy / Paste** are the foundation's responder-chain seam (`Shell/BrowserWindowController+EditCommands.swift`, see "Contribution points"): the
  clipboard feature only registers `edit.cut` / `edit.copy` / `edit.paste`, and their `when` dims the menu lines.
- **Rename in place — the seam `PaneViewController.beginRename(_ url:)`**: it hands the request to the pane's view if it conforms to `RenameableContent`
  (`Features/FileOps/RenameSeam.swift`; `ListViewController` does, the icon / column views add the same). A view only gives `InlineRename.begin(field:entry:restoreFocus:context:)`
  the text field that shows the name; the rest is shared: the field turns into an editable one with the name WITHOUT its extension selected (`FileNaming.baseNameLength`),
  Return commits, Esc cancels, Tab / ⇧Tab and a click elsewhere commit, then `FileOpsRunner.finishRename` applies Finder's rules — an empty name puts the old one back, `/` or `:` are
  refused with a sheet and the field comes back with what was typed, a changed / dropped extension asks "Are you sure you want to change the extension…?" ("Keep .pdf" is the default button, as in Finder, "Use .txt" the other),
  a name that begins with a dot asks first when hidden files are not shown (the item would vanish; Finder refuses such a name, we ask: "Use Dot" / "Cancel"), a
  taken name says so. Triggers: Return / Enter and File ▸ Rename (`file.rename`), the slow click (`SlowClickRename`: one local event monitor; a view gives the name's
  hit-test through `EntryNameHitTesting`, the decision is `RenameArming` in Core: also, the files must have had the keyboard in the key window BEFORE the click — one that comes back from the terminal or from another window only means "here", X28), ⇧⌘N / ⌥⌘N (the new item is selected, then renamed). `WindowContext.beginRename(url, in:)`
  starts one from anywhere.
  **A name that opens later than it was asked for asks again whether the user is still there (X28)**: the slow click opens it after the double-click interval, a new item's
  once it is listed (up to 2 s). By then a key may have taken the user to the terminal, the other pane or the search field, and the name would take the keyboard back from
  there: `SlowClickRename.filesHaveTheKeyboard` and `PaneContext.mayEditName(of:)` say no. Only a refused name (`InlineRenameDraft`: kept 3 s, used once) comes back
  wherever the user is, as in Finder: a sheet has just told them. (A local event monitor does not hear of a key that `KeyRouter` took — Tab, Space,
  Return, ⌃Tab: `sendEvent` returns before AppKit asks the monitors. Never cancel something "at the next key" with a monitor alone.)
  **A name that is being typed stays with its file until the user ends it, and is kept however they go on (X28; `X28_NamesTests`).**
  - *The user goes on:* `BrowserModel.onDeparture` runs before every way of going somewhere (a row or a tag of the sidebar, Back, Forward, Up, a history menu, another view) and
    `PaneAreaViewController` ends the editing there — in ONE place: left to the reload that follows, the list and the icon view threw the name away and the gallery's field stayed open over
    the next folder. A press beside the field ends it before the press is handled (`PaneActivation`; a control — a scroll bar, a chip — does not), so it also ends in the parts that
    take no keyboard (the gallery's big picture) and before a right-click builds its menu.
  - *…in the very turn in which a view has parked the name* (the tile was scrolled away, a column reloads): there is no editor to end, so `SplitActions.finishEditing` asks
    `InlineRename.leaveParked` first; who goes on with a parked name asks `isWaiting`. Nothing is written to the field of a parked session: it may show another file by then.
  - *The pane goes by itself* (a `cd` in the terminal beside it): `BrowserModel.onTakenElsewhere` keeps the name that is being typed in THAT pane.
  - *Something else happens:* the view parks the session and goes on. `InlineRename.suspend(in:)` / `resume(_:)` for a view that is only moved (the split is arranged anew because the shell
    beside it ended — AppKit calls `viewDidAppear` again for it), `suspend()` / `resume(_:on:)` for a reload. Two traps: a field that still holds its old editor must `abortEditing()`
    while the session is parked, or taking the keyboard back ends the old editing and saves half a name; and a parked session is `leave`d (kept), never resumed, when the user has gone elsewhere.
- **Trash**: `FileManager.trashItem(at:resultingItemURL:)` (the resulting URL goes in the journal), never the home folder, a volume or the startup disk; Finder's
  "move to trash" sound as an `AudioServices` system sound, which macOS itself silences when System Settings turns interface sounds off (`TrashSound` reads no preference). Under e2e `SE_TRASH_DIR` replaces the real Trash (`Trasher.folder`).
- **Driver seams** (`features.fileops`, `features.clipboard` in `state`): `journal`, `alerts` (everything said), `alert` (the sheet that is up: title, detail, buttons — the
  driver cannot click a sheet, so the commands `fileops.alert.button-1…3` press its buttons), `rename` (path, the field's text and selection, its `frame` in the window and `inSight`: a tile of the
  icon view is one accessibility element, so `elements` does not list the field in it; X28), `contextMenu` (what the
  right-click menu holds for the active pane — the real one is modal), `trashSounds`, `dimmed` (rows drawn faded), `cut`, `pasteboard`.
- Context-menu groups used: `new` 10 (background only: New Folder / Text File / Markdown File), `file` 20 (Rename 2, Duplicate 4 — Finder's order, gaps for Get Info 1 / Compress 3),
  `clipboard` 30 (Copy, Cut, Paste Item), `trash` 6 (`ContextMenuGroup.trash`: Move to Trash sits in Finder's top block — C1). File menu groups: 5 new items, 10 open, 20 rename /
  duplicate, 40 trash. `features.fileops.contextMenu` is the WHOLE right-click menu for the active pane's selection, built on each poll as a right-click builds it (`ContextMenuBuilder.build(for:)`, no popup counted; `outline` format) — other stories read their lines there; `features.contextmenu` is what the last real right-click built.

### The list view (L1: `Features/ListView/`, Core `ListColumns` / `ListViewSettings` / `RowSelection` / `NameFolding+TypeSelect` / `FastOrder` / `EntryPipeline` / `BulkListing`)

Finder's list on a stock view-based `NSTableView` (`.inset`): sort descriptors with the header indicator, resizable / reorderable columns,
a blank **filler column** last (it takes the width the real columns leave, so the table always fills the window: a press right of the last
column is a press on the table — `fitFiller()` sets it by hand, `columnAutoresizingStyle` is `.noColumnAutoresizing`).
- **Sorting.** A header click sets `pane.sort` (`SortKey`: name, dateModified, dateCreated, dateLastOpened = access time, dateAdded, kind,
  size); the same header again reverses; the first click is Finder's direction (`SortSpec.firstClick`: A→Z for Name / Kind, newest / biggest first
  for dates / Size). Commands `list.sort.<key>` do the same from the menu. Order is `FinderOrder` (`localizedStandardCompare`); from 16 entries on
  (X28; it was 2000, and a folder of 1,500 files was sorted the slow way on the main thread each time something in it changed)
  `FastOrder` sorts by an ASCII comparator and then the exact pass fixes any difference, so the result is **always exactly Finder order**.
- **Columns.** Ids in `ListColumnID`: `name date created opened added kind size tags` (Tags: T1's `TagsListStyle` fills it). Right-click a header for
  Finder's column menu — its lines in Finder's order (`ListColumnID.headerMenu`: Date Modified, Date Created, Date Last Opened, Date Added,
  Size, Kind, Tags; no line for Name, which cannot hide) — whose lines run the commands `list.column.<id>`; a divider drag resizes, a double-click on it fits the widest
  name (`ColumnFit`), a header drag reorders (`ListColumnLayout.allowsMove`: Name stays first). A name that is cut off has its full text as a tooltip.
- **Per-folder memory** (settings namespace `list-view`, `ListViewSettings`, `ListSettingsStore.shared`): each folder keeps its own sort and column
  layout; a folder you never touched starts with the **last used** ones. LRU of 5000 folders, `rebase(from:to:)` follows a renamed folder.
  `FolderMemoryController` (an overlay) applies the remembered sort when a pane arrives in a folder and records user changes; writes are
  immediate except column widths (debounced) and everything is flushed at quit.
- **Selection and keys** (as Finder): click, ⌘-click, ⇧-click, ⌘A, arrows, ⇧-arrows; **⌥↑ / ⌥↓** select the first / last row; **Home / End / Page Up /
  Page Down only scroll** (the selection stays); typing selects the first name that starts with the text — and **the nearest name when none does**
  (X14, "Type to select in every view" below) — **ignoring case and accents**
  (S1's `NameFolding` — the one folding of the app, so type-to-select and search agree; the prefix part is `NameFolding+TypeSelect`:
  "resume" finds "Résumé", NFC or NFD), scanning from the top each time, and a name that matches *as typed* beats one that only matches
  without its accents. The model's `pane.anchor` is the ⇧ anchor (`RowSelection.anchor`); the list reads ⇧ from `ListTableView.handlingModifiers`
  (the event the table is handling), not `NSApp.currentEvent` (stale for events the driver hands to the window). **Only a row's icon and
  name ARE the file** (MS1, as Finder): a press anywhere else — empty space, the empty rest of the NAME cell, the other columns — and a
  drag of 4 pt draws a **selection rectangle**, so a drag there never carries a file by mistake. The name cell says which part is which
  (`FileNameCell.isOnFile`, `EntryCells.swift`: from the icon's left edge to the end of the name's text; a new name-column cell adopts it,
  as S1's `MarkedTextCellView` does — a snippet under the name is background) (`ListTableView.trackRectangle`; ⌘ toggles, ⇧ adds, Esc cancels, it autoscrolls;
  drawn in the neutral grey of Finder's and the icon view's rubber band, never the accent colour — that vanishes on the rows it selects). A plain press beside the name of
  an unselected row selects the row on the press, without waiting for the release to rule out a drag.
  **`ListTableView` must never override `mouseDown(with:)`** — an `NSTableView` subclass that does (even one that only calls `super`) gets AppKit's older
  click handling for every press (measured on macOS 27: a ⌘-click selects on the press, and the second press of a ⌘-double-click toggles the row off
  again, so N2's ⌘-double-click on a file opened the rest of the selection). A press that may start a rectangle is routed by hit-testing instead: while a
  left mouse-down is dispatched, `ListTableView.hitTest` answers with a private `PressCatcher` subview for such presses; the catcher runs the rectangle, a
  press that was only a click goes on to the table's own `mouseDown`, and the second press of a double-click there opens the selection through
  `doubleClicked` (the same as `doubleAction`). Every other press — the name cell, a control in a cell — is the stock table's, untouched. (A local event
  monitor that ran the rectangle before the window saw the press was tried: AppKit stopped dispatching events after a double-click through it.)
  Code that hit-tests under a press (N2's `CommandDoubleClick`, F1's slow-click rename) must walk up to the table and ask it for the row — the hit
  view may be the catcher or the table itself, never a row; `CommandDoubleClick.entryURL(under:in:)` does.
  **D1 (drag and drop):** a press on the *name* cell goes straight to the stock table, so a file drag needs only the data-source methods —
  `tableView(_:pasteboardWriterForRow:)`, `validateDrop`, `acceptDrop` in an extension of `ListViewController` in D1's own file, plus
  `table.registerForDraggedTypes` / `setDraggingSourceOperationMask` — nothing in `ListTableView` has to change; the other cells keep drawing the rectangle.
- **Live update.** A refresh is a diff (`ListDiff.between`: common prefix / suffix + `CollectionDifference` on the middle, ≤ 3000 changed): rows are
  inserted / removed / reloaded in place, so the selection, anchor and scroll position stay and nothing flickers; a different folder or a re-sort that moved
  everything `reloadData`s and puts the selection back from the model. **The model may select what the folder does not list yet** (a rename: the pane follows the
  journal at once, the listing comes some milliseconds later): `syncSelection` leaves the rows as they are and selects it when it comes (`needsSelectionRestore`, X28).
  It used to take the empty answer for the whole one: after every rename in the list no row was highlighted and ↓ went to the top.
- **Big folders** (measured, 100,300 entries, debug build; numbers are in the L1 report): `getattrlistbulk` listing (`BulkListing`) ≈ 0.2–0.3 s. It answers
  **only on APFS and HFS+**, and returns `nil` — the caller then lists with `FileManager`, as before L1 — for every other volume (exFAT / FAT / SMB / NFS: the raw
  call also returns the AppleDouble `._name` files that `FileManager` and Finder never list — measured on exFAT, 6,024 names for 3,012 files), a folder it may not
  open, a read that fails (`EINTR` is retried), an entry the kernel reports an error for (`ATTR_CMN_ERROR`), a name that is not UTF-8 or a record that does not fit
  its buffer. It reads the Finder flags too (`ATTR_CMN_FNDRINFO`): a folder with the bundle bit is a package, a file with the alias bit has the Kind "Alias" whatever its
  extension. A name the kernel hands back twice because the folder changed mid-read is listed once. `BulkListingTests` compares both routes field for field on a mixed
  folder (NFD / NFC names, a line break in a name, 255 bytes, links, aliases, packages, hidden flags) — and on any folder you name: `SE_TEST_LISTING_DIR=<path> swift
  test --filter CoreTests.BulkListingTests` (a mounted volume, a 100,000-file folder; it prints both times). **A field added to `FileEntry` is set on BOTH
  routes** (`DirectoryLister.entries(from:in:)` and `entry(for:listedIn:)`) and compared in `expectSameEntries` — C1's `isAlias` is
  `!isSymlink && raw.finderFlags & BulkListing.aliasFinderFlag != 0` there, with C1's Kind rule for links (a link to a folder says "Alias" too); the *Kind* text is resolved once per extension / UTI under a budget (`KindResolver.Session`) — never
  `localizedTypeDescription` per file; filter + sort run **off the main thread** from 3000 entries (`PaneEntries.backgroundThreshold`, `EntryPipeline.prepareInBackground`,
  ticketed so a stale result is dropped — and a result's "nothing changed" only counts while the rows it was compared with are still the rows on screen
  (`entriesVersion`), and a selection check whose result was dropped or overtaken by the user is owed to the next result (`owedPrune`)); ⌘A pushes the selection as one array equality (`setSelection(..., normalized: true)` skips 100k path normalisations).
  `ctx.selection` (`BrowserModel.selectedEntries`) is cached per pane (entries version + the selection array), because every menu validation and every command's `when`
  asks for it on each key press: with 100,300 rows selected an uncached answer cost ~0.3 s a time. A `when` may use it freely; per-entry work in a `when` is still a bug.
  (The cache reads `entries` on every call, hit or not, so an observer of the selection — Q1's panel — also hears when the selected files change on disk.)
  **Selection ↔ rows go through `PaneEntries.index`** (`EntryIndex`, Core: URL → row, built off the main thread with a big listing, lazily for a small one): one
  lookup per selected item — a pass over the rows hashed 100,000 URLs (~50 ms) on every arrow key. ⌘A is recognised as `RowSelection.isWholeList` (identity
  compares in Core), and a whole-list selection follows a re-sort in the new order (`EntryPipeline.Output.reorderedSelection`). Type-to-select scans in Core
  (`NameFolding.nearestMatch` → `firstMatch`) and folds Latin letters with accents letter by letter without Foundation (`latinPrefixMatch`, checked against `fold` for
  every letter U+00C0–U+024F). **Main-thread stalls** (the longest stretch without a frame, `MainThreadStalls`, measured with nobody polling the app) on
  100,300 entries: see the L1 report / `L1 STALL` lines of `L1_BigFolderTests`.
  The Core target is built `-O` even in debug (`Package.swift`) so a debug app measures like release. A new place that lists many entries must use
  `BulkListing` / `EntryPipeline`, never `contentsOfDirectory` + per-file resource values.
- **The API other stories use** (`ListViewAPI.swift`; `ListViews.handle(for: paneID)` is `nil` while the pane shows another view):
  `scrollState` (get / set a `ListScrollState`: top entry + offset, survives re-listing — N1 saves it on Back / Forward), `reveal(url)`,
  `refreshRowStyles()` (in place: no reload, so a name being edited and the selection are untouched; every row the table holds, also the ones it keeps ready
  just off screen). **Rename in place has ONE seam, F1's** — `RenameableContent.beginRename(_ url:)`, which this controller conforms to (`InlineRename`, real
  rename rules; it survives a reload, `updateRows` suspends / resumes it); the list has no rename API of its own.
  **Row styles — how a feature decorates rows without touching the table:**
  `ListViewHooks.shared.rowStyles.add(ListRowStyleContribution(id:, order:, style: { entry in ListRowStyle(…) }))` and
  `ListViewHooks.shared.invalidateRowStyles()` when what the style depends on changes. A `ListRowStyle` carries `dimmed` (F1's cut items are the
  `clipboard.cut` style: faded to `ListRowStyle.dimmedAlpha`, redrawn on `ClipboardState.cutMarksDidChange`), `nameAccessory` (+ `nameAccessoryLabel` for
  VoiceOver: a small image at the trailing edge of the name cell, where Finder's list draws tag dots — the name is cut off before it) and `columnText`
  (the text of a column the entry has no data for). **T1 (tags)** is one contribution: `ListRowStyle(nameAccessory: <the dots, one NSImage>,
  nameAccessoryLabel: "Red, Work", columnText: [.tags: "Red, Work"])`, looked up from a dictionary by `entry.url` (the closure runs for every cell that
  scrolls into view), with `invalidateRowStyles()` when tags change; the Tags column and its header-menu line already exist. Contributions are merged in
  `order`: any may dim, a later accessory / column text replaces an earlier one. Sorting by Tags needs a `SortKey` (T1's to add: `ListColumnID.tags.sortKey` is `nil`).
- **Menu:** the list owns **View ▸ as List (⌘2)**, command `view.as-list`, `.view(10, order: 2)` (V1 owns `view.as-icons` ⌘1, V2 `view.as-columns` ⌘3, same group).
- **Test hooks:** the `list` testState reports `rowCount`, `entryCount`, `visibleRange {first,last}` (**a cheap read for a big folder**, no names), `columns`
  (id / title / visible / width, in table order), `sortIndicator`, `headerMenu`, `tooltips`, `dimmed`, `accessories` (rows with a name accessory), `scroll`, `updates {diffs, reloads}`,
  `geometry` and `perf {listMs, processMs, entries, longestStallMs, stallsOverFrame}` (the stall numbers count since the E2E-only command
  `list.debug.reset-stalls`; a rename in progress is F1's `features.fileops.rename`); E2E-only commands `list.debug.*` (scroll save /
  restore, dim, decorate = a name accessory + a Tags text, move-column, reveal, switch to icon mode) exist because a header drag and a second view cannot be
  made with synthetic events. The selection rectangle is pictured while the button is down (`drag(…, screenshotWhileDown:)` →
  `docs/screenshots/L1-selection-rectangle.png`). The header menu is a stock `NSMenu`: its lines are asserted through `headerMenu`, a picture of it cannot be
  taken (the window server refuses a menu window, even to the app itself). A header drag-reorder with a real mouse and the selection rectangle's autoscroll are
  checked by hand.

### The right-click menu (C1)

Finder's menu, built natively (`NSMenu`) from `contextMenuItems`. Files: `App/ContextMenuBuilder.swift` (build, popup, test seam), `App/ContextMenuLine.swift`
(the lines a contribution makes), Core `ContextMenuLayout` (pure: stable sort by group / order, a divider between groups, ⌥ alternates glued behind their item) and
`ContextMenuRules` / `ContextMenuTitles` (which lines a selection gets, the wording), `Features/OpenWith` (the top block), `Features/ContextMenu` (the rest).

- **One shared path for every view.** A view's right-click is its `menu(for:)`: select what is under the pointer unless it already is selected (right-clicking
  one of several selected items keeps them all), clear the selection on empty space (that gives the background menu), then return
  `ContextMenuBuilder.menu(for: commandContext)`. The list and the icon view do those steps on their own control (`ListTableView`, `IconCollectionView`); a view
  with nothing of its own (columns, gallery) gets all of it in one line from `PaneContext.contextMenu(hit:)`:

      override func menu(for event: NSEvent) -> NSMenu? { context.contextMenu(hit: entryURL(under: event)) }   // nil = empty space

  Return the menu from `menu(for:)` (do not pop it up yourself): that is the path on which AppKit appends the Services.

- **Adding a line.** `ContextMenuContribution(id:order:group:title:when:run:symbol:)` for a plain line. A submenu / several lines / a native item:
  `.lines(id:order:group:when:) { ctx in [ContextMenuLine(…)] }` (`ContextMenuLine` = title, symbol or image, state, enabled, `submenu`, `.separator(id:)`, or a
  `native:` `NSMenuItem`). **A line that belongs to a command another story owns**:
  `.forCommand("file.get-info", id:order:group:symbol:title:when:)` shows up only while that command is registered and is dimmed per its `when`, so a story
  that lands later (I1 Get Info `file.get-info`, I2 Compress `file.compress`) makes its line appear by registering the command — no edit here. ⌥ alternate:
  `alternateOf: "clipboard.ctx.copy"` (Copy as Pathname, ⌥⌘C `edit.copy-pathname`; `MenuPlacement.isAlternate` puts it behind Copy in the Edit menu).
  **Symbols are the system's call.** A line gives an SF Symbol (`symbol:`); it is set as the item's `image` and left at the default
  `NSMenuItem.preferredImageVisibility` (`.automatic`). macOS 27 (what this Mac runs; the SDK header says so) hides menu item images unless the system configuration
  shows them — the real popup shows none of ours, only Share's own — and macOS 26 shows them: either way it looks like the system's menus. Never force `.visible`
  for a symbol. A bitmap (`image:` — an app's 16 pt icon in Open With ▸) does show.
- **Open With ▸** (`OpenWithService` → Core `OpenWithApps`): `NSWorkspace.urlForApplication(toOpen:)` is the default, marked "(default)" and first, then
  `urlsForApplications(toOpen:)` deduplicated and sorted the way Finder sorts, then "Other…" (an `NSOpenPanel` sheet in /Applications). A selection of several files
  offers the apps that open ALL of them (intersected from the whole lists, cut to 40 after); two different defaults mark none; a selection of more than 25 kinds
  offers no app, only "Other…" (the kinds past the 25 looked up might not open in it). Cached per extension for 30 s. Not for folders, applications or links.
- **Links.** `FileEntry.isAlias` (a Finder alias file; a symbolic link is `isSymlink`) and `isLink` (either): Kind reads "Alias", icons carry the arrow badge
  (`NSWorkspace.icon(forFile:)` draws it — a path icon, `FileEntry.hasPathIcon`: **a view that picks a type icon vs a path icon must use `hasPathIcon`**, never
  `isDirectory || isPackage`), and **Open resolves them** (`LinkOpening`, Core `FileLinks` / `OpenPlan`): a folder link enters the folder, a file link opens the original,
  a broken one says "The alias “x” can’t be opened because the original item can’t be found." Show Original (⌘R) goes to the original's folder and selects it;
  its right-click line sits where Finder has it, after Make Alias and before Quick Look (`file` block). ⌘R is shared with S1's `search.reveal` (Show in Enclosing
  Folder, enabled only in search results), as in Finder. AppKit would stop at the first ⌘R line of the menu even while it is dimmed, so **both list ⌘R in
  `extraKeys`**: the key router runs the first ENABLED one in `order` (reveal 50, in results; Show Original 83 elsewhere). Two commands that share a chord do the same. A chain of links is followed up to 16 steps and a loop
  (symbolic links or aliases pointing at each other) is reported as broken, never followed for ever (`FileLinksTests`).
  `Opening.open` (`NavigationFeature`) delegates to it, so ⌘O, ⌘↓ and a double-click all resolve.
  **Every lister must fill `isAlias`, and say "Alias" as the kind of a link — both paths.** `DirectoryLister.entry` (URL resource values) does: `.isAliasFileKey`,
  minus symbolic links (the key is true for those too). The bulk reader (L1's `getattrlistbulk` path, `DirectoryLister.entries(from:in:)`) takes the flag from the
  FinderInfo it already reads: `isAlias = !isSymlink && raw.finderFlags & BulkListing.aliasFinderFlag != 0` (`kIsAlias`, 0x8000 — `FileLinks.hasAliasFlag` is the
  same test with one `getxattr`, for a single path), and both routes test "link or alias" FIRST for the Kind (the system's words, else "Alias" — a link to a folder or
  an app too). `BulkListingTests.expectSameEntries` compares `isAlias`; it, `FileLinksTests` and `AliasMakerTests` (a made alias must list as `isAlias`) fail
  if a route forgets it (checked by breaking the bulk route).
- **Open in New Tab / Window** are the tabs feature's (N2, `Features/Tabs/TabsFeature.swift`): it owns the commands `file.open-in-new-tab` /
  `file.open-in-new-window` and the two lines (`tabs.open-in-new-tab` / `-window`, block `open`, orders 3 and 4; "…Tabs" / "…Windows" for several folders).
  C1 registers nothing for them (the first cut had its own commands with the same ids — a duplicate id asserts at launch).
- **Make Alias** (`file.make-alias`, ⌃⌘A, File menu and the `file` block, order 5): Core `AliasMaker` writes a bookmark file (`URL.bookmarkData(.suitableForBookmarkFile)`
  + `URL.writeBookmarkData`) named Finder's way — `report.pdf alias`, `report.pdf alias 2` — into a name it took atomically first (never overwrites), journaled
  as a created file (`.newFile`, so undo removes it); the alias ends up selected. **Quick Look** is Q1's own line (`quicklook.ctx`, same block, after these).
- **Send with Super Drop ▸ (NB11)** is a `.lines` contribution (`superdrop.send`, clipboard group, order 11) right after Share, inside its block: nothing divides them. Only for sendable files and folders; see NB11.
- **Share ▸** is `NSSharingServicePicker.standardShareMenuItem`. **Services are not a line of ours**: `ContextMenuFeature` calls
  `NSApp.registerServicesMenuSendTypes([.fileURL, NSFilenamesPboardType], returnTypes: [])`, `BrowserWindowController` answers
  `validRequestor(forSendType:returnType:)` / `writeSelection(to:types:)` with the selected files (`ServicesSupport`), and AppKit then appends the services that
  apply to the right-click menu itself (a few as lines under a divider — "Show in Finder", a user's Quick Actions —, many as "Services ▸") and fills App ▸ Services.
  Without the registration nothing is offered; a hand-made "Services ▸" item pointed at `NSApp.servicesMenu` stays empty (both measured with the real popup).
  **The requestor methods are `nonisolated`** (AppKit calls them from Objective-C; a main-actor `@objc` thunk carries an executor check that kills the app if one is
  ever called off the main thread): they read the model only on the main thread — off it `validRequestor` answers nil and `writeSelection` asks the main thread.
  **Not built, and why:** Finder's "Quick Actions ▸" (Rotate, Markup, Create PDF…) is Finder's own use of action extensions — there is no public API that lists them
  for another app's menu; the user's own Automator / Shortcuts quick actions do reach this menu, as services. The **Cut** line of the clipboard block is F1's (Hap had
  it; Finder has none — ⌘X / Edit ▸ Cut stay either way).
  What AppKit appends is not in `NSMenu.items` — only the picture shows it.
- **A view's own test state** that reports "the menu my right-click built" reads `ContextMenuBuilder.lastPopup` after calling `menu(for:)` — under e2e that call
  answers nil (the menu is kept, not shown); the column view does.
- **Test seams** (`features.contextmenu`, `features.openwith`): `lastOutline` / `last` (the menu the last right-click built: titles, `-` for a divider, `⌥ ` for an
  alternate; as data with ids, enabled, checked, submenus), `popups` (a counter to wait on), `servicesRequestor`, `servicesProbe` (command `contextmenu.services.probe`),
  `opened` (what `NSWorkspace.open(_:withApplicationAt:)` would have been asked), `picker` (the Other… panel; `openwith.picker.cancel`).
  **The real popup** (`contextmenu.popup-probe`, e2e only, `Features/ContextMenu/PopupProbe.swift`): shows the real menu for the selection for one second, notes
  what it holds (`popupProbe`) and closes it — the one test where AppKit really tracks the menu and asks the window for the files. With `SE_POPUP_CAPTURE=<png>`
  it takes a picture of the open menu (`screencapture -l` of the MENU's window number, found by pid and window level; only that window is in it), with
  `SE_POPUP_SUBMENU="Open With"` of that submenu. `docs/screenshots/C1-context-menu-popup.png` is that picture (the menu over the window, as drawn): look at it after
  touching the menu. Now and then (on a locked screen, under load) the capture holds only the menu window, its material flat grey — the lines are
  still right; rerun `C1_ContextMenuTests/realPopup` alone for the proper picture. (The row under the screen's middle shows highlighted: the probe's pointer.)
  Still checked by hand: the menu on a real right-click in an active window, and what the system adds there on another Mac (its own services).

### Quick Look (Q1)

Space, ⌘Y or File ▸ Quick Look “name” opens **the system's `QLPreviewPanel`** (the one Finder uses: zoom out of the item's icon, full screen,
share, "Open with …", the ‹ › buttons and the grid when several items are selected) — **Space is never a viewer of our own**. Since X17 a *double-click* on a
picture does open one (the viewer window, see "The picture viewer (X17)" below); Quick Look stays the system's. Lane `Features/QuickLook`.

- **Commands.** `quicklook.toggle` (⌘Y, File ▸ Quick Look “a.txt” / Quick Look 3 Items / **Close** Quick Look “a.txt” while it is open) opens the
  panel for the active pane's selection or closes it — *this is what the preview pane's "Open Full Size" button runs*. **Nothing selected = the
  folder the pane shows** (Finder: File ▸ Quick Look “Documents”, and the panel shows the folder when the file on show is deselected or deleted).
  `quicklook.space` is Space, the key only (no menu line, as in Finder): same toggle, but it takes the key only while the keyboard is in the file pane
  (`CommandContext.keyboardIsInPane`: a toolbar control under Full Keyboard Access keeps its own Space; the sidebar never takes the keyboard), never
  while a text field is edited (the KeyRouter's `NSText` guard) and never in the middle of a type-to-select (next bullet). `quicklook.escape` is Esc
  while the panel is open and the browser window has the keyboard (the panel's own Esc only works while it is the key window). Right-click ▸
  Quick Look “name” is `quicklook.ctx` (group 20, order 6: the last line of Finder's Get Info · Rename · Compress · Duplicate · Make Alias · Quick Look block).
- **Space and type-to-select — the seam `QuickLookTypeSelect`** (`QuickLookTypeSelect.swift`). "my f…" must jump to "my file.txt", not open the
  panel, and only the view knows whether a name is being typed. Since X14 every view has its own type-to-select (`GridTypeSelect`), and the view that
  gets the key (list table, column browser, icon grid, gallery strip) conforms to `TypeSelectsWithSpaces` (`typeSelectInProgress`: a name was typed
  less than a pause ago); `viewDecidesSpace` also looks up the superview chain (the column browser's inner tables hold the keyboard) and says no for a
  field editor. While it is true the KeyRouter leaves Space alone, so `app.key("space")` answers `responder`, otherwise `router` (Quick Look). A view
  with no type-to-select needs nothing. Proven by `Q1_QuickLookTests.spaceWhileTypingAName` ("my" Space "n" finds my notes.txt, no panel; after the pause Space previews it).
- **The panel's control lives once, on the window controller** (`BrowserWindowController+QuickLook.swift`: `acceptsPreviewPanelControl` /
  `begin…` / `end…`), at the end of every pane's responder chain, so the list, the icon grid, the columns and search results need **no panel code**.
  `QuickLookCoordinator` (one per app, `QLPreviewPanelDataSource` + `Delegate`) takes the items from the model — **the active pane's selection, else
  its folder** (`QuickLookCoordinator.urls(in:)`) — and follows it with an `ObservationLoop` while the panel is open: ↓ in the list (one item
  selected) moves the selection and the panel follows, clicking another file shows it; with several items selected the panel steps through
  exactly those with ← / → (its own keys) and the selection stays; a file that is written to while it is on show is drawn again
  (`refreshCurrentPreviewItem`, told by the entry's date / size). Items are bare URLs — nothing of a file is held in memory.
  **Keys the panel offers us** (`previewPanel(_:handle:)`): what moves the selection goes to the pane's first responder — arrows, Home / End / Page
  keys and typed characters (type-to-select), so each view moves its selection its own way (Finder: in the list ← / → do nothing, in the icon view
  all four move). **Never Space or Esc**: the panel offers them before it acts on them, and a delegate that takes them leaves the panel open
  (`QuickLookRules.panelHandsToView`, Core). Space in the browser window toggles.
  **Windows and tabs** (a tab is a window): the panel belongs to the window that controls it — `end…` on the old window and `begin…` on the new
  one when the key window changes (in either order: a late `end` of the old window never takes the panel from the new one), and a selection made
  in any other window is none of its business. The window (tab) closing takes the panel with it.
- **The seam for views — `QuickLookSource`** (`QuickLookSource.swift`): the zoom animation needs the icon's frame on screen (`sourceFrameOnScreen`) and a
  picture to cross-fade (`transitionImage`). A pane view conforms with **an empty body** — `extension IconViewController: QuickLookSource {}`
  (`ListViewController` does) — and the defaults find the element by the rule-of-the-road identifier **`entry:<absolute path>`**, its first `NSImageView`
  (the icon) and clip the frame to the scroll view's visible part (`QuickLookRules.visibleSourceFrame`: mostly scrolled away = the panel fades instead of
  zooming from nowhere). A view that follows the identifier rule needs nothing at all: the coordinator falls back to the same search through the pane's
  whole view tree. Implement `quickLookFrame(for:)` / `quickLookTransitionImage(for:)` yourself only when your tiles are drawn some other way.
  The coordinator looks for the conformer among `PaneViewController.children` of the active pane, so a `paneOverrides` view (search results) conforms the same way.
- **The dynamic menu title is `Command.menuTitle`** (one definition, in `App/Command.swift`, applied in `CommandDispatcher.validateMenuItem`; the
  driver's `menu` command validates first, so a test finds the line by its *current* title).
- **Test state** `features.quicklook`: `visible`, `items` (paths the panel was given), `index`, `current` (the file it shows), `dataSourceIsOurs`,
  `controlled`, `window` (index of the window that has the panel), `refreshes`, `fullScreen`, `frame` / `windowNumber` (the panel's), `source` (the
  zoom origin in window coordinates, top-left origin, like `elements`) and `chainFindsController` (see below).
  The panel is a system window: under `SE_E2E=1` the commands `quicklook.test.{left,right,up,down,space,escape}` send a REAL key event to it (what the
  keyboard does while it is the key window; the panel ignores its own Esc while it is still zooming open — let a test do something else first) and
  `quicklook.test.capture-panel` saves its picture (`screencapture -l <panel window>`) to `<SE_USER_DATA>/quicklook-panel.png`.
  **An e2e app is never active, so it has no key window and the panel never looks for its controller there**: `toggle` hands the panel to the
  window by hand (`controlled: false`). What the panel would do is tested in two pieces: `chainFindsController` walks the responder chain from the
  first responder the way the panel does and is true when the first object that accepts the panel is the window's controller, and
  `quicklook.test.hand-over` / `…hand-over-late` make the `end…` / `begin…PreviewPanelControl` calls of a key-window change on the real controllers
  (`panelFollowsTheWindow`). The panel's own walk in a real, active window remains a check by hand (open Quick Look, click another window).

### Transfers (TR1): progress, Cancel, turns

Every paste (⌘V, ⌥⌘V), Duplicate (⌘D) and drop (D1's `DropPerformer`) is a **transfer** — Hap's E2.10, natively. `FileOpsRunner` does `TransferCenter.shared.begin(…)` (synchronous, so transfers keep the
order of the user's actions) then `await center.run(transfer, sources:, mode:, work:, finished:)`: `work` is a blocking `FileOperations` call that takes the `TransferTracker`
(`ops.paste(…, transfer: tracker)` / `ops.duplicate(…, transfer: tracker)`), `finished` runs on the main thread with its result — **record the journal and read the clipboard
there**, because the transfers waiting for this one start only after it returns. **Any new code that copies bytes must go through `CopyEngine.copy(from:to:tracker:)`** (never
`FileManager.copyItem`), and a new long operation in the app goes through `TransferCenter.run`.

- **Core (`SuperExplorerCore/Transfers/`, unit-tested on real files):**
  - `CopyEngine` is `copyfile(3)` with `COPYFILE_ALL | COPYFILE_NOFOLLOW | COPYFILE_EXCL` (+ `COPYFILE_RECURSIVE` for a folder, + `COPYFILE_CLONE` unless throttled) and a status
    callback: bytes per 1 MiB step (`COPYFILE_STATE_COPIED` is cumulative per file), files, the current name, and `COPYFILE_QUIT` the moment the tracker is cancelled (`copyfile` then removes
    its own partial file). Measured traps, all handled in `CopyEngine`: the `ERR` stage MUST answer `QUIT` (else `copyfile` returns 0 with a partial copy), `COPYFILE_EXCL` with
    `RECURSIVE` silently SKIPS an existing destination (so it `lstat`s first and throws `EEXIST`; a single file is copied without `RECURSIVE`, so `EXCL` is atomic), a clone has no data
    callbacks (the file's size is credited when it finishes), a read-only / `uchg` folder is made writable at the `RECURSE_DIR` finish callback while it is being filled (`copyfile` restores mode,
    flags and times itself), and **the creation date is NOT copied unless the file was cloned** (neither by `copyfile` nor by `FileManager.copyItem`: a copy to another disk came out "created" at its
    modification date) — `CopyEngine.keepCreationDate` sets it (`setattrlist` `ATTR_CMN_CRTIME`) on every file, link and folder as it is finished, as Finder does. Names stay atomic: the copy goes into F1's hidden `.se-copy-…` working folder and is renamed onto the first free name, so **a cancel removes only the partial
    item and never anything that was there before**, finished items stay (journaled by the caller), the originals of a move are deleted only after a complete, verified copy and a cancel never interrupts that delete.
  - `TransferTracker` (thread-safe: bytes, files, current name, totals, `isWaiting`, an atomic cancel flag + handlers, the throttle) is what the copying thread writes and the UI reads; `nil` = nobody
    watches (the plain 2-argument functions of F1). `PasteResult.cancelled` / `OperationResult.cancelled`: a cancel is **not a failure** — no alert, the unfinished items are in neither list.
  - `TransferMeasure`: the budgeted pre-walk (≤ 1.5 s, ≤ 300 000 entries; `nil` = unknown → an indeterminate bar) run next to the copy; a move on the destination's own disk costs nothing (it is a rename: no bytes, no row).
  - `TransferLanes` (Hap's `lanes.ts`): transfers that touch the same folders take turns — a transfer waits for every earlier one when a path of the one (its sources, its destination) is the
    same as, inside or around a path of the other (resolved with `realpath`, NFC, lower-case; > 32 sources in one folder collapse to the folder). `arrive` is synchronous and FIFO, `ready(ticket, cancel:)`
    waits (a cancel ends the wait, the ticket keeps its place until `release`). Otherwise two transfers run side by side. `TransferPlan.unfinishedSources` says what a cancelled cut-move leaves cut.
  - `TransferText` (title "Copying 3 items to “Downloads”" — Finder's words and quotes, "1.2 GB of 4.8 GB — about 2 min left", "Waiting for another transfer to finish…", shown after 0.4 s, a time left after 1.5 s from an EMA rate)
    and `TransferProgressPublisher` (the `NSProgress`: file kind, `fileOperationKind` copying / duplicating, `fileURL` = the destination folder, cancellable — Finder's cancel reaches the tracker).
- **App (`Features/Transfers/`):** `TransferCenter` (app-wide `@Observable`, not per window: closing the window that started a transfer does not stop it) owns the list, runs the work on a GCD queue
  (a copy blocks its thread), looks at every tracker 8×/s and publishes the `NSProgress` once a transfer is shown. The toolbar item `transfers.progress` (`toolbarItems`, order 900) is a ring button
  (`progress.indicator` symbol, value = everything running; with no total known it plays the system's iterative variable-colour symbol effect — an image view inside the button draws the ring, because only `NSImageView` plays symbol effects; no timer animation of our own, and the system tones it down for Reduce Motion) that is **hidden while no transfer is shown** and opens `TransferPopover` (`NSPopover` + SwiftUI list;
  also Window ▸ Show Transfers, `transfers.show`); the popover **never opens by itself** (it would take the keyboard from the list 0.4 s after ⌘V — Safari's downloads do not either) and closes when none is left. A row: title, bar, line, current file, ×.
  **Cancel** stops the copy at its next chunk (≤ one 256 KiB piece, so promptly); a cancelled **cut** keeps the items it did not move cut (`TransferPlan`).
- **⌘Q holds** while transfers run: `AppDelegate.applicationShouldTerminate` answers `.terminateLater`, cancels every transfer like its button and waits (≤ 5 s) until each has cleaned up. A **new
  `applicationShouldTerminate` hook must keep that call** (and anything that terminates the app from code must do so from an event or a run-loop timer, not from inside a Swift task or a main-queue block:
  the nested run loop AppKit spins for `.terminateLater` cannot run another main-queue block while it is inside one — the driver's `quit` therefore uses a `Timer`).
- **Test seams:** `SE_COPY_THROTTLE_MS` (above); `features.transfers` in `state` (every transfer: title, kind, visible, waiting, cancelling, line, current, bytes / files, fraction, `published`; `visible`, `ring`,
  `popoverShown`, `buttons` = each window's ring: hidden, spinning, value); commands `transfers.test.cancel-1…3` (only under `SE_E2E=1`: Cancel of the n-th transfer — the popover is not a browser window); and the driver's **`target`
  parameter** (below), which lets `click` / `elements` / `screenshot` address the popover (`target: "transfers"`) — register such a window with `E2EAuxiliaryWindows.register(name) { window }`.
- **Unit tests stop a copy from inside the copy, never from a second thread on a clock (FLK).** `TransferTracker(throttleMilliseconds:onProgress:)` (internal, `@testable`) calls `onProgress` **on the
  copying thread**, right after it counted bytes, finished a file or named the next one, and the copy waits for it to return: a test cancels there, at a known point ("inside `big.bin`, past 300,000 bytes" —
  `TransferEngineTests.trackerThatCancels(inside:after:)`), or holds the copy there until another thread has cancelled. A watcher task that polls `snapshot()` and cancels "once the big file has started" lost
  that race whenever the whole unit suite ran on a busy Mac (Swift Testing's own parallel tests fill the cooperative pool, the watcher was not scheduled for the 0.3 s the copy took: 3 failed runs in 10, 0 in 50
  since). A throttle of 1 ms stays in those tests only so that the file is written in 256 KiB chunks instead of cloned in one step. No wall-clock assertion either: "promptly" is "not one more chunk after the cancel".
- Not covered by e2e (hand check): a real ⌘Q (the driver's quit is a timer), the ring next to other toolbar items in a very narrow window, a copy to another volume.

### Undo, redo and follow moved folders (U1)

Every `FileJournal` entry becomes an undoable step; every move or rename (by the user, a paste, an undo) makes everything that remembers a path follow.
Both listen to `FileJournal.didRecord` (`FileJournal.observe { entry in … }`, `Features/FollowMoves/FollowMoves.swift`) — **a new file operation needs nothing but
`journal.record`** to be undoable and followed.

- **Core, pure and unit-tested on real files** (`SuperExplorerCore/Undo/`, `FollowMoves/`; `UndoEngineTests`, `FollowMovesTests`): `UndoRecord.capture(entry)` (identity =
  `FileNode` (device, inode) of every item, plus `FileStamp` — a SHA-256 of the names / sizes / mtimes under a created item, `.DS_Store` and folder mtimes ignored),
  `UndoEngine.apply(record, .undo | .redo, env:)` (blocking, returns an `UndoOutcome`: what was done, `UndoFailure`s, whether the entry is `isStale`, and the events to journal as replays),
  `UndoWording` (action names in **Finder's own wording**, read from Finder's string table on this macOS: "Move of “a.txt”" / "Move of 3 Items" / "Copy of …" / "Duplicate of “a.txt”" (the item the user acted on, not the copy) / "Rename" / "New Folder" — a move to the Trash is a "Move of …" there, so it is here; and the refusal sentences), `TrashLocator` (the Trash folders).
  The rules ported from Hap: items are found **by inode**, never by name; **never overwrites** (a taken name refuses — `renamex_np(RENAME_EXCL)` plus a pre-check); undoing a
  copy / duplicate / new item moves it to the Trash only while its **stamp** still matches (a duplicated folder the user worked in is refused: "has changed since, so it was left alone");
  a trashed item is put back from the exact `trashedURL` the journal recorded (`lstat` + inode check), else by an inode scan of the Trash folders, else (the system Trash is closed
  to the app without Full Disk Access) by the item's name, else **Finder** (`FinderMover`: `osascript -l JavaScript`, paths as `argv`, the one-time "wants to control Finder" prompt,
  never under `SE_TRASH_DIR`) after which the item must be the same inode; an item that is gone / replaced / changed is **stale**. Across disks an undo is copy → verify → remove (any doubt keeps the original and takes the copy away again; the hidden working folder is in the `StagingLedger` like a paste's, so a crash mid-copy leaves nothing).
- **App** (`Features/Undo/`): `FileUndo.shared` owns the app's ONE `UndoManager` (50 levels, memory only, `groupsByEvent = false`, one explicit group per entry so the Edit menu says
  "Undo Move of 3 Items"). The manager does not retain its target: the registered closure holds the step. The handler registers the inverse at once (that is what makes Redo appear)
  and runs the engine in a detached task; Undo / Redo are dimmed while a step runs. A **stale** result drops the entry from both stacks (`removeAllActions(withTarget:)`); a
  refusal that may pass later (taken name, folder missing, Trash closed) puts the entry back where it was by "flipping" it (the registered inverse runs once without work), so the
  history is unchanged and the user is told in an `NSAlert` sheet ("Couldn’t undo the rename." + the reason; with no window open, an app-modal alert). An undo / redo is journaled with `isReplay: true` — followers see it, undo ignores it.
  What an undo put back is selected in the active pane (as Finder does).
- **Edit ▸ Undo / Redo are the standard Edit lines (`undo:` / `redo:`)**, answered by `BrowserWindow` — the `NSWindow` subclass every browser window is made from (`Features/Undo/BrowserWindow+Undo.swift`; one line in `BrowserWindowController.init`): the file history, unless a text
  field / text view that takes typing has the keyboard, then that text's own manager ("Undo Typing"), as in Finder (a read-only text leaves ⌘Z to the files). `BrowserWindow`
  is declared there and **overrides `validateMenuItem` there** — a class has one such override, so a later story that validates a window-level action adds its case to it. NSWindow's built-in `undo:` cannot be pointed at a shared manager (it caches the manager
  it makes when a content view asks before the delegate is set, and its validation ignores an `undoManager` override), so do not try `windowWillReturnUndoManager` again. With **no window open** (the last one closed, the app stays) the app delegate — the end of the responder chain — answers the same two actions
  (`Features/Undo/AppDelegate+Undo.swift`), so the history outlives its windows as Finder's does. Commands `edit.undo` / `edit.redo` exist for the palette (`runWithoutWindow` too).
- **Follow moves — the seam.** `FollowMoves.shared.register("<id>", onMoves: { moves in … })` (a `[PathMove]`, `from` → `to`, for `.move` / `.rename` including the ones an undo
  does) and `register("<id>", onTrashed: { urls in … })` (the folders that went to the Trash). **Whoever has several paths makes ONE `PathMoveTable(moves)` (`TrashedPathTable(urls)`)
  and asks it about each** (`rebase(url)`, `destination(of:)`, `touches(folder:)`; `landing(of:)`, `holds(_:)`): it looks a path up by the folders above it (`PathRebase.upwards`), so
  thousands of files moved at once cost milliseconds. `PathRebase.rebase(url, moves)` is for ONE path — it makes a table each time; comparing every remembered path with every move
  held the main thread for ten seconds after a move of 1,000 files (X28, `PathRebaseTests.thousandsOfFilesAreFollowedAtOnce`). The rules (innermost move wins, never chains) are
  Core's, unit-tested: a path is moved only when it IS the moved folder or lies inside it by whole components (`/a/b` never moves `/a/bc`), and a change of case only
  (`proj` → `Proj`) is a rename like any other. `BrowserModel.followMoves` sets its `state` only when a pane of the window is concerned. A new store that keeps paths adds ONE `FollowMoves.shared.register(…)` call in **its own** feature's `register(in:)`
  (handlers run on the main thread, in registration order, right after the operation landed — the order between stores does not matter) — no edit to anybody
  else's file; `FollowMovesFeature` registers the two that predate the seam. Wired today: **panes** (every window: path, history, selection,
  anchor and what every history entry remembers — X28: Back into a folder that was renamed meanwhile knew nothing of its selection and place, and dropping a trashed entry put the
  memory out of step with the history — `BrowserState.followMoves` / `followTrashed`; a pane whose folder is trashed goes to the nearest surviving parent and a search it had open there ends; a
  searched folder that is renamed keeps its search), the **per-folder view memory** (V1, `FolderViewStore.followMoves`) and the **per-folder sort and columns** (L1,
  `ListSettingsStore.followMoves` → `ListViewSettings.followMoves`, Core), **folder groups** (G1, `GroupsStore.followMoves` / `forget(trashed:)`) and the **launcher sets** (LB1,
  `LauncherStore.followMoves`), the folder new windows open in (K2, `AppPreferences.follow`), the **saved terminal setups** (TM5, `TerminalSetups.followMoves`; X28 — they opened the nearest folder
  that was left), the palette's recents, the **Drop Stack** (DS1, registered in `DropStackFeature`: `DropStackStore.followJournalMoves` / `followTrashed`) and **tag edits in the undo history** (T1, `TagUndo` — tags register their own steps on `FileUndo.shared.manager`, see "Tags"). Favorites find their folder by bookmark (SB1) and need nothing.
  **A folder that somebody else renames** (a terminal, Finder) while a pane shows it, or something in it, is announced to the same stores (R1: `FollowMoves.shared.announce(moves:, except: "panes")`),
  so a store may hear of one move twice (two windows notice it) and must not mind. Nobody hears of a rename outside while no pane is in the folder: only what keeps a bookmark (Favorites, groups,
  Super Drop's receive folder) finds it then.
- **Driver seams**: `features.undo` (`canUndo`, `canRedo`, `undoTitle`, `redoTitle`, `busy`, `levels`, `recorded` / `captured` = operations registered / with their identities and stamps taken — the capture runs off the main thread right after the operation, so a test that changes an item behind the app's back waits for `captured`, never sleeps —, `told` = every sentence said, `log`), `features.followMoves.followers`. The commands
  `edit.undo` / `edit.redo` run the same code as ⌘Z / ⇧⌘Z. Under e2e the Trash is `SE_TRASH_DIR`; Finder is never asked.
- **Extract is covered (P4)**: `JournalOp.extract`, a *creating* op like a duplicate — `[JournalItem(from: archive, to: extracted folder)]`, undo sends the folder to the Trash
  while its stamp holds ("Undo Extract of “site.zip”"). **Compress is covered (I2)**: `JournalOp.compress`, a creating op (`[JournalItem(from: nil, to: zip)]`). **Batch rename** is ONE `.rename`
  entry with every item: an entry with more than one item is replayed together (`UndoEngine.applyRenames` → `RenameRunner`), so a shifted
  series or a swap comes back in one ⌘Z. Not covered: the real-Trash put-back through Finder, which only a human can check (Automation prompt).

### Share, Compress, Rename many (I2)

- **Share** (`Features/Share`): File ▸ Share… and the preview header's icon open `NSSharingServicePicker`; the right-click line is the
  system's own item (`ServicesSupport`). **Under e2e no picker is shown** and nothing may ever be sent by a test: assert on
  `features.share.offers` (source, paths — the first 100, so a huge selection does not slow every state poll — anchor) / `contextOffer`, and never perform the context menu's Share… item. `share.probe`
  (e2e only) opens the real picker for a moment, records the proposed services and closes it.
- **Compress** (`Features/Compress`, Core `FileOperations.compress`): `ditto -c -k --sequesterRsrc` into a hidden staging holder, then
  lands as `name.zip` / `Archive.zip` / `Archive 2.zip` (never over anything). A transfer (`TransferKind.compress`) with Cancel; it has
  no byte progress.
- **Rename many** (`Features/BatchRename`, rules in Core `BatchRename`): `file.rename` with several items opens a sheet. Every rename goes
  through `FileOperations.renameMany`: exclusive renames, all or nothing, a temporary "name (renaming xxxxxxxx).ext" only for rings.
  Sheet seams: `features.batchrename.sheet` (title, note, rows with problem kinds), identifiers `rename.*`. Its pop-ups are AppKit
  `NSPopUpButton`s: click one, then `app.sheetPress(label:role: "AXMenuItem")`.

### Settings, tokens, metrics

- **Settings:** `SettingsStore` (Core) = one JSON file per namespace, `<SE_USER_DATA>/settings/<ns>.json`:
  `settings.get(ns, fallback)` / `settings.set(ns, value)` (Codable). `AppServices.shared.settings`. A store that keeps a
  namespace in memory must re-read it when the file changes under it once there is more than one window (E14.4's job).
- **Colours: system colours first (native first).** `NSColor.labelColor` / `.secondaryLabelColor` / `.tertiaryLabelColor`,
  `.controlBackgroundColor`, `.windowBackgroundColor`, `.separatorColor`, `.controlAccentColor`, `.selectedContentBackgroundColor`;
  in SwiftUI `.primary` / `.secondary` / `.tint` / `.bar` / materials. They follow light/dark, the user's accent colour,
  Increase Contrast and Reduce Transparency with no code. **Never write a hex or a hand-picked colour where a system colour
  exists.** A stock `NSTableView` / `NSTableCellView` / `NSTextField` flips its text colour on a selected row by itself — set a
  semantic colour and leave it. The S0.1 window uses nothing else.
  `Token` (Core `ColorTokens.swift`, an exhaustive enum of the **62 colours of Hap's `tokens.css`**, each with a light and a
  dark value, pinned by `ColorTokensTests`; `Token.x.nsColor` / `.color` in the app, `tokens` in the test driver) is kept only
  for the colours macOS has **no** semantic colour for (a file-kind colour, a drop-target highlight…). Reach for it there,
  and delete the tokens nobody ended up using.
- **Sizes / fonts:** system font at standard sizes (`Metrics.bodyFont` = `NSFont.systemFontSize`; SwiftUI text styles
  `.body`, `.subheadline`…), stock row heights and header, SF Symbols, `NSWorkspace` icons at 16 pt. `Metrics`
  (`Theme/Metrics.swift`) holds only the layout numbers macOS has no standard for (sidebar width, window size, column widths, status bar
  height), read off the Main artboard — the artboards give layout, content, hierarchy and copy; **macOS gives the style**.
- **Icons:** `IconProvider` serves `NSWorkspace` file icons (real Finder folder/app icons), cached per path/extension.

### Window shell

`BrowserWindowController` owns a `BrowserWindow` (an `NSWindow` subclass, declared with its Edit ▸ Undo / Redo in `Features/Undo/BrowserWindow+Undo.swift`: a title bar row with the tab strip (TB1), the `.expanded` toolbar
under it, `.fullSizeContentView`; the title (hidden, used by the Window menu and the tabs) and `representedURL` follow the active folder) whose content is `MainSplitViewController` (sidebar | content | **inspectors**, see "The preview pane"): the system **sidebar** split item (SwiftUI
`List(.sidebar)` in an `NSHostingController`, starting below the toolbar), the **content** item (`ContentViewController`: `PaneAreaViewController` →
`PaneViewController` per pane (view from `views` / `paneOverrides`, `paneTops` above it) + the `overlays` host) running under the sidebar
(`automaticallyAdjustsSafeAreaInsets`), and the SwiftUI **status bar** as the content item's bottom accessory.
`ToolbarController` builds the `NSToolbar` from `toolbarItems`; it is customisable (right-click ▸ Customize Toolbar…) and autosaves its
configuration (not under e2e).
The list view is `Features/ListView`: `ListTableView` (an `NSTableView` subclass: first click works in an inactive
window, `menu(for:)` delegates to the context-menu slot) with `style = .inset`, `EntryRowView` (a stock `NSTableRowView`: the system
draws the selection highlight; it only carries the URL, and under `SE_E2E` reports itself emphasized because an e2e app is never
the active one), `NameCellView` / `TextCellView` (a system `NSTextField` in a stock `NSTableCellView`) and the **stock header**.
Sorting UI (click a header, the indicator) is L1's story, so the headers are plain for now.

- **Menu bar** (`App/MenuBuilder.swift`): the standard Apple layout. App (About, Settings… ⌘,, Services, Hide / Hide Others / Show All,
  Quit), File (commands, among them New Window / New Tab / Close Tab / Close Window), Edit (Undo / Redo / Cut / Copy / Paste / Select All as responder-chain selectors), View
  (commands + Show / Hide Tab Bar ⇧⌘T and Show All Tabs ⇧⌘\ via the `NSWindow` tab selectors + Hide / Show Sidebar ⌃⌘S via `toggleSidebar:` +
  Enter Full Screen, which AppKit owns and decorates with its Globe-key variants), Go (Finder's shortcuts), Window (`NSApp.windowsMenu`, with the system's Move Tab to New Window / Merge All Windows), Help (`NSApp.helpMenu`, so the search field comes free).
  **Finder's shortcuts wherever Finder has one**; a story adds a `Command` and picks its Finder shortcut, never invents one.
- **Strings and formats.** All user-visible text goes through `String(localized:)`; sizes, dates and the clock come from
  `ByteCountFormatter` / `Date.FormatStyle` (Core `Formatting`, the system's region settings), so Date Modified reads "Today at 16:02"
  and sizes "184 KB" the way Finder does; a folder's size is Finder's `--`. There is no `.xcstrings` catalogue yet — the first
  localisation story adds one (`Resources/*.lproj` is copied into the bundle by `make app`).

### Sidebar (SB1: `Features/Sidebar`, `Features/Favorites`, `Features/Volumes`, `Shell/SidebarView`)

`SidebarView` is one `List(.sidebar)` (SwiftUI over AppKit's source list), so the system supplies the look: collapsible headers, icons that follow
System Settings ▸ Appearance ▸ Sidebar icon size, native insertion lines and reordering. **Do not draw your own rows** — contribute a section.
- **Favorites** (`FavoritesStore`, one for the app; settings ns `favorites` = `{items: [{path, label?, bookmark?}]}`): the five defaults (Home,
  Desktop, Documents, Downloads, Applications; `SE_HOME` honoured) are *shown, not saved* — only a change the user makes writes the file. Pin a
  folder by dragging it between rows, File ▸ Add to Sidebar (**⌃⌘T**, command `favorites.add`: the selected folders, or the folder the pane
  shows), or right-click ▸ Add to Sidebar; reorder by dragging; right-click ▸ Remove from Sidebar (also the command `favorites.remove`).
  Every pin carries a **file-ID bookmark** (`FavoriteBookmarks`, Core), looked up again off the main thread when the app comes forward and every
  2 s while active: a renamed / moved folder is the same favourite, a folder that is gone **or in a Trash folder** is *dimmed* (`isMissing`; no
  `url`, so no navigation) and clicking it opens an alert offering "Remove from Sidebar". The pure rules (defaults, add at a slot, remove,
  `move` with `List.onMove` semantics, follow a move, dedupe by normalised key) are `PinnedFolders` / `PinTargets` / `SidebarSymbols` in Core.
- **Locations** (`VolumesStore`): this Mac's boot volume + every mounted volume Finder lists (`NSWorkspace` mount / unmount / rename
  notifications; `mountedVolumeURLs(.skipHiddenVolumes)` — no Recovery, no installer images), `VolumeList.sorted` (boot, internal, external,
  network; by name). Drives you can unplug (external / network) have a trailing **Eject** button (`NSWorkspace.unmountAndEjectDevice`, off the
  main thread) and a right-click Eject; a failure is a sheet in plain words (`EjectFailure`); a pane that was inside an ejected drive goes
  home. File ▸ Eject (**⌘E**, `volumes.eject`) ejects the drive the active pane is on. Under `SE_E2E=1` + `SE_VOLUMES_DIR` the list is that
  folder (see the env table); Eject there records the request in `features.volumes.ejects`, takes the drive out of the list (never touches the
  folder) and refuses a drive that has a file named `.busy`.
  **Which drives there are and how full they are is separate (X28)**: `VolumesStore.volumes` / `mount(for:)` never carry free bytes, `volume(for:)` /
  `disk` do. The free space changes with every file anybody writes, and the sidebar's body reads the list: with the numbers in it every sidebar of
  every tab was made anew every 30 s and after each file operation (`features.sidebar.rebuilds` counts them). `VolumeSpace.looksLike` = the new number
  READS the same, so nothing is written.
- **Disk card** (`.bottom` section, order 10): the volume of the active pane's folder — name, the system's capacity gauge (accent tint) and
  "120 GB available of 494 GB" from `volumeAvailableCapacityForImportantUsage` (what Finder calls available, purgeable space included). Re-read
  when the pane goes somewhere and every 30 s while the sidebar is on screen (`VolumesStore.refreshCapacity`).
- **The path bar is the address bar in the toolbar** (`PathBarView`, a flexible toolbar item, placement `.address`; the artboards'
  look: disk symbol, crumbs, the current folder bold, "⌘L to type a path"). ⌘L, a click beside the crumbs or on the current
  folder types in place — never a sheet (⇧⌘G stays Finder's sheet). View ▸ Show Path Bar (⌥⌘P) off shows the window title instead.
  Its setting is `address-bar`; the old `pathbar` (the bottom bar, gone) is not read.
- **The title's menu** (right-click / ⌘-click the title) is filled by us (`Features/Navigation/TitlePathMenu.swift`): AppKit's own
  lines open the Finder. A choice navigates the active pane with the folder we came from selected.
- **App memory** (`Features/AppMemory`, `.bottom` section, order 20): "Memory: 182 MB" (`ProcessMemory`, the app's `phys_footprint`,
  Activity Monitor's figure; shells and web content processes are not in it), read every 2 s while the sidebar is on screen, and the
  terminal button (`terminal.open-here`). Ids `sidebar.app-memory` / `sidebar.terminal`; state `features.app-memory`.
- **A new window never lies on top of a window that fills the screen**: `WindowPlacement.newWindow(beside:in:preferred:)` cascades
  while there is room, else gives the new window the default size centred on the old one. The Dock icon's menu has New Window.
- **Collapse state**: settings ns `sidebar` = `{collapsed: [section id]}` (`SidebarState`, all windows).
- **A row with no folder can still take files (NB11):** `SidebarItem.fileDrop` (a `DropDelegate` factory) + `isDropTarget` (lights the row) give a row without a `url` a drop target of its own — Super Drop's computer rows use it; the `url` rows below are unchanged.
- **Drop targets for D1.** Every `SidebarItem` with a `url` is a folder drop target through `SidebarDropSeam` (`Shell/SidebarState.swift`).
  D1 installs `SidebarDropSeam.shared.delegate` (a factory `(folder, window) → DropDelegate`: `SidebarRowDrop`, which can refuse, choose
  the cursor and count down for spring-loading); `handler` is only the fallback a plain `dropDestination` uses when no delegate is
  installed (it can neither refuse nor choose the operation). `SidebarView.dropOnRow` prefers the delegate and overlays
  `SidebarSpringBlink`. A drop *between* the rows of a section is that section's own `dropURLs` (Favorites pins the folders), never the
  seam. D1 owns the drop logic (see "Drag and drop (D1)").
- **Tests.** The sidebar rows are `sidebar:<path>` (a Locations row for `/` is `sidebar:/`), the eject button `sidebar.eject:<mount path>`
  (a real `NSButton`, role `AXButton`, label "Eject <name>"), the disk card texts `sidebar.disk-card.name` / `.caption`. State:
  `features.favorites` (items with `missing`), `features.volumes` (`locations`, `disk`, `ejects`), `features.sidebar` (sections with their
  rows, `collapsed`, the `alert` that is up). An `NSAlert` sheet is invisible to the driver, so `PlainAlert` (reusable) mirrors it in
  `features.sidebar.alert` and the commands `sidebar.alert-default` / `sidebar.alert-cancel` press its first / last button. Collapse a
  section with `app.press(label: "Hide" | "Show", role: "AXUnknown", index: <header #>)` (the button is hover-only — a click cannot find it).
  `press` also takes a `role` alone (`app.press(role: "AXLink")`, P3) and uses the element's own name for its press when that is not "AXPress" (PDFKit's link elements list, and
  only answer, "AXPressAction").
  **A click in the sidebar leaves the keys with the file list** (Finder: the row is highlighted grey, ↓ walks the files): the list's
  outline view refuses the keyboard focus (`SidebarKeysStayInTheList` in `Shell/SidebarView.swift`; VoiceOver is not affected). The disk card's 30 s tick and the Favorites' 2 s look-up
  exist only while they can be seen (`OnScreenProbe` — window on screen, sidebar not collapsed; app in front): a hidden or minimised app
  wakes nothing. `OnScreenProbe` (`Features/Volumes/DiskCardView.swift`) is reusable for any SwiftUI view that polls.
  **A native drag cannot be started by a test**, so `SidebarE2EDrag` (e2e only; command `sidebar.e2e-drag`, job file
  `<SE_USER_DATA>/e2e-sidebar-drag.json`) makes the calls AppKit makes during a drag — `validateDrop` then `acceptDrop` with a stand-in
  `NSDraggingInfo` — on the sidebar's real outline-view data source, so SwiftUI's own `onInsert` / `onMove` wiring is what is tested
  (`SB1_SidebarDragTests`). D1 can reuse it to prove drops on rows. It is not a second pointer-drag helper: moving the mouse with the
  button down (a marquee, a column divider) is the driver's `drag` command; this seam only stands in for the DROP of a native drag session.

### Tags — Finder colour tags (T1: `Features/Tags`, `SuperExplorerCore/FinderTags|TagEditing|TagStorage|TagWalk`)

The tags are **the real Finder tags**: the extended attribute `com.apple.metadata:_kMDItemUserTags` (a binary plist array of `"Name\nN"`
strings, N = 0 none, 1 gray, 2 green, 3 purple, 4 blue, 5 yellow, 6 red, 7 orange) — the same data Finder, Spotlight and every other app read,
and the data a copy keeps (F1 proved it). What was measured on macOS 27 and decides the design:
- **`URLResourceValues.tagNames` reads names only and its setter is lossy**: it writes the seven standard names with their digit, and **every
  other name with `\n0`, wiping the colour a custom tag had** (`Urgent\n6` → `Urgent\n0`). It also sets the legacy label (FinderInfo
  `labelNumber`), which a raw `setxattr` does not. So `TagStorage.write` calls the setter (FinderInfo + the system's own bookkeeping) and then, when the
  attribute differs from the strings we meant, puts those exact strings back with `setxattr`. Reads use the attribute directly (names and digits);
  a file whose attribute cannot be parsed is **never rewritten** (`Raw.unreadable`).
- **There is no readable list of tag colours.** `~/Library/SyncedPreferences/com.apple.finder.plist` does not exist; `defaults read
  com.apple.finder FavoriteTagNames` has names and order only; `NSWorkspace.fileLabelColors` are the legacy pastel colours (not used: the dots use
  the adaptive `NSColor.systemRed` … so they follow Increase Contrast and dark mode). The colour of a tag: the standard name's colour (names come
  from `NSWorkspace.fileLabels`, so a German Mac's "Rot" is red; English names still count), else the digit the tag carries on a file
  (`TagColorBook`, learned as files are read and by one probe per sidebar tag, persisted in settings ns `tags` = `{colors: {name: digit}}`), else
  **no colour** (a hollow ring in the sidebar / menus / popover, no dot beside a file name — Finder draws none either).
- **Spotlight** indexes tags (`kMDItemUserTags`, names only, no colour) a second or two after a change and **does not index `/private/tmp`**.
  `NSMetadataQuery` with `valueListAttributes = ["kMDItemUserTags"]` answers "which tags are in use, how many files each" in ~40 ms without
  reading a single result; `kMDItemUserTags == "name"` lists the files. Hence `TagIndex` (`SpotlightTagIndex`; under e2e `WalkTagIndex` for
  `SE_SPOTLIGHT_ROOT`, else `NoTagIndex`).

**The seam every view uses — `TagStore.shared` + `TagDotsView`.**
- `TagStore.shared.tags(for: url)` → the file's tags with colours resolved, from a cache, `nil` while the first read is on its way (reads are
  batched, ≤ 400 paths, off the main thread). It follows changes made behind our back: a folder some pane lists and whose files are cached keeps a `DirectoryListing`
  subscription (every such folder: with a limit of 8, the tabs beyond it did not notice a tag set in Finder, X28) and re-reads what it holds when FSEvents says something in the folder
  changed (xattr writes included). That subscription is `refreshing: false` (see "Directory service" above).
  The cache is Core's `TagCache`: ≤ 4,000 files of a folder, ≤ 20,000 altogether, and **when it is full it makes room for thousands, never for one** — it used to go through all of itself for
  every further file, so from the 20,000th file of a big folder on every step of a scroll took seconds (X28, `TagCacheTests`). A cache that makes room does it like that.
  `TagStore.didChange` (userInfo `paths`) is posted after every change; `generation` is `@Observable`.
- **Writes** go through `TagStore.shared.apply(.add(tag) | .remove(name) | .set(names), to: urls)` — one write at a time for the whole app
  (`TagWriter` actor: a read-modify-write per file, so two quick toggles never lose one), never a "set all tags" of a stale list, so a tag the
  popover does not show survives. A file that cannot be changed gives a sheet in plain words (`TagAlerts` + Core `TagWriteFailure`: "“a.txt” is
  on “Backup”, a disk that can’t be written to." / "“a.txt” is locked. Unlock it in Get Info to change its tags." / a general sentence — the
  reason is asked only after a write failed), the others are still done. **Removing the last tag removes the attribute** (the system setter given
  `[]` leaves an empty list behind; `TagStorage.write` then `removexattr`s it). Measured: the setter keeps every other xattr and the rest of
  FinderInfo (only the label bits change), follows a symbolic link (the item it points to is tagged — as every read here follows it too), and fails
  on a locked file (`.failed`, nothing written).
- **⌘Z undoes a tag edit** (`TagUndo`): a tag change is not a file operation (nothing moves, `FileJournal` has no op for it), so it registers its
  own step on U1's ONE history, `FileUndo.shared.manager` — Edit ▸ Undo says Finder's words ("Undo Add Tag “Red”", "Undo Remove Tag “Red”",
  "Undo Edit Tags", "Undo Remove All Tags") and the order is shared with the file operations. Each step keeps every file's strings before and
  after (`TagStorage.changeKeepingBefore`); undo / redo write them back exactly (custom colours too) through the same `TagWriter`, but only on a
  file that still holds what the edit left (`TagStorage.restore` → `.changedSince` leaves it alone, as U1 leaves an item that changed since).
  Steps follow folders moved in the app (`FollowMoves` "tags-undo"). Each change the popover makes is its own step (Finder groups a popover's).
  A tag step plays by U1's rules through two small seams on `FileUndo`: `didRegisterForeignStep()` (a new step of another feature counts
  like a new operation, so a refused file step that is being put back never pops it) and `runForeignStep { … }` (Undo / Redo are dimmed
  while the tags are written, so a second ⌘Z cannot overtake the first). A step none of whose files still holds what the edit left is
  **stale** and leaves both stacks (`Outcome.leftAlone`); a file that cannot be written says so in the usual sheet.
- **`tagsNow(for:)`** (menus, the popover: they need the answer this instant) reads uncached files on the spot, **at most `readNowBudget` (1,000)**;
  past that an item is `nil` (not known) and `TagCoverage.of(_:inPartlyKnown:)` never says `.all` — so a ⌘A of 100,000 files does not stall the
  menu, and its lines add a tag rather than take one off things nobody read. The popover shows no tokens while some items are not known.
- **`TagDotsView`** (a plain `NSView`, hidden and zero-sized when the file has no coloured tag): `dots.url = entry.url`; it reads the store, repaints
  itself when the tags change and draws ≤ 3 distinct colours overlapping like Finder's (`ringColor` = the row's background, the selection colour on a
  selected row; `onChange` for the owner's layout). **The icon view** puts one in the info row in front of the size / item count (`IconItemView.tagDots`,
  the tile's VoiceOver value gets "Tags: Red, Urgent"). **The list** needs no view: `TagsListStyle` is a `ListViewHooks.shared.rowStyles` contribution (L1's seam) that gives a tagged row
  `nameAccessory` = `TagImages.dots(colors)` (one image of the dots, parted by a transparent ring instead of a background colour, so it reads on a
  selected row; L1 draws it at the trailing edge of the Name cell), `nameAccessoryLabel` "Tags: Red, Urgent" and `columnText[.tags]` = "Red, Urgent"
  (every name, with or without a colour). `TagStore.didChange` → `invalidateRowStyles()` restyles the rows in place (no reload). **Not done: sorting
  by the Tags column** (`ListColumnID.tags.sortKey` is still `nil`; it needs a `SortKey` in Core). The gallery and column views ask the same two
  things (`TagDotsView` or `TagsListStyle.style(for:)`) — nothing else to write.
- Colours of a tag: `TagColor.nsColor`, `TagImages.chip(for:)` (menus, popover, banner).

**Sidebar ▸ Tags** (`TagSidebarModel`, `SidebarSectionContribution` order 40): the seven colours in Finder's order, Finder's other favourite tags,
then the named tags in use (Spotlight's value list, most files first, ≤ 12), each with a **coloured dot** — `SidebarItem.tint: NSColor?` (new,
additive: the symbol's colour through SwiftUI's `.listItemTint(.fixed)`, kept by the system when the row is selected). `SidebarItem.isCurrent`
(new) highlights a row that has no `url` to compare with the pane (the tag whose list the pane shows). Refreshed when the app comes forward and
2.5 s after one of our writes adds a name. Rows: `sidebar.tag:<name>` (Tags is the sidebar's last section: under the Drop Stack card its last rows are scrolled out of a default-sized window — a test that clicks one calls `TagsTests.showEveryTag(app)` first, see "Drop Stack").

**"Files tagged X" — a pane state, not a view.** `PaneState.taggedFiles: String?` (Core) is the tag the pane lists instead of its folder.
It is one of two **overlays** a pane can have (the other is S1's `search`): at most one is open — `setTaggedFiles(name)` ends a search and
`setSearch(…)` ends a tag's list — and **Back closes whichever is open before it touches the history** (`PaneState.hasOverlay`, `canGoBack`,
`goBack`; the folder and history are left as they were: Hap's Q2.9). **One rule ends both** (`closeOverlay`, used by `goBack`, `navigate`,
`goForward`): the selected items that are in the pane's folder stay selected (Hap's `closeTagView`), the rest are dropped — so a file picked
in "Files tagged Red" that lives in the folder is still selected there, and a file from elsewhere never is. The session never saves an
overlay's selection as the folder's (`sessionSnapshot` filters by `hasOverlay`).
Escape (`tags.close`) and the banner's ✕ close the list too, by that same rule (`setTaggedFiles(nil)` → `closeOverlay`). The entries are not a custom view: `PaneEntrySources` (new, `Model/`) is
a tiny seam where a feature says "while this pane is in my state, **`PaneEntries.entries` are mine**" — so the list, the icon view, selection,
the status bar's count, Quick Look, the preview, Open, drag and the right-click menu all work on the listed files with no code of their own, and
the folder's listing stays subscribed underneath (it is back, fresh, the moment the list closes). It is asked synchronously on every
`PaneEntries.bind`, i.e. whenever the pane's state changes, and the entries get the pane's own sort, hidden-files rule and `entryFilters`
(`PaneEntries.display`). **S1's search results do not use it**: they are pushed with `PaneEntries.setOverride(entries)` in the order they
are ranked. While a source is answering, `setOverride` / the selection pruning of the folder's listing stand aside (a search that is ending
in the same breath as a tag's list opens must not put the folder back).
`TagPanes` answers it: the files come from the `TagIndex` (Spotlight `== tag`, ≤ 2,000, Trash dropped), **every file is re-checked against its own
tags** (Spotlight can be a second behind) and a write of ours patches the list at once (a file that gains / loses the tag joins / leaves).
`TagListBanner` (`paneTops`) is the strip above ("Files tagged “Urgent” · 2 items", `tags.banner.*`).

**File ▸ Tags… (`tags.edit`, no shortcut — Finder has none)** opens `TagsPopover` on the selection: an `NSTokenField` whose tokens are the tags EVERY
selected file has (what is typed stays a `String` until Return / a comma / leaving the field turns it into a `TagToken` — `tokenField(shouldAdd:)`),
completion from the known tags, and under it the list of tags to click (check = all have it, dash = some do). Changes are applied as they are made
(a `TagStore.apply` per added / removed name) and when the popover closes. Laid out by hand: Auto Layout in a popover that sizes itself from its
content loops for ever with a token field's height. The table refuses the keyboard, so typing and Delete keep working after a click in the list.

**Right-click ▸ Tags ▸** (C1's `ContextMenuContribution.lines`, id `tags.menu`, group `ContextMenuGroup.tags` = 60 — the menu's last block, Q2.11):
one **Tags** line whose submenu holds the seven colours (+ the named tags the selection wears) as lines with their `TagImages.chip`, `.on` when
every selected item has the tag, `.mixed` when some do; then a divider and "Tags…" (`TagsPopover.show`). Choosing a line adds the tag to every
item, or takes it off every one when all have it (`TagCoverage.choosing`). Only when something is selected (not the background menu).

**Tests.** `Tests/E2ETests/T1_TagsTests.swift` tags fixtures with the system's own setter (`Tagging.set`, restoring a custom colour by hand) and
starts the app with `SE_SPOTLIGHT_ROOT` = the fixture. State `features.tags`: `dots` (every dots view on screen: path, colours, names), `store` (cache
size, read batches, writes, re-reads, tracked folders, `listings` = how many listings each followed folder finished), `sidebar` (rows: name, colour), `index` (`spotlight` / `walk` / `none`), `pane` (`tag`,
`count`, `loading`, `canGoBack`), `popover` (open, title, tokens, suggestions, keyboard, `windowNumber`), `menu` (the last right-click menu's Tags ▸
lines: title, state on / mixed / off, hasImage; reach them with `app.menu(["Context Menu", "Tags", "Red"])`), `store.failures` (items whose write failed),
`store.undoRestores` (undos / redos run; the Edit menu's wording is U1's `features.undo.undoTitle`). The list's side: `features.list.accessories` (rows wearing dots). Popover: `app.popoverClick(identifier: "tags.popover.row:<name>")`,
`popoverType`, `popoverKey` (identifiers `tags.popover.field`, `.list`, `.row:<name>` with value on / off / mixed).

### Thumbnails — `ThumbnailService` (V1, `Features/Thumbnails`)

One small service every view that draws a file uses — the icon view today; the preview pane (P1) and the column view (V2) call the same thing:

```swift
let t = await ThumbnailService.shared.thumbnail(for: entry, size: 96)        // FileEntry, or a bare URL (reads mtime + size itself)
let t = await ThumbnailService.shared.thumbnail(for: url, size: 256, style: .content)   // .icon (default) or .content
// nil = no thumbnail (a folder, a package, an empty file, a type Quick Look cannot draw): draw the file's icon instead
tile.image = t?.image ?? icon                                                  // Thumbnail: Sendable; .image is an NSImage in points
```

- **Quick Look, off the main thread.** `QLThumbnailGenerator` (its own process); the awaiting, queueing and caching never touch the main
  actor (`@concurrent`). At most **8 requests in flight**, and the **newest request goes first** (`LIFOGate`, Core): the tiles on screen
  now asked after the ones that scrolled past. **Cancel the awaiting `Task`** (the tile was reused) and a queued request leaves the queue,
  a running one is cancelled in Quick Look — a tile's `prepareForReuse` / `didEndDisplaying` must do exactly that (`IconItem.stopWork`).
- **Shape (Q2.3).** `.icon` = what Finder draws in an icon (the picture in its frame with the shadow, a page with its corner turned): a
  *square* image with the picture inside; `Thumbnail.contentRect` (fractions, origin bottom-left) says where, `contentAspect` is the
  picture's own width ÷ height (1.6 for a 320 × 200 photo). `.content` = the bare picture at its own proportions. Draw either with
  `.scaleProportionallyUpOrDown`; never into a square that is not the image's.
- **Sizes are bucketed** (`ThumbnailSizing`: 32 48 64 96 128 160 192 256 pt) so dragging the icon-size slider asks Quick Look for a handful
  of sizes, not one per pixel; `cached(for:size:)` answers the exact bucket or the nearest other one (`isExact == false`) so a slider drag
  never blanks the grid. `isKnownWithout(_:size:)` remembers "Quick Look has nothing" (no second request for a `.xyz123` file).
- **Cache: memory only** (`NSCache`, 192 MB of decoded pixels, key = path + mtime + size + bucket, so an edited file gets a new thumbnail).
  The limit is a cost limit, so memory does not grow with the folder — measured: after scrolling through 5,000 PNGs at 64 pt the app's
  footprint is ~260 MB (debug build; `state.features.thumbnails.residentMB`, asserted < 500 MB by `fiveThousandImagesScrollSmoothly`).
  **No private disk cache — measured:** Quick Look's own cache is on disk and survives restarts. 400 PNGs (640 × 400), 64 pt, one request
  at a time: cold 14.9 ms/file, warm (same run) and warm in a **new process** 2.0 ms/file; 8 at a time 0.4 ms/file. Twelve 12-megapixel
  JPEGs at 96 pt: cold 18 ms/file serial, 5.5 ms/file with 8 at a time, warm 1.3 ms/file. A private disk cache would decode a PNG/JPEG per
  tile (≥ 0.3 ms) to save ≤ 1.3 ms, and would have to invalidate itself — not worth it.
- `state.features.thumbnails` (test driver): `requests`, `cacheHits`, `generated`, `noThumbnail`, `cancelled`, `peakInFlight`, `maxConcurrent`,
  `averageGenerationMs`. A new view should add no thumbnail code of its own — call the service and cancel its task.
- **File icons (`BakedIcons`, `Features/IconView`).** `NSWorkspace` icons are lazy `NSISIconImageRep`s: every `NSImageView` that receives one goes
  through IconServices again (a placeholder, a locale lookup, a render) — **half of the main thread's time while a big folder scrolled**
  (profiled with `sample`). `BakedIcons.shared.icon(for:points:scale:)` renders each icon once into a `CGImage`-backed `NSImage`. A view that
  puts many file icons on screen should use it (or its idea) rather than `IconProvider.icon` directly. **A folder's or package's own
  icon can change** (a custom icon pasted in Get Info is an `Icon\r` file inside it; an app is updated): the baked icon's key carries the
  item's modification time, and the icon view's `ChildFolderWatcher` calls `BakedIcons.shared.invalidate(path:)` for a child folder
  something happened in, then redraws that tile — so the new icon shows without a relaunch (`iconBakes` in the icon view's test state; X16 adds Quick Look's folder-icon arrivals to it, because a real folder's tile is read by Quick Look now).

### Folder icons and colours (X16: `Features/FolderIcons`, Core `FolderColor.swift`)

On macOS 27 `NSWorkspace.icon(forFile:)` / `effectiveIcon` answer the PLAIN generic folder for every folder (no paper sheet, no colour). **Quick Look's icon
representation is Finder's icon**: `QLThumbnailGenerator.Request(…, representationTypes: .icon)` draws the white sheet between the flaps of a folder that holds
something (at 16 pt too), the folder's colour, the special folders' glyphs and a customised icon (`com.apple.icon.folder#S` — never written by us). Measured:
300 folders in 0.04–0.11 s, and it answers FRESH right after a tag or content change (no stale cache). It returns 256 px whatever is asked, so `FolderIcons`
redraws it into the size asked (a 32 px row would otherwise hold 256 KB).
**The colour of a folder IS its Finder colour tag** (macOS 27): the LAST tag with a colour wins (`[Red, Blue]` → blue, `[Urgent\n6]` → red, `[Work\n0]` → default blue).

- **`FolderIcons.shared`** (main actor): `icon(for: entry | forPath:, points:, scale:)` → the cached Quick Look icon or `nil`, and on a miss ONE request is queued
  (deduplicated per path + size, ≤ 12 in flight, newest first, a cost-limited LRU of 48 MB). Real folders only (`applies(to:)`: `isDirectory && !isPackage && !isLink`;
  by path: an `lstat` that says directory, not a package name, not `/`). **Seams (additive):** `IconProvider.icon(for:size:)` / `pathIcon(_:size:)` and
  `BakedIcons.icon(for:points:scale:)` ask it first and fall back to `NSWorkspace`'s icon, so nothing ever waits and the first paint is today's icon. When an answer lands
  `FolderIcons.didChange` (`paths`) is posted and every `FolderIconSurface` redraws those rows / tiles **in place**; a stale icon keeps showing until its replacement comes.
- **`FolderIconSurface`** (`FolderIconSurfaces.swift`): a view that shows folder icons registers itself (weakly): list (`ListViewController`, `refreshIcons`), icon grid,
  columns (`columnTable(_:).reloadData(forRowIndexes:)` — a column is a cell-based table), gallery strip + big icon, search results, and the tab strip
  (`TabItemView.refreshIcon`, its own observer). SwiftUI bodies (preview card, status crumbs, Drop Stack, folder size, groups) draw through `IconProvider.pathIcon`
  / `BakedIcons`, which `touch` `FolderIconsGeneration` (an `@Observable`): only an arrival for a path some body drew bumps it, so a scroll through a big folder
  does not redraw them every 30 ms. A new view that draws folder icons implements the protocol
  (parents to watch, `folderIconsChanged`, `shownFolderIcons` for the test) — no other code.
- **Staying right.** (1) `TagStore.didChange` → `FolderIcons.tagsChanged`: only a folder whose COLOUR differs from the one its icon was asked for is asked again (a tag
  "Work" added costs nothing). (2) **Contents**: a folder's FSEvents stream does not report a change INSIDE a child folder, so `FolderIconSurfaces` runs ONE
  `ChildFolderWatcher` (V1's stream) per folder some surface lists (`folderIconParents`), shared and stopped when no surface lists it — never one per child; the icon
  grid keeps its own watcher and reports what it hears (`childrenChanged`). A stream is blind until live: 0.6 s after one starts, `verifyChildren` compares the cached
  folders' mtimes. (3) the entry's `modified` changing marks its icon stale (safety net). Quick Look needs the screen scale: the caller's, else the main screen's.
  (4) A bare-path lookup (tabs, crumbs: no `modified` to compare) trusts its picture for 15 s, then asks again (the old one keeps showing). A folder Quick Look
  could not draw is left alone for 30 s (`failedAt`: no retry on every paint); Quick Look in practice answers an icon even for a missing or locked folder.
- **Folder Color ▸** (`FolderColorMenu`): right-click ▸ Folder Color ▸ (No Color, divider, Red … Gray with `TagImages.chip`; `.on` / `.mixed` per colour; only when
  every selected item is a real folder; group `tags`, order 0 = just before Tags ▸), File ▸ Folder Color ▸ (a `MenuPlacement` with `submenu:`), commands
  `folder-color.none|red|orange|yellow|green|blue|purple|gray` (palette + test handle; `when` = all real folders). It goes through T1: `TagStore.apply(.folderColor(c))`
  → `FolderColor.setting` inside the writer (standard colour tags off, the chosen one LAST, every other tag kept), `TagUndo` ("Undo Folder Color"), `TagAlerts`.
  Core `FolderColor` (`color(ofRaws:)`, `setting`, `coverage`) is unit-tested (`FolderColorTests`). "No Color" takes only the STANDARD colour tags off: a folder that also
  wears a coloured tag with a name of its own (`Urgent\n6`) stays that colour, as in Finder.
- **Test state** `features.folderIcons`: `icons` (every folder icon a view shows [plus `tabIcons`: the key window's tab strip]: `path`, `points`, `source` = `quicklook` when the view holds the very image the service
  handed out else `fallback`, `sheet`, `sheetScore`, `tint` [r,g,b] of the front flap, read off the pixels the VIEW holds), `requests`, `cacheHits`, `invalidations`,
  `arrivals`, `failures`, `watchers` (folders with a stream), `repaints`, `menu` (the last right-click's Folder Color ▸ lines). A sheet shows as white (255) at
  the paper row at every size (16 / 64 px); an empty folder scores ≤ 145 there (`FolderIconSample.sheetThreshold` 200). The column view's state asks its table for the
  cell it WOULD draw, so it does not prove the redraw — that was checked by hand (disabling `folderIconsChanged` leaves the sheet out of the column).
  `X16_FolderIconsTests` also checks a 1,000-folder list asks Quick Look for ≈ a screenful (25 shown, 28 requests).

### Type to select in every view (X14: `Features/TypeSelect/GridTypeSelect.swift`, Core `TypeSelect.swift`)

The moment a window is open, typing a name selects it — in the **icon grid, list, columns (the focused column) and gallery strip** alike — and when no name starts
with what was typed the **nearest** name is selected instead of nothing. One engine for all four: `GridTypeSelect` (app target) takes the key from the view's
`keyDown` (`IconCollectionView` — the gallery's `GalleryStripView` inherits it —, `ListTableView`, `ColumnBrowser`) and returns the item to select; each controller
selects it through its own selection path (so the status bar, preview pane and Quick Look follow; the ⇧ anchor becomes that item) and scrolls it into view.
**AppKit's own type-select is switched off** (`allowsTypeSelect = false` on the table and the browser): it searches the row range it is given and excludes the row the
word began on, so "xome" with Home selected was "no match" and AppKit restarted the word from "e"; a collection view has none. Keys with ⌘ ⌃ ⌥ are never letters (⇧
makes a capital), Return / Tab / Esc / Delete / arrows are not characters of a name and end the word, a pause (`TypeSelect.pause`, 1 s — the system's) starts a new word,
and a Space is part of the name only while one is under way (`TypeSelectBuffer.isTyping`; otherwise Quick Look's — the `TypeSelectsWithSpaces` seam in Quick Look).
A text field being edited or a sheet has the keyboard, so keys never get here. A word that grows by a letter is searched from where the shorter one first matched
(`narrowing`, dropped when the list or that row's name changed), so 100,000 names are scanned once per word, not once per key; a key held down is typed once (its
repeats are swallowed).
**"Nearest" (`NameFolding.nearestMatch`, Core, unit-tested in `TypeSelectTests`; everything case-, accent- and Unicode-form-insensitive through `NameFolding.fold`):**
(a) a name that starts with the typed text wins (`firstMatch`: exact accents first, top of the list first); (b) else the name sharing the **longest start** with it ("hoem"
shares "ho" with Home and Hotel, nothing with Images — the first letter keeps its promise); (c) among those the **closest in spelling**: the Damerau (optimal string
alignment) distance between the typed text and the best-matching START of the name, `min over k of d(typed, name.prefix(k))` ("hoem" → Home by one swap, "homx" → Home);
(d) still tied: the alphabetical neighbour — the first of them that sorts at or after the typed text, else the last one before it; (e) still tied: the one higher in the
list. With no shared first letter b is empty and c–e run over all names ("xome" → Home; a lone "x" with no X-names → the name right after it, else the last). Only the
first 32 typed letters count, names are folded only as far as the word needs; 100,000 names take ~25 ms (`NearestMatchSpeedTests`). Proven end to end by
`X14_TypeToSelectTests` (all four views, no click first, Space, rename field, search field, ⌘⌃⌥, a new tab, a relaunch into icons).

### Icon view (V1, `Features/IconView`)

`views` contribution `icon` (replaces the view switch's placeholder): ⌘1, View ▸ as Icons, the toolbar's view switch. An `NSCollectionView`
with a stock flow layout (uniform item size ⇒ O(1) layout, and only the tiles on screen exist: **50,000 entries show in 0.7 s and scroll
at 6,000 pt/s without one late frame**). Finder's look: the icon (or its thumbnail), the name under it wrapped to **two lines and cut in the
middle** (`NameFitting`, Core — measured with the very label that draws it), **"12 items"** in secondary text under a folder (hidden files do
not count; `FolderItemCounter`, counted off the main thread, ≤ 4 at a time, newest tile first, remembered by the folder's mtime so a revisit
costs a `stat`; `ChildFolderWatcher` is one FSEvents stream on the shown folder that recounts the child folders something happened in).
Selection looks like Finder's: a grey rounded square behind the icon and an accent-coloured pill behind the name (system colours only;
grey while the window is inactive).

- **The header and the tiles follow the GridView artboard** (every feature of the design ships; the style is macOS'):
  - *Header* — the top of the grid's section header (`IconSectionHeaderView`, a flow-layout supplementary view, so it scrolls with the tiles
    and under the toolbar like them): **"4 folders · 5 files"** in secondary text (`GridSummary`, Core: a folder of apps says "53 apps",
    nothing while the folder loads or cannot be read) and the **sort pull-down** "Sort: Kind, then name" — a small stock `NSPopUpButton`
    (`pullsDown`) listing Name / Kind / Date Modified / Size and Ascending / Descending, the current ones ticked (`GridSort`, Core). Its items
    run the commands `icon-view.sort.<name|kind|dateModified|size>` and `icon-view.sort.ascending|descending` (no menu line, no key, icon
    view only), which set **the pane's sort** — the list shows the same order. Under it the section's title, **"Folders and files"**.
  - *Seams for G1 (groups)* — `IconViewSeams.groupCount = { pane in … }` puts "3 groups · " in front of the line;
    `IconViewSeams.headerAccessories.append { ctx in <one stock control> }` adds a control after the sort pull-down ("Groups first");
    a "Groups" section is one more section of the collection view with the same header view and its own title.
  - *Tiles* — under the name, in secondary text: a folder's "12 items", a **file's size** ("184 KB", the system's formatter), a package's
    kind ("Application"). A file wears its **kind badge** — the extension in capitals, at most four letters ("PDF", "MD", "XLSX", "SH"),
    white on a small rounded rectangle in a system colour (`KindBadge`, Core: PDF red, sheets green, code and office documents blue,
    archives purple, audio teal, the rest grey) at the bottom right of its picture. No badge on a folder, a package, a name without an
    extension, a photo or a video (the picture is the content), nor on icons under 48 pt. VoiceOver reads a file as name + "PDF, 184 KB".
  - *Rename and cut are F1's seams* — the controller is `RenameableContent` (Return / File ▸ Rename / a new folder edit the tile's name
    label through `InlineRename`, a reload under it is survived with `suspend` / `resume`), the grid is `EntryNameHitTesting` (the slow
    click on a name), and a cut tile is drawn at `ClipboardState.cutAlpha` until it is pasted.
- **Selection:** click, ⌘-click (toggle), ⇧-click (the range from the anchor — `IconCollectionView` does it itself, the collection view only adds the one
  tile), ⌘A, arrows in two dimensions (native; ⇧ + arrow extends in reading order, `GridSelection` in Core; **with nothing selected** — after a click on empty space, a folder that was just opened — the collection view does nothing, so the first arrow selects the first tile, ← / ↑ the last: `GridSelection.start`, X28), the **rubber band** from empty
  space (native; ⌘ adds) — and **empty space includes a tile's margins and the room around a short name** (MS1, as Finder): only the icon
  and the name pill are the file (`IconItemView.hitTest` / `isOnFile`, which the collection view asks for its selection, its rubber band
  and its drag alike; code that looks by frame uses `IconCollectionView.fileIndexPath(at:)`, never `indexPathForItem(at:)` alone — clicks,
  double-clicks and the right-click follow it). The native band takes every cell it touches, so the controller's
  `shouldSelectItemsAt` / `shouldDeselectItemsAt` keep only the files whose icon or name it touches (`IconGridMetrics.band`, asked of the
  layout so tiles scrolled out of sight count too; both return at once when no band is running — ⌘A over 100,000 items must cost nothing) and
  the tiles' live highlight follows it (`bandRect`, grown in `mouseDragged` / `mouseUp`). Tiles are at least `IconGridMetrics.itemSpacing` /
  `lineSpacing` (12 pt) apart, a plain click inside a multi-selection collapses it on mouse-up (also ours — the collection view does not).
  The controller pushes the selection into the model and follows the model back (Up, ⌘A…); the anchor/focus of ⇧ are view-local.
- **What gets selected comes into sight (X28)** — a typed name, ⇧ + arrow, a new folder, a paste, a renamed file, the folder ⌘↑ comes from — through `bringIntoSight(_:)`
  (Core `GridScroll`: no further than it takes; the first row brings the header along), **never `scrollToItems(at:scrollPosition: .nearestVerticalEdge)`: on macOS 27.2 it
  does nothing at all** (measured; `.bottom` and `.centeredVertically` do scroll), so all of those were selected out of sight and a new folder's name did not even open.
  Only what was not selected before scrolls the grid: a ⇧-click never does (its tile is under the pointer), nor does a file of the selection that went away
  while the user had scrolled on. `X28_InSightTests` asks the same of all four views.
- **…and stays there when the tiles flow into other rows (X28)**: a terminal opens beside the pane, the preview, a narrower window, another icon size. `tilesMayHaveFlowed()`
  goes along with the first selected tile if the user could see it (`selectionIsInSight`: looked at on every step of a scroll, one tile, so it costs nothing); who had scrolled
  away from it stays where they are. A grid that is made anew (the pane showed another view, a search ended) is filled in `viewDidLoad`, before it has a size: its first scroll —
  to the selected file, or to where Back left the folder — waits for one (`waitingScroll`). Two traps, both measured: the insets come in a SECOND round of the same layout pass and
  change the columns once more (so it looks again a turn later), and while a pane is put into another place of the split the flow layout answers with EMPTY frames, which are no answer.
- **A tile whose name is being edited can go at any moment (X28): `NSCollectionView` uses the tile with the first responder again like any other** (a table keeps such a row). Measured on
  macOS 27.2: with other columns (a wider window, a pane beside it) it configures the tiles IN PLACE for other files — the open field then named another file —, and a tile that is scrolled
  away is HIDDEN first (`-[NSCollectionViewItem _setHiddenForReuse:]`), which ends the editing before `prepareForReuse` is called and saved half a name. So the field tells of its end while
  its tile is hidden (`TileNameField.onTaken`), `prepareForReuse` asks too, and `IconViewController.nameLosesTile` → `goOnRenaming` goes on: in the tile that shows the file now, else in a
  field of its own at the file's place in the grid (`tilelessName`, moved along by `placeTilelessName`), so the user can scroll away, type on and come back.
  ⌘O / ⌘↓ / double-click open through `file.open`, as in the list (Return renames since F1).
- **Icon size:** the slider at the right of the status bar (a `statusItems` contribution, `status.icon-size`, only while the active pane shows icons;
  32–256 pt, default 64 like Finder) + View ▸ Make Icons Bigger / Smaller (±16). One value for the whole app, remembered in settings namespace
  `icon-view` (`IconViewPreferences`; written 250 ms after the last change).
- **The view choice is remembered per folder** (`FolderViewMemoryFeature`, settings namespace `folder-views` = `{path: viewId}`, 2,000 folders, oldest
  go first; `FolderViewMemory` in Core). It works for **every** registered view (list, columns…) and needs no edit anywhere: one invisible
  `overlays` contribution per window watches the panes. Arriving in a folder shows its remembered view; choosing another view while in a
  folder remembers it for that folder. A folder nobody chose a view for keeps the view the pane already has.
- **Test hooks:** `state.features["icon-view"]` = `iconSize`, `columns`, `entries`, `visibleTiles`, `tilesWithThumbnail`, `scrollY`, `bench`,
  `summary`, `sortTitle`, `sectionTitle`, `iconBakes`, and `tiles[]` (name, path, `info` = the count / size text, `badge`, `dimmed`, `label` = the name as shown, `labelLines`, `hasThumbnail`, `thumbnailAspect`, `thumbnailPixels`, frame).
  Each tile is ONE accessibility element: role `AXCell`, identifier `entry:<path>`, label = name, value = "18 items" / "PDF, 184 KB", `selected` = its selection.
  The header's elements are `icon-grid.summary`, `icon-grid.sort` (an `AXMenuButton` whose label is its title — its menu is modal, so a test runs the
  `icon-view.sort.*` commands) and `icon-grid.section-title`. The
  list's own `identifier` is `icon-grid` (E2EKit's launch waits for `list` **or** `icon-grid` — a folder may open in icons straight away).
  e2e-only commands: `icon-view.bench-scroll` (a scripted top-to-bottom scroll on the display link, falling back to a 60 Hz timer when the
  display is asleep, recording frame intervals into `bench`), `icon-view.scroll-to-end` / `icon-view.scroll-to-start`. Never ask the app for `state`
  *while* measuring — a state answer lists every name and costs the main thread real time.
- **A file that is written to changes its own tile only (X28).** While the files and their order stay the same (`ListDiff.between(…, maxStretch: 0)`), the grid and the gallery's strip
  call `refresh(with:)` on the tiles whose entry changed — the text under the name and the picture, which stays until there is a new one (asked for half a second later, so a log that grows all
  the time asks twice a second at most) — and leave the rest, the selection and a name that is being typed in that very tile alone. `reloadData()` makes every tile anew: an agent at work beside the
  icons took twice the processor. It is for files that come, go or change places, and for a tab nobody sees (`isShown`): that one is made when it comes forward. URL → row is `PaneEntries.index`
  (for a big folder it comes from the background; never a dictionary of the view's own), and the header's counts are made when the entries change, not on every selection. Test state
  `reloads` / `refreshes` (`QuietTests.oneFileIsWrittenTo`).
- **The grid never sits sideways (X24).** While the window's chrome moves (a terminal opens as the preview pane slides away, a pane is taken out
  of one split and put into another) a pane can for a moment have safe-area insets WIDER than itself — the owner's log: a pane 766 pt wide with
  insets of 210 and 1,236. `NSCollectionView` then gives itself a frame thousands of points to the left and **stays there** when the insets are
  sane again: the right height (so the scroll bar looks fine), no tile on screen, none in the accessibility tree ("165 items" and an empty pane)
  until the view is made anew. The list, the columns and the gallery come back by themselves; the grid does not. So `IconViewController.watchAxis`
  follows the grid's frame, the clip view's bounds / frame and `contentInsets`, and one main-queue turn after a change (never inside the layout
  pass) `putBackOnAxis` puts the grid at x 0 and the clip at `-contentInsets.left`, and invalidates the layout — only when it is off
  (`isOffAxis`; nothing while the insets still leave no room). Anything that scrolls the grid by code keeps that x (`-contentInsets.left`, never 0:
  the content runs under the sidebar). Test state `gridX`, `scrollX`, `insetLeft` / `insetRight`, `axisRecoveries` (0 in ordinary use); the e2e
  command `split.e2e-impossible-insets` gives every pane such insets, and takes them away again (`X24_GridOffAxisTests`, all four views).
  The cause in AppKit was not removed (the transient insets are its own); a new pane view built on `NSCollectionView` needs the same guard.
- **Measured** (`V1_IconViewTests/fiveThousandImagesScrollSmoothly`, 5,000 PNGs, a scripted scroll top to bottom on the display link, on a Mac with load ≈ 8; "late" = a
  frame more than 1.5 display intervals after the one before): release build at 60 Hz — first screen with thumbnails after 0.2 s; at 4,000 pt/s 1,211 frames,
  **8 late (0.7 %)**, worst gap 33 ms (one missed frame); at 8,000 pt/s 583 frames, 27 late (4.6 %), worst gap 33 ms. An idle Mac at 50 Hz: 0 late at 4,000 and 4 late
  at 8,000. Debug build: p95 24 ms, worst 54 ms. At 8,000 pt/s Quick Look (≈ 450 thumbnails/s) cannot keep up, so ~1,400 requests of tiles that had already scrolled
  off were cancelled. The e2e asserts what a user sees at any refresh rate (typical gap < 33 ms, < 3 % of gaps over 50 ms, none over 0.4 s), because "late" depends on
  the refresh rate and on load.
  Before the fixes below it was 70–80 % late (typical gap 50–95 ms): file icons going through IconServices on every tile (`BakedIcons`) and a text-field
  measure per name (`IconItemView.displayName`: a one-line Core Text width answers it for every name that fits).

### Windows, tabs and the session (N2)

**Native tabs.** Every window is a `BrowserWindowController` (`tabbingMode = .automatic`, one `tabbingIdentifier`), and a *tab* is
one of them, grouped by AppKit (`NSWindowTabGroup`), with the system's ⇧⌘\ overview. **The tabs are drawn by the app (TB1)**, not by
AppKit's bar: see "Tabs in the title bar" below. So each tab has its
own `BrowserModel` (history, selection, view, sort, hidden flag) and, later, its own preview state. `WindowRegistry` (in
`AppServices`) lists every tab in `controllers`; `tabGroups` is what the user sees as windows (each an `NSWindowTabGroup`, tabs in
tab-bar order), `tabs(of:)` / `selectedTab(of:)` navigate it, and `focused` is the tab showing in the key / last focused window.
- **Open one from code** (the seam other stories use): `ctx.window.openInNewTab(url, select:, activate:)` — a tab right after the current
  one, on `url`, copying the view / sort / hidden flag of the pane it came from — and `ctx.window.openInNewWindow(url, select:)` (a
  window cascaded from the current one). Both are `WindowContext` extensions in `Features/Windows/WindowManager.swift`
  (`WindowManager.openTab(at:from:)` / `openWindow(at:from:)` when there is no context). A context-menu item for a folder uses the
  commands `file.open-in-new-tab` / `file.open-in-new-window`.
- **⌘-double-click a folder** opens it in a new tab (`Features/Tabs/CommandDoubleClick`, called from `SuperExplorerApplication.sendEvent`):
  one hit test for the `entry:<path>` accessibility identifier, so every view — present and future — gets it with no code of its own.
  `Opening.open` (Navigation) still opens a folder in place; opening several folders at once as tabs is a one-liner there.
- ⌘N opens a window on the **active folder** (`WindowManager.newWindowFolder` — K2's "new windows show" setting goes there). With no
  window open ⌘N / File ▸ New Window opens one on the start folder (`Command.runWithoutWindow`); the app stays alive without windows
  and the Dock icon opens one. ⌘W closes the tab, ⇧⌘W the window with every tab (`WindowManager.closeWindow`).
- **View ▸ Show All Tabs (⇧⌘\), Window ▸ Move Tab to New Window, Merge All Windows** are the system's own selectors on the `NSWindow`
  (lines added in `MenuBuilder`; AppKit validates them). There is no "Show Tab Bar": the strip always shows.
- **Tabs in the title bar (TB1, `Features/Tabs/TabStripView`, `BrowserWindow+TabStrip`).** Windows use the `.expanded` toolbar style with a
  hidden title, so the title bar has its own row above the toolbar; the strip fills it, under the traffic lights: folder icon and name per
  tab, the showing tab a card that runs into the toolbar, "+", a close button on hover, middle-click, a context menu, drag to reorder
  (pulled well away = a window of its own), and file drags (drop = into that tab's folder, resting = show that tab). Every window of a tab
  group has its own strip listing the group; `TabStrips.setNeedsReload()` rebuilds them all after anything that changes a tab.
  AppKit's tab bar (a `.bottom` title bar accessory) is kept hidden by `BrowserWindow`; `state.windows[i].systemTabBarVisible` must stay
  false. The strip is a **subview of the title bar view**, not a `.left` accessory: the binary is stamped SDK 26.0 (SwiftPM stamps the
  deployment target) and AppKit then gives such an accessory both title bar rows, over the toolbar — a prototype built with `swiftc`
  alone (SDK 27) does not show this. Because the toolbar spans the window, the sidebar and the inspectors have
  `allowsFullHeightLayout = false` and the toolbar has no tracking separators. **Their glass still runs up behind the see-through
  title bar to the window's top** (their wrappers are full height whatever that flag says), so the bar over them took their tint and
  a tab across the sidebar's edge was two colours: `installTitleBarBackdrop` puts the window's background material
  (`.contentBackground`, within-window, takes no click) at the bottom of the system's title bar BACKGROUND view — the bottom-most
  sibling below the title bar view; inside the title bar view it covers the system's light tint (the bar goes as dark as the list),
  and in a sibling above it, it covers the tabs. macOS 26+ only. Check by pixel: the same colour left and right of the sidebar's edge. Tests find tabs as `tab:<index>`, `tab.close:<index>`, `tab.new-button`.
  The two rows make the title bar 76 pt (the single unified one was 52): a new window is 724 pt tall, and the close button's centre is
  (16, 16), not (26, 26).
  **The toolbar's buttons are Finder's size (X21: 36 pt tall, 8 pt above and below — measured against a Finder window on macOS 27.2,
  where a 52-pt unified toolbar is 8 + 36 + 8).** Two facts of the `.expanded` style make that: (1) AppKit stretches every bordered item
  to the TALLEST item of the row, so `PathBarView.height` (36) is what sets the height of all the capsules (at 28 they were 28-pt
  capsules; a taller item gives taller buttons, not padding); (2) it puts them flush against the top of their row and leaves 8 pt
  under them, so their top padding comes out of the tab row: the strip's band stops 8 pt short of its row's bottom
  (`TabStripView.toolbarPadding`), which left a 24-pt band for 22-pt tabs and the 18-pt Update capsule (3 pt clear, X19).
  **TB6 (the owner's call: taller tabs): the padding is 5 pt now, the band 27, the tabs 26** — the row's 32 pt are AppKit's and cannot grow, so more tab is less padding.
  A press anywhere at a tab is the tab's (`TabStripView.clickArea`: the row's whole height, the padding under it too, and half the space to its neighbours).
  A window saved before X21 keeps its frame, so its files lose the 8 pt; new windows are 8 pt taller (`Metrics.windowSize`).
  **Control size (X22, `ToolbarItems.useFinderSize`).** In the `.expanded` style AppKit builds the toolbar's controls as `.large` (28 pt)
  and only stretches their glass capsules to the row (X21), so single buttons were upright ovals (31.5–34 pt wide) and a group's
  highlight was 24 pt tall in a 36-pt capsule, touching its end. Finder's are `.extraLarge`. There is no setting for it: on every
  toolbar `refresh` (next run-loop turn) the `.large` controls inside the title bar's `NSToolbarItemViewer`s are made `.extraLarge` —
  a private class NAME is matched, nothing private is called, and if it changes the toolbar just looks as after X21. The search button
  is as wide as its folded field, so the field gets a least width of 36 (`se.round`). Tried and dropped: redrawing each symbol on a
  wider canvas (right outer sizes, wrong insets inside, the magnifier off centre; it also needed an own sidebar button).
  Compare with Finder by pixel, and look INSIDE the capsules too (icon centring, the highlight's inset), not only at their outlines.
- **The first tab starts where the sidebar ends (TB2, `TabStripView.leadingWidth`).** With the sidebar shown (window not in full screen) the first tab's
  left edge is the sidebar's right edge (`sidebarEdge`: the sidebar split item's view, converted into the strip), never less than `clearOfWindowButtons`
  (the zoom button's right edge + 12) — which is also where it starts with the sidebar hidden, and in full screen. It follows live through
  `NSSplitView.didResizeSubviewsNotification` and the sidebar view's frame notification (`watchSidebar()`, called from `installTabStrip`): a divider drag,
  ⌃⌘S and its slide (210 → 81 in ~8 layout passes), a window resize. **Measured (macOS 27): a collapsed sidebar's view rests at its full size at x 0, so
  `isCollapsed` alone says nothing about its edge — it counts only while its view is left of x 0 (sliding)**; the capacity cap keeps the tabs' least width,
  "+" and the drag room inside a narrow window. Test state `features.tabs.strip` = `{leading, clearOfWindowButtons, sidebarEdge, firstTabX, trailingRoom,
  trail (the places the first tab started at, each once), emptyLeadDragsWindow, registeredForDrops}`; e2e `TB2_TabsAfterSidebarTests`.
- **The address bar starts where the first tab does (TB3, `Features/PathBar/AddressBarItemView`).** The bar's toolbar item is a wrapper: an empty gap, then the bar.
  The gap follows `TabStripView.leadingWidth` (`alignAddressBar`, asked for by the strip's layout and the wrapper's own); it is 0 where the toolbar's buttons already reach
  further (sidebar hidden or very narrow, full screen) — there the TABS start where the bar does (`TabStripView.addressBarStart`; with the bar hidden, at `clearOfWindowButtons`) — and never squeezes the bar under `PathBarView.minimumWidth`. Measured on macOS 27.2: an empty item in front cannot do it (the toolbar
  gives every item at least 36 pt), and a negative alignment rect moves the crumbs but not the glass (the system's capsule covers the item's alignment rect). So the item is
  `isBordered = false` and the wrapper holds the capsule itself, an `NSGlassEffectView` (macOS 26+; macOS 15 draws none). `item.view` is the wrapper: find the bar with
  `PathBarView.find(in:)`. Test state `features.pathbar.item` = `{gap, earliestX, glassX, systemCapsule}`; e2e `TB3_AddressBarAfterSidebarTests` checks the glass's edge, not only the view's.
- **The sidebar button stands right in front of the address bar (TB5, `Features/Sidebar/SidebarToggleItemView`)**: our own item `sidebar.toggle` (placement `.sidebar`), not the system's `.toggleSidebar`,
  because the gap that pushes it to the sidebar's edge has to be inside the item (TB3's reason). It is unbordered and its button sits in an `NSGlassEffectView` circle (as the address bar does). `TabStripView.alignAddressBar`
  aligns the button first, then the bar takes what is left; `AddressBarItemView.earliestStart` leaves the button's `push` out (else the tabs would never slide back). It is pushed only while the bar
  is the next visible item. A saved toolbar is migrated (`ToolbarConfigMigration.sidebarButton`). e2e `TB5_SidebarButtonTests`; identifier `toolbar.sidebar.toggle` — whose accessibility frame is the whole ITEM, gap included: click at `features.sidebar.button`'s frame.
- A tab's switching (⌃Tab, ⇧⌘], ⌃⇧Tab, ⇧⌘[) is `Tabs.select(offset:)`, not `selectNextTab:` — AppKit only honours that for a key window
  whose tabs have all been on screen (a restored window's other tabs have not). All four chords are in the commands' `extraKeys`, so
  the KeyRouter takes them before any view sees the key (the list's type-select, the key-view loop); the Window menu lists them in
  the system's order (Show Previous Tab, Show Next Tab, Move Tab to New Window, Merge All Windows).
- Under e2e `-AppleWindowTabbingMode manual` is passed to the app (E2EKit), so a developer's "Prefer tabs when opening documents" never
  turns a test's ⌘N into a tab.

**The session** (`SuperExplorerCore/Session.swift`, `WindowPlacement.swift`; app side `Features/Windows/SessionRecorder` +
`WindowManager.restore`). `<SE_USER_DATA>/settings/session.json` = `SessionSnapshot { version, windows[] }`, windows back to front (the
last is the frontmost), each `{ frame, isFullScreen, selectedTab, tabs[] }` (frame = the one outside full screen), each tab
`{ layout, activePane, panes[] }`, each pane `{ path, history (±50), historyIndex, selection (≤ 500), anchor, viewMode, sort, showHidden }`.
- *Written* ~350 ms after any change (a model's state, a window move / resize, full screen, the tab bar: KVO on `tabGroup.windows` /
  `selectedWindow`), and **last thing on quit** (`applicationShouldTerminate` → `saveForTermination`; after that nothing writes, so the
  windows closing at exit never empty it). Closing the last window keeps the session as it was just before — the next launch
  brings that window back **with every tab it had** (Hap's E14.4); an empty session is never written. The red close button of a
  window with tabs closes every tab, and by `windowWillClose` AppKit has already taken the tab out of its tab bar, so the
  session is noted in `windowShouldClose` (`SessionRecorder.windowMayClose`: the tab bar is still whole) and written by
  `windowIsClosing` once no window is left; ⇧⌘W does the same through `whilePaused`. The file is replaced in one step
  (`SettingsStore.set` writes atomically): a crash mid-write leaves the previous session.
- *Read* at launch before the first window: every window and tab comes back — frame, tab order and grouping, the tab that was showing,
  full screen (toggled last, once every window exists), stacking (the window that was in front is in front). A saved frame goes through
  `WindowPlacement.place`: a frame whose title bar is on a connected display stays; one on an unplugged display is centred on the main
  screen, shrunk to fit, and cascaded when several had to move. A folder that no longer exists reopens at its **nearest existing parent**
  (`SessionSanitizer`, run off the main thread right after the windows appear; history entries that are gone are dropped, a selection in a
  vanished folder too) — and a folder on a **disk that is no longer mounted reopens at home** (`reopenFolder`: when the nearest
  parent would be `/Volumes`, the e2e `SE_VOLUMES_DIR`, or `/`, that says nothing about where the user was). A damaged file, a newer
  `version`, or windows without tabs: the normal first window opens. Saved windows come back as the windows they were even with
  System Settings ▸ "Prefer tabs when opening documents: Always" (each one is ordered in with `tabbingMode = .disallowed`, then
  `.automatic` again — that setting is about new windows; ⌘N still follows it).
- **Adding a field to the session** (a pane's column widths, a tab's split, a window's preview state): decoding asks only for what a
  window cannot come back without (frame + tabs, panes, path). Give the new field a default in the memberwise `init` and read it
  with `(try? c.decodeIfPresent(…)) ?? default` in the struct's `init(from:)` — a file written by the build before yours must still
  bring the user's windows back (`SessionTests.aFileFromAnotherVersionKeepsItsWindows`). Bump `SessionSnapshot.currentVersion` only
  when an OLDER build must not read the new file at all.
- **Why our own file and not `NSWindowRestoration` / `encodeRestorableState`** (S0.1 first used AppKit's; N2 replaced it — `SE_RESTORE`,
  `AppEnvironment.restoresWindows`, `AppDelegate: NSWindowRestoration`, `BrowserWindow.encodeRestorableState`, the `NSQuitAlwaysKeepsWindows`
  default and `setFrameAutosaveName` are gone). AppKit restoration is skipped when System Settings ▸ "Close windows when quitting an
  application" is on, and Finder always reopens its windows — we must come back whatever that says. It saves only what each window
  encodes (here: a folder — no history, selection, sort, view, tab order or grouping), lives in `~/Library/Saved Application State/`
  (outside `SE_USER_DATA`: a test could neither isolate nor read it), and does not sanitise a display or a folder that is gone. So every
  window sets `isRestorable = false` (nothing is restored twice) and no frame autosave name; `state.windows[i].isRestorable` /
  `frameAutosaveName` report it. A feature with state worth restoring adds it to the pane / tab snapshot in `Session.swift` (and a test).
- Every window has `collectionBehavior.fullScreenPrimary` (the green button, View ▸ Enter Full Screen ⌃⌘F). Full screen is the one thing a
  routine `make e2e` must not do (it switches the owner's display to a new Space): that test is opt-in, `SE_E2E_FULLSCREEN=1 swift test
  --filter N2_TabsAndWindowsTests/fullScreenComesBack`.

### Column view (`Features/ColumnView`, V2)

View id `column`, ⌘3 (`view.as-columns`, View ▸ as Columns), `hidesPreviewPane: true`. It is Finder's own column control, a stock
**`NSBrowser`** in item mode (`ColumnBrowser` = a thin subclass: right-click menu from `contextMenuItems`, → on a file does
nothing). **A row drags its file only from its icon or name** (MS1): `canDragRowsWith` refuses a drag that began in the empty rest of the
row, and the column's own table then selects the rows the pointer passes (no rectangle is drawn — `NSBrowser`'s tables are not ours to
subclass). The press point is `ColumnBrowser.pressLocation` (noted in `hitTest`): the delegate is handed the DRAGGED event, whose
location has already moved. **← in the first column does nothing — Finder's, and `NSBrowser`'s own behaviour** (Hap's E3.2 went up one folder there;
native first wins: ⌘↑ goes up). The model stays the truth; the browser is driven by **plans**
(`SuperExplorerCore/ColumnLayout.swift`, pure and unit-tested): `ColumnPlan.make(root:path:selection:)` says which folders the
columns list and what each selects, `ColumnPlan.paneTarget` turns what the browser shows back into the pane state — *the pane is
in the folder of the deepest column that has a selection, and selects what that column selects* (so a selected folder is
selected in its parent and its contents are the next column; opening it with ⌘↓ / ⌘O / double-click makes it the pane's folder —
both read as the same plan). `ColumnViewController` compares plans (`matches`), so a change that came from the browser never
rebuilds it. **The first column** is the folder the pane was in when the view was entered; it stays while the pane is inside it
and the columns start over from the new folder when the pane leaves it (sidebar, Back past it, ⌘↑ at the first column).
- Each column lists its folder through the directory service (`ColumnFolder`: same entries as the list — hidden files, entry
  filters, Finder order — and the shared FSEvents watch), so a change on disk reloads **that column only**
  (`reloadColumn`, selection restored by URL — read off the rows the column showed BEFORE the change, `ColumnFolder.childrenBeforeChange`;
  the column keeps its scroll offset, and a selected row that was on screen is scrolled back into sight when an arrival above pushed it
  off); `ColumnNodes` keeps one `NSObject` per URL because the browser remembers items by identity. Packages and files are leaves
  (preview column), folders are branches.
- **Preview column**: `NSBrowser` shows the preview view controller of a selected leaf as its last column (stock AppKit
  controls: big picture, name, "Kind – size", Created / Modified). It keeps only the controller's VIEW, so
  `ColumnViewController` owns the controller; it asks for the same leaf again on every second click, so return the same
  controller. The picture is the file's Quick Look thumbnail at its own proportions (`ThumbnailService`, `.content`; the icon until it
  arrives and for what Quick Look cannot draw); name and details are leading-aligned, as in Finder.
- **A folder that goes away under the columns** (deleted or renamed outside the app while it is a middle column — or Back into one that
  is gone): `leaveVanishedFolder` walks the folders from the first column down to the pane's; when a column's listing no longer holds the
  next one (asked of the raw listing, so a hidden folder counts as there) and a `stat` agrees, the pane's own listing is asked to look
  again (`relistAsked`, once per folder) — it never navigates itself. Where the pane goes is R1's `Features/Vanished` (below), the same
  in every view: settle, a rename in place followed, the dead places out of the history, the notice. (Each folder has its own watch, so
  the column that shows the change can be a moment ahead of the pane's listing; a navigation of the column view's own used to win that
  race and land in the parent of a folder that was only renamed.)
- **A folder that cannot be listed** (no permission) is an empty last column that says why in plain words: the note is a label inside
  that column's table (`placeMessage`; `features.column-view.message`), never a banner across the dividers.
- **Links**: a linked folder is a branch and lists what it points to under its own path (`DirectoryLister.listSync` lists the real folder
  when the folder that was asked for IS a link — Foundation answers "Not a directory" there); a link back up opens one column per click,
  nothing walks a loop by itself; a link to nothing is a file.
- **Dragging a row out** puts the file itself on the pasteboard (`pasteboardWriterForRow:column:` on macOS 27, `writeRowsWith…` before), so a drop in Finder / Mail / a Terminal is a real file. Dropping *onto* the browser, spring-loading and the drag's session are D1's (`ColumnDragDrop`, see Drag and drop).
- **Rename in place** (F1's `RenameableContent` seam, `ColumnRename.swift`): Return on a row lays a stock `NSTextField` over the row's name inside
  its column's table and hands it to `InlineRename` (the browser draws names itself, so there is no cell field to turn editable). A column
  reloading under the field parks the session (`InlineRename.suspend`), puts the field back on its row and resumes it a turn later, after
  the browser has taken the keyboard for its column (resuming at once commits half a name). Return renames (Finder's); **⌘↓ / ⌘O open**.
  A new folder's name waits until the browser has selected it (`showsThePane`, X28): it takes the keyboard for its column when it does, which ended the editing at once.
  A rename that is parked asks whether the user is still there before it goes on (`PaneContext.mayEditName`, else `InlineRename.leave`: the name is kept).
- **`NSBrowser` takes the keyboard for the column it reloads (X28, measured on macOS 27.2: `-[NSBrowser _itemBasedReloadColumn:]` calls `makeFirstResponder` itself), whoever has
  it.** A selected file that was renamed or deleted from outside — what an agent does all day — took the keyboard from the terminal beside it, or from the address bar, and
  made the files the active pane. So the window asks first: while the controller changes the browser (`applying`) `ColumnBrowser.mayTakeKeyboard` says no, unless the
  browser has the keyboard already, or nobody has it and its pane is the active one (`BrowserWindow.makeFirstResponder`, beside the HTML preview's rule: a class has one
  such override). `X28_ClickMapTests.theFilesChangeBehindTheUser`, in every view.
  The field starts right of the row's icon, its text exactly where the browser draws the name (measured: `rowIconInset`, `ColumnQuickLook.swift`).
- **The selected rows are in sight when the view opens (X28)**: a browser that is made anew shows every column from its top; once it has a size `bringSelectionIntoSight` scrolls each
  column to its selected row (another view before, a folder that read again after it was away).
- **Quick Look** (Q1) needs no panel code here — but `NSBrowser` draws its rows itself, so the empty-body `QuickLookSource` conformance would
  find no `entry:` view: `ColumnQuickLook.swift` works the icon's frame out from the item's row in its column (`place(of:)`; a file in the column
  that lists it, the pane's folder in its parent's column; scrolled away = `.zero`, the panel fades). A Space in the middle of
  a typed name is the name's (`ColumnBrowser` is `TypeSelectsWithSpaces`) and any other Space toggles Quick Look, as in the list (`V2_ColumnViewQuickLookTests`).
- **Layout**: the browser is pinned to the root view's safe area — the content runs under the glass toolbar, sidebar and status bar
  (S0.1), so a column pinned to the edges would hide behind them (`entersColumnView` checks the frames).
- **Big folders**: a type-select proposes a selection for every row it passes: `selectionIndexesForProposedSelection` schedules one
  `syncModel` per turn (`syncScheduled`) and `ColumnFolder.row(of:)` is a dictionary — a 5000-row folder answered in minutes before.
- **Remembered per folder** by V1's folder view memory (a folder left in columns reopens in columns, also after a relaunch); the e2e launch helper's
  readiness check therefore accepts `column-view` next to `list` / `icon-grid` (`E2EKit/SuperExplorerApp.swift`).
- **Widths** are `ColumnWidths` (Core): one width per depth, remembered in settings namespace `column-view`; drag a column's
  grip to resize it, ⌥-drag resizes them all (`NSBrowser`'s `userColumnResizing`).
- **Test handles**: `testState` `features.column-view` = `{root, columns: [{folder, names, selected, width, resizeHandle}], preview,
  savedWidths, reloads, hidesPreviewPane, dragged, menu (titles of the last right-click menu — the real one is modal), renameField (window frame),
  message}` (`preview.thumbnail` = the Quick Look picture has arrived). An `NSBrowser` draws its rows itself, so the driver names them through
  `E2EBrowserRows` (a delegate protocol in `E2EDriver+Elements.swift`): rows report `entry:<path>` with their frame, like list rows.

### Gallery view (V3, `Features/GalleryView`, rules in `SuperExplorerCore/Gallery.swift`)

`views` contribution `gallery` (order 40, after list and columns): ⌘4 (`view.as-gallery`, View ▸ as Gallery, ticked while the pane shows it), the toolbar's view
switch. **Finder's Gallery view:** a big preview of the item on show fills the pane, its **name** (semibold, cut in the middle) and **kind · size** ("PNG image · 24 KB",
"Folder · 12 items") under it, and under that a horizontal **strip of thumbnails** — an `NSCollectionView` with a stock horizontal flow layout in a 90 pt scroll view
(a vertical wheel / swipe scrolls it sideways), the item on show **in the middle** (the strip's left / right insets are the centring inset, `GalleryLayout`, Core;
`center(on:)` scrolls its tile to the middle, never animated). The strip has **no scroll bar** (`GalleryScrollView` keeps it off — where scroll bars are always shown
it would take 17 pt of the 90 and push the tiles against the strip's top). It is not P1's info sidebar: no metadata beyond the two caption lines, and it registers
`hidesPreviewPane: false` — Finder keeps its Preview pane beside the gallery, so P1's pane stays as the user left it.

- **Registration:** `app.addView` only, like every view; the pane's `viewMode` is `gallery`. The view choice per folder (`FolderViewMemoryFeature`) needs nothing.
  `GalleryStripView` subclasses V1's `IconCollectionView` (so ⌘-click / ⇧-click / plain-click-collapses are the icon grid's), which is why that class is no longer `final`.
  What it must NOT inherit is overridden there: ↑ / ↓ and ⇧↑ / ⇧↓ do nothing (the grid's ⇧ + arrow grows a 2-D range), and a press beside the tiles starts no rubber band
  and keeps the selection (the gallery always shows an item). A press dragged across tiles selects no range either (pinned by `clickingAndSeveralSelected`).
- **Selection:** a click, ⌘-click, ⇧-click, ⌘A and ← / → (⇧ extends; ↑ / ↓ have nowhere to go in a row; the keyboard is the strip's the moment ⌘4 shows it — the controller
  is `FocusableContent`). The model's `selection` is the truth. **The preview shows the item last clicked / stepped to** (`focusURL`, view-local; `GalleryFocus.previewItem`),
  else the last of the selection: with several selected the strip shows them all and the preview one of them. An empty selection on arrival selects the first item (Finder
  does), once per folder; when the item on show is deleted the one that took its place is selected.
- **A click's centring waits out `NSEvent.doubleClickInterval`** (`GalleryStripView.isMouseSelecting` + `centerSoon`): moving the strip under the pointer would send the
  second click of a double-click to another tile. The keyboard and the model re-centre at once. A listing change that shifts the item's index re-centres only if the user has
  not scrolled the strip since.
- **Open / rename / cut:** double-click on a tile or on the big preview, ⌘O / ⌘↓ open through `file.open` (a folder opens in the gallery, ⌘↑ leaves it selected); Return
  renames **on the caption** (`RenameableContent` → `InlineRename.begin(field: caption.nameField …)`; an item that is not on show is selected first); a cut item's tile and the
  preview are drawn at `ClipboardState.cutAlpha`; the context menu is `ContextMenuBuilder`'s (a right-click on empty space of the strip keeps the selection).
- **The strip's thumbnails** come from V1's `ThumbnailService` (64 pt bucket, `.icon` style, the shared cache and LIFO gate) with `BakedIcons` as the instant fallback — nothing
  duplicated. **The big preview has its own loader** (`GalleryPreviewLoader`, because `ThumbnailService` stops at 256 pt): an image is **ImageIO-downsampled to the size it is drawn
  at** (orientation applied, never above 3072 px, never drawn above 1 pt per pixel — a 160 × 100 picture stays 160 × 100; HEIC, GIF — its first frame — and camera RAW
  take the same path); a picture of more than **120 megapixels** is never opened in this process (`GalleryLayout.decodesInProcess`: ImageIO decodes some formats whole —
  a 1-bit 20,000 × 20,000 PNG costs 387 MB — so Quick Look draws it in its own process); anything else (PDF, text, video, Office…) is a Quick Look
  thumbnail (`QLThumbnailGenerator`, `iconMode = false`) at that size; a folder, a package, an empty file and a file nothing can draw show the big baked icon (a folder also its
  item count, `FolderItemCounts`). **Off the main thread, ≤ 2 at once** (`LIFOGate`), keyed by the box in 256 px steps + mtime + size (so a resize re-asks only when the box really
  changed, and an edited file shows its new picture), 96 MB `NSCache`, the **previous picture stays up for 140 ms** before the icon replaces it, the **next and previous items are
  prefetched**, and a request for an item the user already stepped past is **cancelled** before it decodes.
- **Quick Look (Q1):** `GalleryViewController` is a `QuickLookSource` whose zoom starts at the **big preview's picture** for the item on show (Finder's gallery), at the
  strip's tile for another selected item. Space is the key router's unless a name is being typed (the strip type-selects since X14); ← / → in the panel step the strip and the panel follows.
- **Test hooks:** `state.features["gallery"]` = `entries`, `visibleTiles`, `tilesWithThumbnail`, `tiles[]` (path, name, selected, dimmed, hasThumbnail, thumbnailPixels, x, y, width, height),
  `stripOffset` / `stripWidth` / `stripHeight` / `clipHeight` / `contentWidth` / `contentHeight` / `inset`, **`centerError`** (how far the item on show is from the strip's middle, points), `selection`, `preview` (`content` =
  `none` | `icon` | `picture` | `quicklook`, `path`, `frame*`, `area*`, `box`, `pixels`, `dimmed`), `caption` (`name`, `detail`), `loader` (`requests`, `cacheHits`, `decoded`, `quickLook`,
  `noPicture`, `cancelled`, `inFlight`, `peakInFlight`), `residentMB`, `bench`. Accessibility: every tile is an `AXCell` `entry:<path>` (label = name, value = "PNG image, 24 KB"),
  the preview an `AXImage` `gallery.preview` labelled with the item's name, the caption `gallery.name` and `gallery.detail`, the strip `gallery.strip`. e2e-only commands:
  `gallery.bench-scroll`, `gallery.scroll-to-end`, `gallery.scroll-to-start`. **E2E launches the bundle `make app` built**, so run `make app` after a source edit before `swift test`.
- **Measured** (`V3_GalleryViewTests/fiveThousandImagesScrollSmoothly`, debug build, 5,000 PNGs, the strip scrolled end to end at 20,000 pt/s = 250 tiles a second): first screen
  with thumbnails and the big picture after 0.27 s; 1,169 frames, **1 late (0.1 %)**, p50 / p95 16.7 ms, worst gap 33 ms; 4,990 thumbnails generated, never more than 8 at once;
  the big-picture loader was not asked for anything by the scroll; memory 250 MB afterwards (thumbnail cache limit 192 MB). `fastSteppingCancelsTheLoads`: 25 quick steps with every
  decode delayed 400 ms made 27 requests, **24 cancelled**, 3 decoded.

### Status bar (ST1: `Features/StatusBar`, `Shell/StatusBarView`, Core `StatusFit` / `StatusText` / `SelectionSize` / `Crumbs` / `CrumbFit`)

Three regions that never overlap. **Left**: `status.item-count` (order 10) "7 items" / "7 items, 3 groups", `status.selection` (20) "1 selected" + `status.selection-size`
"(3.2 GB)". **Centre**: `status.crumbs` (10), the one selected item's path — every folder a button with its Finder icon that opens it (the folder you came from stays
selected, like Up), the item itself plain text with its icon; it shortens from the LEFT behind a "…" menu (the folders it swallowed, nearest first) and only for exactly one selected item.
**Right**: `status.volume` (order **1**) "Macintosh HD · 412 GB of 994 GB free" for the volume of the active pane's folder (SB1's `VolumesStore`, the same numbers as
the disk card; `StatusBarModel.refreshVolume()` runs on navigation, on `FileJournal.didRecord` and when the window becomes key). A later right-hand item (V1's icon-size
slider, order 5) must sit AFTER it: the slider keeps the far-right place.
- **Fit is measured, never guessed** (`StatusBarLayout`): hidden copies of the left (full / short) and right (full / short) regions report their natural widths, Core
  `StatusFit.choose(bar:gap:widths:centerUsed:)` picks the longest wording that leaves the centre its minimum (200 pt; then the path may drop to a 120 pt floor before the disk text is hidden — whatever else the right region holds, the slider, stays), and the choice reaches every item as the
  environment value `statusWording` (`@Environment(\.statusWording)`: `.left` `.full/.short`, `.right` `.full/.short/.hidden`). **A new status item with a long and a
  short wording reads that value** (short forms: "7 items · 1 sel.", "412 GB free"); never compare the window width. The crumbs measure themselves the same way
  (`CrumbFit.hiddenCount`, Core). A hidden copy has `@Environment(\.statusIsMeasured)` = true: an item that holds an AppKit control draws only a placeholder of its
  size there (the icon-size slider: one `NSSlider` per window, kept while it is out of sight), and the path row is ONE row that is refilled as the selection moves —
  never `.id(target)`, which made every folder button twice for every arrow key (X28; why: "Keep controls, never remake them" in the rules of the road).
- **Selection size** (`StatusBarModel`, per window, follows the pane through `ObservationLoop`): files are summed at once; up to 5,000 selected items it is inline,
  above that a `@concurrent` task after a 40 ms debounce, cancelled by the next change (⌘A on 100,000 items never stalls). The size is blank until the answer arrives:
  a NEW selection blanks it at once, so one selection's total is never drawn beside another's count (`features.status-bar.selection.current`).
  **What is counted is the pane's `PaneEntries`**: a pane whose view is replaced (S1's search results, T1's tagged files) puts what it shows there, and the bar counts,
  sizes and paths exactly that ("4 items", the selected result's path); only a pane with a `hidden` view (a terminal) shows no count, selection or path.
  A folder that FS1 has measured counts in the total; one it has not yet (a moment after the selection, or a volume's root) says "(—)" for a folders-only selection, a mixed one counts what it
  can and its tooltip says folders are not counted.
- **Seams** (`StatusBarSeams.shared`, set from your own `Feature.register(in:)`; documented in `StatusBarSeams.swift`):
  `groupCount: ((PaneContext) -> Int)?` (G1: "7 items, 3 groups"; read inside the SwiftUI body, so `@Observable` state keeps it live) and
  `folderSizes: (any FolderSizeSource)?` (FS1: `measuredSize(of:)` is a lookup in memory, `requestMeasurement(of:)` says which are missing (FS1 ignores it: the window already wants its selection); post
  `StatusBarSeams.folderSizesDidChange` when it has new numbers and the bar adds the selection up again). A measured folder counts in the total, one that is not
  yet leaves the "(…)" without it and is asked about. FS1 walks with Core's `FolderSize.measure` (I1's — the app's one folder walker, see "Get Info").
- **View ▸ Hide Status Bar / Show Status Bar (⌘/, Finder's; command `view.toggle-status-bar`)** — one choice for every window, remembered in settings namespace
  `status-bar` = `{hidden}` (`StatusBarVisibility.shared`). A hidden bar costs nothing: the shell hides the accessory (`MainSplitViewController`, one `ObservationLoop`),
  `StatusBarView` builds no content and `StatusBarModel.stop()` ends the loop, the observers and any sum under way (`start()` on show reads everything again). A status
  item contributed by another feature (the icon-size slider) goes with the bar, as in Finder. After a file operation only a tab that shows
  (`NSWindow.isShown`, X28) reads the free space again — the numbers are `VolumesStore`'s, shared, and a tab that comes forward becomes key and asks then.
- **Tests.** Identifiers `status.left` / `status.crumbs` / `status.right` (groups labelled "Items and selection" / "Path of the selected item" / "Disk space" inside
  `statusbar`, labelled "Status bar"), `status.item-count`, `status.selection`, `status.selection-size` (the
  AX value is the SPOKEN text, "3,2 GB" without the brackets, plus "folders still being measured are not counted" while some are), `status.volume`, `status.crumb:<folder path>`,
  `status.crumbs.collapsed` (the "…" menu), `status.crumbs.name`. State `features.status-bar`: `wording {left,right}`, `barWidth`, `widths`, `selection {…, text}` (what is
  drawn), `volume {name, available, total, full, short}`, `volumeRefreshes`, `backgroundSums`, `crumbFrames` (e2e only), `fs1Requests`, `hidden`, `following`. e2e-only commands (registered under
  `SE_E2E`; resize the window with `app.setFrame`): `status.e2e.groups-3` / `groups-off`, `status.e2e.fs1-install` / `fs1-answer` (a stand-in `FolderSizeSource`).
  **A labelled SwiftUI group is fine for the driver** (ST1's review): a SwiftUI accessibility node that has an `.accessibilityLabel` / `.help` answers the legacy
  `accessibilityAttributeNames` with just `AXAttributedDescription`, and the walker used to read such a node the legacy way — an `AXUnknown` with no frame and no
  children. `AXReader` now reads every SwiftUI node through its getters, so label your `.accessibilityElement(children: .contain)` groups (VoiceOver needs the label)
  and a SwiftUI `Button` with a `.help` is an `AXButton` with a real frame: click it by identifier. (`crumbFrames` + clicking a point predates that and still works.)
  A `.help` on a container makes its AX element as big as the container: put it on the leaf.

### Search this folder and below (S1: `Features/Search`, `Core/NameFolding.swift`, `Core/Search.swift`)

⌘F focuses the toolbar's native `NSSearchToolbarItem` (id `search`, its field `search.field`; the magnifier's menu holds the three scopes). Typing
searches the active pane's folder and everything below it, as you type (150 ms debounce, the walk is cancelled on every keystroke); the pane shows the
results instead of its folder; Esc, an emptied field, Back or navigating away bring the folder back with its selection.

- **The state is the pane's**: `PaneState.search: SearchSpec?` (`text`, `scope`) — **non-nil = the pane is searching** (`pane.isSearching`; **LB1: hide the
  launcher bar while it is true — the scope bar takes its place**). `BrowserState.setSearch` / `BrowserModel.setSearch` (blank text = nil); `navigate` and
  `goForward` clear it; `goBack` closes it first and stays in the folder (`canGoBack` is true while searching, Hap's Q2.9). Only the pure rules are in Core
  (`SearchStateTests`).
- **`NameFolding`** (Core, unit-tested): `fold(_:)` = case- and accent-insensitive key (ß→ss, æ→ae, ø→o, ł→l, composed = decomposed), `matchRanges(of:in:)` (what to
  highlight on the ORIGINAL text), `NameMatcher` (UTF-8 fast path for ASCII names). **L1 / anything that matches names must use it, not its own copy.** L1's
  type-to-select does: `Core/NameFolding+TypeSelect.swift` (`Needle`, `hasFoldedPrefix`, `firstMatch`, and a letter-by-letter fast path for Latin names whose
  table is built from `fold` and checked against it for every letter U+00C0–U+024F, `NameFoldingTypeSelectTests`). X14's nearest name is in `Core/TypeSelect.swift`.
- **Back / navigate around a search (merge notes):** `navigate` keeps only the selected hits that sit directly in the folder before it ends a search (so a history
  that remembers the selection — N1's `rememberLeaving` — never stores hits from deeper down), and `sessionSnapshot` saves a searching pane's folder, never the
  search, with the same folder-only selection. Since T1 this is **one rule for both overlays** (a search and a tag's list): `PaneState.closeOverlay()`
  (both nil, folder-only selection, anchor kept if still selected), called by `goBack` (then it stays put — the next Back goes on in the history), `navigate`
  and N1's `go(to:)` (Forward, the history menus) before it moves. **U1** (`PaneState.followMoves`): a renamed / moved searched folder keeps
  the search (`SearchStore` follows `pane.path`); a pane that lands on the parent of its trashed folder ends it (`search = nil`, `PaneState.followTrashed`).
- **The walk** (`SearchEngine.run(SearchRequest) -> AsyncStream<SearchEvent>`, Core, `nonisolated`): `readdir` + `d_type` (no `stat` per file), level by level with
  6 workers, batches of ≤ 64 hits / 50 ms, cap `defaultMaxResults` = 5,000 (`summary.truncated`), packages are files (never entered), symlinks never followed,
  hidden items only when the pane shows hidden files (or the text starts with "."), `skipNames` (node_modules, .git, build, dist, .next, Pods, DerivedData) while
  the scope bar's switch is on. `SearchRequest.accepts` is **S2's seam** (a per-entry test after the name matched: kind, date, size, contents);
  `SearchHit.note` is the line a contents match puts under the folder trail; `SearchSpec` grows with S2's filters (it is `Equatable` — a change restarts the walk).
- **`SearchStore`** (per window, `windowContext.search`, an `@Observable` made by the `search.store` overlay): follows `PaneState.search` with an `ObservationLoop`
  and keeps one `SearchSession` per searching pane (hits, the order they are drawn, status). A run is keyed by `SearchRunKey` (text, scope, folder, hidden, skip,
  `generation` — bumped by `FileJournal.didRecord`, so results follow a rename / trash); typing debounces, everything else restarts at once; the old results stay on
  screen until the new walk's first batch replaces them. The scope and the skip switch are in memory per window (not saved).
- **`PaneEntries.setOverride(_:)`** (shared seam in `Model/`): while a search shows its hits they ARE the pane's `entries` (`SearchStore` sets them, in the order
  drawn), so `ctx.selection`, the status bar, Open, Copy / Cut, the context menu, the rename seam (`SearchResultsViewController` is a `RenameableContent`)
  and Quick Look work on hits without knowing about search. The folder's listing prunes nothing while an override is set; a pane that navigates drops it.
- **Results view** = a `paneOverrides` contribution (`SearchResultsViewController`): a stock `.inset` table (the list's `ListTableView` / `EntryRowView` /
  `TextCellView`, rows are `entry:<path>`) with Name (icon + the match in semibold on `findHighlightColor`), Folder (the trail below the searched folder, " › "
  separated; "Location" for This Mac), Date Modified, Kind, Size; header clicks sort (`SearchSort`; relevance until one is clicked); the count line
  ("12 results in Downloads + subfolders"), the capped note ("Showing the first 5,000 results…") and "Not finding it? Search This Mac" at the bottom. The scope bar
  (`SearchScopeBar`: scope segmented control, skip switch, "Indexed N subfolders") is the top of that view; **`SearchScopeBar.accessories`** (`[(PaneContext) -> NSView]`)
  is where S2 adds its Name / Name and contents control and its Add Filter button (S2's filter rows come from `SearchScopeBar.panels`).
- **Results by folder** (the artboard's sidebar, Hap's E5.2): a `sidebarSections` contribution (`search.by-folder`, order 15) listing the top-level folders that
  hold hits with their counts (`SearchOrdering.topFolders`); a click sets `SearchSession.folderFilter` (the pane's entries, the status bar and the count line —
  "38 results in Projects + subfolders · 21 in api-server" — follow), the folder in use is the sidebar's current row with a ✕ (`search.by-folder.clear`). Two
  additive sidebar seams came with it: `SidebarSectionContribution.hidesWhenEmpty` (header and all, while it has no rows; `isShown(in:)` says whether it is
  there — code that maps sections to the outline's header rows, like `SidebarE2EDrag`, skips the ones that are not) and `SidebarItem.isCurrent` (the row
  highlighted as current although it names no folder). Row ids `search.by-folder:<name>`.
- **The field gives the keyboard back for good (X28, `ToolbarSearchField`).** `NSSearchToolbarItem.beginSearchInteraction()` means to hand its field the keyboard once the
  field has opened; we hand it over at once (⌘F and typing on), so AppKit finds it in use, does nothing — and does it at the end of its NEXT animation, the one that
  folds the field up: 0.2 s after Esc, a click on the files or on the terminal, the keyboard was in the search field again, once after every ⌘F (measured on 27.2.1:
  `-[NSSearchToolbarItemView _postProcessForBeginningSearchInteraction]` → `selectText:`). What was typed for the terminal started a new search, and ⌥⌘1–4 were dead. So the
  item's field is our own subclass: for 3 s after the user has left it, `selectText(_:)` does nothing until somebody asks for it again (`becomeFirstResponder`: ⌘F, a click, Tab;
  or the magnifier, which shows the folded field: `viewDidUnhide`). It is set up like the one the item makes itself (alignment, scrollable, `sendsSearchStringImmediately`).
- **Live results:** this app's own file operations search again (`FileJournal.didRecord` → `generation`); another app's changes reach the results through
  `SearchTreeWatcher` (one recursive FSEvents stream on the root while a walk scope is shown, folder-level events, 0.5 s): the hits that are gone leave the list
  (`SearchSession.dropVanished`, one `lstat` per hit, off the main thread). New files from elsewhere are not added until the next search; This Mac is not watched.
- **Keyboard:** ⌫ over the last letter ends the search but keeps the keyboard in the field, so typing goes on there: a list that appears never takes it from who is typing
  (`PaneContext.giveKeyboard(to:)`), and gets it when the user has left the field by then. (The field used to fetch it back for 0.2 s, also from who had just pressed Esc or
  clicked into the files: X28.)
- **The end of a search is over before a new view looks (X28):** `PaneViewController` calls `SearchStore.follow()` before it makes a pane's view. Observation loops run in no fixed
  order, and a gallery that was made first found the hits still listed and nothing selected — so it selected the first hit, one time in three. Anything that hangs a state of
  its own on `PaneEntries.setOverride` has the same duty.
- **Narrow windows:** nothing in the results view may widen the window: the scope bar lets go of the folder count, the "Search in" label, S2's accessories and the
  skip switch (stack visibility priorities 100–400, below the window's 500), the folder's name in the first segment is shortened in the middle, the count lines
  truncate. The magnifier menu also holds the skip switch (`search.skip-heavy`), so it is a visible choice before anything is typed.
- **This Mac** = `NSMetadataQuery` on `kMDItemFSName` (`SpotlightSearch`, names; S2 adds contents, same `SearchEvent` stream, hits carry their absolute folder in
  `relativeFolder`). Under e2e `SE_SPOTLIGHT_ROOT` stands the index in (a walk of that folder); `AppEnvironment.spotlightRoot`.
- **Test state** `features.search`: `active query scope defaultScope skipHeavy field placeholder fieldHasKeyboard sessions` and, while searching, `status stale root
  count shown results folders truncated foldersScanned header folderFilter sort`. Identifiers: `search.field` (the toolbar's text field), `search.scope` (segmented control),
  `search.skip`, `search.indexed`, `search.summary`, `search.message`, `search.footer-note`, `search.search-mac`, `search-results` (the table), `status.search-hint`.
  **Gotchas for tests:** a table header ignores the click that would only make an inactive e2e window key (click a row first); the field's clear button reports a
  bogus frame (click at the field's right end); digit grouping follows the Mac's region (`5 000`), compare numbers without separators.

### Search inside files and filter the results (S2: `Features/SearchContents`, Core `SearchContents.swift`, `SearchFilter.swift`, `SearchFilterLabels.swift`)

The scope bar gains a second strip under S1's row (`SearchMatchBar`, `search.match-bar`): a stock segmented control **Name | Name and contents** (`search.match`) and a
**+ Add Filter** button (`search.filter.add`), and under that the Finder-style filter rows (`SearchFilterPanel`, `search.filters`; one row per attribute, ⊖ removes it, hidden
while there are none). Both are `SearchScopeBar.panels` contributions: S1's row is already full at the default 1100 pt window (scopes, skip switch, "Indexed N subfolders"),
so S2 adds no accessories to it. Everything is applied live to the walk: a change restarts it at once. **In a narrow pane they give way, never widen the window**
(S1's rule): the strip clips, a row's value controls sit in a stack of their own whose pop-ups shorten to `SearchFilterRow.minPopUpWidth` (56 pt) before it clips, and the
⊖ stays at the row's edge (`S2_SearchContentsTests.narrowWindow`: a 640 pt window with all three rows and a custom date range).

- **Contents** (`ContentReader` in Core, called from the walk's workers — never the main thread): `probe` looks at the extension (`TextSniffer.isBinaryExtension`: images, archives,
  media… are never opened) and the filters first, then reads at most `ContentSearchOptions.maxFileBytes` (8 MB; a bigger file is **not** searched and is counted in
  `SearchSummary.contentTooLarge` → footer note "1 file over 8 MB was not searched inside.") and sniffs the first 8 KB (NUL byte / control-character ratio = binary, skipped). A
  whole search reads at most `budgetBytes` (500 MB; then `SearchSummary.contentLimited`). Encodings: UTF-8 (BOM or not), UTF-16 only with a BOM, else Latin-1. Matching is
  `NameFolding` (accents, case, composed/decomposed) on the decoded text; a line of megabytes is looked at in pieces; a line with non-ASCII letters is folded letter by letter
  through `ContentScanner.FoldCache` (the file's letters folded once each — `NameFolding.fold` per line read a text with an accent on every line at ~3 MB/s, the cache at
  ~80 MB/s on a debug build). The file is opened `O_NOFOLLOW | O_NONBLOCK` and `fstat`ed: one swapped for a FIFO since the walk's `lstat` never blocks a worker. Measured
  (reviewer): 20,000 files + six 100 MB logs + 24 accented 7 MB texts — the app's memory rose 26 MB during the search. Packages and folders are never read, a symlink is never followed (a loop of folder links ends; a link to a file is not read a second time), and once the results are full (5,000) no worker opens another file. A name match still
  gets its snippet when the text also holds the query. `SearchHit.note` = the one-line snippet (≈ 28 characters before the match, 90 after, whitespace collapsed, "…" at cut
  ends), `matchCount` / `matchLine` feed the row's tooltip ("3 matches, the first on line 12").
- **Results view**: with contents on, rows are 40 pt tall: the name, and under it the snippet (`search.snippet`, 11 pt secondary label, one line, tail-truncated, the match in
  semibold on `findHighlightColor`; a selected row keeps white text). The Name column keeps at least 440 pt (less in a narrow pane) while snippets show (`fitNameColumn`: its `minWidth`, with Folder, Date Modified, Kind and Size giving way at each layout — a width set once is taken back by the table's own autoresize). The "Folder" column no longer
  carries the note. The count line names the filters ("12 results in X + subfolders · Images · last 7 days", `SearchLabels.header(...filters:)`), "No results" says so with them too.
- **Filters** (Core, pure, `SearchFilterTests`): `SearchFilter` = `.kind(SearchKind)` (Folder, Image, PDF, Document, Code, Archive, Audio, Video — by extension table, UTType as the
  fallback, `SearchKind.classify`), `.modified(SearchDateRange)` (today, last 7 days, last 30 days, this year — rolling / calendar from `now` and the calendar — and custom
  from–to, whole days inclusive) and `.size(SizeComparison, amount, unit)` (larger / smaller than N KB / MB / GB, decimal units like the Size column). One filter per attribute
  (`SearchFilters.normalized`), AND-combined in `SearchFilterSet` (`accepts` = authoritative, `rejects(fileExtension:…)` = an early reject before a file is opened). The amount
  field reads either decimal separator (`SearchFilters.parseAmount`). `SearchSpec.filters` / `.match` hold them per pane; `SearchStore.defaultMatch` / `defaultFilters` are what a
  NEW search of this window starts with (like the scope: in memory, not saved), so a filter survives ending a search and typing again.
- **Seams I added to S1's files (all additive)**: `SearchScopeBar.panels` (`[(PaneContext) -> NSView]`: strips under the scope row, next to `.accessories` which stays the place for
  small controls ON the row — S2 does not use it), `SearchResultsViewController.viewWillAppear` pins the results view's width to the pane (the pane's stack gave it only its fitting
  width — the scope row's — so with a short row the view sat narrower than the pane, with a gap beside the sidebar and the header clicks landing elsewhere), `SearchRunKey.match` / `.filters`, `SearchRequest.contents` / `.filters`, `SearchHit.matchCount` / `.matchLine`, the magnifier's "Search Names Only /
  Names and Contents" items (tags `2000 + index`), `SearchSession.folderGroups` (the sidebar's list, refreshed with the order, not per batch), `SearchSession.orderingRun` (a
  cancelled ordering pass never clears the next pass's handle), the "nothing found" message's width bounded by the safe area (the view runs under the sidebar: a long sentence
  hung out under it and past the window's edge instead of wrapping), `spotlightHits(limit:)` (no stat or snippet read past the 5,000 cap).
- **Commands** (Edit, group 61): `search.match.name`, `search.match.contents` (both `checked`), `search.filter.add` (Add Search Filter, adds the next unused attribute with its
  starter value), `search.filters.clear`. Everything the panel does is therefore reachable from the keyboard / menu bar; the controls carry VoiceOver labels ("Search matches",
  "Filter by", "Kind", "Date Modified", "Size comparison", "Size unit", "Remove Kind filter"…) and identifiers `search.filter.<attribute>` (the row), `.attribute`, `.value`, `.operator`,
  `.amount`, `.unit`, `.from`, `.to`, `.remove` (attribute = `kind` | `modified` | `size`).
- **This Mac**: the predicate is `kMDItemFSName CONTAINS[cd]` OR (contents) `kMDItemTextContent CONTAINS[cd]` (a substring like the folder walk's match — `BEGINSWITH` would only match the start of a word); every hit is judged
  by `SpotlightJudge` (the filters, and the snippet read with `ContentReader`), so the filters mean the same in both scopes. The real index's summary never says "files over 8 MB were not searched inside": Spotlight did search them — a file the reader leaves unread there is only a hit without a snippet. Under e2e `SE_SPOTLIGHT_ROOT` still stands the index in.
- **Cost control while results stream (do not undo — measured)**: the table redraws at most every 250 ms while a walk runs (`SearchResultsViewController.shouldRedraw`; the last
  redraw is immediate once the walk is done) and when the visible rows are unchanged only `noteNumberOfRowsChanged()` runs (no `reloadData()`, no new cells);
  `SearchSession` orders / publishes at most every 200 ms while running (`scheduleOrdering(urgent:)`: the end of the walk, a header sort and a sidebar folder click wake the wait at once,
  `waiter` / `wake()`). Before that a 20,000-file search with 400 hits had main-thread turns of 0.5–1.6 s (88 reloads, ~1,900 cells).
- **Test state** `features.searchContents`: `match defaultMatch filters filterSummary` (filters as strings: `kind:image`, `modified:last7Days`, `modified:custom:<ISO>:<ISO>`,
  `size:largerThan:1.0:megabytes`), `snippets` (the marked ranges read back from the visible `search.snippet` cells), `drawing` (redraw telemetry), `stall` (`StallMeter`: longest
  main-thread run-loop turn since `search.stall-meter.reset`, wall `maxTurnMs` and the thread's CPU `maxCpuMs` / `cpuOver50ms` / `cpuOver100ms`, only under e2e), `threads`, and while a session exists `sessionMatch sessionFilters hits withSnippet tooLarge limited elapsed`.
  **Gotcha:** after a filter / match change the pane's spec changes one main-actor turn before the session restarts, so "status done" may still be the old run's: wait on
  `sessionMatch` / `sessionFilters` (`waitForFinished(match:filters:)` in `S2_SearchContentsTests`). A popup in the panel is driven by clicking it and pressing its `AXMenuItem`;
  wait for the `AXMenu` to go before the next click (a click during the fade-out is swallowed). Perf: `SearchContentsBenchmarkTests` (Core: 20k files, < 10 s, first batch < 2 s,
  cancelled searches leave no threads) and the 20,000-file e2e (asserts the CPU time of the longest turn < 300 ms and `drawing.reloads` ≤ 20; measured 30–150 ms CPU on a debug build, 60–350 ms wall at load 25–35 — wall time on a busy Mac counts the waits for a core, so it is reported, not asserted).

### Groups of folders (G1: `Features/Groups`, Core `Groups.swift`)

A group is a way of SHOWING folders together — never a folder on disk, nothing ever moves. Select folders ▸ File ▸ New Group with Selection (**⌃⌘G** (the design's ⇧⌘G is Finder's Go to Folder) —
the owner's decision; ⌃⌘N stays free for Finder's New Folder with Selection) or right-click ▸ New Group with Selection (N Items) (context menu group 40, order 42):
the folders leave the list, one tile appears in the **"Groups in <folder>" strip** above it and the group's popover opens with its name ready to type over.
Packages and files in the selection are left out (the title counts the folders).

- **Rules are Core** (`GroupBook`, a value type, 30+ tests in `GroupsTests`): a folder lives in ONE group (adding it to another moves it), `suggestedColor` rotates
  blue → orange → green… per parent, `uniqueName` ("New Group", "New Group 2"), a blank rename is ignored, `forget(trashed:)` / `apply(resolutions)` drop what is
  gone — and a group the user emptied himself stays while one whose folders all vanished goes. A move is followed by U1's `PathMoveTable` (the
  innermost move wins, never a chain). `GroupFile` decodes leniently (a damaged group is dropped, an unknown colour is blue). `GroupViews.hidesHeldFolders` — list,
  icon and gallery hide the held folders, **the column view does not, on purpose** (G1 review): a column is a path to walk — the column that lists a folder must be
  able to select the one the next column shows (`ColumnPlan`), and opening a group's folder from the popover in column view selects it in its parent's column; a
  filter that hid it there would leave that selection nothing to point at. The strip still shows above the columns.
- **`GroupsStore.shared`** (app-wide `@Observable`; every window and tab shows the same groups) persists settings namespace `groups` (`GroupFile`, saved on
  every change). Each folder carries a **file-ID bookmark** (made off the main thread right after it joined), so a folder renamed / moved by anybody is still the
  member and one that was deleted drops out. **A bookmark resolves the PATH first** (measured: rename `A` → `B`, make a new `A`, and the old bookmark answers the new
  `A`), so `GroupBookmarks.makeBookmark` records the folder's `fileIdentifierKey` in it and `resolve` checks it: when another item took the name, the folder is looked up
  by its ID on that volume (`fsgetpath`) — found there, in the Trash (gone) or nowhere (gone), never the stranger (skipped on volumes without persistent IDs). A folder
  is `.gone` only when the nearest existing place above it says so (`isGoneForSure`: `lstat` ENOENT up to a folder that exists and is not `/Volumes`); a place that
  cannot be asked (EPERM from the privacy settings, EACCES, a disk that is not mounted) is `.unreachable` and the group waits. A group whose own folder is gone while its
  folders were found elsewhere (the folder it lives in was renamed behind the app's back) moves to where most of them are (`GroupLookup.missingParents`,
  `GroupBook.apply(_: GroupLookup)`); one whose folder cannot be found at all is **away** (`GroupsStore.isAway`): dimmed in the sidebar, a click opens nothing, it is kept.
  `refresh(in:)` (coalesced, `@concurrent` look-up) runs: for the groups of ONE folder when that folder's listing changes (the strip subscribes while it is on screen, so
  nothing is watched without a group and a busy folder never makes every group of the app be looked up), for all of them when the app comes forward, a disk is
  mounted / unmounted, and after every change. Panes filter again (`PaneEntries.filtersDidChange`) only when what is hidden where changed
  (`GroupBook.hidingSignature`) — a new name, colour or bookmark leaves a 100,000-file list alone.
  Moves, renames and trashes made INSIDE the app (an undo's too) arrive through U1's `FollowMoves` ("groups", registered in `FollowMovesFeature`) and are folded in at once
  (`GroupsStore.followMoves`, `forget(trashed:)`), so the folder never flashes back into the list.
- **Seams used** (`GroupsFeature.register`): `paneTops` (`GroupsStripView`: a container that hides itself — no height — with no group, while a search shows its results
  (`GroupsActions.showsGroups`) or in a pane that lists no folder; it starts under the toolbar through its `safeAreaLayoutGuide`, the way the scope bar does), `entryFilters`
  (`groups.hide-held`), `sidebarSections` (`groups`, order 20, `hidesWhenEmpty`; a row = the group's colour dot, `activate` = go to the group's folder with the group open,
  right-click Open Group / Hide from Sidebar / Ungroup), `StatusBarSeams.groupCount` ("7 items, 3 groups"), `IconViewSeams.groupCount` ("3 groups · 4 folders · 5 files"), a
  command + a context-menu item, and `testState`. **New shared seam: `PaneEntries.filtersDidChange`** (a `Notification.Name`) — post it when what an `entryFilters`
  contribution answers changed although the listing did not; every bound pane recomputes its entries and lets go of a selected entry the filter now hides.
- **The strip** is a SwiftUI row in an `NSHostingView` (stock look: `.quaternary` squares with up to four small folders in the group's tag colour, name, "N folders", a dashed
  "New Group" tile that makes a group from the selection — or an empty one). **The open group is a system popover** (SwiftUI `.popover` on the tile, `GroupPopoverView`):
  colour dot, name (click it or the pencil to rename inline; Return commits, Esc cancels, clicking away keeps it), "3 folders · in valon", the folders as tiles
  (item count counted off the main thread; click = go there and close; ✕ on hover takes it out — drawn at 1 % opacity otherwise, because at 0 SwiftUI drops it from the
  accessibility tree; right-click Open / Remove from Group), **Add Folder** (the system's `NSOpenPanel` as a sheet, starting in the group's folder), the seven
  system tag colours (`GroupColor.nsColor`, a button each with the selection as its accessibility *value*), Show in Sidebar, Ungroup. A popover that is asked for while its tile
  is not on screen yet (the sidebar click from another folder) waits a beat for the tile — the tile presents it, from `GroupsWindowState` (`openGroupID`, per window).
- **The popover's grid and search (G2):** Core `GroupPopoverLayout` — at most **four tiles to a row** (`columns(tiles:screenWidth:)`: fewer for a small group, and only as many as take 60 % of the
  window's screen), the popover as wide as its tiles need (never under 376 pt), the column count fixed by the whole group so a search does not resize it. A **search box**
  (`groups.search-field`, clear button `groups.search-clear`, empty line `groups.search-empty`) above the grid narrows the folders by name (`filter`: `NameMatcher`, case / accents /
  Unicode form ignored); no Add Folder tile while searching; Esc clears the search before it closes the popover; going to the search ends an open rename (after the first 0.5 s, while the
  system picks the first field). The grid shows about two and a half rows (240 pt) then scrolls: the popover stays under 560 pt. The strip's tile glyph keeps its four folders
  small (12 pt, 7 / 5 pt apart) inside the rounded square.
- **Gotchas:** `.help()` on a container swallowed the clicks of a Button inside it (put it on the leaf); `screencapture -l` of the popover alone fails ("could not create image
  from window") but the popover is inside the compositor picture of its parent window; mutating `GroupBook` members cannot be called inside `#expect`.
- **Dragging and groups (D2):** done — see "Drag and drop everywhere (D2)" in the D1 section: ⌥⌘ + a folder dropped on a folder makes a group, a group's tile takes drops, the
  popover's "Add Folder · or drop one here" takes a folder. C1: New Group is a `contextMenuItems` contribution today (group 40); move it if C1 restructures the menu.
- **Test state** `features.groups`: `groups` (id, name, color, parent, folders, showInSidebar, bookmarks, away), `saved`, `refreshCount`, `strip` (`groups`, `count`), `open` (the focused window's open
  group), `popover` (`windowNumber`, `frame`). Identifiers: `groups.strip-title`, `groups.tile:<id>`, `groups.new-tile`, `sidebar.group:<id>`; in the popover `groups.popover`, `groups.name`,
  `groups.name-field`, `groups.rename-button`, `groups.subtitle`, `groups.folder:<path>`, `groups.remove:<path>`, `groups.add-folder`, `groups.color:<name>`, `groups.show-in-sidebar`,
  `groups.ungroup`. e2e commands (`SE_E2E=1`): `groups.test.close-popover`, `groups.test.app-came-forward` (the look-up the app makes when it comes forward — an e2e app never
  does); a test that needs groups up front writes `<SE_USER_DATA>/settings/groups.json` before launching (`manyAndBigGroupsStayResponsive`: 50 groups, one of 200
  folders — the popover of 200 is up in ~0.3 s, its lazy grid builds ~12 tiles); "Add Folder" reads its answer from `<SE_USER_DATA>/e2e-groups-pick.json` (`{"paths": [...]}`).
- **The popover is a window of its own** — the driver reaches it with `"windowNumber"` (new, additive: `click`, `press`, `key`, `type`, `elements`, `screenshot` accept it; `window(p)` in
  `E2EDriver.swift`) and E2EKit has `app.overlay(number)` → `OverlayWindow` (`SuperExplorerApp+Overlay.swift`: `elements`, `element`, `click`, `press`, `key`, `type`, `waitForElement`).
  `state.feature("groups")["popover"]["windowNumber"]` says which window.

### Drag and drop (D1, `Features/DragDrop`)

Finder is the model: everything is AppKit's own drag and drop (system drag image with the count badge, system cursors, system
spring-loading delay), so a drag works into Finder, Mail and the Desktop and a drop from them works here. The shared logic is one facade,
`FileDrop.shared`; views never decide a drop themselves.

- **The rules are in Core** (`SuperExplorerCore/DragDrop/DropRules.swift`, `DropRulesTests`): `DropRules.choose(offered:isOwnDrag:crossesVolumes:)`
  (move by default; ⌥ copy; ⌘ move even across volumes; ⌃ and ⌥⌘ — alias — refused; another app's items and another volume copy), `DropSourceFacts(urls:).resolve(into:)` /
  `DropRules.decide` → `DropDecision` = `.refuse(DropRefusal)` or `.accept(items:choice:)`. **Identity is `st_dev` + `st_ino` (`FileIdentity`),
  never path strings**: "the items are already there", "a folder into itself / into its own subfolder (also through a link)", "another volume"
  are all decided by inode, so `/var` vs `/private/var`, an NFD name or a symlinked folder cannot fool them. Repeats collapse, an item inside
  another dragged folder is not a second thing to move, items already in the target are skipped, nothing left = refused. A dragged folder that
  holds the target refuses the WHOLE drop (Finder shows no target either). ⌥-dropping into the folder the items are in is refused (no duplicate-by-drag).
- **`FileDrop` (`FileDrop.swift`)**: `decide(info, into:)` / `decide(urls:into:)`, `operation(for:)` (the `NSDragOperation` to answer), `perform(_:into:in:)`
  (→ `DropPerformer`), `canSpring(…)`, `isOwn(info)` (an AppKit view: `draggingSource != nil`) and `isOwn(urls:)` (a SwiftUI site, which has no source:
  the tracker `ownDrag` + a 3 s grace after the drag ended, because SwiftUI loads the dropped URLs after the source says "ended" — and only while the
  system-wide drag pasteboard's `changeCount` is still the one our drag left: every drag that starts, in any app, rewrites it, so a Finder drag of the
  same files a second after ours is foreign and COPIES; a drag that is not provably ours never moves anything), `decideCurrentDrag(into:)` /
  `canSpringCurrentDrag(into:)` (a SwiftUI site asks about the drag in flight; its URLs and their inodes are read once per drag, by that `changeCount`,
  not on every pointer move — 1,000 files stay instant), `pasteboardWriter(for:)`
  (the file URL — what Finder writes), `dragBegan` / `dragEnded` (a drag that ends with `.delete` = dropped on the Dock's Trash: the items are trashed,
  through `FileOperations`). While a drag that started in this app runs, `FileDrop.ownDrag` holds its paths (it is in the driver state).
- **`DropPerformer.perform` has exactly ONE `ops.paste(items, into:, mode:, transfer:)` call**, run as a TR1 transfer exactly like `FileOpsRunner.paste`
  (`TransferCenter.begin` at the drop, `run` with the work, the journal in `finished`): a big drop shows the toolbar's ring and its row with Cancel, takes
  turns with other transfers in the same folders, and is cancelled cleanly by ⌘Q. It never copies bytes itself. It journals through F1's `FileJournal` (copy / move), reports
  failures through `FileOpAlerts`, and — once the destination listing shows them — selects the items that landed in every pane showing that folder.
- **Adapters (one per kind of view, each ~250 lines; a new view copies one):**
  - `TableDragDrop` (list, `NSTableView`; a row drags by its icon or name only — L1's selection rectangle owns the rest of the row, as in Finder; tests drag
    from `frame.minX + 44`, which is on the name's text for a name of a few letters): `pasteboardWriterForRow` (file URL), `draggingSession(willBeginAt:)` → `FileDrop.dragBegan`, the Finder-style drag image
    (`DragRowImage`: the icon, and the name on the selection pill — what Finder's list drags; the pieces are made only for the items AppKit draws; the
    system adds the badge — never the whole row), `validateDrop` / `acceptDrop`, spring-loading
    (`NSSpringLoadingDestination` on `ListTableView`, `SpringBlinkView`). **A folder row under the pointer DECIDES**: it takes the drop (row highlight) or the
    drag is refused (`[]`, nothing lights up) — it never falls through to the pane's folder; anywhere else the pane's folder is the target (accent frame:
    `DropFrameView`). `ListTableView.dragDrop` and one line in `ListViewController` are the whole hook in L1's files.
  - `GridDragDrop` (icon view, `NSCollectionView`): same policy and the same calls; the drag image of a tile is `IconItem.draggingImageComponents`
    (`IconItem+DragImage.swift`: icon + name pill). **Always propose `.on` a tile, never `.before`** — a `.before` proposal makes AppKit open its
    insertion gap between the tiles (the look of a reorder; a drop here never reorders). An EMPTY grid has no tile to be on: there it is `.before` the first
    (`gridBackgroundDrop`). A `.before` used to kill the app (SIGSEGV in the layer display): AppKit asks the data source for the gap indicator
    (`elementKindInterItemGapIndicator`) and the icon view answered with its section header — it now answers any kind but the header with an empty view
    (D1's review; a collection view with supplementary views must do the same). For the background the proposal is `.on` a tile that does NOT look like a target (`IconItem.refreshSelection` lights a tile only when
    `GridDragDrop.isDropTarget(entry)` says so) and the drop goes to the pane's folder. `IconCollectionView.dragDrop` + one line in `IconViewController`.
  - `SidebarRowDrop` (SwiftUI sidebar rows, see SB1 above) and `PathBarDrop` (below) are the same rules behind a different API.
- **Spring-loading** (E2.9 in Hap): a drag resting on a folder blinks it (`data-spring` look) and opens it — a folder row / tile in its own pane, a sidebar row or a
  path-bar crumb in the active pane — as a normal `navigate`. AppKit views answer `springLoadingEntered/Updated/HighlightChanged/Activated` (the
  system counts down and honours "Spring-loading delay" and Force Touch); the SwiftUI row and the crumb count themselves (`SidebarSpring`, `SpringLoading.delay` =
  the system's `com.apple.springing.delay`, a timer in `.common` run-loop mode because a drag runs the run loop in its tracking mode). A folder that is being
  dragged never springs open (it would open the thing being carried).
- **Path bar crumbs (`PathBarDrop.swift`, adopted by N1's `PathBarView`).** The path bar is a stock `NSPathControl`, which takes drops through its `NSPathControlDelegate`
  (`validateDrop` / `acceptDrop`; it registers the file types itself once the delegate is set). `PathBarView.init` adopts it with ONE line after creating the control,
  keeping the result (the control's `delegate` is weak): `dropAdapter = PathBarDrop.install(on: control, window: context)`. The adapter finds the crumb under
  the pointer by the cell's own hit test, asks `FileDrop`, answers the cursor, performs the drop, and springs the crumb's folder open. An `NSPathControlDelegate`
  hears of no exit, so a control that wants the countdown to end the moment the drag leaves forwards `draggingExited(_:)` to `dropAdapter?.draggingExited()` (the
  override in `PathBarControl` does; without it the countdown ends when the control stops being asked, 0.6 s later).
- **Any new list / grid view.** A view built on `NSTableView` / `NSCollectionView` copies `TableDragDrop` / `GridDragDrop`
  (`init(table:context:entries:)`; forward the data-source / delegate methods as `ListViewController+DragDrop.swift` does, adopt
  `NSSpringLoadingDestination` as `extension ListTableView` does, and register the `DropSurface` the adapter is so the e2e seam finds it).
- **The column view (V2's `NSBrowser`, `ColumnDragDrop.swift` + `ColumnViewController+DragDrop.swift`).** `NSBrowser` has its own drag API: the
  controller (the browser's delegate) forwards `validateDrop` / `acceptDrop` and macOS 27's `draggingSession(willBeginAt:forRowsWith:column:)` /
  `(endedAt:operation:)` to its `dropAdapter` (one stored property + one line in `viewDidLoad`; V2's own `pasteboardWriterForRow` already writes the
  file URL). A folder row under the pointer DECIDES (the browser's own drop pill on it, or nothing); anywhere else in a column the drop goes into that
  column's folder (`row −1, .on`) and the column gets the grid's accent `DropFrameView` — the browser draws nothing for a whole-column drop
  (screenshots `D1-drop-on-folder-columns` / `D1-drop-on-column`). **AppKit's destination is the column's own `NSBrowserTableView`, not the browser**
  (measured: `features.dragdrop.e2e.destination`), so no `NSSpringLoadingDestination` of ours is asked and the browser never hears that a drag left: the
  countdown is ours (`SpringLoading.delay`, the user's setting) and, while the frame or countdown is up, a 0.1 s watch asks where the drag is
  (`dragPoint`: the real pointer — button down, over this window — or the seam's fake drag until `E2EDraggingInfo.isFinished`). A folder held long
  enough blinks and opens (the pane navigates; its column opens; the drag goes on into it); a folder whose column is already open does not open again.
  Drag-out sessions are reported only through macOS 27's delegate calls (on 26 a drag out of the columns is not known as ours: the SwiftUI sidebar
  then COPIES it — the safe side). Tests: `D1_DragDropColumnTests.swift` (point drops reach the real `NSBrowserTableView`).
- **Window tabs are not a drop target — checked, not built.** AppKit's native tab bar (`NSTitlebar` tab buttons) is not a view anyone can register for
  dragged types: probing every view of the window at the tab centres found none that is registered, `NSWindowTab` has no drop or spring-loading API, and
  the hit view there is AppKit's private tab view. So dropping on a tab and springing a tab open are not offered (the tab bar still accepts drags of
  tabs themselves). A window-level destination with accessibility frames of the tab buttons would be a private-layout guess — not done.
- **Test seam (`SE_E2E=1` only; `DragDropE2E.swift`).** A test cannot start a native drag session, so the command `dragdrop.e2e-drop` hands the REAL
  destination (the pane's `NSTableView` / `NSCollectionView`, a SwiftUI row's drop view, an `NSPathControl`) what AppKit hands it — a fake `NSDraggingInfo` with a
  real pasteboard (`draggingEntered/Updated` → AppKit's own hit-testing and our `validateDrop`, then `prepare/performDragOperation`, or `draggingExited`; the spring
  calls) — and a refused drag is never dropped, like AppKit. The job is `<SE_USER_DATA>/e2e-drop.json`: `{urls, target: {entry | background | point:[x,y]},
  source: own|foreign, modifiers: [opt|cmd|ctrl], phase: drop|hover|exit, spring: blink|open, pane}` (`hover` keeps the drag in flight so a screenshot can show
  the highlight; a `drop` after a `hover` lets that drag go — at the job's `entry` / `background` if it names one, as if the pointer moved there, else where it
  rests — and asks `draggingUpdated` again first, as AppKit's periodic updates would: a folder may have sprung open or been deleted since). The outcome is `features.dragdrop.e2e` (`destination`, `types`, `operation`, `performed`, `surface`). `features.dragdrop.pathControl` describes the
  focused window's real path bar control (`pathbar.control`: each crumb's position in `crumbs`, `adopted`), so a `point` drop at a crumb reaches it.
  The drag SOURCE is tested with a real mouse drag (`app.drag`): AppKit starts its session and the log (`features.dragdrop.log`, event `began`) records the
  pasteboard and the pieces of the drag image. Such a session is REAL: the window server follows the real pointer until a real button is released (or the app
  quits), so under `SE_E2E=1` the source offers nothing outside the app (`FileDrop.outsideMask` = `[]`) — a release on the owner's Finder window or the
  Dock's Trash takes nothing. Driver state `features.dragdrop`: `ownDrag`, `dragChangeCount`, `log` (began / drop / spring events with the decision), `e2e`,
  `sidebarSpring`, `surface` (what the active pane's view shows: the highlighted row / tile, the blink, the frame), `pathControl`.
- **⌘Z undoes a drop** like any move or copy (the drop is journaled; U1, `U1_UndoTests.dropIsUndoable`). A drop is a transfer (TR1): progress ring, Cancel, turns.

### Drag and drop everywhere (D2: groups, gallery, search)

D2 puts D1's adapters on the views D1 did not reach and gives groups their drops. Nothing here changes what a plain drop does.

- **⌥⌘ + folders dropped on a folder make a group (list, icons, gallery; not columns, not search results).** The gesture is ⌥⌘ because every other
  key is taken: ⌘ alone is D1's "move, even across volumes", ⌥ alone "copy", ⌃ "alias" (refused); ⌥⌘ is Finder's alias chord, which this app never
  performs, so it is free. (Hap's E7.3 made the group with ⌘ or ⌃ held at the drop.) It applies only when EVERY dragged item is a real folder (a file or a
  package refuses the whole gesture — those drops keep their D1 meaning), the target is excluded from the dropped ones **by inode**, a dragged folder that
  holds the target refuses it, and the target must be a listed folder of the pane's own folder (`GroupDropRules.make`, Core, `GroupDropRulesTests`). A group is a
  reference, so none of D1's move / copy / volume rules apply; the cursor answers a reference operation (`FolderGestures.referenceOperation`: the alias cue).
  **⌥⌘ never moves or copies a file (D2's review):** the system narrows the mask to `link` for ⌥⌘ (and ⌃), so `FileDrop.localMask` offers `link` inside the app —
  without it the narrowing came to nothing and the keys were either ignored (a ⌥⌘ drop of files on a folder MOVED them) or left an empty mask (the gesture got no
  operation) — and `FileDrop.offeredOperations` answers `link` whenever ⌥⌘ is held, whatever the mask says. D1 refuses `link` everywhere (list, icons, columns, gallery,
  sidebar, path bar, a group's tile), so a ⌥⌘ drop that is not a group does nothing; the e2e seam narrows `["opt","cmd"]` to `link` the same way. The popover's footer
  is ONE line (G3: "Only shows folders together. Nothing moves." + Ungroup); the sentence "Hold ⌥⌘ while dropping a folder on another to make a group." is its tooltip and
  accessibility value (`groups.gesture-hint`), the New Group tile's tooltip too. The new group is named
  `GroupDrag.name(target:dropped:)` ("Alpha & Beta") and opens in its popover with the name ready to rename, like File ▸ New Group with Selection.
- **The seam that keeps `DragDrop` group-agnostic:** `FolderDropGesture` / `FolderGestures.handler` (`FolderDropGesture.swift`). `TableDragDrop` and `GridDragDrop`
  ask the handler first for a folder row / tile under the pointer: an offer lights the folder as the target, answers its operation, is performed by
  `acceptDrop` (asked again at the same pointer) and suppresses spring-loading for that folder. `GroupsFeature.register` installs `GroupDropGesture`
  (`Groups/GroupDrops.swift`); a feature that wants another key combination on a folder registers the same way (one handler today).
- **A group's tile (the "Groups in <folder>" strip) takes drops** (`GroupTileDrop`, a SwiftUI `DropDelegate`): the dragged FOLDERS join the group (a reference —
  nothing moves on disk; Hap's E7.3 and `GroupDrag.plan`), everything else — files AND packages — MOVES into the group's first folder with D1's rules (⌥ copies,
  another app's files and other volumes copy, a name clash is numbered; `GroupDropRules.tile` decides, its move part is a `DropDecision` run through
  `FileDrop.perform`). A mixed drop does both. **Deviation from the story text** ("a file or folder dropped on a tile moves into the first folder"): a folder moving
  into the group's first folder would make the group's folders nest, which is what a group exists to avoid, and G1's `GroupDrag.plan` already says folders join. Refused
  (cursor "no", tile not lit): everything already in the first folder, only folders the group holds, an alias-only drag. The lit look is
  `GroupDropHighlight.shared` (`features.groups.drop`: `tile`, `addTile`, `operation`). **A join from another app is answered `copy`, never `move`**
  (the tile, the popover's Add Folder, and `FolderGestures.referenceOperation(offered:isOwnDrag:)` for the ⌥⌘ gesture): the source is told the answer,
  and no other app is told "moved" about a folder that stays where it is. The file part of a tile drop is a `DropPerformer` transfer, so ⌘Z takes
  it back (`tileAndGalleryDropsAreUndone`); the join itself is no file operation and stays (the popover removes a folder).
- **The popover's "Add Folder · or drop one here"** (`GroupAddFolderDrop`): folders the group does not hold join it (files and held folders refuse). Caveat: the popover is a
  transient window, so a real drag from the list may dismiss it before the drop; the seam proves the drop site (`dragdrop.e2e-drop` takes a `"window"` number now, so a
  `point` can be in the popover's window — `DragDropE2E.Job.window`).
- **Gallery (V3).** The strip is an `IconCollectionView`, so it is `GalleryDragDrop: GridDragDrop` (the grid adapter is no longer `final`; it exposes
  `scrollPosition`, `dropFrameRect` and `refreshHighlightedTiles` for the subclass): tiles drag out (`GalleryItem.draggingImageComponents`: the thumbnail, not the ring and
  backdrop) as file URLs with the system's image; a folder tile takes the drop into itself (`GalleryItem` draws the grid's drop look); the strip's empty space is the pane's
  folder; so is the area round the preview (`GalleryDropZone`, registered on `GalleryBackgroundView`). **The big preview drags out too** (`PreviewDragOut`: press +
  4 pt of movement = an `NSDraggingSession`; the item on show, or the selection when it is part of it; icon + name as the image). The delegate calls are in
  `GalleryViewController+DragDrop.swift`, which also answers every supplementary kind with an empty `NSView` — the gap indicator of an EMPTY folder's `.before` proposal
  (D1's SIGSEGV came from answering it with a header). With NO such method AppKit does not crash here either (tried), so the answer is insurance, not a fix; the
  empty-folder hover test also checks `~/Library/Logs/DiagnosticReports` for a new report.
- **Search results (S1).** `ListTableView.dragDrop` is a `TableDragDrop(backgroundTakesDrops: false)` (`SearchResultsViewController+DragDrop.swift`): hits drag out as file URLs
  (one or several, the Finder-style image), a FOLDER hit takes a drop into itself, and everywhere else — the empty space, a hit that is a file — shows nothing and refuses
  (the results are no folder). `backgroundTakesDrops` (default true) is the one knob of the shared adapter.
- **Test seams and lessons.** `D2_DragDropEverywhereTests` uses `dragdrop.e2e-drop` for every drop (list, icons, gallery strip, results, the strip's SwiftUI tiles by `point`, the
  popover by `point` + `window`) and real mouse drags for the three SOURCES (gallery tile, big preview, search hit — only the `began` log, as D1). **A real drag session never ends
  on a locked screen** (no `draggingEnded`, the next click is lost, the drop never lands): a test that starts one makes it its LAST act and never asserts a real drop.
  `GroupDropRulesTests` (Core) holds the rules; `DropSourceFacts.items` is no longer `private` for them.

### The mouse's Back / Forward buttons (MS1: `Features/Navigation/MouseNavigation.swift`, Core `SwipeNavigation`)

A side button reaches the app in one of two forms, and **both** are Back / Forward:
- no driver: `otherMouseDown` / `otherMouseUp` with button number **3 / 4** (acted on when it comes up, the press is taken too);
- **Logi Options+**, Mac Mouse Fix, LinearMouse…: the driver keeps the button and posts a **navigation swipe** instead (`NSEvent`
  type `.swipe`, the three-finger trackpad swipe's event): **`deltaX` +1 = left = Back, −1 = Forward**. The first event of the pair has
  `deltaX` 0 and goes nowhere. (The owner's MX Master 3S works this way; before MS1 the sign was inverted and only a pane heard a swipe.)

One local event monitor takes both **before any view**, so they work over the files, the sidebar, the toolbar, the bars and the preview
pane: the split pane under the pointer (`SplitGridView.paneID(containing:)`), else the active pane; the pane becomes active and takes
the keyboard (`PaneSwipe.go`, which does nothing at all while a sheet or a modal dialog is up). Going back or forward first ENDS a
name being typed in the files (it is kept, as in Finder) — like every other way of going somewhere (`BrowserModel.onDeparture`, X28). Only browser windows (not Settings, Get Info, a sheet, a popover). Other button numbers are never guessed
at: every extra-button event and swipe is written to the unified log (category `mouse`, debug) and, under e2e, to
`features.navigation.mouse.log`. ⌘[ / ⌘] are the Go menu's, as before. In full screen the toolbar lives in a window of AppKit's own,
so a press on it there is not ours.

### The command palette (K1: `Features/Palette`, Core `Palette/`)

⌘K (Go ▸ Command Palette…): every command that can run now, the Favorites, the recent folders and the open tabs, fuzzy matched.

- **Your command is listed by itself if it has a `menu:` placement** — the palette reads the menu bar built from the registry
  (`PaletteCatalog`), with `menuTitle`, `menuHidden`, `when`, `checked` and the first chord as its shortcut. A command without a
  menu line is not listed unless `PaletteCatalog.place(ofMenuless:)` names it (sorting, Open in New Tab / Window, Show Package
  Contents). The standard AppKit lines (Undo, Select All, Settings…) are an allow-list of selectors there, too.
- It is a **sheet** (`PalettePanel`, a `CloseableAuxiliaryWindow`), so nothing acts on the window behind it. A sheet blocks ⌘Q
  unless it sets `preventsApplicationTerminationWhenModal = false`, as this one does. What can run is read before it opens; the chosen command runs after it has closed, in the context of the pane it was opened from.
- Scoring, sections and limits are Core (`FuzzyMatch`, `PaletteModel`); recents are `PaletteRecents` in the settings namespace
  `palette` (they follow moves and drop trashed or deleted folders). Test state: `features.palette`.

### The "Open here" launcher bar (LB1: `Features/Launcher`, rules in `SuperExplorerCore/Launcher*.swift`)

A bar of app buttons above every file list ("Open here  [▣] [▣] [▣] [>_ npm run dev ⌥4] [+ Add app]  Set on **Projects** · used by all subfolders"): a
`paneTops` contribution (`launcher.bar`, order 10 — the first user of that point; it hides itself while `pane.isSearching`, the scope bar takes
its place). Each chip is a stock `.accessoryBarAction` button with the app's real icon (`AppServices.shared.icons.pathIcon`) — **an app's chip is
its icon alone at every width** (X26, the owner's call: a row of named chips filled the bar after four apps); its name and ⌥N are the tooltip
and the VoiceOver label (`LauncherBarFit.showsName`: only a custom command, whose icon is a generic terminal glyph, and "+ Add app" carry a
name while there is room) — and opens the
**target** — the one selected real folder (a package is a file), else the pane's folder — with `NSWorkspace.open([folder], withApplicationAt:)`.
⌥1…⌥9 are commands `launcher.open1…9` (File menu lines, titles "Open Here in <App>", hidden while there is no Nth app, standing back while a
text field or a sheet has the keyboard); `launcher.setup` (File ▸ "Set Apps for This Folder…", right-click ▸ "Set Apps…" in `extras` group 40,
order 44: one selected folder — the background menu stays Finder's short one, F1 pins it) and `launcher.add-app` (the bar's "+ Add app": the sheet, with the app picker already up).

- **Sets** (settings namespace `launcher` → `<userData>/settings/launcher.json`, `LauncherSettings { sets: [folder path: LauncherSet { items, inherit }] }`,
  lossy decode, keys normalised): an item is an app (`appPath` + `bundleID`, so a moved app is found again) or a custom command, each with a "show when"
  (`.always` | `.has([globs])`). Resolution (`LauncherRules.resolve`, Core): the **nearest saved set wins** — a folder's own set whatever its `inherit` flag,
  an ancestor's only when `inherit` is on; with none, the default set, which lives on the home key, is **derived** (Terminal + whichever of Xcode, Visual
  Studio Code, Fork, Tower `urlForApplication(withBundleIdentifier:)` finds — never a hard-coded path) and never saved. The set resolves for the PANE's
  folder; "show when" is evaluated against the TARGET's names (Xcode only where there is a `*.xcodeproj` / `*.xcworkspace` / `Package.swift`; the folder
  is read off the main thread by `LauncherNames`, which hands back only WHICH patterns matched — `LauncherGlob.matched`, one pass; the names never reach the main actor, so a 100,000-file folder costs milliseconds and L1's main-thread budgets hold; re-read when the pane's entries change, at most twice a second); ⌥N counts the SHOWN items whose app is installed.
- **What a folder holds is remembered per folder, not in one shared table (X28, Core `LauncherFits` / `LauncherFolderFit`)**: a bar holds the answers of the folder it
  shows and follows only those; the store forgets the 65th folder without any bar noticing. And **a bar keeps its buttons**: `LauncherBarView.rebuild` refills the ones it has
  and hides the spare ones. `features.launcher.work` = `{folderReads, rebuilds}` (neither grows while nothing happens), e2e-only command `launcher.e2e-rebuild` = a thousand
  refills of the bar in front (`X28_QuietTests.rebuildsCostNoMemory`).
- **The sheet** (`LauncherSetupSheet`, a standard `presentAsSheet`; identifiers `launcher.*`): "Apps for “<folder>”", the origin line, radios "Same as
  <inherited folder> (…)" / "Custom apps for this folder", "Reset to Inherited", a table (App · Show when · Keys: ⌥N), Add App…,
  Add Command… (an inline row: name + one-line command), Remove, "Use in all subfolders of …", Cancel (Esc) / Save (Return). Reorder by dragging a row,
  ⌥↑ / ⌥↓, the row's context menu or VoiceOver actions; Delete removes. Editing while "Same as" is on flips to Custom (on a copy). Save refuses a blank
  pattern or a bad command and says why (`launcher.sheet.problem`). `LauncherDraft` (Core) is the pure editing model.
- **Custom commands never put the folder into shell text.** The folder is the working directory: a 0700 `.command` script
  (`<per-user temp>/se-launcher-<uid>/<uuid>/` — `confstr(_CS_DARWIN_USER_TEMP_DIR)`, never `$TMPDIR`; the root is used only when `lstat` says it is a
  real 0700 directory of ours; the run folder by `mkdir`, each file by `open(O_CREAT|O_EXCL|O_NOFOLLOW)` with its mode from the first byte, so nothing can be
  planted or swapped before Terminal reads it) `cd`s to a folder read as DATA from a 0600 sidecar file (`IFS= read -r -d ''`), runs the user's own one-line
  command text (in `zsh -il`: the user's zsh startup files run; a bash / fish user gets zsh for the command, then their own shell) and `exec`s the login
  shell; it deletes itself, and leftovers older than a day are swept at launch. Terminal opens it with `NSWorkspace.open([script], withApplicationAt:)` —
  no Apple Events (no Automation prompt), no shell between the app and Terminal.
  `LauncherCommand` (Core) builds it; its unit test runs it in a real `/bin/zsh` against hostile folder names. Nothing is ever built with `sh -c "… \(path)"`.
- **A narrow pane (SP1 puts a bar in every pane, down to 240 pt): the bar gives way like an `NSToolbar`** — `LauncherBarFit.plan` (Core, pure,
  `LauncherBarFitTests`) decides from measured widths, in this order: the origin text is cut (never under 96 pt) and then leaves (it stays the title's
  tooltip) → the buttons that still carry a name — commands, "Add app" — lose it (icons only; an app's chip never had one) → the buttons that still have no room, and
  "Add App…", go into a **» menu** (`launcher.overflow`, "More apps": icon, name, ⌥N) → the "Open here" title leaves last. Nothing ever clips or scrolls.
  So the row is laid out by frames (`LauncherRowView` → `layoutRow()`), not by a stack view; ⌥1…9 open their app whether its button is in the bar or in
  the menu. State: `features.launcher.bar.fit` = `{ style (full|icons), width, visible [ids], overflow [ids], addInBar, overflowShown, originShown,
  titleShown, buttons [{id, showsName, width, toolTip}], addShowsName }`. A new piece of the bar must be measured into `LauncherBarFit.Pieces` and placed in `layoutRow()`.
- **Follows moves**: a rename / move of a folder that holds a set (or an ancestor of one) moves the keys (`LauncherFollow.rebase`), an undo's too: U1's
  `FollowMoves` calls `LauncherStore.followMoves` ("launcher", registered in `FollowMovesFeature`).
- **P1 seam (the preview pane's "Apps for this folder" card)**: `Launcher.describe(folder:) -> LauncherStore.Description` (`folder`, `source` = the folder the set
  lives on, `isDefault`, `isInherited`, `apps` = `[Item { title, appPath, isCommand }]`, `originText`, `originName`) and the command `launcher.setup` (opens the
  sheet for the active pane's folder; `LauncherSetupSheet.present(folder:in:)` for another folder). P1 owns the card's text and layout.
- **Test state** `features.launcher`: `sets` (per folder: `inherit`, `items`), `bar` (`hidden target setFolder isDefault origin items[{id title shortcut isCommand}]`),
  `launches` (every open the e2e seam recorded: `folder` + `app`, or `command` + `script`), `defaults`, `e2eDrag`. Identifiers: `launcher.bar`, `launcher.chip:<itemID>`
  (label "Open here in <name>"), `launcher.add`, `launcher.overflow`, `launcher.origin`; in the sheet `launcher.table`, `launcher.row:<id>`, `launcher.name:<id>`, `launcher.command:<id>`,
  `launcher.when:<id>`, `launcher.pattern:<id>`, `launcher.source.same|custom`, `launcher.reset`, `launcher.add-app`, `launcher.add-command`, `launcher.remove`,
  `launcher.inherit`, `launcher.sheet.title|origin|problem`, `launcher.cancel`, `launcher.save`.
- **e2e seams (all inert without `SE_E2E=1`)**: nothing is ever launched — a launch is recorded in `features.launcher.launches` (a command also records the script text);
  the "Add app" panel answers from `<userData>/e2e-launcher-pick.json` (`{"path": "/System/Applications/Notes.app"}`, consumed on use; absent = cancelled); a native
  drag session cannot be finished by a test, so command `launcher.e2e-drag` reads `<userData>/e2e-launcher-drag.json` (`{"row": 0, "slot": 3}`) and runs the table's
  pasteboard writer + `drop(id:toSlot:)` (outcome in `features.launcher.e2eDrag`). **A sheet is its own window**: the driver's `click` / `key` / `type` /
  `elements` / `screenshot` take `"sheet": true` (E2EKit: `sheetElements`, `sheetClick`, `sheetKey`, `sheetType`, `waitForSheetElement`, `waitForNoSheet`,
  `sheetScreenshot` in `SuperExplorerApp+Sheet.swift`) to act on the sheet attached to the window; the menu answer has `hidden` (a `menuHidden` line with nothing to offer).
  A bare ⌥ chord (⌥1) goes to the menu bar first in `key`, like a real keystroke. Tests use system apps that exist on every Mac (Calculator, TextEdit, Notes).
- **Gotchas**: an `NSControl` answers VoiceOver and the driver through its CELL — set identifier and label on both (`launcherIdentifier` / `launcherLabel` in
  `LauncherBarView.swift`); the bar pins its row to its own `safeAreaLayoutGuide` (it sits under the glass toolbar and beside the floating sidebar, no manual
  insets); a label with an `attributedStringValue` takes its line breaking from the string's paragraph style, not from `lineBreakMode` (without one
  the origin text was cut at a word with no "…"); a pull-down menu is never popped up under `SE_E2E` (a menu's tracking loop blocks the driver) — a
  test asks the » button for its menu with `contextMenu(x:y:pick:)`; a Sendable notification closure cannot read a MainActor value — observe `FileJournal.didRecord` and read `journal.entries` inside `MainActor.assumeIsolated`.
- **Not done here (hand checks)**: a real click on » (the popped-up menu), the real "Add app" `NSOpenPanel`, a real app launch / a real Terminal running a command, and a mouse-driven row drag in the sheet
  (the e2e covers the table's drop logic through the seam above).

### Split panes (SP1: `Features/SplitView`, `Shell/PaneAreaViewController`, Core `SplitLayout.swift`)

A tab shows **one, two or four panes** (Hap's E9). Each pane is a full browser — its own folder, view, selection, sort, history
(Back / Forward per pane), search and scroll — and the window's chrome follows the **active** pane: title, proxy icon, path bar, status
bar, toolbar view switch, ⌘F, Get Info / Inspector, Quick Look, New Folder, Copy / Paste, the preview pane (P1, see below). Never
write "the pane" as `panes[0]` or `model.activePane` baked in at creation: a command takes `ctx.paneID` (the active one unless
a caller says another), a view takes its own `PaneContext`.

- **The rules are Core's, pure and unit-tested** (`SplitLayout.swift`, `SplitLayoutTests`): `TabLayout` = `single / right / down /
  quad` (`paneCount` 1 / 2 / 2 / 4); `TabState.setLayout(_:)` appends **copies of the active pane** (folder, view mode, sort, hidden
  flag — no history, no selection) or, going smaller, keeps the active pane plus the earliest others in their order
  (`TabState.keptPanes`) — **Single keeps the pane you were in**; `closePane(_:)` never closes the last pane, a grid of four keeps its
  grid with three (two on top, one spanning the bottom), a grid of three becomes Split Right when the spanning pane went and Split Down
  otherwise, and a closed active pane hands over to the one **before** it (the first when it was first). `SplitShape` = the grid as rows of
  pane ids (the numbers 1…4 are the reading order; `next(after:)` / `previous(before:)` wrap). `SplitSizes {col,row}` (0…1, the share of
  the first column / row; a damaged number reads 0.5) and `SplitRatio` (clamp to the 240 × 160 pt minimums, 2 % key steps, four decimals;
  too little room = the middle). `BrowserModel.setLayout / closePane / setSplitSizes` call them and bring up / let go of the
  `PaneEntries` and scroll savers of panes that came / went — **a new way to remove a pane must go through them**.
- **Session** (N2): `SessionTab.split` (`{col,row}`) next to `layout` and `activePane`; an older file without it reads as 50 / 50, a layout
  that does not fit the panes the file holds becomes the one that does (`TabLayout.fitting`), more than four panes are cut at four.
- **The grid** (`SplitGridView`, hosted by `PaneAreaViewController`, which owns the `PaneViewController`s): **stock `NSSplitView`s with thin
  dividers** — one pane is just its container; right = a vertical-divider split; down = a horizontal one; four / three = an outer split of
  rows whose rows are inner splits. So the dividers are the system's (the resize cursor, AX `AXSplitter` elements, the delegate's
  minimums). **The tab owns the positions, not the split views**: every layout puts each divider back at its share (`place`), a drag writes
  the share back when the mouse goes up (`DividerSplitView.onDragEnded` → `BrowserModel.setSplitSizes` → the session; so does a
  `setPosition` that is not the grid's own — VoiceOver sets the splitter's value, and without this the next layout undid it;
  e2e command `split.e2e-accessibility-divider`), and in a grid the
  vertical divider is **one line through both rows** (the inner splits follow each other while one is dragged). A split view draws its
  divider's line as a layer of its own, placed by ITS layout: when `place` moves a divider from inside a layout pass (every window resize — the
  split view resizes in proportion first) `DividerSplitView.layout()` lays out once more, or the old line stays behind, straight across a pane
  (the panes are see-through; `dividers[].lineOffset` in the state is that line's distance from the gap, 0 = right). Shares are shares of the
  **safe area** — the content runs under the floating sidebar, the toolbar and the bottom bars, so "50 %" is half of what the user sees
  (hiding the sidebar re-lays the panes out and the shares stay). **Double-click** a divider = back to 50 / 50 on its axis.
- **A narrow window — decision: panes keep a 240 × 160 pt minimum and the window's minimum size grows with the layout** (two columns:
  ~691 pt wide with the sidebar; four panes also ~481 pt high), never a fallback to fewer panes. `SplitGridView.updateWindowMinimum` sets
  `NSWindow.minSize` (so the user cannot drag the window smaller than its panes) and `ensureRoom` grows a window that is already too small
  when a bigger layout is chosen. `minSize` only stops the user's own drag, so the grid also checks at every layout (`growIfTooSmall`): a
  visible window that shows a split tab and is smaller than its panes need — made small behind another tab of the window (native tabs
  share one frame), set by code, restored — grows to the minimum (once per minimum, never in a live resize or full screen; a hidden tab's
  window is measured again when it comes forward, on `didChangeOcclusionState`). The divider delegate keeps every pane at its minimum.
  The state says `windowMinSize`.
- **The active pane is marked twice, quietly** — `ActivePaneMarker`: a 2 pt frame inside the pane's visible area (its safe area: below the
  toolbar, above the bars; shown only while the tab is split; takes no clicks) in the **system focus-ring colour**
  (`keyboardFocusIndicatorColor` — the user's accent at half strength, what AppKit draws around the control that has the keyboard, so it
  reads as "the keyboard is here", not as a selection), the full `controlAccentColor` under **Increase Contrast**, a grey
  `tertiaryLabelColor` while the window is not key; and its **header** is tinted with the accent (12 %, 28 % under Increase Contrast) with a
  filled number badge. All of them are system colours re-read on `NSColor.systemColorsDidChangeNotification` / the workspace's
  `accessibilityDisplayOptionsDidChangeNotification` / key changes, so light, dark, a non-blue accent and Increase Contrast follow by
  themselves (`activeMarkColor` in the state: `focus | accent | inactive`). Under `SE_E2E` the frame is drawn as for a key window (an e2e
  app never is).
- **The grid lays out only when its structure or shares change.** `PaneAreaViewController` calls `SplitGridView.apply` on every change
  of the tab, a selection included; asking for a layout each time took a click in a 100,000-item folder from ~60 ms of held main thread
  to ~120 ms, with one pane too. `features.split.layoutPasses` counts them (`SplitViewTests.selectingDoesNotLayTheGridOut`). The same
  for anything new that hangs on the whole tab (`model.activeTab`): do no layout, file system or per-item work there.
- **The pane header** (`PaneHeaderView`, a `paneTops` contribution, order 0 — above the groups strip and the launcher bar; hidden, no
  height, with one pane): the number (`N.square` SF Symbol), **Back of THIS pane** (`go.back` with this pane's context), "parent › folder",
  "N items · M selected" (it goes first when the pane is narrow) and ✕ (`split.close:N`, `PaneCloseButton`). Accessibility identifiers
  `split.header`, `split.back:N`, `split.crumbs`, `split.count`, `split.close:N`, `split.badge`; labels "Close Pane N", "Pane N".
- **A click anywhere in a pane activates it** (`PaneActivation`, one local `NSEvent` monitor for left / right / other mouse-down: the view
  under the pointer in the whole window, so the toolbar, sidebar and bars are not "in" a pane): rows already did, this covers empty space
  and the strip. The ✕ of a pane never activates it (closing an inactive pane keeps the active one). `BrowserModel.activatePane` is the
  only state change; whoever activates by keyboard also gives the pane the keyboard (`SplitActions.activate`). After the grid is rebuilt
  (a layout change moves views, and AppKit drops the first responder with them) `onRearranged` gives the keyboard back to the active pane.
  **A press always brings the keyboard, too (X28)** — also in the pane that is the active one already, and in a tab with one pane: the keyboard may be in the
  search field, the address bar, a PDF, another shell, or with nobody, and most of a pane (its strip, the launcher bar, the rim of a shell, an empty folder's
  message) takes it from none of them by itself. Once the press has been handled `PaneViewController.takeKeyboard` asks Core's `PanePress`: only a press on a CONTROL
  (`NSView.isPartOfControl`) of the pane that was active anyway leaves a text that is being typed alone. A pane view with several parts says which one was pressed
  (`FocusableContent.focusPart(containing:)`: a terminal's shells). ⌥⌘1–4 and ⌥⌘← / → work while a text is being typed as well: they end it, as the press does.
  `X28_ClickMapTests` presses a grid of points over both panes in every view, from the other pane and from outside, and lists every one that missed.
- **The active pane and the keyboard never part.** (1) The pane the keyboard goes into becomes the active one: the grid observes
  `NSWindow.firstResponder` (`SplitGridView.onKeyboardMoved` → `activatePane`) — a Full Keyboard Access Tab walk, VoiceOver, any
  `makeFirstResponder`. Not while the window is being put on screen (`isVisible` is still false when AppKit picks a first key view of its
  own — that would undo the restored active pane). (2) **A pane view takes the keyboard in `viewDidAppear` only when it is the active pane's** — it calls `context.giveKeyboard(to:)`
  (`PaneContext.isActivePane`; list, icon, column and gallery views do) — a new view kind must do the same, or a pane that appears steals
  the keyboard, and with (1) the active pane. **Nor does it take it from somebody who is typing, in whatever text field of the window** (`WindowContext.isTyping`: the address bar, the
  search field, a file's name; X28): a view also appears by itself — a folder an agent renames, deletes or writes anew is "no longer exists" for a moment and then a list again, and that list
  took the keyboard from whoever was typing an address; and AppKit says `viewDidAppear` again, a turn later, for every view the grid only put into another place. (3) A layout the user
  chooses, or a pane they close, first ends a text field being edited in the grid
  (`SplitActions.finishEditing`: the rename field commits, as a click elsewhere would) — the rebuild would drop the typed name. A pane that goes BY ITSELF (its shell ended) does not: the
  name goes on in its new place (`SplitGridView.apply` parks it round the rebuild; X28).
  (4) **Nobody never has it for long (X28)**: when the view with the keyboard leaves the window, or a field ends and AppKit finds no next one, the window itself is the
  first responder and every key goes nowhere. The grid sees that too, looks again after 0.1 s and gives it to the active pane (`SplitGridView.keyboardMayBeLost` →
  `onKeyboardLost`; `features.split.keyboardRescues` counts them, the e2e command `split.e2e-keyboard-to-nobody` makes one). It is the net, not the way: who ends a
  field still says who is next. (5) **Who goes somewhere is in the files (X28)**: Back, Forward, Up, a row or a tag of the sidebar, a crumb or the Go menu while the search field,
  the address bar or the preview's title has the keyboard gives it to the files (`BrowserModel.journeys`, read by `PaneAreaViewController`); so does choosing another view. A folder that changed under the pane is not a
  journey: `replace: true` (vanished, ejected), `followMoves`, `byUser: false` (the terminal's `cd` beside it) and a view the folder remembers (`setViewMode(…, remembered: true)`)
  take nothing from who is typing.
- **Keys — none is Finder's, none collides with another command here** (verified against the registry): **⌃⌘1 / 2 / 3 / 4** Single / Split
  Right / Split Down / Four Panes (⌘1–4 are the views, ⌥1–9 the launcher; ⌃ + ⌘ is the pair Finder leaves alone), **Tab / ⇧Tab** next /
  previous pane (the dual-pane file managers' key — ForkLift, Commander One, Total Commander; a hidden shortcut, **never a menu key
  equivalent**: that would take Tab from every text field; it runs only with ≥ 2 panes, no text being edited, the keyboard in a pane
  — `keyboardIsInPane` — and **Full Keyboard Access off** (`SplitActions.tabWalksControls` = `NSApp.isFullKeyboardAccessEnabled`: with it on,
  Tab is the system's key for walking every control, the pane headers' buttons included, and the pane the walk enters becomes active; ⌥⌘←/→
  and ⌥⌘1–4 stay) — so Tab stays the key-view key in the rename field, the search field, the path field, the sidebar, and in a single pane), **⌥⌘→ / ⌥⌘←** next / previous (menu lines), **⌥⌘1–4** go to pane N (the number in its header), **⌃⌥⌘ ← → ↑ ↓** move the
  divider 2 % (the accessible, keyboard way to resize), **⌃⌥⌘ =** equalize. All of them are lines of **View ▸ Split ▸ …** — the first
  **submenu** of the menu bar: `MenuPlacement.view(group, order:, submenu: "Split")` (`MenuBuilder` puts the submenu where its first command
  would be; groups inside it are separated by dividers; a submenu line is an ordinary command line with a key equivalent). The toolbar
  has the same four layouts in its one **View and layout** pull-down, next to the four views (X25, below; SF Symbols
  `rectangle` / `rectangle.split.2x1` / `rectangle.split.1x2` / `rectangle.split.2x2`; the tick follows the tab's layout, the keyboard too).
- **The status bar says nothing about the panes** (the owner had "2 panes · active: 2 (Projects)" removed on 18 December 2026: "is not needed"). Its count and
  selection items are the active pane's (the header strip says each pane's own); the frame and the tinted header are what mark the active pane.
- **Files between panes** are D1's, unchanged: a pane's list is a `DropSurface` (a drop on its background = its folder, on a folder row = in
  it; move by default, ⌥ copies; a TR1 transfer). Copy in one pane, activate the other, Paste: `ctx.path` is the active pane's folder.
  An e2e drop names the pane (`"pane": "<id>"` in the `dragdrop.e2e-drop` job; `state.features.split.panes[].id`).
- **The preview pane (P1) is the active pane's**: it reads `model.activePane` inside its `ObservationLoop`, so a click, ⌥⌘1–4 or Tab
  into another pane re-targets it even when that pane's selection does not change. It is one per window and floats over the panes'
  trailing edge, so a share is a share of what is left beside it: the grid lays out again whenever its **safe area** changes with no change
  of its own frame (the preview opening, closing or resized, the sidebar) — a hidden `safeAreaProbe` pinned to the safe-area guide makes
  Auto Layout lay the grid out then. A split tab needs more room beside the preview than one list column: `PreviewPaneViewController.roomNeeded`
  adds the panes' minimum width (`SplitMetrics.minimumSize`) beside the sidebar **as the user left it** (`restingSidebarWidth`: AppKit
  swings the sidebar out to its maximum for a moment while the inspector opens — read then, the pane would step aside at once and the sidebar
  stay wide), so in a window too narrow for the panes the preview steps aside (the user's ⇧⌘P wish is kept) and comes back with one pane or
  a wider window. The window's minimum does **not** count the preview (it makes room by stepping aside). Four panes get the compact 260 pt
  (P1's rule). `SplitViewTests.previewFollowsTheActivePane` proves all of it.
- **Test state** `features.split` = `{ layout, paneCount, active (1…4), sizes {col,row} (the tab's), gridSizes (the grid's), panes [{ number, id,
  active, path, frame (window coordinates, top-left) }], dividers [{ axis, share, x, yFromTop, lineOffset }], windowMinSize, activeMarkVisible,
  activeMarkColor, keyboardPane (1…4 = the pane the first responder is in, 0 = none), fullKeyboardAccess, firstResponder (its class), keyboardMoves (how often the keyboard
  went from one view to another), lastPress { hit (the views from the pressed one up), pane, wasActive, keyboardWasIn } }`; `panes[].visible` is the part of `frame` the bars leave free. Two e2e-only commands (a launch
  argument cannot switch Full Keyboard Access on — `-AppleKeyboardUIMode` never reaches `NSApp.isFullKeyboardAccessEnabled`):
  `split.e2e-full-keyboard-access` toggles what `tabWalksControls` answers, `split.e2e-keyboard-to-next-pane` moves the first responder into
  the next pane WITHOUT activating it (what a Tab walk does).
  A tab's own panes (path, view mode, selection, history…) are in `state.windows[].tabs[].panes`.
- **Writing an e2e test with panes**: two panes in one folder show the **same** `entry:<path>` identifiers — pick a row by its frame
  inside the pane's frame (`SplitViewTests.row(_:_:inPane:)`; a list row is wider than its pane, so click 60 pt in from its left edge, not
  its middle), or give each pane its own folder. A new pane is a copy of the active one, so after Split Right both panes show the same
  folder. The toolbar buttons are `AXRadioButton`s labelled "Single Pane" / "Split Right" / "Split Down" / "Four Panes" (the selected one has
  `value == "1"`).
- **Two AppKit timings a test must wait out** (measured on main too, one pane, nothing of SP1's): a `toggleSidebar:` that arrives as the
  collapse animation ends (200–250 ms after Hide Sidebar) is dropped about one time in ten — show the sidebar again with
  `SplitViewTests.showSidebar` (it chooses the line again while it still reads "Show Sidebar"); and a click on a row within the
  double-click interval after the double-click that opened the folder is selected half a second late (the table's own click recognizers
  hold the press) — wait for the selection before a screenshot or an assertion that needs it.
- **The Drop Stack (DS1) in a split window**: File ▸ Add to Drop Stack takes the ACTIVE pane's selection, "Move all to…" starts its
  picker in the active pane's folder, and what arrives is selected in every pane that shows the folder (`SplitViewTests.dropStackInASplitWindow`).
- **Four Panes on a grid of three** (one of four was closed) brings the fourth pane back; any other layout the tab already has is a no-op
  (`SplitActions.setLayout`).
- **Undo in a split window** (U1): a rename / move follows in every pane (`BrowserModel.followMoves`), and what ⌘Z puts back is selected in
  the pane that shows its folder — the active one when it does, else another pane of the tab (`FileUndo.select(arrivalsOf:)`).
- **Known limits (hand check)**: the "Open here" launcher bar (LB1) lives in every pane (the artboard has one for the window) — it gives
  way in a narrow pane, see its section; a real Tab walk with Full Keyboard Access on and the look under Increase Contrast are checked by
  hand (the e2e goes through the seams above); an open Quick Look panel follows the active pane's selection, a Get
  Info window stays with the items it was opened for; a click on the toolbar or the sidebar never changes the active pane (they are not
  in a pane).

### One toolbar dropdown for view and layout (X25: `Features/ViewSwitch`, Core `ToolbarConfigMigration`)

The toolbar's two segmented groups (the view switch `view-switch`, SP1's layout switch `split-switch`) are ONE stock `NSMenuToolbarItem`, **`view-layout`**
(`ViewLayoutMenu`, trailing, order 10, label "View", palette label "View and layout", the system's chevron). Its picture is the SF Symbol of the active pane's
view; the tooltip and VoiceOver label are "View and layout: List, Split Right" (`ViewLayoutMenu.nameButton` puts that label and the identifier
`toolbar.view-layout` on the button's own view in the title bar: AppKit would give a menu button the item's constant label "View"). Refreshed by the
toolbar's `refresh` (the window's observation loop), so the picture and the ticks follow the view and layout however they changed.
- **The menu** = the registered non-hidden `views` (placeholders dimmed), a divider, the four layouts (`split.single|right|down|quad`), the current view and layout
  ticked (`checked`). Each line **runs the existing command through `CommandDispatcher`** — commands stay the one source of truth (the same `when` dims a line).
  **The lines carry NO key equivalents** (measured on macOS 27.2): an item of another live menu with the same chord made AppKit strip it from the menu bar's own
  line — ⌘1–4 stopped working after the first navigation (`X25_ViewLayoutMenuTests.menuBarChordsSurvive`). The chords live on View / View ▸ Split only.
  The item has no `action`: a press anywhere opens the menu.
- **A toolbar pull-down hides a NEW first item of its menu** (measured on macOS 27.2 with a probe app, SDK stamp 26.0 and 27, unified and expanded): the control behind an
  `NSMenuToolbarItem` without an action is a pull-down `NSPopUpButton` (`NSToolbarPullDownButton`) that shares our menu, and the moment the item at index 0 is another OBJECT
  (the menu emptied and refilled in `menuNeedsUpdate`, the same items taken out and put back, the old first one removed) AppKit sets `isHidden` on the new first one, at once —
  the open menu began with "as List" and Icons could not be chosen (0.9.18–0.9.25). The menu the item is GIVEN (`item.menu =` with the items in it) shows every line, an item
  changed in place stays, and un-hiding the first item right after the change holds. So `ViewLayoutMenu.fill` runs once before the item takes the menu and then **updates its
  items in place** (title, picture, tick, enabled; a chosen item finds its line by `tag`), and a menu that cannot keep its items (the viewer's Open With, another list per file)
  ends its rebuild with `NSMenu.showFirstItemOfPullDown()` (`App/PullDownMenu.swift`). A new pull-down toolbar menu does one of the two. An item WITH an action (Back / Forward)
  is no pull-down. The driver's `toolbarMenu` answers the lines the menu SHOWS (hidden items are left out and listed in `hidden`; `index` counts the shown ones), and
  `view-layout.e2e-open-probe` (e2e only) presses the real button, notes what the open menu shows (`features.view-layout.openProbe`: `opened`, `shown`, `accessible`, `hidden`,
  `menuWindowOnScreen`) and closes it (`X25_ViewLayoutMenuTests.theOpenMenuShowsEveryLine`).
- **The saved toolbar** (users who customised it): `ToolbarMigration.run(toolbarIdentifier:)` (first line of `ToolbarController`'s `toolbar`) rewrites the saved
  `NSToolbar Configuration …` once through Core `ToolbarConfigMigration.migrate` (both old ids → one `view-layout` at the place of the first one; a configuration with neither is left alone).
  Under e2e the real defaults are never touched: the file `<SE_USER_DATA>/e2e-toolbar-config.json` stands in (`features.view-layout.migration`).
- **Getting Started's "Show Me"** points at the button (`TipAnchors.layoutControl`, found by role `.menuButton` + identifier `toolbar.view-layout`). `WelcomePicture`
  still draws the old two groups as a schematic (not changed).
- **Driver:** the toolbar menu is `app.toolbarMenu("view-layout")`, E2EKit has `viewLayoutMenu()`, `chooseView("List")`, `chooseLayout("Split Right")`
  (`SuperExplorerApp+ViewLayout.swift`); state `features.view-layout` = `symbol`, `toolTip`, `accessibilityLabel`, `menuTitles` (divider `-`), `checkedViews`, `checkedLayouts`,
  `lines[]`, `showsIndicator`, `toolbarItems`, `migration`. Old `AXRadioButton` clicks on "Icons" / "Split Right" are gone from every test.
- **A title-only pull-down needs its own accessibility label.** Measured (X25 review, `AXDescription` read through the legacy attribute API and `accessibilityLabel()`): once the
  window holds an `NSMenuToolbarItem` (even one with no menu), AppKit answers an EMPTY label / description for an `NSPopUpButton` that has no explicit
  one, though its `AXTitle` ("Sort: Name") stays. So the icon grid's sort pull-down sets `setAccessibilityLabel` to its title (`IconGridHeaderBar.show(sort:)`); a new pull-down
  does the same. The driver deliberately does NOT fall back to the title, so a missing label shows in the tests (`X25_ViewLayoutMenuTests.otherPullDownsKeepTheirTitle`).
  The toolbar button itself answers `AXDescription` "View" (the item's `label`) and the state ("View and layout: Icons, Single Pane") as its help text and tooltip.
- **A terminal is no file view**: while a terminal pane is active the lines tick, and the button shows, the view of the file pane a choice changes
  (`TabState.filePane(near:)`, what `BrowserModel.setViewMode` redirects to); the layout tick is the tab's.

### Hostile files (H5: the parsers that run in this process)

The app is unsandboxed, so what reads a file from elsewhere has a limit and a CoreTests test (`H5_Hostile*Tests`): ZIP entries may
not share data, a link target is at most `PATH_MAX`; XML parts with endless attributes, nesting or namespace declarations are refused
before `XMLParser` (libxml2 is quadratic there and cannot be cancelled); cell text is cut by code points as well as characters; padding
rows count against the workbook's budget; the Finder tag attribute is bounded before any name is copied, and `URLResourceValues.tagNames`
is only asked after `TagStorage.systemMayRead` (a property list can list one long string thousands of times). Keep these when adding a reader.

### Release builds, the DMG and About (R2: `scripts/`, `Makefile`, `VERSION`, `Features/About`, Core `DistributionBuild` / `AboutInfo`)

- **One version.** `VERSION` (repo root, `0.1.0`) is the source of truth. `scripts/stamp-version.sh <Info.plist>` writes it into
  `CFBundleShortVersionString` and sets `CFBundleVersion` to the **commit count on HEAD** (`git rev-list --count HEAD`; a shallow clone is refused —
  the number would be wrong). `make app` stamps every bundle it builds (so the About panel and the e2e see the real values);
  `Resources/Info.plist` keeps the placeholders (`0.1.0` / `1`) — never edit the version there. Bump `VERSION`, nothing else.
- **Before every release run `make superdrop-bench`** (NB8): it measures Super Drop on loopback (1 GiB file; 10,000 files of 100 KiB, which must stay within 1.5x of it; 10,000 files of 2 KiB), prints the table and exits non-zero when a budget is missed. A release that misses one is not released.
- **`make release`** = the `app` recipe with `CONFIG=release`, into **`dist/release/Super Explorer.app`** (its own folder, so it never replaces
  the `dist/Super Explorer.app` the e2e suite drives), stamped `--distribution`, then `scripts/sign-app.sh`. It prints the Developer ID
  identities the keychain has and **signs ad hoc** (`codesign --force --deep -s -`: runs on the Mac that built it); only `SIGN_ID="Developer ID
  Application: …"` signs with that identity. No hardened runtime, no secure timestamp, **never notarized, never uploaded** — a copy that reaches
  another Mac by download is quarantined and needs System Settings ▸ Privacy & Security ▸ Open Anyway once (README says so).
- **An installed app never runs test code.** The seams were already gated on `SE_E2E=1` (`AppEnvironment`, `ThumbnailService`, `GalleryPreviewLoader`,
  `SuperExplorerApplication`); on top of that a bundle stamped `SEDistributionBuild = true` (only `make release` / `make dmg` do it)
  has `DistributionBuild.scrubEnvironment(info:)` — the **first statement of `main.swift`** — unset every `SE_*` variable, so a stray
  `SE_E2E=1` (a shell profile, `launchctl setenv`) can not start the driver or move the Trash, wherever it came from. It does the same when the
  executable is signed by a developer (a Team ID, H4): started through a link or a copy outside the bundle there is no Info.plist to carry the
  stamp, but the signature travels with the executable. `scripts/notarize.sh` refuses an unstamped app, as `make-dmg.sh` does. Not `#if DEBUG`: the e2e
  suite also runs against release builds (`make app CONFIG=release`, `SE_APP_PATH=…`; the benchmarks do) and that is **not** a distribution
  build. **A test must never launch a distribution bundle** (it ignores `SE_E2E`: it would run as an ordinary app on the real folders and defaults
  — `SuperExplorerApp.launch` refuses one, and `CFFIXED_USER_HOME` does NOT keep it off the real defaults domain); `scripts/verify-dmg.sh` only
  reads its Info.plist and signature. A new variable needs nothing: it is dropped by prefix. Pinned by
  `Tests/CoreTests/ReleaseBuildTests.swift` and `R2_AboutTests.bundleIdentity` (`make app` must not stamp `SEDistributionBuild`).
- **`make dmg`** = `make release` + `scripts/make-dmg.sh`: `ditto` the app into a staging folder with an `Applications` symlink and the
  volume icon, `hdiutil create` (HFS+, read-write), attach it (`-nobrowse`, no Finder window), give the volume its custom-icon flag
  (`xattr com.apple.FinderInfo`), detach, `hdiutil convert -format UDZO` → `dist/Super Explorer-<version>.dmg` (~2.5 MB). The volume is named
  "Super Explorer <version>". **The window layout** (window size / place, icon size 128, the app left and Applications right, no toolbar or
  sidebar) is a `.DS_Store` that `scripts/dmg-layout.swift` writes by hand — Finder offers no API for it and AppleScript would drive the
  owner's Finder; its allocator is laid out like Finder's own files (block 0 = the root block, the header's 2048, Finder's header bytes, free lists
  that cover the whole address space — checked against the `ds_store` library dmgbuild uses), and `dmg-layout check` re-reads the records AND
  verifies those allocator invariants (the verify script runs it). Nothing but a real Finder can confirm it draws, so it is a
  **hand check** (a file Finder rejects just opens the disk with its default window; `DMG_LAYOUT=0` skips it). `SIGN_ID` also signs the .dmg.
  **Background picture (X11).** `Resources/dmg/background.tiff` (540 × 360 pt, 1x + 2x in one TIFF: `tiffutil -cathidpicheck`) is the window's
  background: Codex drew the art (`Resources/dmg/background-art.png`, prompt `background-prompt.txt`: no words in it, image models garble them)
  and `scripts/dmg-background.swift` puts the caption "Drag Super Explorer to Applications to install it" on it in the system font. `make-dmg.sh`
  copies it to `.background/` on the disk and writes the `.DS_Store` only AFTER the read-write image is mounted: `dmg-layout write … <picture>`
  makes a `pBBk` bookmark (`URL.bookmarkData`) to the picture on THAT volume and sets `icvp`'s `backgroundType` 2 — the bookmark finds the
  picture wherever the disk is mounted later (`verify-dmg.sh` resolves it at its own mount point). Finder threw away an `icvp` without
  `backgroundColorRed/Green/Blue` (its own records always have them): before X11 the icon size 128 never applied (Finder said 48). The window is
  540 × 384 (frame, title bar 32 pt included): the caption stays clear of a path bar, which Finder shows on every window when the user turned it
  on. Hand check, done for X11 in a real Finder: mount the image, `open disk "<name>"` with Finder in the BACKGROUND (an installed Super Explorer
  with the X8 takeover on takes Finder windows while Finder is in front), read `icon size of icon view options of container window` (128) and
  `screencapture -l <window id>`; Finder's AppleScript `background picture` errors for a bookmarked picture even when it draws it.
  **The .dmg file's own icon (X12).** The last step of `make-dmg.sh` gives the .dmg file the app's icon in Finder (`scripts/file-icon.swift set`:
  `NSWorkspace.setIcon` — the icon goes into the file's extended attributes, `com.apple.ResourceFork` + the custom-icon flag in
  `com.apple.FinderInfo`), AFTER signing: the image's data and its signature are untouched (`codesign --verify` and `hdiutil verify` still pass).
  It travels with a Finder copy, AirDrop or a disk; a plain web download drops extended attributes and with them the icon (every app's .dmg is
  so). `verify-dmg.sh` checks the flag and the icon (`file-icon check`). The image is finished in the work folder (converted, signed, icon) and
  MOVED into `dist/` last: Finder draws a file's icon when the file appears and not again for a change of extended attributes alone — an icon
  set on the .dmg in place kept showing the generic one in an open Finder window.
- **A release must be updatable (X19).** The in-app updater finds a release by its tag `v<VERSION>` on `ValonHajredini/super-explorer` and its **one `.dmg`
  asset**, whose app must be signed by **the same Developer ID team** as the running copy (and chain to Apple), have the same bundle identifier and the
  release's version, and pass `spctl`. So a release is **never ad-hoc signed** (an ad-hoc app is refused as "not signed by a developer"), the .dmg is
  uploaded to the release (GitHub then publishes its SHA-256 `digest`, which the updater checks), and the release is published, not a draft or a pre-release.
  Copies older than the first version that has the updater (0.9.4 or later) cannot update themselves: they are updated by hand once.
- **`scripts/verify-dmg.sh [dmg]`** attaches the image read-only at `/private/tmp/se-verify-dmg.XXXXXX` (`SE_VERIFY_PREFIX` renames it),
  checks `hdiutil verify`, the contents (app, `Applications` link, layout), `codesign --verify --deep --strict`, the Info.plist (version = `VERSION`,
  numeric build, category, minimum macOS 26.0, copyright, the folder document type, `SEDistributionBuild`), arm64 and `LC_BUILD_VERSION` sdk ≥ 26,
  then detaches and removes the mount point (also when a check fails). Exit 0 = all passed. It installs and opens nothing.
- **Info.plist identity:** `LSApplicationCategoryType` productivity, `NSHumanReadableCopyright` ("Copyright © 2026 Super Explorer"),
  `LSMinimumSystemVersion` 26.0 (= the SDK target), and `CFBundleDocumentTypes` "Folder" (`public.folder` / `public.directory`, role **Viewer**,
  rank **Alternate** — never the default app): that is what makes the Dock accept a dropped folder and Finder list the app under Open With
  (R1 builds the handling). The privacy prompts listing a folder can raise all have a usage string (Desktop / Documents / Downloads, removable
  and network volumes, File Provider — cloud storage folders); `R2_AboutTests.bundleIdentity` and `verify-dmg.sh` pin them, so a new prompt
  the app starts raising needs its key here too. Add a new key beside these, never instead.
- **About** (App menu ▸ About Super Explorer, no shortcut): the system's `NSApp.orderFrontStandardAboutPanel(options:)` — the app icon, the
  name, "Version 0.1.0 (212)", the credits line "A file explorer for macOS — Finder's calm, Explorer's power." and the copyright line; no custom window.
  The words are Core `AboutInfo` (read from `Bundle.main.infoDictionary`, with fallbacks so an unbundled `swift run` still has a panel);
  `AboutPanel.options(for:)` maps them to the panel's options; the menu item targets `AppDelegate.showAbout(_:)` (declared in
  `Features/About`, like `showSettings`). Test state `features.about` = `name`, `version`, `build`, `versionLine`, `credits`, `copyright`,
  `panelVisible`, `windowNumber` (0 while closed): the panel is a window of its own, so a test reads its accessibility tree with
  `app.overlay(number).elements()` and takes its picture with `app.screenshot(name, overlay: number)` (E2EKit `SuperExplorerApp+OverlayScreenshot.swift`).
- **e2e and tracked screenshots.** An e2e run on a locked / asleep display overwrites the committed `docs/screenshots/*.png` with flat
  in-process pictures (no glass): after one, `git status docs/screenshots` and `git checkout --` everything that is not yours.

### Feels at home: open from outside, unreadable folders, folders that vanish (R1: `Features/OpenFromOutside`, `Features/Access`, `Features/Vanished`, Core `OpenPaths` / `FolderError` / `VanishedFolder` / `AtHomeEnvironment`)

Ported from Hap's E14.5 / Q2.4 (logic and wording, not code). All the rules are pure Core and unit-tested; the features only decide when.

- **Open from outside.** A folder dropped on the Dock icon, `open -a "Super Explorer" <path>`, Finder ▸ Open With ▸ Super Explorer: AppKit calls
  `application(_:open:)`, which is the ONE hook in `AppDelegate` (plus `OpenFromOutside.shared.sessionRestored()` after the saved windows are
  back). `OpenPaths.classify` (Core) turns the URLs into `OpenTarget`s: non-file URLs skipped, `realpath` (the disk's spelling), a folder opens itself,
  a file **or a package** opens its parent with the file selected, missing paths skipped, repeats dropped, at most **30** tabs (`maxOpen`; at most 200
  paths are looked at, `maxProbed`). It runs off the main thread (`classifyOffMain`, deliveries chained so they stay in order). They open as NEW TABS of
  the front window — each tab chained after the one before (`WindowManager.openTab(at:from:select:activate:)`), only the last one `activate: true` — and
  with no window open the first target opens a window and the rest are its tabs. The app is never brought forward (`NSApp.activate` is Launch Services'
  job). **During launch** `OpenQueue` (Core) holds what arrives until `sessionRestored()` (plus one run-loop turn, so the restore's own "put the key
  window back" has happened); the queue keeps the first 30. Test state `features.openFromOutside` = `{ready, pending, batches: [{urls, targets, queued}]}`
  (`batches` is kept under `SE_E2E` only: an app that runs for weeks does not remember every path it was handed).
  e2e seam (only `SE_E2E=1`): command `open-from-outside.e2e-deliver` (also with no window) reads `<SE_USER_DATA>/e2e-open-urls.json` (array of paths) and
  calls `NSApp.delegate.application(_:open:)` exactly like AppKit; `SE_E2E_OPEN_ON_LAUNCH` does so from the feature's `register`, before the first window.
  Never test with `open -a` (Launch Services could reach the owner's running copy): the real Dock drop / Open With is a hand check.
- **An unreadable folder says so (`Features/Access`).** One `paneOverrides` contribution whose `matches` is "this pane's `paneEntries.loadState` is
  `.failed`": the SAME `FolderErrorViewController` replaces list, icons, columns and gallery (their own message labels stay for what they show
  alongside — the column view's in-column note for a middle column). It is a SwiftUI `ContentUnavailableView` (symbol, title, message, hint, and **Open
  Privacy Settings** `.borderedProminent` when macOS is what says no) in an `NSHostingView` with `sizingOptions = []` and the lowest hugging /
  compression priorities — **the pane's strips (launcher bar, groups) sit above it in a stack view, and a content view with an intrinsic size
  stretches them instead**. Its background is the system's content-background material (`NSVisualEffectView`, `.contentBackground`) on the
  controller's root view, not a `controlBackgroundColor` fill: in dark mode the wallpaper tints a list's background and a plain fill (AppKit's
  or SwiftUI's) stays neutral grey — measured in the compositor pictures, the pane changed colour as the list gave way. The words are Core `describeFolderError(path:code:rawMessage:home:volumes:)` (the errno decides): `EPERM` → "Super Explorer can’t open
  “X” because macOS hasn’t given it access." (+ the pane: Files & Folders for Desktop / Documents / Downloads under home and anything under `/Volumes/*`,
  else Full Disk Access), `EACCES` → "You don’t have permission to see the contents of “X”.", `ENOENT` → "“X” no longer exists.", `ENOTDIR` → "“X” is a
  file, not a folder.", anything else → "Super Explorer can’t open “X”." + the system's text small. **The errno is not in the Foundation error's own code**:
  a failing `contentsOfDirectory` is `NSCocoaErrorDomain` 257 with the POSIX error underneath (`FolderErrors.posixCode(of:)` walks the chain;
  missing is Cocoa 260 / OSStatus -43), so `DirectoryListing.failurePosix` carries it next to `failure`. The button runs the command
  `access.open-privacy-settings`, which opens one of two FIXED `x-apple.systempreferences:` URLs (`PrivacyPane`) — never built from a path; under
  `SE_E2E` it records the URL in `features.access.privacyOpened` instead of opening System Settings. Test state `features.access` = `{screens: [{paneID,
  path, kind, symbol, title, message, hint, technical, privacy}], privacyOpened}`; accessibility ids `access.title` / `access.message` / `access.hint` /
  `access.open-privacy-settings`. **A split tab's pane can be far smaller than the empty state** (four panes: about 240 × 110 pt under the strips):
  `FolderErrorContent` is a `ViewThatFits` — the whole state, else the sentence and the button, else that in a scroll view — so the button is never
  cut off. The controller is `FocusableContent` (its background view takes the keyboard when nobody has it, only for the active pane, and is no
  key-view stop): without it Tab into such a pane left the keyboard in the pane just left, and Tab stopped working. **Access given in System Settings changes nothing on disk, so no watcher reports it**: when the app comes
  forward again (`NSApplication.didBecomeActiveNotification`) every empty state on screen that is about access (`protected` / `denied`) lists its
  folder again (`FolderErrorViewController.recheckAccess`, counted in `features.access.rechecks`) and the pane puts its view back by itself. e2e: the
  command `access.e2e-app-activated` says "the app came forward" (an e2e app never does), and `SE_FAKE_EPERM` stops failing once
  `<SE_USER_DATA>/e2e-fake-eperm-lifted` exists. `SE_FAKE_EPERM` makes `DirectoryStore.listFault` fail a folder with the `EPERM` the prompt leaves behind. A test must not
  START inside a failing folder (launch waits for a list view): navigate into it afterwards. **The override REPLACES the pane's view, so a column
  view is torn down and a new one built when the folder reads again**: `ColumnRoots` (`ColumnViewController.swift`) parks the old view's root in its `deinit`
  when the listing was failed, and the next view for that pane (≤ 30 s) takes it up again while the path is inside it — else the columns to the left of
  where the pane lands would be lost. The same goes for anything else a view keeps that is not in the pane model.
- **A folder that vanishes (`Features/Vanished`).** `VanishedHostController` (an `overlays` contribution, one per window, no view of its own but the
  notice) watches every pane's `paneEntries.loadState` through an `ObservationLoop`. A pane whose listing fails with `ENOENT` / `ENOTDIR`
  (`FolderErrors.isGone`) shows the "no longer exists" state and waits the **settle** (600 ms, `SE_VANISHED_SETTLE_MS`). **That settle is what keeps it off
  U1's follow-moves**: a rename / move / trash done in the app moves its panes through the file journal in the same breath, so at the end of the settle the
  pane is no longer on the dead path and nothing happens (a pane already moved is also filtered out before navigating). The one operation of the
  app that takes longer than a breath is a **move to another disk** (copy, delete the originals one by one, THEN the journal): while
  `TransferCenter` holds a `.move` transfer nothing steps away — the settle starts over (`heldForMoves`) until the move and its journal entry
  are done, so a pane inside a folder on its way to another disk is followed there instead of being stepped out of it. Then, off the main thread,
  `VanishedFolder.resolve`: the nearest existing ancestor (`SessionSanitizer.nearestExistingFolder`; a vanished mount point goes home), and a **rename in
  place is found by file identity** (`FileIdentity` = device + inode, captured while the folder was `.loaded`, looked up by `opendir` + `lstat` in the
  surviving ancestor — never `stat`, a link to the folder is not the folder; ≤ 50,000 names). The panes of the window then move by U1's rules,
  never a plain navigation: a rename is `model.followMoves` (path, history and selection point at the new name — Back still leads into it), a
  delete is `model.followTrashed([goneFolder])` (every pane inside the dead tree goes to the folder above it, and the dead places leave the
  histories, so Back never returns into one), a lost disk is `navigate(…, replace: true)` home. A glass-capsule notice says "“X” was moved or deleted" /
  "Followed “X” to “Y”" (5 s, VoiceOver announcement; `glassEffect`; ONE line, a long name loses its middle; centred in the overlay's SAFE AREA — the file area the sidebar and the preview pane leave — not in the window); a delete names the folder that went (`VanishedFolder.goneFolder`: the first one below the
  survivor — a pane deep inside a deleted tree says the tree's name), a rename the folder that got another name. **That may be any folder above the pane's**: the
  identities of all of them are remembered (`VanishedFolder.identities(of:)`, up to the root of the disk but without it — every disk's root has the same inode), so a tab in
  `app/src` stays there when `app` is renamed in a terminal (X28; it was thrown out to the folder above `app`, its history with it), and **everything else that is remembered by path goes
  along** — the folder's view, its order, its "Open here" apps, setups saved in it, the folder new windows open in (`FollowMoves.announce`, above): only the panes did, and a folder that
  was renamed in the app and got its old name back in a terminal had lost all of it. A folder that is back by the end of the settle (an atomic save, `git checkout`, an
  undo) stays: its listing is read afresh, at most once per 10 s per folder (a second time inside those 10 s is looked at again when they are over, never dropped). Not-gone errors (EPERM…) never move the pane. The column view
  never moves a pane away from a vanished folder itself: its `leaveVanishedFolder` (V2) only makes the pane's listing look again. Test state `features.vanished` = `{steps, settling, identified, identityReads, heldForMoves, notices, noticeOnScreen}` (a folder that came back is another folder: its identity is read again, so a later rename of it is still followed).
- e2e: `Tests/E2ETests/R1_AtHomeTests.swift` (every case above, plus pictures `docs/screenshots/R1-*.png`, light and dark). `chmod 000` is the real EACCES
  (restore the mode in a `defer`), `SE_FAKE_EPERM` the EPERM.

### Desktop and Finder folders → Super Explorer (X8: `Features/FinderTakeover`, Core `FinderTakeover.swift`)

macOS lets no app be the default for folders (`LSSetDefaultRoleHandlerForContentType` / `NSWorkspace.setDefaultApplication` answer -50 for `public.folder`)
and the Desktop belongs to Finder, so no setting can make a Desktop double-click open here. What works is a **window takeover**: Finder opens a NEW
window on the folder, the app notices, asks Finder (Apple events) which folder it shows, opens the folder in a NEW WINDOW of its own IN THE PLACE of Finder's window — its frame, right above it — and closes Finder's window underneath (X10; X9: a window of its own; before that a tab).

- **The setting.** Settings ▸ General, below X7's row: "Open folders from the Desktop and Finder in Super Explorer" (`AppPreferences.takesOverFinderFolders`,
  off by default; footnote "Works while Super Explorer is open. Finder’s window shows for a moment, then the folder opens here. Hold ⌥ to keep a folder
  in Finder.") and "Open Super Explorer at login" (`SMAppService.mainApp`; the box reads `status` back on `didBecomeActive` and `onAppear`, so it matches
  System Settings ▸ General ▸ Login Items; `requiresApproval` shows a line + "Open Login Items Settings…"; a refusal shows the system's words). The
  rows are `FinderTakeoverSettings` (a view of its own, one line in `GeneralSettingsView`). Ticking switches `FinderTakeover.setEnabled`
  (an `ObservationLoop` in `FinderTakeoverFeature`); unticking stops the timer, the observer and every list that is in flight at once (`generation`).
- **Permission.** Ticking sends `AEDeterminePermissionToAutomateTarget(Finder, ask: true)` (own queue: it can take ~12 s the first time and must never
  hold up a list). Denied → the box stays ticked, a line says Super Explorer may not control Finder and a button runs `finder-takeover.open-automation-settings`
  (fixed URL `x-apple.systempreferences:com.apple.preference.security?Privacy_Automation`; recorded, not opened, under e2e). The answer is read again
  (never asking) whenever the app comes forward. `NSAppleEventsUsageDescription` names the takeover.
- **Watching costs nothing while you work elsewhere.** The watch begins when `NSWorkspace.didActivateApplicationNotification` says Finder is in front (a
  Desktop double-click activates Finder first; so do `open <folder>`, a Dock folder, ⌘N) and ends `TakeoverWatchRules.graceAfterLosingFront` (3 s) after it
  stops being frontmost. A tick (1/60 s since X9, main run loop; `CGWindowListCopyWindowInfo` costs 0.26 ms) reads ⌥ and Finder's on-screen window numbers from the window
  server — no Apple event; only a number that is new asks Finder, about THAT window only (`bridge.windowTarget(id:)`, `Finder window id N`, `NSAppleScript` on one serial queue; a window with no alias
  target — Recents, AirDrop, Network, or an id that is no Finder window at all — answers an empty path and stays in Finder). The whole list (`repeat with w in every Finder window` + `id of w` fails with -1700,
  iterate `Finder window i`) is asked for once per watch, as the baseline. **CPU (debug build, whole-process `ps` cputime over 20 s; the test copy itself idles at ~36 % of a core, so read the differences):**
  no difference from "off" while another app is in front (no timer runs); while Finder is frontmost and the watch ticks: +0.8 % of a core at 10 Hz (X8), +1.8 % at 60 Hz (X9).
- **How long Finder's window shows (X9) — where the time goes.** Measured with Finder in the background (a recorder polling the window server every 2 ms; windows made on the second display):
  Finder fades a closed window out for ~0.27 s AFTER the close event returns (alpha 1 → 0.5 at ~55 + 40 ms, < 0.1 at ~140 ms, < 0.03 at ~170 ms, gone from the window list at ~320 ms), whatever we do — that part is Finder's own
  animation and nothing here shortens it (moving the window off-screen first is slower, the move is animated too: visually gone at ~250 ms against ~220 ms; `set visible … to false` is refused; collapsing is a 0.5 s genie;
  Finder's `DisableAllAnimations` would very likely remove the fade, but it is the user's own Finder preference and the app does not touch it). The close itself never waits for the
  activation (own queue); since X10 it waits for OUR window (see "in Finder's place" below), so Finder's window now shows until ours covers it — and that is not a flash any more. What WAS ours, per step, before → after: detection by the tick 0–100 ms (avg 50) → 0–17 ms (avg 8); asking Finder 165 ms (whole list) → 14–30 ms (one window; an Apple event to Finder costs about
  one frame, 16.6 ms, so an `exists` check first doubled it and was dropped, a combined read-and-close event was SLOWER at 70–100 ms than the two events at ~20 + ~33); the close event 33–50 ms, now sent before the open.
  Total from the window showing to gone from the window list ~0.51 s → ~0.32 s (5 runs each: 488–525 ms → 308–332 ms); alpha < 0.5 after ~285 ms → ~95 ms, alpha < 0.1 after ~330 ms → ~145 ms.
  The owner's recorder on the real Desktop showed 0.74–0.81 s before (slower first Apple events, a busier Mac).
- **What is "new" (the safety rule).** Finder's window `id` IS the window server's window number (checked: 24050 = 24050), and window numbers only grow
  system-wide. At the start of a watch `TakeoverPlanner.begin(watermark:)` is given the highest number of the whole system (`CGWindowListCopyWindowInfo(.optionAll)`,
  one look, ~6 ms); **a window is taken only if its id is above it**. A window that was open before — behind others, minimised, on another Space (the
  window list does not show those, which is why an on-screen baseline would not do), brought into view later — is never touched; a list that fails takes
  nothing (retry in 1 s). (First attempt: an Apple-event baseline list at the start. It RACED: with `open <folder>` from a shell Finder activates, and its window
  shows ~0.2 s later; the list came back 0.5 s after the activation and already held the new window.) The numbers measured: activation notification → window on
  screen 0.19–0.24 s, number = the highest at activation + 1 (once + 2).
  **Three more rules, all failing safe (review):** (1) the highest number of the *visible* world can be LOWER than a minimised / other-Space Finder window (the newest window of all, hidden
  since), so a listed window is taken only if the window server shows a window with that very number on screen right now (`decide(_:onScreen:)`; if Finder's `id` and the
  window number ever disagreed, nothing would match and nothing would be taken); (2) the first list of every watch is the baseline (`applyBaseline`): what it lists above the
  watermark and that has not been on screen since the watch began was hidden, so it is known and never taken, whenever it shows later; nothing is decided before the baseline is in
  (`requestList` waits for `ensureBaseline`; a failed baseline is asked for again; since X9 each new number is then asked about alone — the same `decide` rules, one window at a time); (3) a Finder launched less than `TakeoverWatchRules.finderSettle` (10 s) ago takes nothing — it restores its old
  windows with new numbers (`killall Finder`, a crash, login). **Every failure takes nothing — "everything is new" must never be reachable:** the watermark must come from a usable window-server list
  (`TakeoverPlanner.validWatermark`: present, positive, not below a Finder window that is on screen); otherwise no watch starts. Finder's list is read strictly (`FinderWindowList.parse`: one bad line = no
  answer, never a shorter list) and a failed list decides nothing and is asked for again (baseline included). Finder's launch date unknown = nothing taken. A **floor** (monotone) holds the highest Finder number
  known to be old — every Finder number seen on screen in any watch, and the highest id of one idle list Finder gives when the setting is switched on while Finder is behind and each time a watch ends;
  a watch's watermark is never below it, so a Finder window minimised after being seen (newer than everything else in the system) stays old. Remaining theoretical gap, accepted: a window that was
  minimised, is the newest window of the whole system, was never seen by a watch nor listed in an idle list, and is un-minimised within ~0.3 s of Finder coming to the front (a Dock click) — it would
  be taken. e2e `failuresTakeNothing`, `floorFromAnIdleList`, `hiddenWindowIsNeverTaken`, `relaunchedFinderIsLeftAlone`. Checked live and read-only against the real Finder: its `id`s and the window server's layer-0 Finder numbers are the same
  numbers (3 of 3 windows, one of them off screen). Window numbers are 32-bit and only grow until the window server restarts (which ends this app too: no wrap to handle); one list covers
  every display and Space.
- **A taken folder opens in a window of its own (X9).** `OpenTarget.inNewWindow` (Core, false by default) is set only by the takeover; `OpenFromOutside.open` then calls its `openWindow(for:from:)`:
  Finder's own rule — if a Super Explorer window whose SELECTED tab shows exactly that folder (`ExpectedFinderPaths.key`: realpath, NFC, lower-case) exists, that window comes to the front
  (`WindowManager.show`) and no duplicate opens; otherwise `WindowManager.openWindow(at:from:)` (cascaded from the front window, key and in front; with no window open, centred). The focus hand-over
  is unchanged. e2e `takenFolderOpensInAWindow`; the batch record carries `newWindow` (and, X10, `replacing`: Finder's window number).
- **…in Finder's window's place (X10).** Before, Finder's window (920 × 436 by default here) faded ~0.15 s after showing and ours opened ~0.2 s later at 1,400 × 700, cascaded somewhere else, zooming in
  from 98 % with a spring past 100 %: the owner saw "it opens a small window, then it grows". Now the new window takes the place of Finder's: `OpenTarget.replacing` (Core `ReplacedWindow`:
  Finder's window number + its frame) travels through `OpenFromOutside` (and its launch queue) to `WindowManager.openWindow(…, replacing:)`, which gives the window that frame
  (`WindowPlacement.replacing`: as it is; a window under 640 × 400 grows down and right from its top-left corner; then `place` keeps it on a screen), turns its open animation off
  (`animationBehavior = .none`, back to `.default` 0.5 s later) and, while Super Explorer is in the background, orders it right above Finder's window (`order(.above, relativeTo:)` works across apps; a
  background app's `makeKeyAndOrderFront` lands BEHIND the front app's windows — measured: index 4 under the front app's 2 — so it would wait under Finder's until the activation). Finder's window is
  closed only then (`receive(…, onOpened:)`, run after the window is open — for a delivery held in the launch queue, after the flush): its close and fade happen underneath ours, no gap.
  **The frame is Finder's own word for it**: the target script reads `bounds of Finder window id N` in the same event (`FinderWindowAnswer.bounds`, window-server coordinates — origin top-left of the primary
  display, y down — turned into AppKit's by `WindowPlacement.appKitFrame(fromWindowServer:primaryHeight:)`). The window server's rectangle (`FinderBridge.windowFrame(id:)`) is only the fallback: Finder's
  window opens with the same system zoom, and the takeover looks at it ~40 ms in — measured 914 × 434 for a window that settles at 920 × 436, which left Finder's edges 3 pt outside ours. No frame at
  all (neither answers): cascaded as in X9. A window that already shows the folder still just comes forward. Live (debug build, real Finder in the background, a test copy taking only a throwaway
  folder): ours at exactly Finder's frame, z 1 over Finder's z 2, Finder's fade wholly underneath; Finder's window showed 0.31 s before ours covered it (0.25 s of it building the window in a debug build).
  e2e `Tests/E2ETests/X10_WindowInFindersPlaceTests.swift` (frame, a small window growing, no frame = cascaded, Finder closed only after ours is open) + `X8 …unopenableFolderStaysInFinder`; rules
  `Tests/CoreTests/X10_WindowInPlaceTests.swift`; picture `docs/screenshots/X10-window-in-finders-place.png`. **Hand check that needs no prompt:** launch the test copy's executable straight from the shell
  (`nohup "<copy>/Contents/MacOS/SuperExplorer" &`, not `open`): it is then the terminal's responsibility and borrows the terminal's Automation permission for Finder — no question for a new bundle id.
- **The taken window keeps the focus (X10b, `Features/Windows/TakeoverFocus.swift`).** The activation is asked for at once and usually goes through
  BEFORE our window exists (installed build: in front 30 ms after Finder's window showed, our window 270 ms later). macOS then switches a display to
  the Space of the window that was key ("switch to a Space with open windows for the application"), and when that slide ends AppKit makes that
  OLD window key again — measured 180 ms after the taken window had become key, with the taken window on the other display left inactive. For 2 s
  after a takeover (`TakeoverFocus.keep`, from `WindowManager.takePlace` and for a window that already showed the folder) the taken window gets the
  focus back whenever it resigns key while the event at hand is no click and no key press, or when the app becomes active / the Space changes
  while it is not key. A window the user clicks (mouse-down, or the mouse-up of a menu pick) or picks with the keyboard — an event handled within the last 0.5 s
  (when it was HANDLED counts, not when it was made: on a busy main thread a click is older than that before anybody sees it, and its window was taken away from the user,
  X28; Core `FocusGuardRules.isUsersDoing`), `NSApp.currentEvent` is stale when a Space switch posts the notification — is never taken back; a closed or minimised one is left alone, and so is a
  focus that went to a sheet, an alert or modal loop, Settings or a Quick Look panel (only a key window that is another browser window is taken back
  from). `keep` returns at once under e2e (review): a hand check (two displays, the old window on another Space of the other display).
  Review (X9): a minimised window that already shows the folder is deminiaturised. **A folder that cannot be opened here leaves Finder's window as it is** (X10; X9 closed first and handed the folder back to
  Finder with `opener.open`): when `OpenFromOutside.receive(…, onNothingToOpen:)` finds nothing to open (gone, unreadable for us) Finder's window is never closed (`leftInFinder` in the test state; e2e
  `unopenableFolderStaysInFinder`). The one-window script returns `ok<TAB>l,t,r,b<TAB>path` (X10: the window's `bounds`, see below; the older `ok<TAB>path` still parses)
  for "no folder" (-1700 / -1728 / -1708 / -1719 / -10006: Recents, AirDrop, an id that is no Finder window, a window that has gone) but `error<TAB>number` for anything else (Finder busy or gone, Automation withdrawn),
  which is no answer: nothing is taken and it is asked again in a second. The tick's timer tolerance is 2 ms (a tolerance as big as the tick lets the system coalesce ticks).
- **What stays in Finder** (Core `TakeoverVerdict.leave`): no folder path; the Trash (`.Trash` / `.Trashes`); **⌥ held** — `OptionHistory` notes `NSEvent.modifierFlags`
  at every tick (readable by any app, no permission) and counts ⌥ as held when it was down within the last 1.2 s, because the window shows 0.25 s or more after the
  click; windows Super Explorer itself asked for — `OpenService.reveal` / `open(folder)` call `FinderTakeover.expectFinderWindows` (the folder above a revealed item, the folder
  itself for an open), kept `ExpectedFinderPaths.timeout` (10 s) and used up by the window that matches. Two windows on one folder within 1.5 s open one tab
  (`shouldOpen`). **Show in Finder from the app's own menu** (`OpenService.reveal`, the preview pane's More… ▸ Show in Finder) must reach FINDER whoever the Mac's file viewer is: with X7's
  setting on, `NSWorkspace.activateFileViewerSelecting` would come straight back here. `FinderReveal.route(for:)` reads `NSFileViewer` afresh: Finder holds it → the system call; anybody else (us, ForkLift) → an Apple
  event to Finder (`reveal` + `activate`, paths as handler parameters, own serial queue), and when Finder refuses it the folder above the item opens with Finder as the app (`open(_:withApplicationAt:)`, no
  selection). Every such window is on the 10 s expectation list. Recorded under e2e as `features.preview.revealRoutes` (`system` / `finder`). The put-back fallback (`FinderMover`) opens no window.
- **Focus — the heart of it.** The folder opens through the same door as a Dock drop (`OpenFromOutside.shared.receive(_, inNewWindow: true)`; a Dock drop, `open -a` and Open With stay new TABS of the front window, R1), but an app in
  the background is not brought forward by that: macOS's cooperative activation refuses it. Measured on macOS 27.2 with Finder truly in front (`frontwatch`: `NSWorkspace.frontmostApplication`
  every 25 ms in a process that pumps its run loop — without that the value is stale and every result looks like "nothing changed"):
  `NSApp.activate()` 0 of 4 · `NSRunningApplication.current.activate(options: [.activateAllWindows])` 0 of 4 · **`NSRunningApplication.current.activate(from: Finder, options: [])` 9 of 9 and 6 of 6 in
  the final build, Super Explorer in front 0.63–0.74 s after the open, right behind the takeover** · an Apple event `tell application id "<ours>" to activate` 4 of 4 (works, needs a round trip, not used).
  (The first prototype's failure was most likely the owner's own running Super Explorer with the same bundle id, which received the Apple event / the `NSWorkspace.open`.) `FocusHandOver` activates
  only while Finder is still the frontmost app, so a user who has moved on is not pulled back. **Order:** the folder opens and Super Explorer is activated AT ONCE, Finder's window is closed alongside
  (an Apple event to Finder takes 40–250 ms and activation is granted only for a moment after the click; the first Apple event of a session costs ~190 ms, so the watch starts with a throwaway list). Since X10 the folder opens first and Finder's window is closed once ours is open (X9 SENT the close first, in the same main-thread turn).
  The first seconds after the app's launch are slow (session restore holds the main thread), which no takeover can help.
- **Seam (`SE_E2E=1`).** The bridge to Finder is `FinderBridge` (`access`, `listWindows`, `windowTarget`, `close`, `onScreenWindowNumbers`, `windowFrame`, `highestWindowNumber`, `isFinderFrontmost`, `isOptionDown`);
  under e2e it is a `FakeFinderBridge` (the real Finder is never touched, `NSApp.activate` is never called) and the login item is a `FakeLoginItem` (never registered). The command
  `finder-takeover.e2e` reads `<SE_USER_DATA>/e2e-finder.json` — an array of `{"op":"open","id":101,"path":"/folder","frame":{"x":…,"y":…,"width":…,"height":…}}` (a Finder window appears; no path = Recents; `frame` in AppKit coordinates is where it is — Finder's `bounds` answer and the window server's rectangle, X10; none = neither knows), `existing` (same, a window
  that is already there), `front` (Finder comes to / leaves the front, `value`), `option`, `access` (`allowed|denied|undetermined|notRunning`), `recheck`, `clear`, `delay` (`ms`), `login`
  (what the system says: `on|off|needsApproval|unavailable`), `login-next` (what the next switch-on gives), `login-fails`, `hidden` (Finder lists it, the window server does not: minimised) / `show`, `relaunch` (`ago` seconds), `window-server` / `list` (`value: "fails"`). Test state `features.finderTakeover` = `{enabled, watching, access, taken, left: [{id,
  reason}], ticks, watches, activations, leftInFinder, expected, automationOpened, loginItem, loginFailure, loginSettingsOpened, fake: {windows, closed, listCalls, targetCalls, accessAsks}}`.
  `SE_FINDER_TAKEOVER_TRACE=1` writes what the watch sees and decides (with timings of each Apple event) to stderr: the tool for a hand check of the real Finder.
- **Hand checks** (a test cannot): the real Desktop double-click, the system's Automation question, ⌥ on a real keyboard, Super Explorer really in front. Run a test copy with another bundle id
  (a `cp -R` of `dist/Super Explorer.app` with `CFBundleIdentifier` changed and re-signed), **never** the same id as an installed copy that is running, and a throwaway folder: close only
  windows whose target is inside it. e2e: `Tests/E2ETests/X8_DesktopTakeoverTests.swift`; rules: `Tests/CoreTests/X8_FinderTakeoverTests.swift`; picture `docs/screenshots/X8-desktop-takeover.png`.

### A folder on the Desktop opens without Finder's window (X20: `Features/FinderTakeover/DesktopClickTap.swift`, `FinderTakeover+DesktopClicks.swift`, Core `DesktopClick.swift`)

The takeover above can only act once Finder HAS opened a window (measured on the owner's Mac: Finder's window alone for ~0.5 s). With the
**Accessibility** permission the app sees the double-click first, so Finder never opens one. It runs exactly while the takeover's box is ticked
AND `AXIsProcessTrusted()`; without the permission nothing changes (X8–X10). Everything it is not sure about goes to Finder, and the takeover
handles the window that opens.

- **How.** An event tap on left mouse-down / -up (`CGEvent.tapCreate`, session, `.defaultTap`). The FIRST click passes and is looked up
  off the tap (`lookUpQueue`): the window server says whether an ordinary window lies under the pointer (then nothing is asked of anybody — a
  browser switches its whole accessibility tree on when it is queried), else `AXUIElementCopyElementAtPosition` **on Finder's own application
  element** (`AXUIElementCreateApplication(finder pid)`) → an element of Finder with an
  `AXURL` whose `AXWindow` is the Desktop's scroll area (a real Finder window is an `AXWindow`), not one of several selected, a plain folder
  (`DesktopClickPlanner.opensHere`: no package, no file, no link, not the Trash, no installer disk). Look-up: 1–15 ms warm, ~50 ms the first time.
  The SECOND click (count 2, within `slop` 6 pt, no ⌘ ⌥ ⇧ ⌃, answer in) is the take: `DesktopClickPlanner` (Core, pure) → `FinderTakeover.openFromDesktop`.
- **Never ask the system-wide accessibility element off the main thread (the 0.9.15 crash).** `AXUIElementCopyElementAtPosition(systemWide, …)`
  is answered IN THIS PROCESS, on the asking thread, when the point is in a window of ours: AppKit hit-tests our views there and the first
  main-actor `hitTest` override (`TabItemView`) traps (`EXC_BREAKPOINT`, queue `app.superexplorer.desktop-click`, `_checkExpectedExecutor`). The
  layer-0 window list does not rule it out: while a window WITH TABS minimizes, the list has no on-screen window of ours where it was (the
  other tabs' windows are off screen) and the hit test still lands in our process — measured with a probe, 83 of 3,460 look-ups in one minimize,
  none for a window without tabs. So Finder is asked alone, and because Finder cannot know what lies on top of its Desktop, the main thread
  then asks the window server (`finderIsOnTop`: `NSWindow.windowNumber(at:belowWindowWithWindowNumber:)` → its owner must be Finder; it skips
  click-through overlays and sees floating panels the layer-0 list misses; 0.2 ms, no app is asked). A busy main thread = no answer = Finder's click. (Measured on the owner's three displays: a bare Desktop point answers Finder's window at layer −2147483603, a point in a window of ours answers ours; the AppKit → window-server y flip uses the primary screen's height, so secondary displays at negative coordinates convert the same way.) The planner's look-up token never goes back on a restart (`DesktopClickPlanner.reset()`): a late answer from before a stop / start cannot match a click after it.
- **The tap is in the path of every click on the Mac: it never waits.** A thread of its own (a busy main thread holds no click up), the
  callback only takes a lock; no answer yet = Finder's click. `tapDisabledByTimeout` re-enables it only while still trusted. The distributed
  notification `com.apple.accessibility.api` (the Accessibility list changed; read again 0.5 s later, the answer lags) and `didBecomeActive` call
  `syncDesktopClicks()`, which starts / stops the tap. Never asks by itself: only the Settings button does (`AXIsProcessTrustedWithOptions`).
- **What Finder gets instead of the second click — all measured on macOS 27.2, do not "simplify":**
  first click ON THE ICON → nothing (down and up are kept); first click ON THE NAME → one plain click (count 1) on the middle of the icon.
  Why: with no second click Finder takes a click on the name of a selected item for a slow click and **starts renaming the folder**; a click on
  the icon ends that. Finder's `AXFrame` of a Desktop item IS its icon (64 × 64 for a 64-pt icon, whatever part was hit), so
  `DesktopFolderHit.make` tells icon from name and knows where to click. What failed: **a click with ⌘** (stops the rename, but an event carrying
  a modifier nobody holds leaves the WHOLE SESSION believing ⌘ is down — `CGEventSource.flagsState` 0x100000, key 55 "down" — until the key is
  really pressed; the same from a `.privateState` source; it happened on the owner's Mac during development: **never put a modifier flag on an
  event**), a count-1 click on the icon after a first click on the icon and a count-3 click (Finder tells a double-click by time and place
  itself and opens the folder), deselecting through accessibility (`AXSelectedChildren = []` succeeds, the rename starts anyway).
- **In front.** `NSRunningApplication.current.activate(from: Finder)` as in X8, but only once Finder IS in front (a quick double-click from
  another app is over before the first click has activated Finder) and the mouse button is up (asked while Finder still handles the click on
  the icon, Finder kept the front: 2 of 2); asked again, up to 4 times in 1.2 s, while Finder stays in front; dropped once the user is elsewhere.
- **Where.** No Finder window to copy a frame from: `WindowPlacement.forDesktopClick` — beside our front window if that is on the clicked
  display, else its size centred on the clicked display. It travels as `ReplacedWindow(number: 0, frame:)`; `WindowManager.takePlace` then
  `orderFrontRegardless()` instead of ordering above a window number. A window that already shows the folder comes forward (X9's rule).
  A folder we cannot open goes back to Finder (`NSWorkspace.open` with Finder as the app, on the 10 s expectation list so it is not taken).
- **Settings.** `FinderTakeoverSettings`: the footnote says "Folders on the Desktop open here directly; for others Finder's window shows for a
  moment first" when allowed; else a line and the button **Open Desktop Folders Directly…** (`settings.finder-takeover.direct`).
  **A stale entry:** the owner's list showed Super Explorer switched ON from an older build while `AXIsProcessTrusted()` was false; `tccutil reset
  Accessibility app.superexplorer.SuperExplorer` and the button's question fixed it. A release build signed with the same Developer ID kept
  the permission across a replace of the app.
- **Seam (`SE_E2E=1`).** `DesktopClickSource`: `FakeDesktopClicks` (no tap, no permission). `finder-takeover.e2e` ops `accessibility`
  (`allowed|denied`) and `desktop-click` (`path`, `option`). Test state `features.finderTakeover`: `seesDesktopClicks`, `catchesDesktopClicks`,
  `desktopOpened`, `desktopClicks {asks, running, passed}`. e2e `Tests/E2ETests/X20_DesktopDoubleClickTests.swift`, rules
  `Tests/CoreTests/X20_DesktopClickTests.swift`, picture `docs/screenshots/X20-settings-direct.png`.
- **Hand check (a test cannot: the real click, Finder, the permission).** A Developer-ID-signed build drops every `SE_*` variable (H), so
  `SE_FINDER_TAKEOVER_TRACE` is dead there, and an ad-hoc build is not the app macOS trusts: for a trace, a TEMPORARY `tracing = true`, `make app`,
  sign with the Developer ID, `open -n --stderr <file>`; never commit it. Clicks came from a helper app with its own Accessibility entry posting
  `CGEvent`s at throwaway Desktop folders, a 3 ms window-list recorder, Finder's focused element (`AXTextField` = renaming) and
  `CGEventSource.flagsState` after every run. Final build, 5 of 5 (icon and name, Finder or another app in front, 80–250 ms between the
  clicks): no Finder window, Super Explorer in front, no rename, flags clean; the release build 3 of 3. NOT checked by hand: switching the
  permission off while OUR tap runs. (A helper's pass-through tap was still listed as enabled 1.5 s after `tccutil reset` took its permission
  away — macOS does not remove a tap by itself at once, so `syncDesktopClicks` stopping ours matters.)

### Get Info (I1: `Features/GetInfo`, Core `GetInfo*.swift`)

**⌘I** (File ▸ Get Info, command `file.get-info`) opens one Get Info window per selected item — nothing selected = the folder the pane shows —
**⌃⌘I** (`file.get-summary-info`, a menu line only while two or more items are selected, always a key) one summary window for the selection, **⌥⌘I**
(`file.show-inspector`, the line reads Show / Hide Inspector) Finder's Inspector: one floating panel that follows the selection of the browser window in front.
Right-click ▸ Get Info is **C1's** (`forCommand("file.get-info")`): it appears by itself once C1 is on main — never add a context-menu line with C1's id.

- **A Get Info window is its own window** (`GetInfoWindowController`, an `NSWindow` titled "<name> Info", 320 pt wide, never the main window, `tabbingMode = .disallowed`,
  not restorable, content = an `NSHostingView` — NOT a hosting controller, which puts a frame the code set back). `GetInfoCoordinator.shared` keeps one per item (⌘I again on an
  item that has one brings it forward), cascades several (`cascadeTopLeft`), and **asks above 10 items** (`askAbove`; `FileOpAlerts` sheet: "Do you want to open N info
  windows?" — Open N Windows / Show Summary / Cancel). The window is as tall as its sections (`fit`, a turn after the content's height changed, capped by the screen) until the
  person drags its edge. **⌘W** closes the Get Info window, not the tab behind it: `GetInfoWindow.performKeyEquivalent` (a key window is offered ⌘-keys before the menu bar) and
  `tab.close` (`TabsFeature`: the window that `isKeyWindow` and that is — or whose controller is — a `CloseableAuxiliaryWindow` is closed first, `Tabs.isCloseableAuxiliary`; **a new
  auxiliary window that should close with ⌘W adopts that marker protocol**). The Inspector's panel (`GetInfoInspectorPanel`) and the Settings window do. (The standard About panel cannot adopt it: ⌘W there still reaches `tab.close`.)
- **One model, three hosts** (`GetInfoModel`, `@Observable`): a window, the Inspector (it just `setTargets`) and the tests read the same state. One item = `facts` (Core
  `GetInfoReader.read`: lstat + resource values, **everything blocking runs `@concurrent`**, answers are dropped when their `generation` was overtaken), the sections' data
  (More Info = `GetInfoMetadataReader`: ImageIO for pictures, AVFoundation for movies / sound, PDFKit for PDFs, then Spotlight (`MDItem`) for what is missing and for **Last opened**;
  Preview = `ThumbnailService` 256 pt; Open with = `NSWorkspace.urlsForApplications(toOpen:)`, the default first), the folder's size state and the edit state. Several items = a `Summary`
  (kinds "PNG image × 8, Folder × 3", common parent else "Several locations", the sum of the files plus one walk per folder). The wording is Core (`GetInfoFormat`,
  `GetInfoMoreInfo`, `GetInfoSection` — unit-tested); `GetInfoModel+Rows` builds the label / value lines the view draws AND the driver reports.
- **Folder size** (`FolderSize.measure`, Core): an `fts` walk — physical (links are not followed), same volume, **hard links counted once** (dev + inode), logical bytes of regular files,
  "on disk" = `st_blocks * 512` including folders, a folder it cannot open counted and said so ("some folders couldn’t be read"), cancellable (checked every 64 entries), progress every
  150 ms. It shows **"Calculating…" + "N items so far"**, then **"1.2 GB on disk (3,412 items)"** with the exact bytes under it. **It is the app's ONE folder walker** (ST1's
  `SelectionSize` walks nothing — it asks a `FolderSizeSource`): FS1 measures with `FolderSize.measure` / `FolderTotals` behind its `FolderSizeSource`, never with a second walker. The
  window walks again when something below the folder changes (`SearchTreeWatcher`, S1's recursive FSEvents stream, owned by the window and stopped with it) — **never by cancelling a
  count that is running** (a folder that changes all the time would never be counted to the end): once it is over, at the earliest 400 ms after the change and at least as long after the last
  count as that count took. **Closing the window cancels the walk** (`Task` cancellation; `walkStats.cancelled` in the test state), and so does a rename / move of the item mid-count — which
  starts it again at the new path. **A drive being ejected** (`NSWorkspace.willUnmountNotification`) stops a count that walks it at once (its open folders would make the eject fail "in use";
  it resumes 5 s later if the drive stays), and once it is gone (`didUnmountNotification`) the item is read again, found gone, and the window closes (the Inspector goes back to the selection). The
  eject tests mount real disk images through E2EKit's `DriveFixture` (see "Writing an e2e test"): a drive a killed test process left mounted is detached by the next run instead of failing it.
- **Live**: the parent folder is watched (`directories.watcher`), `FileJournal.didRecord` is folded in (`GetInfoFollow.apply`: a rename or move of the item or an ancestor re-targets the
  window — the SAME window, new title; the trash closes it), and an item changed behind the app's back is found again by a **file-ID bookmark** (`GetInfoLocator`: resolved path first
  would answer a stranger that took the name, so the file ID is compared; a path in a `.Trash` / `.Trashes` or nothing = gone → the window closes).
  **A window never follows its item onto another volume (FLK):** the model keeps the `GetInfoVolume` (`st_dev` + the volume's UUID) the item was on when it was first read, `GetInfoLocator.locate(_:bookmark:volume:)`
  answers `.gone` for anything found on another one, and a reload that finds something at the path on another volume treats the item as missing. It has to: with its volume ejected, a bookmark resolves to the
  same place on a volume that **looks like it** (measured on macOS 27 with two disk images made the same way — same volume name, same file IDs, different UUIDs: the bookmark of `A/report.txt` answers
  `B/report.txt`, flagged stale), so the windows of an ejected drive stayed open, re-targeted at the twin. An item is never on two volumes (a move across disks is a copy), so only this app's own move
  (`journalDidRecord` → `.movedTo`) takes the window to another volume — it forgets bookmark and volume and reads both anew. Favorites' and Groups' bookmarks do not check the volume yet.
- **Edits**: *Name* goes through the app's `fileOperations.rename` + `journal.record(.rename)` (journaled, undoable once U1 is in, every pane follows) with Finder's rules replicated from F1
  (`FileNaming.problem` — empty puts the old name back, `hidingName` "Use Dot", `extensionChange` "Keep .txt" default, taken name — through `FileOpAlerts`); *Hide extension* is the file's own
  `hasHiddenExtension`; *Comments* are Finder's own comment, the `com.apple.metadata:kMDItemFinderComment` extended attribute (a binary plist holding one string; empty removes it), saved when
  the field loses focus; *Open with* writes `com.apple.LaunchServices.OpenWith` for that file alone (choosing the default removes it), **Change All…** asks, then
  `NSWorkspace.setDefaultApplication(at:toOpen:)` (under e2e it is only written to `changeAllRequests` — a test must never change what the developer's documents open with); *Locked* is
  `isUserImmutable`; *Sharing & Permissions* lists owner / group / everyone with Read & Write · Read only · Write only (folders: Drop Box) · No Access, and is editable only on the user's own, unlocked
  items (`GetInfoPermissions.canChange`; the lock shows which; **no privileged changes**, no ACLs — Finder's "custom" is not modelled). Edits that fail say why in plain words
  (`GetInfoWriteFailure.sentence`) under the section the edit belongs to (`editErrorSection`). Comment, lock and permission writes are not journaled (they are not file moves). A rename
  is asked about and done once per Return: the field losing focus to the question's sheet does not start a second one (`isResolvingName`).
- **Tags**: without T1, Get Info shows the tag names the file carries (`URLResourceValues.tagNames`) as a read-only "Tags" line. **T1 sets**
  `GetInfoSeams.shared.tagsRow` (`Features/Tags/TagsInfoRow`): the tags with their colour chips, live through `TagStore.generation`, read only
  (`get-info.row.tags`, VoiceOver "Tags: Urgent, Clients"). Editing them in Get Info (Finder's token field) is not built: File ▸ Tags… and right-click ▸ Tags ▸ do it.
- **Sections** are stock `DisclosureGroup`s (found in the accessibility tree by their label = the title; the group has no identifier, SwiftUI would stamp it on every row inside); General,
  More Info, Name & Extension, Preview and Sharing & Permissions start open, Comments and Open with closed; what the person opened or closed is remembered in settings namespace `get-info`
  (`GetInfoSectionState`: only the sections changed from their default are stored). More Info and Preview only exist when the file has something to put there. Pop-ups are SwiftUI `Picker(.menu)`
  (native menus cannot be clicked by the driver; see the e2e commands below).
- **Test state** `features["get-info"]`: `windows` (each: `targets`, `title`, `windowNumber`, `frame`, `key`, `rows` {id → value: kind, size, where, created, modified, last-opened, dimensions, duration,
  pages…}, `secondary` {size → "4 KB on disk"}, `headerLine1/2`, `sizeState` none|calculating|done, `itemsSoFar`, `sections`, `open`, `nameDraft`, `comment`, `commentsSaved`, `apps`, `currentApp`, `chosenApp`,
  `changeAllRequests`, `permissions`, `mode`, `locked`, `hideExtension`, `canChangePermissions`, `summary`, `contentHeight`, `reloads`, `walks`), `count`, `questionsAsked`, `inspector` (the same
  keys + `shown`), `walkStats` {started, finished, cancelled, held}, `sectionState`. Identifiers: `get-info.header.{name,line1,line2}`, `get-info.row.<id>` (+ `.secondary`), `get-info.name-field`,
  `get-info.hide-extension`, `get-info.locked`, `get-info.comment`, `get-info.open-with`, `get-info.change-all`, `get-info.privilege.<owner|group|everyone>`, `get-info.lock`, `get-info.preview`,
  `get-info.error`. e2e commands (`SE_E2E=1`): `get-info.test.hold-walks` / `release-walks` (a walk waits before it starts: look at "Calculating…", close the window mid-walk),
  `get-info.test.set.<class>.<readWrite|readOnly|writeOnly|none>` (the permission pop-ups), `get-info.test.open-with.other` / `.default`, `get-info.test.change-all`; they act on the newest window.
  E2EKit: `app.overlay(number).screenshot(name)` = R2's `app.screenshot(name, overlay: number)` (the compositor picture of ONE window; `SuperExplorerApp+OverlayScreenshot.swift`).
- **Gotchas:** `NSApp.keyWindow` is nil in an e2e app (it is never active) — use `window.isKeyWindow`; a hosting CONTROLLER as `contentViewController` resets a frame the code set (the window never grew);
  `fit` must not run inside SwiftUI's layout pass (the window and the content chased each other and the main thread stuck) — it is deferred and debounced; a fixture path is long, so the Where line wraps
  in a screenshot while `~/Documents` does not; `kMDItemTitle` is the file's own name for plain text, so a "Title" equal to the name is not shown.
- **Not built:** Finder's own copy of a comment in the folder's `.DS_Store` (only the attribute is written — whether Finder's window shows a comment written here is a
  check by hand), ACLs / Finder's "custom access", the privileged "click the lock" unlock (only the user's own items are editable), editing several items together (the summary window only reads), the Inspector's "follow the pointer" mode.

### The preview pane (P1)

⇧⌘P (View ▸ Show Preview / Hide Preview, and the toolbar button over the pane) shows a native **inspector** at the right edge of the
window — `Features/Preview/PreviewPaneViewController`, added through the `inspectors` point as an
`NSSplitViewItem(inspectorWithViewController:)`, so it gets the system's glass and full-height look. One pane per window (so per window tab).
It follows the **active pane's selection**: one item → the best `previewRenderers` match, else the pane's own **info card**; several → "3 items" +
stacked icons + the files' total size; nothing → the pane's own folder (like Hap). The info card is the large `NSWorkspace` icon, the name, "Kind · size"
(folders: "Folder · N items", live while the card is up), the rows (`previewInfoRows`: Created, Modified, Where — a link that shows the folder in the
active pane with the item selected — a "Size  --" row for a folder, the seam for FS1 — and Tags as coloured dots + names when the item has Finder
tags) and the buttons (`previewActions`): the bar reads **Open · Open With · More…** (More… = Add to Drop Stack — DS1's line, `dropstack.preview.add` — · Copy Path ·
Show in Finder: three buttons is what a 300-point pane holds), and the icon at the right of the title is **Open Full Size** (in the title's row, so it never covers a renderer's page, picture or scroll bar).

- **The keyboard is never left with nobody.** When what has the keyboard in the pane goes away (a PDF being read or its find field; the
  pane hidden by ⇧⌘P, the column view or a narrow window; another file shown), the active pane's view gets it (`handBackKeyboard`).
  Ask before collapsing the item: AppKit takes the first responder from a collapsing item and gives it to the window.
- **One width.** `PreviewWidth` (Core): 300 pt, 260 pt in a window narrower than 1100 or with four panes, dragged between 240 and 640 by the pane's edge
  and never wider than leaves the panes 320 pt (`Metrics.contentMinWidth`). What is selected never changes it (Hap's Q2.2). Dragging the edge past the
  minimum closes the pane, which is the same as ⇧⌘P. Settings namespace `preview` = `{visible, width}` (a width is saved after the drag has rested; a drag
  that ends by closing the pane saves none). A view with `hidesPreviewPane` (the column view) takes the pane away while it is the ACTIVE pane's view
  (`PreviewPaneRules.isShown`; a `paneOverride` such as search results is a list again) without touching what ⇧⌘P chose.
  **A window too narrow for the pane** (less than sidebar at its narrowest + 320 pt of list + 240 pt of pane = 740 pt — a split tab: its panes' minimum beside the sidebar as it is, see Split panes; `PreviewWidth.roomNeeded` /
  `windowHasRoom`) makes the pane step aside, as it does for the column view, and come back (at the width it had) once the window has 24 pt to spare.
  Without that AppKit holds the window at the inspector's minimum and a window cannot be made narrow while the pane is open. The seam: an
  `InspectorHosting.windowWillResize(toWidth:from:)` that `BrowserWindowController.windowWillResize` → `MainSplitViewController` forwards to every
  inspector (a drag of the window's edge reaches the line already clamped, so the pane must be gone then). The pane's width follows the window:
  300 pt from a 1100 pt window up, the compact 260 pt below it — the width is re-applied after a resize and after the opening animation's pinned limits are released.
  **The default window is 1400 × 700** (`Metrics.windowSize`): the list's old 1100 + the pane's 300, so with the pane open the list is as wide as before the pane existed
  (other stories' layouts and tests assume that width). Only a NEW window gets it, cut to the screen it opens on (`WindowPlacement.newWindowSize`: 20 pt to spare on
  each side — a 13" MacBook Air's 1470 pt holds it as it is, a 1280 pt display gets 1240); a restored window keeps its saved frame (N2). A list that runs under the pane learns of a change of its insets by KVO on `scrollView.contentInsets`
  (`ListViewController`), not only by the clip view's frame.
  The window's native tab bar ends where the pane begins, so the tab bar's "+" (AX label `add`) is not at the window's right edge while the pane is open — find it by label, never by position.
- **A renderer** is a `previewRenderers` contribution: `match(entry) -> Int` scores the entry (image 20; 0 = not mine; text / PDF / media / HTML / sheets pick theirs, the
  info card is the fallback), `make(entry) -> NSViewController` builds the controller that fills the area above the title. The rules every renderer (P2–P6) follows:
  - **`match` is asked on the main thread at every selection change** (and by the driver's `state`): decide from the `FileEntry` alone — extension,
    `contentTypeIdentifier`, size — never open or stat the file there.
  - **Lifetime = the selection, and the pane decides it** (`PreviewRendererLifetime`, Core): the controller is **kept and left alone** while the same file stays
    selected and unchanged (another file of the folder changing, a re-listing, a layout pass never reach it); when the file's **size or modification date**
    changes the pane calls `PreviewRendering.update(entry:)` — refresh in place, keep zoom and scroll, return `true`; a renderer that returns `false`, or is a
    plain `NSViewController`, is replaced by a fresh `make(entry)` — and the pane **lets go of it the moment the selection moves on**: a new file gets a new
    controller, so its state starts fresh. `update(entry:)` is therefore only ever called with a changed file; it need not compare dates itself. Start the work
    in `loadView` / `viewDidLoad` (a controller the user arrowed past before it was drawn never loads its view) and cancel it in `isolated deinit`
    (`task?.cancel()`; a task must hold `self` weakly, or the `deinit` never comes): nothing may keep running for a file nobody looks at
    (`features.preview-image.liveRenderers` proves the image renderer is released).
  - **A pane nobody sees holds no renderer.** While the pane is away (⇧⌘P, the column view, a window too narrow) it makes no controller, counts and watches
    no folder and sums nothing; the controller it had is released (so its work is cancelled), and showing the pane again makes a fresh one for what is
    selected then. A renderer needs no "am I visible?" check of its own.
  - **Never read the disk on the main thread**, and bound the work: read / decode / parse in a `@concurrent` function that checks `Task.isCancelled` before the expensive
    part and goes through a `LIFOGate` (Core: newest first, a cancelled waiter leaves the queue) — `ImageDecoding.decodeForPreview` is the pattern (2 at a time; holding ↓
    through 1,000 photos decodes the first and the last, `P1_PreviewPaneTests.fastArrowing`; measured with 1,000 pictures of 3000 × 2000: a step costs the
    main thread about 2 ms more with the pane open than with it hidden). Something expensive that only matters once the user stays (full detail, a second
    page) waits for the selection to rest — the image renderer's detailed pass starts 150 ms after the quick one is on screen. A Quick Look request is cancelled in Quick Look (`withTaskCancellationHandler`).
  - **The pane's size is not the renderer's.** `PreviewContentHost` gives the controller's view exactly the room it is offered (its own wishes — a long line, a wide
    table — are ignored, and what it draws is clipped): it can never widen the pane or push the title off it. Read well from 240 pt up: wrap, or scroll inside.
  - **Errors are plain words, never a throw or a blank area:** put `PreviewMessage.label("This PDF can’t be shown. It may be damaged.")` in the middle of the view
    (`PreviewMessage.center(_:in:)`; secondary colour, centred, identifier `preview.message` — `P1_PreviewPaneTests.damagedPicture` reads it) — the image renderer does it for a damaged picture.
  - Adopt `PreviewZoomable` and View ▸ Zoom In / Zoom Out / Zoom to Fit / Actual Size (⌘+ ⌘− ⌘9 ⌘0) act on it; adopt `PreviewRendering`'s `testState` for
    `features.preview.rendererState` in the driver. A renderer adds its own information as `previewInfoRows` (Tags; a text renderer's "Lines") and its own buttons as
    `previewActions` (`.more` lines are the cheapest: the bar holds three buttons).

```swift
// Features/PreviewText/PreviewTextFeature.swift
final class PreviewTextFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.previewRenderers.add(PreviewRendererContribution(
            id: "preview.text", order: 30,
            match: { isText($0) ? 15 : 0 },          // beat the info card, lose to nothing that is more specific
            make: { TextPreviewViewController(entry: $0) }))
        app.previewInfoRows.add(PreviewInfoRowContribution(id: "preview.row.lines", order: 26, label: String(localized: "Lines")) { entry in
            LineCounter.shared.count(for: entry).map { .text("\($0)") }   // nil while it is still counting: no row (an @Observable keeps it live)
        })
        app.previewActions.add(PreviewActionContribution(id: "preview.text.copy", order: 45, placement: .more, title: String(localized: "Copy Text"),
                                                         when: { $0.selection.count == 1 }, run: { … }))
    }
}

final class TextPreviewViewController: NSViewController, PreviewRendering {
    private var entry: FileEntry
    private var task: Task<Void, Never>?
    private let message = PreviewMessage.label()
    init(entry: FileEntry) { self.entry = entry; super.init(nibName: nil, bundle: nil) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    isolated deinit { task?.cancel() }                         // the selection moved on: stop reading

    override func loadView() {
        view = NSView()                                         // + a scroll view that fills it; never a fixed width
        message.isHidden = true
        PreviewMessage.center(message, in: view)
        load()
    }
    private func load() {
        task?.cancel()
        task = Task { [weak self, url = entry.url] in
            let text = await TextLoading.read(url)              // @concurrent, bounded (LIFOGate), checks Task.isCancelled
            guard !Task.isCancelled, let self else { return }
            if let text { show(text) } else { message.stringValue = String(localized: "This file can’t be shown."); message.isHidden = false }
        }
    }
    func update(entry new: FileEntry) -> Bool {                 // only called when the same file changed on disk: read it again, keep the scroll
        entry = new
        if isViewLoaded { load() }
        return true
    }
    var testState: [String: Any] { ["lines": …] }              // features.preview.rendererState
}
```

- **Test state** (`state.feature("preview")`): `target` (`none/folder/single/multiple`), `shown`, `userWants`, `width`, `savedWidth`, `title`, `subtitle`, `rows`,
  `itemCount`, `countedFolder` (the folder the card counts live — the folder you are in rides the pane's own listing and watch, `PreviewFolderCounter`; only a selected subfolder is one more watch, let go when the selection moves on or the pane is put away), `countedListings` (how often that folder has been listed: the folder on screen once, by its pane), `renderer` (the contribution id), `actions`, `rendererState`, `openWithApps`, `revealed`; `features.preview-image` = the image decoder's `requests` /
  `decoded` / `cancelled` / `inFlight` / `peakInFlight` and `liveRenderers`. While the pane is away `target` is `none`, `renderer` and `countedFolder` are null. On screen: `preview.pane` (the group), `preview.title`, `preview.subtitle`,
  `preview.row:<label>` (the text; "Where" is clickable text), buttons `Open` / `Open With` / `More…` / `Open Full Size` (found by label), `toolbar.preview.toggle`;
  the image renderer adds `preview.image.scroll` (double-click it) and the toolbar's buttons `Zoom to Fit` / `Zoom Out` / `Zoom In` / `Rotate` (by label; its line is
  the static text "800 × 600 · Fit"). SwiftUI `Button`s have no frame the in-process driver can click,
  so the pane's buttons are AppKit `NSButton`s and the "Where" link is a tappable `Text`.
- **A thumbnail for the info card**: `PreviewArtwork.thumbnail` (a closure V1's Quick Look service sets once from its `Feature.register`) replaces the
  large icon with a real thumbnail when it has one; the icon stays until it arrives.
- **Images** (`Features/PreviewImage`): fitted to the pane with `NSScrollView` magnification (pinch, ⌘+ / ⌘−, double-click = Fit, or Fit ↔ actual size),
  never enlarged past 100 % by Fit, pixels crisp from 200 %, EXIF orientation applied, pictures over 4096 px decoded smaller (they keep their real size for zoom; a 20,000 px scan costs 64 MB, not 1.6 GB), a picture of more than 64 megapixels drawn by Quick Look in its own process, SVG and animated GIF through
  AppKit. **A big picture is decoded in two passes** (`ImageDecodePlan`, Core): 1280 px first — all the pane needs at Fit, and two to three times as quick (measured: 12 MP 31 ms instead of 63, 48 MP 76 ms instead of 255) —
  then, once it has rested 150 ms, at full detail for zooming; the second pass swaps the bitmap under the same zoom, scroll and rotation (`rendererState.bitmapSide` says which one is up; `P1_PreviewPaneTests.twoPasses`). A picture under 2560 px is decoded once.
  Also: a "can't be shown" message for a damaged file. Under the picture the **image toolbar**: "800 × 600 · Fit" (the dimensions from the file's header,
  then the zoom) and the icon buttons Zoom to Fit (only while zoomed), Zoom Out, Zoom In, Rotate (a quarter turn of the VIEW, never the file; a new
  selection starts unrotated).
- **PDFs** (P3: `Features/PreviewPDF`, rules in `SuperExplorerCore/PreviewPDF.swift` — `PDFPreview`, `PDFFindState`; score 20, like images): a PDFKit `PDFView`
  (subclass `PreviewPDFView`) fitted to the pane, continuous scroll, transparent background (the pane's own material shows), above a **page bar**
  ("Page 2 of 12", ▲ ▼ previous / next page, Fit while zoomed, − +) and a **find bar** ("Find in PDF" `NSSearchField`, "3 of 12", ▲ ▼).
  - **Thumbnails.** `PDFThumbnailView` in a 60 pt column LEFT of the page (the design's strip). macOS has no horizontal `PDFThumbnailView` (a wide short one lays
    out one centred column; `layoutMode` is iOS-only), and PDFKit draws each page 28 pt smaller than `thumbnailSize` (so `thumbnailSize` is 60 × 76 for ~32 pt pages),
    so the strip is **vertical only**, steps aside when the renderer is under 250 pt wide (the narrowest pane, 208 pt, with a 12 pt hysteresis: `PDFPreview.showsThumbnails`)
    and View ▸ Show / Hide Page Thumbnails (`preview.pdf.toggle-thumbnails`) overrides it; the choice is kept in settings namespace `preview-pdf` = `{thumbnails: Bool?}`.
    The strip never changes the pane's width, it takes room from the page. Its inner scroll view is forced to overlay scrollers (a legacy one eats a third of 60 pt).
    PDFKit makes thumbnails lazily (a 2,000-page file has a handful of images).
  - **Which page is "Page N"**: `PDFPreview.currentPage` (Hap's rule: stay on the page while it is fully in view, else the page with most area in view). A page the app itself
    scrolled to (Next / Previous Page, Page Up / Down, a Find match) is **pinned** until the user moves the view (`Pin`: the clip view's origin at the end of `go(to:)`), because
    in a short pane two pages are in view at once and the rule alone would keep naming the first. Page Up / Page Down (plain, with the PDF focused) = previous / next page, never
    a screenful; arrows scroll as PDFKit does.
  - **Find** runs on PDFKit's own thread (`PDFDocument.beginFindString`, `PDFFinder`), case-insensitive, matches arrive one at a time ("1 of 3+" while it runs), capped at
    2,000 ("1 of 2000+", the search is cancelled). Highlights are handed over in 60 ms batches, the current match is orange and scrolled to (`go(to: rect, on: page)` with a little
    of what is above it). The field is debounced 200 ms; Return / ⇧Return = next / previous; Esc clears; a new file or a rewritten one cancels and re-runs the search.
    Commands: `preview.pdf.find` (⌥⌘F, Edit ▸ Find in PDF), `preview.pdf.find-next` (⌘G) / `find-previous` (no key — ⇧⌘G is Go to Folder; ⇧Return in the field and ▲ do it; both only with matches), `preview.pdf.next-page` / `previous-page` (View). They have their own menu blocks (`.edit(62, …)`, `.view(38, …)`): 61 is the search's, 35–37 the split's.
  - **Zoom**: Fit (the default, `autoScales`), ⌘+ ⌘− ⌘9 ⌘0 through `PreviewZoomable` with the image preview's steps (`ImageZoom.stepZoom`), pinch (PDFView's own), range 5 – 800 %.
  - **Locked PDF**: a lock, "This PDF is locked", a secure field and Unlock; a wrong one says "That password isn't right."; the field is emptied at once and the password is passed to
    `PDFDocument.unlock(withPassword:)` and nowhere else (never stored, logged or put in test state). Selecting another file and coming back asks again.
  - **Security: a PDF is shown, never run and never followed — one kind of link opens, and only on a click.** PDFKit has no JavaScript. `PreviewPDFView` takes every press over
    an action annotation itself (`hitTest`, for press events only, so a scroll or a pinch over a page that is one big link still reaches PDFKit). On the release:
    a **click** (press and release within 4 pt, on the same annotation, primary button — `PDFPreview.isClick`) on a link whose address passes **`PDFPreview.webLink`** (Core, pure:
    `http` / `https`, a host, no `user:password@` before it — `https://apple.com@evil.example/` is refused — at most 8,192 bytes) goes to `services.opener.openLink(url)` =
    `NSWorkspace.shared.open` (the default browser; **recorded, never opened, under e2e**: `rendererState.openedLinks`). Everything else does nothing and is counted in
    `blockedActions`: `file:`, `javascript:`, `mailto:`, an app's own scheme, a relative address, a Launch action (PDFKit hands it over as a `PDFActionURL` with a file URL),
    a jump to a page, a named action (Print, Next Page), another PDF (`GoToR`). `perform(_ action:)` is where an **assistive
    technology's press** on a link ends (VoiceOver activating it: PDFKit's `PDFAccessibilityNodeLink` performs the link's action, with no event at all): it follows the rule of the
    click — a `PDFActionURL` whose address passes `PDFPreview.webLink` **and** is the address of a link on a page that is on screen goes to `openLink`; every other action, and
    anything asked for while a document is being put into the view, is refused and counted. (Measured on macOS 27: PDFKit calls `perform` for nothing else on its own — not for an
    `/OpenAction` of any kind, not for a page's or an annotation's `/AA` — and a mouse click on a link never reaches it.) The `PDFViewDelegate` refuses link, print, find, go-to and
    remote-go-to requests — so a press PDFKit handled itself can only ever do nothing. **Text that merely reads like an address** (`www.…`, `file:///…`, a mail address, a phone
    number — PDFKit's data detectors) is not a link: a click on it is refused in `perform`, and **PDFKit's own context menu is cut down to a whitelist**
    (`PDFPreview.allowedMenuActions` / `keptMenuLines`, applied in `menu(for:)` and again in `menuWillOpen`: Copy, Copy Link, Look Up, Translate, Search with Google, the zoom lines,
    Next / Previous Page) — without it the menu offers Open Link (any scheme), Open With, Quick Look Link / File, Compose Email, Add to Contacts, FaceTime. A line a later macOS
    adds is dropped until its action is added to the whitelist. `acceptsFirstMouse` is false over a link (the click that brings a background window forward opens nothing; PDFKit's
    own answer is true), and a force click on a link never reaches PDFKit's preview-of-the-target (`immediateActionRecognizerWillPrepare:`; a force click on plain text still looks
    the word up — check by hand, a test cannot force-click). Nothing opens when
    a document is opened or scrolled (`/OpenAction` is never run), on hover, on a drag across a link or with the secondary button (no "Open Link" menu). A new way to open
    something from a PDF goes through `PDFPreview.webLink` and `openLink` (which checks the scheme again) — never `NSWorkspace` directly. `P3_PreviewPDFTests.webLink` /
    `.hostile` (ten kinds of link — a 10,000-byte web address among them — each also asked for by the file's own `/OpenAction`) prove both sides, `.assistivePress` the same for the accessibility press (`app.press(role: "AXLink")`)
    and `.textThatReadsLikeAnAddress` the menu (`rendererState.selection` / `selectionMenu` = the actions of the menu on the selected text); add a kind to `PDFFixtures.hostileLinks` before touching the rule.
  - **Loading** (`PDFLoading.openForPreview`, `@concurrent`, through a `LIFOGate` of 2 like the image decoder: holding ↓ through a folder of PDFs opens the newest first and a
    request whose renderer was let go leaves the queue unread; `features.preview-pdf` = `requests` / `opened` / `failed` / `cancelled` / `inFlight` / `peakInFlight` /
    `liveRenderers`): a file up to 48 MB (`PDFPreview.inMemoryLimit`) is read into `Data` first, so a PDF rewritten in place can never pull the
    pages from under the viewer (a mapped file that shrinks is a bus error); a bigger one is opened by URL and read lazily by PDFKit (never whole). Core Graphics maps it privately, and on macOS 27 a private
    mapping keeps the pages it had: a file cut short or rewritten while shown is no bus error, and the reload then says what is there now (`.hugeFile` proves it).
    Known limit (any PDFKit app): a volume or share that goes away under a shown file. Empty / unreadable / not a PDF → `PreviewMessage`: "This PDF can't be shown. It may be damaged or unsupported."
    `update(entry:)` reloads when the file changed (rewritten in place, or replaced by a new file of the same name), keeping page, zoom and search.
    The "Pages" row of the info card comes from `PDFPageCounts` (filled when a document opens; no row until then). A 2,000-page PDF opens in ~0.1 s (PDFKit reads the
    cross-reference table, pages and thumbnails on demand). Numbers in "Page 1,877 of 2,000" are written the way the Mac's region writes them (tests compare the digits).
  - **Test state** `rendererState`: `state` (`loading/loaded/locked/failed`), `pageCount`, `page`, `pageLabel`, `thumbnails` (frame, `hidden`, `choice`), `pages`, `fit`, `zoomPercent`,
    `zoomLabel`, `find` (`query`, `state` idle/searching/done, `count`, `current`, `currentPage`, `label`, `capped`, `highlighted`), `blockedActions`, `openedLinks`, `locked`, `lockError`, `message`,
    `keyboardInPDF`, `openMilliseconds`, `pane`. The AppKit controls' accessibility identifiers (`preview.pdf.*`) do not reach the driver (an `NSButton`'s proxy answers none): find
    them by label (`Next Page`, `Previous Page`, `Zoom Out`, `Zoom In`, `Zoom to Fit`, `Next Match`, `Previous Match`, `Unlock`) and by role (`AXTextField` below the toolbar).
    **The driver walks at most 4,000 elements**, depth-first, and PDFKit exposes every page's text: in a PDF of a few hundred pages (the 2,000-page fixture) the footer (find field, buttons) is past the limit —
    drive Find through the menu (`Edit ▸ Find in PDF`) there.
- **Open Full Size** (the icon beside the title) runs Q1's command `quicklook.toggle` — the same as ⌘Y and Space, so the selection (or the pane's folder when nothing
  is selected) goes to the system's Quick Look panel and a second press closes it. **Open With** is the right-click menu's list (C1's `OpenWithService` /
  `OpenWithApps`: the default first and marked, the others, "Other…" — `PreviewOpenWith`), opened through `services.opener` (recorded under e2e:
  `features.openwith.opened`). **Copy Path** runs C1's `edit.copy-pathname` (the app's pasteboard — `SE_PASTEBOARD` under e2e, never the developer's clipboard)
  and **Show in Finder** is `services.opener.reveal(urls)` (recorded under e2e: `features.preview.revealed`). New actions run commands or services the same
  way — never `NSPasteboard.general` or `NSWorkspace` directly. **The buttons' menus under e2e:** a popup is modal, so an e2e app does not show Open With's or
  More…'s menu: it is kept like a right-click menu (`ContextMenuBuilder.keepForTests`), described in `features.contextmenu.last` (`popups` counts them), and
  the driver runs its real items with `app.menu(["Context Menu", "Copy Path"])` (`P1_PreviewPaneTests.menus`).
- **LB1's card** (`previewSections` `preview.launcher`, `PreviewLauncherSection`, words in Core `PreviewLauncherText`): for a folder (the selected one, or the folder you
  are in) "Apps for this folder — Uses the launcher from **home**: Terminal." / "This folder has its own apps: …" and the link "Set apps just for Photos…"
  (`preview.launcher.setup`; the pane's own folder runs `launcher.setup`, a selected one opens `LauncherSetupSheet` for it). `LauncherStore` is `@Observable`: a
  set saved in the sheet shows at once.
- **Seams for later stories**: DS1 adds `PreviewActionContribution(id: "dropstack.add", order: 30, placement: .more, …)` (a line of More…, run through DS1's own
  command); T1 adds a `previewInfoRows` "Tags" row of a higher `priority` (the baseline reads `URLResourceValues.tagNames`, keyed by path + modification date — a tag
  change does not move the date, so T1's row must follow its own tag store; colours from `NSWorkspace.fileLabelColors`); **FS1 added the "Size" row** of a higher `priority`
  (`folder-size.preview-row`: "Calculating…", then the folder's size, live from the `@Observable` `FolderSizeStore` — it replaces the folder's "Size  --", which stays only
  for a volume's root and a folder nobody may open). The subtitle ("Folder · N items") carries no size: there is no seam for it.

### Folder sizes (FS1: `Features/FolderSize`, Core `FolderSizeScheduler` / `FolderSizeRules` / `FolderSizeRanking`)

A folder's size is measured in the background and kept current, and shown in four places: the status bar ("1 selected (3.2 GB)"), the sidebar disk card
("Selected folder · Documents · 3.2 GB", a light slice in its bar, "Light blue in the bar = Documents"), the list's Size column while **View ▸ Show Folder Sizes** is on, and
the preview pane's "Size" row of a folder (P1's `previewInfoRows` seam). **There is still ONE walker** (`FolderSize.measure`, see "Get Info"); FS1 never walks by itself. Sizes shown are **logical bytes**
(what the list shows for a file); the store also keeps `allocatedBytes` (what Get Info calls "on disk"). Get Info keeps its own walk (it was there first and shows more).
- **Pure logic in Core, unit-tested** (`Tests/CoreTests/FolderSize*`): `FolderSizeScheduler` is a value type with an explicit `now` — Hap's `listScheduler`: `setSelected` (tier 0, the
  selection and the folder the card names, settle 0.3 s), `setPane(visible:listed:focus:)` (tier 1 the rows on screen, settle 0.15 s, top row first; tier 2 — only while a list
  is sorted by Size — the rest of its folders, nearest to the visible rows first), `plan(now:) → {start, cancel, wakeAt}`: **at most 3 walks at a time**, a walk for a folder nobody
  wants any more is cancelled, a running walk is never pre-empted by a more important one. `finished(_:totals:)` (nil totals = cancelled, records nothing). `invalidate(under:)`
  marks the folder and every ancestor stale (a walk that was running becomes dirty and is followed by another); `distrust(under:watched:)` marks what lies below a watched
  root that was let go (the pane went elsewhere), so it is shown from memory and walked again when next wanted. A list can hold 100,000 folders: `since` (the settle clock) is
  kept for selected and visible folders only, each pane keeps its own list as a set that a scroll reuses, and pruning never re-sorts answers that are all wanted —
  nothing per scroll or arrow key is proportional to the list. A stale folder is measured again after `max(0.5 s, 10 × its last walk)`
  (never later than 30 s after the first change, so a folder that changes all the time still gets re-measured), a result older than 5 min is refreshed only while somebody looks at it.
  `FolderSizePolicy` (selection limit 200, `isManualOnly`, the card's target, `sortInterval`), `DiskBar` (segments, "too small", the legend), `FolderSizeText`, `FolderSizeRanking`.
- **`FolderSizeStore` (`@Observable`, one per app)** owns a scheduler, runs the walks (`@concurrent`, `Task` per walk, identified by a token so an old cancelled task finishing never
  completes a newer one), keeps the answers (`snapshot(of:) → FolderSizeSnapshot { bytes, allocatedBytes, items, isPartial, isUnreadable, isStale }`, `version`, a coalesced (80 ms)
  `FolderSizeStore.didChange` notification with the folders that changed) and watches them. **Nothing runs on the main thread but bookkeeping**; `store.published`
  (`PublishedFolderSizes`, a `Mutex<[URL: Int64]>`) is the thread-safe mirror the status bar (`FolderSizeSource`) and a background sort read.
- **Who asks:** nobody calls "measure this". `FolderSizeDemandController` (one hidden `overlays` controller per window, an `ObservationLoop`) tells the store what its window
  wants — the selected folders (200 at a time among the first 4,000 selected; the next ones follow as answers come in) and the folder the disk card names, and with Show Folder Sizes on the folders of each list pane that are on screen (`ListViewHandle.visibleEntries()`,
  re-read when `ListViewHooks.visibleRowsDidChange` is posted by a scroll / resize / new entries) plus, while sorted by Size, all its folders — and withdraws it all while the window is
  closed or minimised or its tab is behind another one (`NSWindow.isShown`; until X28 a tab in the background kept its project measured and watched: a dozen tabs, a dozen walks). **The preview pane's row** (`FolderSizeFeature.previewText`, wording in Core `FolderSizeText.previewRow`) reads the store inside the pane's SwiftUI body —
  `version` and `progress` are observed, so it says "Calculating… 1.2 GB" while a long walk runs and follows every later change; the folder the pane describes (the one
  selected in the active pane, else the pane's own) is already wanted by its window. Anyone else reads `FolderSizeStore.shared.snapshot(of: url)` the same way (or observes
  `didChange`). The status bar's `requestMeasurement` is deliberately not implemented: what it would ask for is the selection, which its window already wants (and drops when
  it is deselected). **A symbolic link to a folder is not measured** (`FileEntry.hasMeasurableSize`; Finder and Get Info show the link itself): its row keeps "--", a selected one
  leaves the card on "This folder" — a pane INSIDE a linked folder is measured through the link. **A volume's root is never measured on its own** (`/`, a mount point): the card says "—" and offers **Calculate**
  (`FolderSizeWindowState.calculate()`), the list keeps "--", the status bar leaves it out.
- **Show Folder Sizes** (`view.show-folder-sizes`, ⌥⌘S, View ▸ after Show Hidden Files; **off by default**; settings namespace `folder-size` = `{showInList}`, one choice for the app):
  the Size cell of a folder (and package) row is a `ListRowStyle.columnText[.size]` contribution (`folder-size.cell`): "Calculating…" until its walk has answered, then the size, "--" for a
  folder nobody may open; rows are redrawn in place (`invalidateRowStyles()`) when answers arrive. A file keeps its own size.
- **Sorting by Size uses the real sizes** while the setting is on: `PaneEntries.folderSizesForSort` (a closure set by the feature; when its answers change post `PaneEntries.folderSizesDidChange`, which only panes sorted by Size follow) hands `EntryPipeline.prepare(folderSizes:)` a snapshot,
  `FolderSizeRanking.sorted` substitutes it for the sort only (**entries are never mutated**: the icon view and the status bar still read `entry.size`) and a folder **not measured yet has size −1,
  which sorts last in both directions** (`Sorting.isUnmeasured`, mirrored in `FastOrder`; equal unmeasured ones by name). With the setting off a folder still has no size (nil) and sorts first ascending
  as in L1. While answers come in `FolderSizeCoordinator` re-sorts at most once per `FolderSizePolicy.sortInterval` (≥ 0.4 s, 2.5 s at 100,000 entries) so rows move in steps.
- **Live:** `FolderSizeWatcher` is one recursive FSEvents stream (file-level events with paths, 0.4 s latency) per watched root — the folders of the active pane and of every list pane while
  sizes are on, never a volume's root, mapped back from `/private/…` to the spelling the app uses; a batch invalidates only the changed folders and their ancestors, and
  `FileJournal.didRecord` (our own copies, moves, trashes) does the same at once. **A batch is reduced on the watcher's queue** (X28, Core `MeasuredFolders`): thousands of changed
  folders become the few measured ones they lie in, each once, and the main thread hears of those only (or of nothing) — walking 4,000 folders up to `/` there held it 0.3 s, with a
  batch every 0.4 s during an install. Paths are read as text (`PathUtil.upwards`), never `URL(fileURLWithPath:)` per path, which asks the disk. A brand-new stream is blind for ~0.7 s: `features["folder-size"].watch.live` lists the roots that are past it
  (an e2e waits for it before changing a folder). Lost events (`MustScanSubDirs`, dropped) invalidate every measured folder under the root.
  **Make, start and stop the stream on the watcher's queue**: those FSEvents calls wait for `fseventsd` and held the main thread up to 323 ms on a busy Mac.
- **Disk card seams** (`Features/Volumes/DiskCardSeams.swift`, additive in SB1's `DiskCardView`): `bar(context, volume) → AnyView?` replaces the stock gauge, `footer(context, volume) → AnyView?`
  adds rows under the caption. FS1's bar is a 6 pt capsule — system accent for what is used, a light system blue for the folder's slice (the legend says "Light blue", whatever the accent is), `.quaternary` track, **no hex**; the slice is
  taken out of the used part, never thinner than 1.2 % of the bar ("too small to show" below 0.05 %: the legend says so). The words come from `FolderSizeCardModel` (one place for the card and the test state).
- **Test state** `features["folder-size"]`: `showInList`, `running` (paths of the walks that run), `results`, `walks {started, finished, cancelled, peak, waitingAtGate}`, `held`,
  `watch {roots, live, batches, invalidations}`, `resorts`, `version`, `diskCard {kind, path, kicker, name, size, legend, calculating, needsCalculate, volume, usedPercent, slicePercent, tooSmall}`,
  `visibleFolders` / `cells` (the folder rows on screen and their Size cells). Identifiers: `folder-size.card.kicker|name|size|legend|calculate|bar|slice`. e2e-only commands (`SE_E2E=1`):
  `folder-size.test.hold-walks` / `release-walks` (walks wait at a gate: look at "Calculating…", count the walks that run at once, scroll a row away while its walk waits).
- **Not built (say so, do not assume):** Hap's "keep the selection in place" scroll adjustment while a list re-sorts; the "From pane N ·" prefix of the card in split panes (the card follows the active pane);
  Get Info is not rewired to the store; the icon / column / gallery views show no folder sizes (only the list has a Size column); a size is not shown for a folder inside a search result list;
  the preview pane's subtitle and its "N items" line for a selection of several carry no folder sizes (only the Size row of ONE folder does).
- **ST1 tests after FS1:** the real source is installed at launch, so a test that wants "nothing measured" holds the walks (`folder-size.test.hold-walks`) and one that wants the stand-in
  (`status.e2e.fs1-install`) installs it BEFORE selecting a folder — the bar asks a source once per folder per selection.
- **P1 tests after FS1:** a folder's "Size" row is no longer `--`: `P1_PreviewPaneTests.cards` waits for a filled row; the numbers are read by `FS1_FolderSizeTests.previewRow`.

#### Video and audio (P6)

`Features/PreviewMedia` (renderer `preview.media`, score 18: below the image renderer's 20 and above text) plays video and audio inside the pane.
Pure rules live in `SuperExplorerCore/PreviewMedia.swift` (`PreviewMediaKinds.kind(contentType:ext:)`, `PreviewMediaRules`, `PreviewMediaFormat`,
`PreviewMediaSettings`), tested in `Tests/CoreTests/PreviewMediaTests.swift`. `.ts` is never a video here (TypeScript wins), a `.mts` under 1 MB is not one either (a TypeScript module; an AVCHD clip is
bigger), and a playlist is not media.

- **The file is probed off the main thread** (`MediaProbe`, `@concurrent`: `AVURLAsset` `load(…)` for playable / protected / duration / tracks / metadata, an
  `AVAssetImageGenerator` poster at `min(duration × 0.1, 1 s)` ≤ 640 pt, the cover from the tags through ImageIO ≤ 400 px). Nothing reads the whole file: a 3 GB
  movie is probed and drawn like a small one (the e2e watches `features.preview-media.residentMB`). Probes and posters go through one `LIFOGate` (2 at a time,
  newest first): holding ↓ through 30 movies reads the first and the last (`P6_PreviewMediaTests.fastArrowing`, `features.preview-media.probe` =
  `requests` / `probed` / `cancelled` / `inFlight` / `peakInFlight`). Results sit in `MediaFactsStore.shared` (`@Observable`, LRU 40,
  keyed on url + mtime + size) and reach the SwiftUI info rows the way `TagReader` does. An unreadable / truncated / empty file, or one with no playable track, is
  `.unplayable` ("This video can’t be played. It may be damaged or in a format macOS does not support."; "This audio …"); a file with protected content is
  `.protected` ("copy-protected (DRM)"). The DRM branch is only unit-tested (no local fixture can be made). Every asset comes from `MediaProbe.asset(_:)`, which
  refuses a local movie's references to media on the network (the preview never goes online); a playlist (`.m3u8`) is not media here for the same reason.
- **Video** is an `AVPlayerView` (inline controls, no fullscreen / sharing / PiP, `updatesNowPlayingInfoCenter = false`) under the poster; the poster is in
  its `contentOverlayView` and goes when playback starts. **Do not put the `AVPlayerView` under Auto Layout inside the pane**: it reports a minimum width of about
  320 pt and widens the whole renderer past the 268 pt the pane gives it (the pane's one width must never change, Q2.2). `StageView` places it by FRAME, aspect-fit,
  in `layout()`. The audio bar is the same view at 52 pt height, in an `NSStackView` card (cover or placeholder, title / artist / album when the file has them).
- **Nothing autoplays, nothing plays with the sound on by surprise.** Playback starts on the player's own button, View ▸ Play (`preview.media.play-pause`,
  ⌘↩, titled Play / Pause, enabled while a media file is shown). **Space is Quick Look's** (Q1 `quicklook.space` fires only while the keyboard is in the file
  list, as in Finder); once the player itself has the keyboard (a click on its button) AVKit makes Space play / pause. That is a deliberate split, not an
  omission. Under e2e (`AppServices.shared.environment.isE2E`) the player is always muted with volume 0 (`MediaPlayback.silenced`).
- **Sound on hover** (Hap E4.5, opt-in): View ▸ Sound on Hover (`preview.media.sound-on-hover`, checkable, OFF by default, settings namespace `preview-media` =
  `{ "soundOnHover": Bool }`). With it on a video is silent until the pointer is over it (`PreviewMediaRules.isMuted(soundOnHover:hovering:silenced:)`, a
  tracking area on the player) and the pane says "Sound on hover" under it; with it off sound follows the user's own volume. Audio files are never silenced by it.
- **Playback stops when the audience goes** (`MediaPlayback` keeps a weak registry of live controllers): another selection and the pane put away (⇧⌘P, the
  column view, a narrow window) — the pane lets go of the renderer in both cases and its `isolated deinit` pauses and releases the item, so the pane comes back
  with a fresh player at 0:00 —, another tab chosen (`MediaRootView` follows `window.tabGroup?.selectedWindow` by KVO: the window's occlusion state says it only
  while the display is awake), the view hidden or leaving its window, the window closing / miniaturising / being ordered out, the app hiding or terminating,
  the screens or the Mac going to sleep, and Quick Look's panel becoming key. There is no background audio. A new file always starts paused at 0:00.
  **One player sounds at a time**: the one that starts pauses those of every other window (`MediaPlayback.pauseAll(but:)`). A file rewritten on disk
  while the player has the keyboard hands it back to the file list (`PreviewPaneViewController.updateContent`, `.refresh`) — any renderer that
  takes its focused view out in `update(entry:)` gets the same. A split tab has one preview pane, so one player: it follows the active pane.
- **Info rows** (`previewInfoRows`, orders 22 / 24 / 26 / 28): Duration (rounded to the whole second, `m:ss` / `h:mm:ss`), Dimensions (video, rotation applied),
  Frame Rate (video), Codecs (H.264, HEVC, AAC, PCM …). A broken file gets none of them.
- **Test seams.** `features.preview.rendererState` carries `phase` (`loading` / `ready` / `failed`), `presentation` (`video` / `audio` / `message`), `playing`,
  `currentTime`, `muted`, `volume`, `wantsSound`, `soundOnHover`, `hovering`, `posterVisible`, `ended`, `message`, `hint`, `player` / `stage` sizes, `hasArtwork`,
  `title` / `artist` / `album`, `duration`, `durationText`, `dimensions`, `codecs`. `features.preview-media` carries `playing` (players running across all windows),
  `live` (controllers alive), `probing`, `probe` (the gate's counters), `residentMB`, `players`. With `SE_E2E`: commands `preview.media.test.hover-in` / `hover-out` (the pointer, which a
  test cannot move over a window it is not in front of) and `preview.media.test.app-hide` (posts `NSApplication.willHideNotification`). On screen: the player's
  controls are AVKit's (`AXCheckBox` "play"), the cover is an `AXImage` "Cover art", the tags are plain static text and the message is the pane's own `PreviewMessage` label (`preview.message`).
- **Fixtures** are generated in the test (`Tests/E2ETests/P6_MediaFixtures.swift`): an H.264 clip by `AVAssetWriter`, tones by `AVAudioFile` (AIFF / WAV / FLAC / a bare
  AAC stream), a tagged M4A with a cover by `AVAssetExportSession`, an MP3 written byte by byte (silent MPEG frames + an ID3v2.4 tag with a cover — macOS has no MP3
  encoder), a truncated copy, an MPEG-4 file with no track, a Matroska stub, and a 3 GB movie made by appending a `free` box and sparse-truncating the file. Run with
  `swift test --skip-build --filter P6_PreviewMediaTests`; the Core rules with `--filter PreviewMediaTests`. The Space test needs the display awake (`.needsAwakeDisplay`).

### Text, code and Markdown in the preview (P2: `Features/PreviewText`, Core `TextKinds` / `TextDecoding` / `SyntaxHighlighter` / `SyntaxScanners` / `SyntaxLanguages` / `MarkdownDocument`)

One renderer, `preview.text` (order 30), for every file the tables of `TextKinds` call text. **Scores** (`TextKinds.score`): code 15, Markdown 15, plain text 5, **HTML 8** —
P4's web renderer (`preview.html`, 20) wins for `.html`; its Source is this renderer as a child view. `.csv/.tsv/.svg/.rtf/.rtfd/.webarchive` are never claimed (the sheet,
image and RTF renderers own them). A file with **no extension** (LICENSE, README) is "guessed" text; an extension the tables do not know is believed only when its UTType
says source code / plain text, else the info card stays. A folder, a package and an alias score 0.

- **Why native TextKit and not a `WKWebView` for Markdown.** The rendered view is an ordinary `NSTextView` (TextKit 1, built from an explicit
  `NSTextStorage` / `NSLayoutManager` / `NSTextContainer` stack — `NSTextTable` / `NSTextBlock` and the ruler need the old stack): system fonts and colours that follow
  light / dark / Increase Contrast with no CSS, selection and ⌘A / ⌘C / the find bar / Look Up / VoiceOver for free, no web process or JavaScript engine to lock down, no
  network stack, instant (a 1 MB log is on screen in 0.2 s), and the test state can read exactly what is drawn. Never move it to a web view: "no scripts, no remote content" is
  true here by construction. (The renderer's `deinit` takes the text view's `textSelectionManager` away: on macOS 27 it outlives its text otherwise, 18 KB for every file
  stepped past, X28.) `MarkdownParser` (Core) turns `AttributedString(markdown:)` into a `MarkdownBlock` tree (nesting capped at 24); `MarkdownRenderer` styles it
  (headings, lists with real tab stops, ☐ / ☑ task items — Foundation does not parse `- [ ]`, `takeTaskMarker` does — `NSTextTable` tables, a rounded `NSTextBlock` for
  code with the block's own syntax colours, a bar for quotes). Images are **never loaded** (the alt text, "[Image: alt]"); raw HTML is shown as text; a text block needs
  `setContentWidth(100, .percentageValueType)` or it collapses to one character per line.
- **A text table is laid out whole, on the main thread** — TextKit measures every cell before it places the first row, and no lazy layout helps. Measured in the pane: 3,000
  cells 0.1 s, a 19,000 × 3 table 7 s, 1,000 × 60 sixteen seconds, 50 × 200 six. So the rendered view draws a bounded number of cells as real tables
  (`MarkdownTableBudget`, Core): at most 24 columns, 2,000 cells a table (header included), 10,000 a document. A longer table shows its first rows and the line "Showing the
  first 665 of 19,000 rows. Source has them all."; a wider one, or one after the document's budget is spent, is its rows as text (cells joined by " | ") in the box code gets,
  with a line that says why. Source always shows everything. A new block type that TextKit lays out as one unit needs a budget of its own — measure it at 20,000 lines.
- **Every change of the text is a new `NSTextStorage`** (`layoutManager.replaceTextStorage`, selection reset first): `setAttributedString` over 20,000 list paragraphs took the
  text system a second, and a selection kept across the swap pointed into text that was gone. After it the view scrolls to its top, which is `-contentView.contentInsets.top`
  (the find bar insets the **clip view**, 32 pt — `scrollView.contentInsets` stays 0), or to where the user was when the same file changed on disk.
- **Links are shown, never followed.** Only `http`, `https` and `mailto` (with a host, no control characters, ≤ 2,000 chars: `MarkdownLinks.offered`) are links; `javascript:`,
  `file:`, relative paths and anything else are plain text with a tooltip. A click asks through `PlainAlert` ("Open in Browser / Copy Link / Cancel", the address as the
  detail): `LinkConfirmation`. Under e2e **nothing is launched** (state `lastLink {url, outcome}`, `openedLinks`), and Copy Link writes to `ClipboardState.shared.pasteboard`.
- **The text view's own context menu is cut down** (`PreviewTextView.menu(for:)` / `willOpenMenu`): "Open With" on a link hands it to an app without asking and Quick
  Look of a link loads its page, so only Open Link (it goes through `clicked(onLink:)`: the question), Copy Link, Copy, Look Up, Translate, Search With Google, Share,
  Writing Tools and Speech stay. A force click on a link prepares no preview, and `acceptsPreviewPanelControl` is false so the system's Quick Look panel stays the
  window's (it shows the selected file) while the text has the keyboard — a force click and that panel case are hand checks.
- **Reading is not editing**: `CommandContext.isEditingText` is true only for an EDITABLE text (rename, path bar, search, a find field), so with the keyboard in
  the preview's text ⌘⌫, ⌥⌘← (focus the pane to the left) and the other file and pane commands still work, as they do from a PDF. Plain keys (arrows, Space,
  Return) stay with the text (`KeyRouter` skips every `NSText`), and Edit ▸ Copy / Select All reach it through the responder chain.
- **A renderer that hides what has the keyboard** (a file that became empty or binary while its text was being read) calls `PreviewPaneViewController.giveUpKeyboard(of:)`.
- **Caps** (`TextDecoding`): read 1,000,000 bytes (macOS's "1 MB"; the half last line is dropped, a partial UTF-8 character trimmed), show 20,000 lines, cut a line at
  4,000 characters with "…", colour the first 200,000 UTF-16 units (`SyntaxHighlighter.limit`), render Markdown from the first 300,000 characters (cut at a line). The note under
  the text says which cap applied ("Showing the first 1 MB" beats "Showing the first 20,000 lines"; the Lines row is "18 421+" only when the READ was cut, exact otherwise).
  The text shown has **no trailing line break**. Encodings: BOM (UTF-8 / UTF-16 / UTF-32) first, strict UTF-8, then CP1252, then Latin-1 (the "Encoding" row appears when it is not UTF-8).
  A file with a NUL in its first 8 KB (or > 10 % control bytes) and no BOM is "Binary file"; empty is "This file is empty."; unreadable (permissions, vanished, a pipe) is
  "This file can’t be read." — all three are a message inside the renderer, never a crash. Reading is `TextFileReader` (`open` + `read`, regular files only) in `@concurrent TextLoader.load`,
  which follows P1's rule for every renderer: a `LIFOGate` of 2 (newest first; a renderer the selection passed is released, its task cancelled, and a cancelled waiter leaves the
  queue without reading its megabyte), `Task.isCancelled` between the read, the decoding, the colours and the Markdown parse, and `nil` for a cancelled load.
- **The tokenizer** (`SyntaxHighlighter.spans(in:language:limit:)`, Foundation only): one forward pass over UTF-16, no regex, **linear time**. A scanner may look ahead for a closer
  only if a failed search is never repeated: Markdown's inline scanner remembers where the next `]` / `)` is and which run lengths of backticks, `*` and `_` have no closer left in
  the line (a line of `[a](` or `*a ` was quadratic: 5 s for 200 KB — in the app the 4,000-character line cut hid it). `SyntaxHighlighterTests.pathologicalInputIsLinear` scans 25
  hostile patterns in every language at 100,000 units and, where that is slow, at a quarter of that: four times the text may take four times as long — add a pattern there with every new
  look-ahead. 28 languages share a generic engine configured by `LanguageSpec` (`SyntaxLanguages`) plus hand-written scanners for HTML/XML (with embedded
  `<script>` / `<style>`), CSS, Markdown source (fences coloured by their language) and diffs. To add a language: a `SyntaxLanguage` case, its extension in `TextKinds`, its spec.
  Colours are **system colours** (`SyntaxPalette`: keyword pink, type purple, string red, number blue, comment secondary, function indigo…) so light, dark and the accent just work; the
  font is `monospacedSystemFont` 12 pt.
- **Line numbers** are an `NSRulerView` (`LineNumberRulerView`) that draws only the visible lines from Core's `TextDecoding.lineStartOffsets`; a wrapped line is numbered once. Code and
  Markdown Source have it, plain text and rendered Markdown do not. Text wraps (character wrap) — the pane is 240–640 pt wide.
- **Rendered / Source** is an `NSSegmentedControl` under the text for `.md` files only (also View ▸ Show Markdown Source / Show Rendered Markdown, command `preview.text.toggle-markdown`, `.view(39, …)`).
  The choice is remembered for every Markdown file in settings namespace `previewtext` = `{markdownMode: rendered|source}` (`PreviewTextSettings`).
- **⌘F** finds in the pane: `PreviewTextView.performKeyEquivalent` takes ⌘F (and ⌘G = next match while the find bar is up) while the text view or its find bar has
  the keyboard; otherwise ⌘F is S1's "Find" (search this folder). AppKit offers a key equivalent to the window's views before the menu bar, which is why this works —
  but the driver's `key` goes menu-first, so **the key ⌘F in the
  pane is a hand check**. What the key does is the command `preview.text.find` (Edit ▸ Find in Preview, `.edit(62, order: 4)`, no key of its own: ⌘F is S1's, ⌥⌘F is Find in PDF's): e2e runs it, types into the bar, lets the file
  shrink under it and switches Rendered / Source with it up (`findAndSwitch`). ⌘A / ⌘C are tested through Edit ▸ Select All / Copy; ⌘C under e2e copies to the private pasteboard (`copy(_:)` override).
- **Test state** (`rendererState`): `state` (`loading/ready/binary/empty/unreadable`), `kind`, `language`, `label`, `mode` (`code/plain/rendered/source`), `encoding`, `lines`, `shownLines`, `truncated`,
  `byteLimited`, `lineLimited`, `linesCut`, `note`, `length`, `string` (first 6,000 characters), `selectedLength`, `gutter {visible, digits, lines, width}`, `tokens` (runs per kind), `colors {text, tokens: kind → #RRGGBB,
  runs[]}` (resolved under the window's appearance), `markdown {headings, tables, tablesCut, tableRowsHidden, tablesAsText, codeBlocks, tasksOpen, tasksDone, quotes, lists, rules, links, inertLinks, images, renderCut}`, `linkFrames` (window
  coordinates, y down: click one with `app.click(x:y:)`), `lastLink`, `openedLinks`, `findBar`, `findBarShown`, `firstResponder`, `scrollOffset` (0 = the first line is at the top, under the find bar if that is up).
  `features.preview-text` = the loader's `requests` / `loaded` / `cancelled` / `inFlight` / `peakInFlight` and `liveRenderers` (`fastArrowing`). On screen: `preview.text.view` (the text — its accessibility frame is the
  WHOLE text, so in a long file click a point near its top, not the element), `preview.text.gutter`, the radio buttons
  `Rendered` / `Source` (by label), the note as static text. The info rows "Lines" (order 25) and "Encoding" (26) come from `TextFacts.shared`, filled by the renderer when the read is done.

### Drop Stack (DS1: `Features/DropStack`, rules in `SuperExplorerCore/DropStack*.swift`)

A card at the top of the sidebar (`sidebarSections` `dropstack`, order 1, untitled `.view`; Favorites is 10) that COLLECTS files from many folders and moves
them together. Empty it is a dashed drop zone ("Drag files here to collect them, then move them together"); with items: a fan of the real icons / thumbnails
(the last three collected; the drag handle) with the count as a badge on it, beside "Drop Stack" and "5 items from 3 folders · 2.6 MB" (sizes of files only —
folders are not walked; the tooltip says so), "Hide / Show items" + "Clear", the list (icon, name, source folder, ✕ — a lazy list capped at 5 rows high), "Move
all to…" (prominent) and "Copy all to…" (side by side when the sidebar is wide enough, `ViewThatFits`), "Keep the stack after moving", and a status line. It is
kept short on purpose: it is the first thing in the sidebar and must not push Favorites out of a default-sized window. It is sidebar content: system fills / controls only, no glass on glass. A sidebar row
truncates every `Text` to one line unless it has an explicit `lineLimit` — set one on anything that must wrap.

- **On / off (DS2)**: View ▸ Hide / Show Drop Stack (command `view.toggle-drop-stack`, no key chord) and the card's right-click ▸ Hide Drop Stack.
  `DropStackVisibility.shared` (settings namespace `dropstack-card` = `{hidden}`), shown by default. Off: no card (`SidebarSectionContribution.isOff`),
  `canAdd` is false, and every Drop Stack line leaves the File menu; the collected items stay saved. **Anything new that shows or collects
  into the stack must check it.** Test state `features.dropstack.hidden`.
- **Send with Super Drop ▸ (NB11)** on the card (`dropstack.send`, shown once Super Drop was used) and a fan drag onto a computer send what the stack holds as a COPY: the store is never changed and `DropStackDrag.judge` never sees a move.
- **Collecting never touches a file** — references only. Ways in: a drop on the card (`DropStackDrop`, a SwiftUI `DropDelegate`; reads the drag pasteboard through
  `FileDrop`, so a Hap drag and Finder's both work; answers a `copy` cursor, never a move, so the source never believes its files left), right-click ▸ Add to Drop
  Stack (context group `extras` 40, order 40), File ▸ Add to Drop Stack, the preview pane's More… ▸ Add to Drop Stack (`previewActions` `dropstack.preview.add`,
  order 30 `.more` — first of More…'s lines, offered like the right-click line), and **the seams other code uses: the command `dropstack.add` (the active pane's selection) and
  `DropStackStore.shared.add(_ urls: [URL])`**. The File menu group 42 also has Move / Copy Drop Stack to…, Clear Drop Stack and "Keep Drop Stack After Moving"
  (checked), hidden while the stack is empty. No key chords.
- **State**: `DropStackStore.shared` (`@Observable`, one for the whole app; settings namespace `dropstack` → `<userData>/settings/dropstack.json`,
  `DropStackFile { items: [{path}], keepAfterMove, expanded }`, lossy decode); the rules are `DropStack` (Core: normalised + NFC-keyed paths, deduped, order kept,
  at most 10,000, `rebase`, `forget(subtreesOf:)`), `DropStackMoves.rebase` (innermost move wins, no chain), `DropStackSummary`, `DropStackCheck`, and
  `DropStackOutcome` (what a transfer did, read off `PasteResult` by `from → to` — never by guessing names).
- **Using it**: *Drag out* — `DropStackDragHandle` (an AppKit view over the fan) starts ONE native session with a file URL for every available top-most item
  (an item inside another travels with its folder), `FileDrop.localMask` / `outsideMask`, the Finder-style picture (`DragRowImage`: icon + name pill, AppKit
  stacks them and adds the badge), reported through `FileDrop.dragBegan` / `dragEnded` — so D1's destinations choose move / copy (⌥ copies, another disk or app
  copies). The stack learns what a drop did from the journal: a `.move` entry (not an undo's replay) is "its own drop" only by `DropStackDrag.judge` (Core) — the
  drag is still in flight, or AppKit said it ended WITH a move ≤ 6 s ago and the system drag pasteboard's `changeCount` is still the one the session left (no drag
  has begun since, in any app — D1's rule), and every moved file is one the drag carried. Then "Keep" off removes the items, on makes them follow; anything else
  (a cancelled or copying drag followed by ⌘X ⌘V, a pane's drag or Finder's drag of the same files) is followed like any move; a copy changes nothing. The `changeCount` rule holds **while the drag is in flight too** (as `FileDrop.isOwn(urls:)`): a drag whose "ended" never reached the fan can
  not stay "in flight" and claim a later move — the next drag that begins anywhere ends it. A drop the stack cannot prove its own errs on the safe side: the items follow and stay. *Move all to… / Copy all to…* — an `NSOpenPanel` sheet (folders
  only; `DropStackFolderPicker`), then `FileOperations.paste` off the main thread for the top-most available items, journaled (`.copy` for what was copied, `.move`
  for what moved: ⌘Z), never overwrites ("name 2"). Outcome per item: arrived (→ with Keep on the item follows to its new path; off it leaves), already in the
  folder (a move: leaves, no error), failed (stays, its reason in plain words on the row and in the status line — no alert sheet), a copy never changes the
  stack. The arrivals are selected in panes showing the folder. **It is a transfer (TR1)** like every paste: `TransferCenter.begin` / `run` with
  `ops.paste(…, transfer:)` — the toolbar's ring and row with Cancel, turns with other transfers in the same folders, the quit cancels it — and the card
  says "Moving 3 items to “Dest”…" meanwhile. The journal is recorded in `finished`, inside `recordingOwnOutcome` (which holds back the follow-up of exactly
  those entries; any other move / trash meanwhile is followed), **and the outcome is applied to the stack and saved in that same `finished`** — never after
  the `await`: a ⌘Q that cancels the transfer goes on the moment it is over, and the next launch must not find moved items at their old place. A cancel keeps what it never reached in the stack, without an error ("Copied “a.txt” to
  Dest. Cancelled: 2 items not copied."). A drop of the dragged-out stack is D1's transfer: its journal entry may come minutes later, so
  `DropStackDrag.judge` keeps the moment open while the DROP's transfer runs (`dropTransferRunning`: one begun since the drag began and
  before the 6 s grace ran out — a copy that was already running, or one begun later, never stretches it).
- **Staying correct**: items follow a move / rename made in the app (an undo's too) and leave when trashed — U1's `FollowMoves.shared.register("dropstack", …)`
  in `DropStackFeature` calls `followJournalMoves` / `followTrashed` (except for the stack transfer's own entries); the drop-of-its-own-drag check reads the
  announced entry as `journal.last` (op `.move`, not a replay — the handlers are told no op). Outside the app: each source folder (≤ 24, a `DirectoryWatcher` of the store's own — the
  panes' `watchedFolders` count is untouched), app activation and volume mount / unmount trigger a debounced re-check (`lstat` off the main thread). **An item that is
  gone** (ENOENT on a mounted volume) is dimmed with "Missing — removing" for 1.8 s (`SE_DROPSTACK_LINGER_MS`, e2e only), re-checked, then dropped with a line that
  says so — an editor that replaces a file in place does not lose it; **nothing is let go while the app itself is moving files** (a TR1 transfer of
  kind `.move` is running, or an undo — `DropStackStore.aMoveIsAtWork`): across disks a move is copy → check → remove, item after item, and its
  journal entry comes only when the whole transfer is over, so the first items are gone from their old place for as long as the rest takes — they
  are moving, not deleted, and follow the moment the journal says where to (e2e `aSlowMoveToAnotherDiskIsFollowed`, on a `DriveFixture`); **an item on a volume that is not connected** (`/Volumes/<name>` is no mount point —
  missing, or a folder left behind on `/Volumes`' own device: `DropStackCheck.isMountPoint`) only looks gone: it stays,
  dimmed, "Disk not connected", and is left out of a transfer; an item the app may not look at (EACCES…) is kept.
- **Test state** `features.dropstack` (a running transfer of the stack is also in `features.transfers`): `items[{path name source state(present|missing|offline) vanishing reason isFolder}]`, `count folders summary bytes keep
  expanded busy notice{text problem} saved watched checks leftOut available roots lastAsk{mode count picked}`. Identifiers: `dropstack.card|empty|fan|count|summary|
  clear|toggle-items|list|move-all|copy-all|keep|notice`, `dropstack.row:<path>`, `dropstack.remove:<path>` (label "Remove <name> from Drop Stack"). Commands:
  `dropstack.add|move-all|copy-all|clear|keep`.
- **e2e seams (inert without `SE_E2E=1`)**: the command `dropstack.e2e-drag-cancelled` (registered only under e2e) is AppKit's "the stack drag ended and nobody
  took it" — a test's real drag session never ends by itself; the folder picker answers from `<userData>/e2e-dropstack-pick.json` (`{"path": "/folder"}`, consumed on use; absent =
  cancelled); a drop on the card goes through D1's `dragdrop.e2e-drop` with `target: {point: [x, y]}` at `dropstack.card`'s frame. **A real drag session started by a
  test never ends** (the window server owns the pointer): the drag-out tests do a real mouse drag from `dropstack.fan` (asserting what the session carries in
  `features.dragdrop.log`) and then hand the destination the drop through the seam. **`app.press` (AXPress) does not reach SwiftUI buttons inside the sidebar list under
  e2e — use `click`.** An e2e run rewrites every story's screenshots flat while the screen is locked: `git checkout -- docs/screenshots` the ones that are not yours.
  **The card makes the sidebar longer than a default-sized window** (card, Favorites, Locations, Tags): the list scrolls, as Finder's does, and a row that is
  scrolled out of view is not drawn — so it is not there for `click` / `element` either. A test that needs a row far down the sidebar (T1's last tags) first makes
  the window taller: `try await app.setWindowHeight(1000)` (E2EKit; `TagsTests.showEveryTag`). Never count on a sidebar row being on screen without it.
- **Not done here (hand checks)**: the real `NSOpenPanel`, a real drag from the fan into Finder / the Dock / Mail, VoiceOver activation of the card's buttons
  (AXPress). The screenshots `docs/screenshots/DS1-*.png` are compositor captures (review, unlocked screen).

#### Spreadsheets in the preview pane (P5: `Features/PreviewSheet`, Core `Sheet*.swift`)

A `.csv` / `.tsv` / `.tab`, `.xlsx` / `.xlsm` / `.xltx` / `.xltm` or `.ods` / `.ots` selected alone shows as a **read-only grid** (renderer `preview.sheet`, score 25): column
letters A, B, C… as the table's own header, row numbers in a gutter that stays put while the grid scrolls sideways (the scroll view's vertical **ruler**,
`RowNumberRuler`), the first row in bold when it reads as a header, numbers and dates right-aligned, **sheet tabs** under the grid for a workbook with several
visible sheets (hidden ones are skipped), a status line ("5 rows × 4 columns", or "Showing the first 200,000 rows" when a limit cut it) and, for a sheet that has
formulas, a **Values / Formulas** switch. **A formula cell shows the value the file cached (`<v>`); nothing is ever calculated** — a formula with no cached value
is an empty cell that reads `=A1+B1` in the Formulas view. The pane's rows gain "Sheets" (a workbook), "Delimiter" and "Encoding" (a text file) once the file was
read (`SheetFacts`, `@Observable`). The old binary **`.xls` is recognised but not read**: the file's icon and "Preview not available for this format." (Open is one
click below); reading it needs a BIFF reader nobody could prove here without real files — a follow-up.

- **No dependency: the formats are read in Core** (pure, `Tests/CoreTests/Sheet*`). `SheetWorkbook.open(url:format:locale:cancel:)` → `sheetNames`, then
  `table(at:cancel:)` → `SheetTable` (`rows` of `SheetCell {text, isNumeric}`, row-major and ragged; `columnCount`; `formulas` by address; `truncation`). Both block:
  call them from a `@concurrent` function (`SheetLoading`, 2 at a time through a `LIFOGate`, the pattern of `ImageDecoding`) with a `SheetCancel` — every reader asks
  it every few thousand rows / elements / 64 KB inflated, so arrowing past a workbook stops its parse (`features.preview-sheet`: `requests` = `opened` + `tables` +
  `cancelled` + `failed`, `peakInFlight` ≤ 2, `liveRenderers`).
  - `SheetCSV`: RFC 4180 and the files that exist — quoted fields with delimiters, `""` and line breaks, CRLF / LF / lone CR, ragged rows, Excel's `sep=;` line, and
    the delimiter detected from the first 40 records (`,` `;` tab `|`: the one that splits them into the same number of fields most often; `.tsv` pins the tab).
    `SheetTextDecoding`: UTF-8 (± BOM), UTF-16 (BOM or the zero-byte pattern), else Windows-1252 — a legacy export always opens. Only a regular file is opened
    (a named pipe would wait for a writer for good and hold a reading slot).
  - `SheetZip`: a small ZIP reader **internal to this lane** (central directory + one part at a time, raw DEFLATE through `compression_stream` in 64 KB pieces). P4's
    archive reader lists and extracts; this one only hands parts to the XML readers — do not merge them without need.
  - `SheetXLSX`: `workbook.xml` + its relationships (sheet names, hidden state, the 1900 / 1904 date system), `sharedStrings.xml` (rich-text runs joined, phonetic
    runs dropped), `styles.xml` → `SheetNumberFormat` (Excel's format codes translated to ICU `NumberFormatter` / `DateFormatter` patterns, so separators and month
    names are the user's locale's; built-in ids; `[h]:mm` durations; General = ten significant digits), shared formulas moved to their own cell
    (`SheetFormulaShift`). A merged range shows its top-left value (the other cells are empty in the file). A sheet is parsed when its tab is asked for; the last
    three stay in memory.
  - `SheetODS`: one pass over `content.xml`; a cell shows its stored display text (`<text:p>`), `table:formula` feeds the Formulas view, `number-…-repeated`
    counts are clamped (a file may write 2⁶³ there). A document saved with a password says so (`META-INF/manifest.xml` has `encryption-data`).
- **Limits** (`SheetLimits`; a 2 GB file is never read whole): CSV / TSV — the first **50 MB** of the file and **1,000,000 cells** (a 100,000-row export shows all
  its rows); XLSX / ODS — **200,000 cells** and **50 MB of XML** per sheet (50 MB of shared strings), 4,000,000 cells per .ods document (later sheets say "Too large to
  preview"). **The cell count is what is kept in memory**: every cell a row stores up to its last filled one (the empty ones before a value in column GR too) and
  every formula with no value — count anything new a reader keeps, or a kilobyte of repeats fills the memory. 1,000 format codes of 1,024 bytes per workbook; 200 columns drawn; a cell's text cut at 1,000 characters. A
  table that was cut says "Showing the first N rows" (`SheetTruncation`). The grid is a view-based `NSTableView` with a fixed row height: 100,000 rows cost the
  screenful that is mounted (`mountedRows` in the renderer state). Column widths fit the first 200 rows' text between 44 and 220 pt (`SheetLayout`; the user can
  drag a column wider) and never the pane. A file saved again while shown keeps the sheet and the scroll position (`restoreOffset`, applied when the new table is
  drawn — not on a timer); a read that fails gives the keyboard back to the list (`giveUpKeyboard`).
- **A hostile file** (tests: `SheetXLSXTests`, `SheetHostileTests`, e2e `xxe`):
  - **XXE / entity bombs — three layers** (`SheetXML`, the ONE way this lane parses XML): (1) `SheetXML.prolog` reads the prolog before the parser sees a byte and
    hands on only a UTF-8 / UTF-16 part with no `<!DOCTYPE` (an Office / OpenDocument part never has one); a part that declares another encoding is refused,
    because `XMLParser` honours `encoding="UTF-7"`, where a DOCTYPE cannot be seen in the bytes; (2) `XMLParser.shouldResolveExternalEntities = false`;
    (3) a delegate that stops at any entity declaration it is told about. Layer 1 exists because **`XMLParser` does not report an external entity declaration to its
    delegate while resolving is off** (measured on macOS 27: the reference and the text after it are silently dropped) — the delegate alone would show a hostile
    workbook with a hole in it instead of refusing it. Relationships with `TargetMode="External"` are never followed.
  - **ZIP bombs**: sizes are checked BEFORE inflating — a small part (workbook, relationships, styles) whose declared size is over 8 MB is refused (`tooLarge`), and
    the inflate loop stops at its limit whatever the header claims; a sheet's XML is cut at 50 MB and shows its first rows. ZIP64, more than 20,000 entries or an
    8 MB central directory are refused; an encrypted entry / an OLE container with an `.xlsx` name reads "protected with a password".
  - A cached value can be any number: a date or duration format never traps on 1e300 (outside Excel's 1900-01-01…9999-12-31 the number itself is shown).
  - Every failure is a `SheetError` with plain words (`SheetText.message(for:)`) in the middle of the pane (`preview.message`); nothing throws at the user.
- **Two traps this story fell into** (so the next table in a pane does not):
  - **Never hide an `NSRulerView` from accessibility by overriding `isAccessibilityElement` / `accessibilityChildren`**: `NSScrollView`'s own `accessibilityChildren`
    then inserts nil into an array — an Objective-C exception, and the app dies later in `swift_task_isCurrentExecutor…` (see "Never let an Objective-C exception
    unwind through Swift") the moment VoiceOver or the driver's `elements` reads the pane. Leave the ruler its `AXRuler` and give it a label.
  - **A label is read through its cell**: `preview.sheet.status`, `preview.sheet.note` and this renderer's `preview.message` set the identifier on the control AND
    its cell (`identify`), or `elements` shows an anonymous `AXStaticText`. `NSSegmentedControl.selectedSegment = n` raises for a segment it does not have (a CSV
    has no tabs): guard with `segmentCount`.
- **Test state** (`features.preview.rendererState`): `state` (`loading` / `loaded` / `failed` / `unsupported`), `format`, `sheets`, `activeSheet(Name)`, `tabsShown`,
  `rows`, `columns`, `headerRow`, `status`, `truncated(Rows|Columns)`, `formulasAvailable`, `showFormulas`, `columnLetters`, `firstRows` (12 × 12, formulas when the
  switch is on), `lastRow`, `mountedRows`, `visibleRowNumbers`, `gutterWidth`, `columnWidths`, `keyboardInGrid`, `delimiter`, `encoding`, `error`. On screen: `preview.sheet.table`, cells
  `preview.sheet.cell:<A1 address>` (the mounted ones), column headers `column:c<index>`, the tabs and the Values / Formulas switch as `AXRadioButton`s found by
  label, `preview.sheet.status`, `preview.sheet.note`. Workbooks for tests are XML strings zipped with `/usr/bin/zip` (`SheetFixtures`, `P5_PreviewSheetsTests.workbook`).

### HTML and ZIP in the preview pane (P4: `Features/PreviewHTML`, `Features/Archives`, Core `PreviewHTML/`, `Archives/`)

Two `previewRenderers` (score 20, like the image renderer) and the first operation that is not a copy: Extract.

**HTML (`preview.html`: `.html` / `.htm` / `.xhtml` or `UTType.html`; not an alias)** — the page drawn in a `WKWebView`, with a Rendered / Source
switch (`NSSegmentedControl` `preview.html.mode`; the commands `preview.html.rendered` / `preview.html.source`, no menu line, no key), the file's
address for reading (`preview.html.address`) and the note "Scripts run without a network here, and clicks are off. Open in a browser to use the page."
**Scripts run** (the owner's decision: a local page is drawn as it means to be) and the page is still **untrusted content**: nothing in it may reach
the network, read outside its own folder, reach the app, make a noise, ask the user anything, take the keyboard or outlive the preview. The rules are
in Core (`HTMLPreview`, `HTMLResourceResolver`, pure and unit-tested); the walls:
1. **An own scheme instead of `file://`**: the page is `se-preview://local/<abs path>?v=<mtime>`, answered by `HTMLSchemeHandler` through
   `HTMLResourceResolver` — the document, and pictures / style sheets / `.js` / `.mjs` / fonts **under the page's own folder** (after `realpath`: a
   symlink that leads out is refused, 403), nothing else, ≤ 16 MiB each, four reads at a time and at most 2,000 files / 256 MiB per showing (a script
   can ask for ever). No file URL, no read access to a folder, **no bridge**: no script message handler is ever added.
2. **A Content-Security-Policy header on the document**: inline scripts, the folder's script files, `eval` and WebAssembly (they change what code runs,
   not what it can reach; a `.wasm` file cannot be fetched); `connect-src 'none'` (no `fetch`, XHR, WebSocket, EventSource, beacon), no frame,
   worker, object, media, form or `<base>`; and `sandbox allow-scripts` **without** `allow-same-origin` — an origin of its own with no storage, no
   service worker, no way into a frame it makes, no pop-up, dialog, download or top navigation. Never add `allow-same-origin`: a `srcdoc` frame would
   then hand out a `speechSynthesis` that the guard script has not touched (measured).
3. **A content rule list** (`HTMLRuleList`, compiled once): blocks every `http(s)`, `ws(s)`, `ftp` and `file` load. The CSP does not stop
   `<link rel="preconnect">` (measured), so the page is **not drawn without it** (fail closed: "This page can’t be previewed here…"). **WebKit's
   `url-filter` has no alternation**: `^(https?|wss?)://` silently fails to compile — one rule per scheme (a Core test guards it).
4. **A non-persistent data store with a black-hole proxy** (`HTMLBlackHole`: a SOCKS proxy on a loopback port the app holds bound and never listens
   on, `allowFailover = false`). Loopback addresses bypass a proxy (measured), so it is the last wall, not the first.
5. **The navigation delegate** (`HTMLWebGuard`): exactly ONE navigation is allowed — the document it was asked to load; every other one (a link,
   `location =`, `form.submit()`, a meta refresh, `mailto:` or another app's scheme, a download) is cancelled and counted (`allowed`,
   `blocked[{url, reason}]`, `popupsBlocked`). Dialog, open-panel and capture requests are answered "no" without showing anything.
6. **What goes around all of those** (`HTMLLockdown` + `HTMLPreview.guardScript`, a user script in every frame before the page's own):
   - **WebRTC sends UDP past CSP, rule list and proxy** (measured; e2e proves it with a UDP listener): switched off by preference, and its names
     removed by the guard script; speculative connections, WebTransport, shared and service workers are switched off too.
   - **Sound**: the page is muted and WebAudio is off; **speech has no setting** — the guard script makes `SpeechSynthesis.prototype.speak` do nothing.
   - Location, camera and microphone, passkeys, notifications, clipboard, printing, `window.focus`: taken away.
   - The guard script also stands in for `localStorage` / `sessionStorage` / `document.cookie` (in memory), which the sandbox answers with an
     exception that would stop an ordinary page's script halfway.
   The preference and feature switches are SPI reached by name, each asked for first: after a macOS update run the P4 e2e suite.
7. **The page takes no click, no key and not the keyboard**: `PreviewWebView` ignores input (measured: WebKit opens a connection to a link's server
   the moment the link is clicked, BEFORE the policy delegate is asked), and **`BrowserWindow.makeFirstResponder` refuses it** — `focus()` or an
   `autofocus` field makes WebKit call that, whatever `acceptsFirstResponder` says. Scrolling works; keys go on to the file list. No menu, no drops,
   no link preview, no magnification.
8. **The process ends with the preview** (`HTMLLockdown.end`, `_killWebContentProcessAndResetState`): letting go of a `WKWebView` does **not** stop a
   `while (true)` — its process keeps a core busy for as long as the app runs (measured). Every reload, new selection and closed pane ends it. A
   looping page leaves the app responsive; anything added here must never wait for the web view.

Also: the web view is made only after the selection has rested 120 ms (arrowing through a folder of pages makes one web view, not one per page —
`features.preview-html.webViewsMade` / `liveWebViews`), a document over 8 MiB is not rendered ("too big", its Source still shows), an edit on disk
draws the page again in a new web view, in the mode the user chose. **Source is the text preview's own view** (`TextPreviewViewController` as a child:
colours, line numbers, P2's limits and Find — it reaches Find in Preview through `PreviewTextHosting`, the protocol for any renderer that shows text
inside itself). A page wholly inside `<template>` is blank, as in a browser. **Dark mode**: the web view follows the app's appearance and never forces
colours — a page that sets none is drawn on WebKit's white canvas (black on white, readable) inside the pane's dark card, and a page that declares
`color-scheme: light dark` goes dark. A small page is laid out up to 1280 pt wide and scaled to the pane, never below 60 % (`HTMLPreview.layout`).
Under e2e `SE_HTML_WALLS_OFF` / `SE_HTML_PROXY_PORT` (table above) take walls away; the renderer's `testState` says what happened (`javaScript`,
`persistentStore`, `ruleList`, `policy`, `proxied`, `allowed`, `blocked`, `requests`, `served[{path, status, reason}]`, `processIdentifier`,
`firstResponder`, `title`, `url`, `pageBackground`, `scale`, `mode`, `state`, `sourceState`, `source`, `sourceView`, `note`, `message`). A test reads
what a page's scripts found from its `title`. **A test of "nothing leaves" needs something that listens**: `LoopbackListener` and `DatagramListener`
(`Tests/E2ETests/P4_Fixtures.swift`), and `theDelegateAlone` / `peerConnection` prove they hear once the walls are off.
Residual, by hand only: VoiceOver's "press" on a link to a *loopback* address may still cause that bare TCP connect (no request, no data); a script
that loops burns one core for as long as its file stays selected.

**ZIP (`preview.archive`: `ZipNames.extensions` — zip, jar, war, ear, apk, ipa, epub, xpi, crx, nupkg, whl)** — the contents as a tree
(`ZipPreviewViewController`, an `NSOutlineView`: Name + Size, folders first, a lone top folder shown open), "Inside the archive (not extracted)",
the item count, the totals or the selected row's facts, and the buttons Extract Here / Extract To…. **Nothing is extracted to look**: Core's own
reader (`ZipReader`, pure Swift, no dependency) reads only the central directory at the END of the file — ZIP64, a stub in front (self-extracting),
cp437 and UTF-8 names, DOS and extended timestamps, an archive comment; a 3 GB archive costs its table of contents. `ZipPreviewLoader.entryCap` =
10,000 entries, then "and N more" (`preview.archive.more`); `ZipTree.itemCount` counts the tree's rows (a folder only implied by a path counts too)
plus the cut rest. `__MACOSX/` and `._*` are neither shown, counted nor extracted. A file that is not a ZIP, or a damaged one, is one plain sentence
(`ArchiveText.previewMessage`). Why not `ditto` / `unzip`: no progress, no cancel, and a second parser that may read a hostile archive differently
from the listing.
- **Extract** (`archive.extract-here` / `archive.extract-to`: File menu lines with `menuHidden`, the right-click menu's `archive.ctx.*` in
  `ContextMenuGroup.file` after Rename — where Compress goes —, and the pane's buttons, which run the same commands): `ArchiveExtractRunner` →
  `TransferCenter.run(…, measure: false)` (kind `.extract`: "Extracting 1 item to “Downloads”"; the byte total is the archive's own sizes, so there
  is no pre-walk — the new `measure:` flag) → `FileOperations.extract(_:into:transfer:)` → `journal.record(.extract, …)` → the new folder is selected
  (Extract Here). Several archives are several transfers, one journal entry each. Extract To… asks for a folder with an open panel (under e2e the
  answer is read from `<SE_USER_DATA>/e2e-extract-pick.json`: `{"path": …}` or `{"cancel": true}`; `features.archives.pickerAsked` / `pickerStart` / `pickerAnswer`).
- **Never overwrites, always ONE new folder**: an archive with a lone top-level folder lands as that folder, anything else as a folder named after
  the archive; a taken name becomes "site 2" (F1's `land`, an exclusive rename). The work happens in F1's hidden staging folder beside the target
  (`beginStaging` / `endStaging` / `land` are internal now for it), so a cancel, a bad CRC or a full disk leaves nothing, and nothing shows under its
  name before it is whole.
- **Zip-slip safe, twice**: `ZipExtractor.plan` judges the WHOLE archive before the first byte is written (`ZipPaths`: no absolute path, no `..`,
  no NUL, no entry written through a link the archive makes, no link whose target is absolute, climbs out or runs through another link) and refuses
  it whole — "“../evil.txt” would be written outside the folder it is extracted into, so nothing was extracted."; and the writer opens every path
  component with `openat(O_NOFOLLOW)` and files with `O_EXCL`, so even a fooled plan cannot follow a link. The links are walked **again on disk**
  once written (`verifyLinks`), because **APFS compares names by full case folding** (`ﬁ` = `fi`, `ß` = `ss`, `ſ` = `s`; `lowercased()` does not —
  compare names with `folding(options: .caseInsensitive)`). With a lone top folder the extracted folder is THAT folder: a link may not leave it even
  to come back (it may land as "name 2" beside the user's "name"). Also refused in words: encrypted entries, methods other than stored / deflate, a
  wrong CRC or size, a path deeper than 128 folders or longer than 1,024 bytes, more than 100,000 links, not enough room (checked first; on a volume
  where "available for important usage" is 0 — USB sticks, shares — the plain free number counts).
- **A download stays a download**: the archive's `com.apple.quarantine` is put on every file and folder that comes out (Gatekeeper). Modes are never
  setuid and never writable by group or others; dates and inward links are kept; other extended attributes are not (the `._` files are skipped).
- **An archive's numbers are claims**: sizes are summed with `ZipSizes.add` (ZIP64 can say anything — a plain `+` traps), and the preview's tree is
  at most `ZipTree.depthLimit` (32) levels, the rest of a deeper path being one row (it is built and walked by recursion). A cut list shows no totals.
- **Seams**: `features.archives` (`listings`, `listingsCancelled`, `liveRenderers`, `extractionsStarted` / `Finished` / `Cancelled`, the picker), the
  renderer's `testState` (`state`, `items`, `total`, `shown`, `truncated`, `header`, `count`, `detail`, `more`, `message`, `buttons`, `rowCount`,
  `rows[{name, id, depth, folder, size, expanded}]` (first 300), `selected`), rows are `archive.row:<path in archive>`, sizes `archive.size:<path>`.
  `ZipWriter` (`P4_Fixtures.swift`) and Core's `ZipBuilder` write archives byte by byte — that is how the hostile ones are made; no test shells out to `zip`.
  **A label's accessibility identifier must also go on its cell** (`label.cell?.setAccessibilityIdentifier`) or the driver finds the element with an empty text.
- I2 (compress) adds its line next to Extract in `ContextMenuGroup.file` and can reuse `TransferKind` / `measure:` the same way; a tar / 7z story adds
  a reader beside `ZipReader` and keeps `ZipTree` + the extractor's plan-then-write shape.

**Pages a browser draws as nothing (`HTMLStage`, Core).** The scheme handler rewrites the document it serves (never the file): a
`<template>`-only fragment is unwrapped; a video composition index (`data-composition-src`) gets the scenes that start at 0 s, each
with its own container name (all are `#root`) and without caption layers. A captions file opened by itself keeps its script (it may build the lines), and a still
whose every text starts hidden shows the first one. A 3js-timelapse `preview.html` (an empty harness) is sent the `FILES` of the
`index.html` next to it, as that page would, for three seconds of frames; its runtime must sit in the same folder. A composition (`data-composition-id`) is a still: its
scripts are removed and a small fit script scales its canvas with a CSS transform (`pageZoom` stops at WebKit's minimum text size).
A loaded page that is one flat colour says why under the card (`preview-html.blank`, `.staged` in the test state).

### Settings (K2: `Features/Settings`, `Shell/SettingsWindowController`, Core `Preferences.swift`)

- The window is the system's: `NSTabViewController` in `.toolbar` style, one tab per `settingsPanes`, each a stock SwiftUI `Form`
  in the column style; its title stays "Settings" (Finder keeps its own name too). Minimise and zoom are dimmed. The window handles
  ⌘W itself (Close Window belongs to a browser window and is dimmed while none is open).
- **A choice out of several is a pop-up, as in Finder's settings**: `SettingsPopUp`, the AppKit `NSPopUpButton` (a SwiftUI menu
  `Picker` draws its own, which the driver cannot read or choose from). "New windows open" lists Current folder, Home folder,
  the chosen folder (with its icon), a separator and "Other…", which asks for a folder; Cancel leaves the choice as it was.
- `AppPreferences` (Core, namespace `preferences`) = `{newWindows: current|home|folder, newTabs: desktop|current|home|windows, folder, defaultView, showHidden,
  hiddenSections}`; a field that cannot be read is its default, and the defaults are what the app did before. `PreferencesStore.shared`
  is the one `@Observable` copy. The Drop Stack's card is NOT in it: its checkbox drives `DropStackVisibility` (DS2).
- **A window or tab that names no folder opens through `WindowManager.newTab(from:)` / `.newWindow(from:)`** (⌘T, the tab bar's "+",
  ⌘N, a Dock click with no window) — never `openInNewTab(ctx.path)`. A chosen folder is stat'ed off the main thread first (so
  that window opens a turn later); gone = the current folder, with the reason in R1's notice (`VanishedHostController.show`).
  Opening a folder by name ("Open in New Tab", a Dock drop) ignores the setting.
- **A new tab opens on the Desktop, as the LAST tab, and shows (TB4)**: "New tabs open" (`settings.new-tabs`, `AppPreferences.newTabs`, default
  `desktop`, also for a file from before the choice) is a setting of its own; `windows` = whatever "New windows open" says. `openTab(…, last: true)`
  is only for ⌘T / "+"; a folder opened in a tab by name goes right after the tab it came from. No Desktop folder = the current folder + the notice.
- **Default view** (`nil` = the view of the pane it is opened from) is applied in `WindowManager.model(at:like:)`, so to every new
  window and tab; open tabs keep theirs, and a folder's own remembered view (V1) still wins.
- **Show hidden files** sets the flag of every open pane at once and of windows with no pane to copy; ⇧⌘. stays per pane.
- **A sidebar section** that can be switched off has `isOff: { !PreferencesStore.shared.preferences.showsSection("<id>") }` and a
  checkbox in `SidebarSettingsView`. Favorites is always there.
- X8 adds `takesOverFinderFolders` to `AppPreferences` and two rows at the end of General (see "Desktop and Finder folders → Super Explorer (X8)").
- Test seam (`SE_E2E=1`): the folder panel is the file `<SE_USER_DATA>/e2e-settings-pick.json` (`{"path": …}`; none = Cancel).
  `features.settings` reports the values, `folderMissing`, `folderAsks`, `isOpen`, `windowNumber` (drive it with `app.overlay(n)`:
  pop-ups with `.popUp(identifier:pick:)`; close it with ⌘W sent to that window — the driver's `menu` acts for the browser window).
- **Show in Finder → Super Explorer (X7: `Features/FileViewer`, Core `FileViewerSetting`).** The checkbox **Use Super Explorer for “Show in Finder”** (Settings ▸
  General, under Show hidden files; `settings.file-viewer`, off by default) makes the app the Mac's file viewer: the user's **global** `NSFileViewer`
  preference (`CFPreferencesSetValue("NSFileViewer", …, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)` + synchronize —
  what `defaults write -g NSFileViewer -string <id>` does; ForkLift and Path Finder use the same key) becomes `Bundle.main.bundleIdentifier`, never a typed
  string (outside a bundle — a bare `swift run` binary — there is none: the box is disabled and nothing is written). Another app's Show / Reveal in Finder (`NSWorkspace.activateFileViewerSelecting` / `selectFile(_:inFileViewerRootedAtPath:)`) then comes to
  Super Explorer through R1's `application(_:open:)`: a tab on the file's folder, the file selected. Making an app the default for *folders* is locked on
  macOS 27 (`LSSetDefaultRoleHandlerForContentType` / `NSWorkspace.setDefaultApplication` return -50 for `public.folder`), and the Desktop opens folders
  by itself — so the footnote says folders opened on the Desktop or in Finder still open in Finder.
  - **The rules are Core's `FileViewerSetting(ownID:current:)`** (pure, `FileViewerSettingTests`): no key, a blank one or `com.apple.finder` = Finder; our id
    (case-insensitive) = us = the checkbox is on; anything else = another app (`otherID`). Tick = `.set(ownID)` over whoever had it; **untick = `.remove`
    only while the key still names Super Explorer** — another app's value is never removed or overwritten (`FileViewerStore.set(on:)` reads the preference
    afresh before it decides, so a change made since the box was drawn counts).
  - **The box shows the real state**, read (never remembered) when the General pane appears (`onAppear`), when the Settings window is shown
    (`willShow`) and when the app becomes active (`didBecomeActive`; `defaults write/delete -g NSFileViewer` in Terminal, or ForkLift taking it). When another
    app holds it the box is off and a line says "Now: ForkLift" (`settings.file-viewer-now`; the app's name from `urlForApplication(withBundleIdentifier:)`'s
    `CFBundleDisplayName` / `CFBundleName`, the bundle identifier when no such app is installed).
  - **Test seam (STRICT — the developer's real Mac is never touched):** under `SE_E2E=1` the store never reads or writes the real global domain. The file
    `<SE_USER_DATA>/e2e-file-viewer.json` (`{"NSFileViewer": "<id>"}`; **absent = no value**, an untick deletes it) stands in for it, and
    `features.fileViewer` = `{ownID, value, owner: finder|us|other, isOn, otherID, otherName, source: file|system, reads, writes}`. A test seeds the file, then
    says "the app came forward" with the command `access.e2e-app-activated`. **Never deliver a reveal/open by bundle identifier in a test** (the installed app
    and every dev build share it; Launch Services would hand it to the developer's running copy): use R1's `open-from-outside.e2e-deliver`.
    Tests: `Tests/E2ETests/X7_ShowInFinderTests.swift`.
    The app's OWN "Show in Finder" (preview More… ▸ Show in Finder) never takes this route: it goes to Finder directly (`FinderReveal`, see X8), or it would return here.
  - **Findings (measured on macOS 27.2.1 with a copy of the app under a unique bundle identifier and a helper that calls `NSWorkspace` — the helper's
    `-NSFileViewer <id>` argument-domain override, and for the live check the real key set for a second and deleted again):**
    (1) *Running apps pick the change up at once.* A helper process started BEFORE `defaults write -g NSFileViewer <id>` sent its reveal to the new app, and
    its effective value followed `write` and `delete` within half a second — so there is no "reopen the app" sentence in the footnote. (A client that
    caches the key itself could still differ; only an AppKit client was measured.)
    (2) *A reveal is not distinguishable from an open.* `selectFile`, `activateFileViewerSelecting`, of a file and of a folder, all arrive as
    `aevt/odoc` with the direct object a `bmrk` bookmark and `aapd:1` — byte for byte the event `open -a <app> <file>` sends (the attributes differ only
    in the sender's pid). So a revealed **folder** opens the folder itself (R1's rule), not its parent with the folder selected as Finder does; a revealed
    file opens its folder with the file selected, which is what matters. To re-measure: log `NSAppleEventManager.shared().currentAppleEvent` in
    `OpenFromOutside.receive` (a temporary line), run a copy of the app with another `CFBundleIdentifier` (re-signed ad hoc), and point the helper at it.

### Terminal (TM1: `Features/Terminal`, Core `Terminal/`, `Vendor/SwiftTerm`)

A terminal is **a pane whose `viewMode` is `"terminal"`** (a pane's shells can be split, see TM3 below) (`PaneViewMode.terminal`, a hidden `ViewContribution`); the pane's `path` is the
folder its shell is in, so splits, the session file and the pane header work on it unchanged. SP1's layouts are the only layout there is.

- **A terminal pane shows no files** (`PaneState.listsFolder`). `BrowserModel.navigate` (not `replace:`), back / forward / up, view mode,
  sort, hidden files, search and tags asked of a terminal pane go to the file pane beside it (`TabState.filePane(near:)`; a tab of only
  terminals gets a list on the left). `replace: true` (a vanished folder, an ejected disk) only relabels it. Its `PaneEntries` follow the folder's listing for that (`loadState`) but
  have no `entries`: the files are not sorted for a pane that shows none (X28). **Ask `listsFolder` before a
  new feature treats the active pane as a folder view** (New Folder, Paste, the launcher bar and the folder view / sort memories do).
  A feature that keeps something under a pane id **before** it calls the model (the sidebar's tags and groups) asks
  `BrowserModel.revealFilePane(near:)` for the pane first: the model's own redirect comes too late for what was filed under a terminal.
- **Where it opens** (TM4, `TabState.placeTerminal` → `TerminalPlacement`): **no file pane is ever replaced, moved or given another folder or view.**
  One pane → Split Right, the new pane is the terminal; **fewer than four panes → the tab grows by one pane** for it (two panes become the grid of
  three — `.quad` with 3 panes: the two stay on top in their order, the terminal spans the bottom — three become four); four panes with a terminal →
  no pane is made: the nearest terminal pane (the origin itself when it is one) becomes active and `TerminalActions.arrive` splits **a new shell** into
  it (Split Right of its focused shell, started in the requested folder, TM3's 160 × 80 pt minimum applies — refused = just the active terminal, the
  quiet beep, `refusedSplits`); **four file panes and no terminal → `.noRoom`**: nothing changes, a quiet beep (not under e2e), a stock
  `FileOpAlerts` sheet "All four panes are in use. Close one to open a terminal." (the app has no toast; `features.fileops.alert`,
  `fileops.alert.button-1` dismisses it) and `features.terminal.refusedOpens` counts it. The terminal's partner is the file pane it was opened from
  (TM2). ⌃` goes between the files and the tab's terminal; "Open Terminal Here" on a folder (right-click, the path bar's crumb) uses a terminal already
  in that folder, else places one. Tests: Core `TerminalPlacementTests`, e2e `TM4_TerminalPlacementTests`.
- **The shell** (`ShellProcess`: our own `forkpty`, not SwiftTerm's `LocalProcess`, which only sends SIGTERM — interactive zsh ignores it):
  a login shell (`$SHELL`, else zsh), environment in Core `ShellLaunch`. Ending it sends SIGHUP to **its own process group** (never by
  name), closes the pty, SIGKILL after 2 s; `exit` closes the pane. `TerminalSession` owns screen + shell **by shell id** (TM3; a pane that was never split has one shell, with the pane's id), outside the view
  controller; the `terminal.host` overlay ends those whose pane is gone or whose window closes. The pane follows the shell's `cd`
  (`proc_pidinfo`, after output settles) and tells the header through `BrowserModel.setTerminalFolder`.
- **Every path that ends a terminal from outside goes through `TerminalCloseGuard`** (TM2): the header's ✕ and View ▸ Split ▸
  Close Pane and a smaller layout through `whenAllowed(ending:on:)`, ⇧⌘W and the red button through `closeWindow(of:)`, ⌘W and a
  tab's ✕ through `windowShouldClose`, quit through `shouldTerminate`. A new way to close a pane, tab or window calls it too —
  `model.closePane` / `closeTerminal` / `setLayout` and `window.close()` ask nothing. Busy = a foreground job, or (zsh) a command
  line that runs while no line editor has the terminal (`read`, a loop); background and stopped jobs do not count (Hap's E19.4).
  A logout or shutdown is never held back; a second ⌘Q is "Close" (AppKit takes the sheet down with `.abort`, which the guard
  reads — its alerts set `preventsApplicationTerminationWhenModal = false`, or AppKit would refuse to quit under them).
- **Pairs and following** (TM2, Core `TerminalFollow` / `ShellIntegration`): a terminal follows its `partner` (the file pane it was
  opened from), else the nearest file pane nobody has — dealt for the whole tab at once (`TabState.followTarget`), so two
  terminals never follow one pane; ask it, never pick a pane yourself. **zsh is never typed into**: it gets a key of our own
  (`ESC[5733~<folder>ESC[201~`) and its widget runs `cd` only at an empty first line. bash is typed into only at a primary prompt
  with nothing typed since. Both only while the line editor has the terminal (`ShellProcess.readsWholeLines` is false) and no
  foreground job; a move that cannot be told now is not made up for later. Never send a shell anything else on your own.
- **Keys**: the view is a `RawKeyResponder` — `KeyRouter` routes only ⌘ chords and ⌃Tab past it, so Space, Tab and ⌃C are the shell's.
  ⌘K / ⌘← / ⌘→ / ⌘⌫ / ⌥← / ⌥→ / ⌥⌦ are Core `TerminalKeys`; ⌘C ⌘V ⌘A are the Edit menu's. A drop or a paste of files types Core
  `TerminalText.paths` (quoted, no Return). Copy / paste use `ClipboardState`'s pasteboard. A program cannot read or set the clipboard.
  **Selecting never copies (TM10, Core `TerminalCopy`)**; ⌘C does, and ⌃C while the terminal has something selected (the selection goes, so the next ⌃C interrupts). A program that has the
  mouse selects by itself and the terminal has no selection: ⌘C is then sent to it as the kitty protocol's key (`ESC[99;9u`), only when it asked for that protocol, else Copy is dimmed. **Claude Code's
  full screen copies on select by itself, with `pbcopy`** (measured on 2.1.358; OSC 52 is ignored here): the app cannot stop that, its own `/config` ▸ Copy on select (`copyOnSelect` in `~/.claude.json`, not `settings.json`) does. State `programCopies`.
  **A selection lives through output (TM11, `TerminalPaneView.show(_:)`; the shell's output goes through it, never `feed`)**: SwiftTerm drops it at every output unless `allowMouseReporting` is
  off, so it is off for just that call — not while a program has the mouse, whose own selection comes first — and the selection goes when its text is no longer what was selected.
  **⌘V with only a picture on the clipboard** (a screenshot) types nothing: a program that asked for bracketed pastes is sent an EMPTY
  one (`TerminalText.picturePaste`, what iTerm2 sends) and reads the picture itself — Claude Code attaches it, as for its own ⌃V
  (measured: an empty paste gives "[Image #1]"); anybody else is sent nothing. Text beside the picture is a paste of text. State `picturePastes`.
- **A terminal that does not show is hardly painted** (X28, Core `ScreenDrawing`, used by `TerminalPaneView.setNeedsDisplay`). AppKit paints a tab behind another one like the one in
  front: an agent at work there had every line drawn, 95 % of what it cost the app (twelve agents in twelve tabs: 64 % of a core before, 25 % now). A screen that does not show is painted at most
  every 2 s (so ⇧⌘\'s overview is never older than that), and everything that was left out is painted in the turn it shows again. Its output is still read and parsed at
  once — text, title and activity are never behind. State per terminal: `shown`, `painted` (the screen shows what the terminal holds), `paintings`.
- **Preview** stays away while the tab has a terminal; ⇧⌘P brings it for that tab without changing the saved wish.
- **SwiftTerm 1.21.0 is vendored** (`Vendor/SwiftTerm/Package.swift` says why: its Metal shader needs the separately downloaded Metal
  toolchain). Its sources are upstream's: do not edit or format them. Licence in `Resources/ThirdPartyNotices.txt`, copied by `make app`.
- **Tests**: `state.features.terminal.terminals[]` (pid, running, columns, rows, folder, title, focused, text, screen, insertion,
  selection). Launch with a fixture `home:` holding a `.zshrc` whose `PROMPT` names no user or host, and `env: ["SHELL": "/bin/zsh"]`.
  Under `SE_E2E=1` a quit is never held back, so a test's own `quit()` always works; **`SE_E2E_CONFIRM_QUIT=1`** makes ⌘Q ask
  as it does for the user.

**Split the terminal as often as you like (TM3: `Features/Terminal/TerminalSplitHostView.swift`, Core `Terminal/TerminalSplitTree.swift` + `TerminalShells.swift`).**
The tab's layout (SP1: one, two or four panes) is untouched; **one terminal pane holds a tree of shells**. A leaf is a shell, a split puts two
halves side by side (`columns`) or stacked (`rows`) with a `share` (0…1, the first half's); every split is a real login shell in the folder of
the shell it was split from, and there is **no count limit** — only a size one: a shell keeps at least **160 × 80 pt** (about 22 columns × 5 rows
of the 12 pt text, the least in which a prompt, a command and its answer still read), so a split that would leave less is refused with a quiet
beep (nothing under e2e; `state.features.terminal.refusedSplits` counts them) — `TerminalSplitLimits.canSplit`.
- **Ids.** `TerminalShellID`. The pane's first shell has the pane's id (`TerminalShellID(pane:)`), so TM1 / TM2 (follow, partner, `terminals[]`)
  read unchanged; the others get new ids. `PaneState.terminalSplit` (`TerminalSplit`: tree, `focused`, `primary`, `folders` of the non-primary
  shells) is `nil` = one shell, exactly TM1's pane. `PaneState.shells` (reading order) / `primaryShell` / `focusedShell` / `folder(ofShell:)` read it;
  the changes are `BrowserModel.splitTerminalShell / closeTerminalShell / focusTerminalShell / setTerminalShellFolder / setTerminalSplitShare /
  equalizeTerminalShells` (a new way to end a shell goes through them). `TerminalSession` is keyed by shell id (`TerminalSession.all[shellID]`,
  `sessions(inPane:)`); the host overlay ends those whose shell is no longer in any pane.
- **The tree** (`TerminalSplitTree`, pure, `TerminalSplitTests`): `splitting` (new shell = second half, focused), `closing` (the sibling takes the room;
  `successor` = the shell that lay next to it gets the keyboard), `next` / `previous` (reading order, wrapping), `neighbour(of:_:)` (left / right / up /
  down by the shares, no wrapping), `settingShare(at:)` with `clampedShare` (each half keeps what `minimumSize` says it needs; four decimals),
  `equalized()` (a run of splits along one axis shares by shell count: three side by side get a third each). Everything that walks it is
  iterative; a damaged saved tree (unknown axis, a shell twice, more than 512 shells, deeper than 128) decodes to **one shell**, never a crash.
- **The primary shell.** Only the pane's primary shell follows the file pane beside it and reports its folder as the pane's `path` (TM2); every other shell only
  reports its own folder (`folders`) and is never typed into (zsh is never typed into, as before). **When the primary shell is closed while others live, the first
  of the others in reading order becomes the primary**: the pane's `path` becomes its folder and it starts following from where it stands
  (`TerminalSession.primaryChanged`). A pane whose only shell is not the pane-id one keeps a one-leaf `terminalSplit`; a restored session renames
  the primary back to the pane's (new) id.
- **The view** (`TerminalSplitHostView`, hosted by `TerminalViewController`): **stock `NSSplitView`s with thin dividers** (SP1's `DividerSplitView`), **the tab
  owns the positions**: every layout puts each divider back at the tree's share (`place`), a drag writes it back on mouse-up (`onShare` → model → session),
  double-click = 50 / 50, VoiceOver's `setPosition` is adopted. Clicking a shell, or anything that gives its screen the keyboard, makes it the focused shell
  (KVO on `firstResponder`, not while the window is being put on screen); a changed focus, or a closed shell, gives the keyboard to the focused shell when it was in this pane.
  The focused shell has a 2 pt frame in the system focus-ring colour (`TerminalShellMarker`, grey while the pane is not the active one), only while there are
  several. **The window's minimum size grows with the shells**, SP1's decision: `PaneState.minimumPaneSize` (the tree's `minimumSize` + the 28 pt strip, never under 240 × 160) → `TabState.paneMinimums()` → `SplitGridView.paneMinimums` (`SplitMetrics.minimumSize(of:dividerThickness:pane:)` for `NSWindow.minSize` / `growIfTooSmall`, `SplitMetrics.sides` and `SplitRatio`'s `first:`/`second:` overloads for the dividers and their keys, `PreviewPaneViewController.panesMinimum`); a window made smaller by code is grown back.
- **Ways to split.** View ▸ **Terminal** ▸ Split Terminal Right **⌃⌘\**, Split Terminal Down **⌃⌘-**, Close Terminal Split **⌃⌘W**, Next / Previous Terminal Split
  **⌃⌘]** / **⌃⌘[**, Go to Terminal Split on the Left / Right / Above / Below **⌃⌘ + arrows**, Equalize Terminal Splits **⌃⌘=**; the same split lines (with their keys)
  in the terminal's right-click menu; two small SF Symbol buttons in the terminal's strip (`terminal.header-split-right:N` / `…-down:N`; the strip is shown for a
  lone terminal too). **Why these keys:** none is Finder's and none is in the registry — iTerm's ⌘D / ⇧⌘D are Finder's Duplicate / Go to Desktop, ⌥⌘ ← → are SP1's
  next / previous PANE, ⌃⌥⌘ arrows move SP1's dividers; ⌃⌘ is the app's own pair (⌃⌘1–4, ⌃⌘T / A / G / I) and the key looks like the divider the split makes (`\` a
  vertical line, `-` a horizontal one), `]` / `[` walk forward / back as ⌘] / ⌘[ do. Every one has ⌘, so it reaches the menu from the terminal view; plain keys and ⌃-letters stay the shell's.
- **Closing.** `exit` closes only that shell (the sibling takes its room; the keyboard goes to the shell that lay next to it); the last shell's exit closes the pane as TM1's. Every
  path that ends shells goes through `TerminalCloseGuard`, which now looks at **every shell of the pane**: the pane's ✕, a smaller layout (`whenAllowed(ending:)`, Core
  `TabState.shells(ofPanes:)` / `shellsEnded(by:)`), the window, the tab and quitting count all shells; closing one split (`whenAllowed(endingShells:in:)`) asks about that shell
  only. The question names how many are busy ("2 terminals are still running commands.").
- **Session.** `SessionPane.terminalSplit` (the tree with its shares, the focused shell, each non-primary shell's folder; the primary's is the pane's `path`; ids are labels —
  `TerminalSplit.restoring` gives every shell a fresh id and the primary the pane's). Absent = one shell, so older files read unchanged. Shells restart in their folders (a folder that is gone → its nearest parent).
- **Test state.** `state.features.terminal`: `terminals[]` (one per shell, in reading order per pane) gained `paneID`, `shellID`, `primary`, `modelFocus`, `frame` (window coordinates, top-left); `splits[]`
  per terminal pane = `{ pane, shells[], count, focused, primary, tree (nested {shell} / {axis, share, first, second}), dividers[{path, axis, share, shown, x, yFromTop}], markVisible, markColor, frames }`;
  `refusedSplits`. Tests: Core `TerminalSplitTests` (tree, shells, session, guard rules); e2e `TM3_TerminalSplitTests` (six shells each with its own output, focus by click and keys, menus, buttons, right-click,
  exit, busy questions, dividers, the minimum, follow / primary, relaunch, screenshots `TM3-terminal-splits[-dark].png`). A test needing many shells makes the terminal the only pane first (`ctrl+cmd+1`): a split needs a shell of ≥ 321 pt (≥ 161 pt high) to share.
- **Known limits (hand check).** A shell can be a half pixel under 160 pt at the window's minimum size (a split of it is then refused); a terminal tab's shells in the background keep running as before; the focus colour under Increase Contrast was not looked at by hand.

### Saved terminal setups in the footer (TM5: `Features/TerminalSetups`, Core `Terminal/TerminalSetups.swift`)

A **setup** is a tab's layout and folders saved by name: the layout and divider shares, each file pane's folder / view mode / sort / hidden flag, and each terminal pane
with its TM3 split tree, shares and each shell's folder. Shells start fresh as login shells; **the only things ever started in them are the dev server or agent that ran there (TM12, below)**.

- **Store.** Core `TerminalSetups` (`{version, items[{id, name, tab: SessionTab}]}`) in `<settings>/terminal-setups.json` (settings key `terminal-setups`), via `AppServices.settings`.
  It reuses Session.swift's tab encoding; a damaged file, another version or a bad item reads as no setups / skips that item; max 100 setups, names ≤ 60 characters, whitespace
  collapsed, a blank name is refused. `TabState.setupSnapshot` (no history or selection), `TabState.init?(restoringSetup:)` (fresh pane and shell ids, sets `setupID`), `TabState.becoming(_:)`
  (Open Here: keeps the tab id and the i-th file pane with its history, navigates it, replaces the terminals), `TabState.panesEnded(becoming:)`.
- **The tab remembers its setup.** `TabState.setupID` / `SessionTab.setupID` (absent in old session files = no setup). Open in New Tab / Open Here set it; Save and Update set it on the tab.
- **The footer.** One AppKit strip (`TerminalSetupStripView`: stock recessed `NSButton`s, SF Symbols, a mini `NSProgressIndicator` for busy) as the status item `status.terminal-setups`
  (centre, order 5, before the crumbs). It takes at most its natural width (`sizeThatFits`), so the left and right items keep theirs; `StatusBarSeams.centerContent` tells `StatusFit`
  the centre is used. Core `TerminalSetupChipFit.visible` picks which chips fit (the tab's own chip always stays); the rest are in the » menu. The Save Setup button is shown while the
  active tab has a terminal and no setup. No shortcut is bound (View ▸ Terminal ▸ Save Setup…, group 44).
- **Live.** `TerminalSetupsModel` (@Observable singleton) refreshes on `.terminalActivityDidSettle` (posted by `TerminalSession` when output settles, a prompt / command mark or a status
  report arrives or a shell ends; coalesced 150 ms), when another window or tab comes to the front, and, only while some tab has a terminal, a 1 s timer. What a chip shows is TM6's
  `TerminalActivity` (below) — **not** `TerminalSession.isBusy` / `runningCommand`, which stay the question before closing (a program resting at its own prompt still runs).
- **Clicks.** Open in this tab: only `TerminalActions.focus` of its terminal. Open in another tab / window (TM7): `TerminalSetupActions.goTo` — `WindowManager.show` and the keyboard to that tab's terminal, **no question** (`TerminalSetupActions.openTab(of:preferring:)`: the clicked window's most recent copy, else the most recently focused window's); a second copy is the chip menu's "Open in New Tab" (first line). Open nowhere: Open in New Tab / Open Here /
  Cancel. Open Here asks `TerminalCloseGuard.shared.whenAllowed(ending:)` first (it silently returns while a sheet is attached, so the follow-up runs in a `Task` after the sheet is ordered out).
  `WindowManager.openSetup(_:from:)` makes the tab; vanished folders fall back like a session restore (`resolveVanishedFolders`).
- **Update Setup (TM8).** A tab that is a saved setup and has changed in STRUCTURE since it was saved (`TerminalSetup.differs(from:)`, Core `SetupArrangement`: the layout, pane and divider shares to the thousandth, which panes are files and which terminals, each terminal's split tree with its shares; **folders — a file pane's, a shell's — view mode, sort, the hidden flag, ids, focus, history and selection never count**, or browsing would make the button permanent noise: a terminal follows its file pane) shows **Update Setup** (`terminal-setup.update`, label "Update “<name>” with this tab") where Save Setup sits, and View ▸ Terminal ▸ Update Setup (`terminal.update-setup`, no key); both run `TerminalSetupActions.update` with no sheet, and what that SAVES is everything as it is now, folders included. State: `updateButtonVisible`, `strip.updateShown|updateTitle|updateLabel`. The strip's leading button is Save OR Update (`leading`), never both.
- **Test state.** `state.features.terminalSetups`: `items[{id, name, openIn{window, tab, windowNumber}|null, openCount, busy, selected, panes, terminals, shells}]`, `saveButtonVisible`,
  `strip{chips[{id, spinner, pressed, frame}], visible, overflow, ...}`, `lastQuestion{kind, title, message, buttons}`, `file`, `busyIDs`; the tab dict has `setupID`. Ids: `terminal-setup.save`,
  `terminal-setup:<id>`, `terminal-setup.overflow`; sheet `terminal-setup.sheet.{name,confirm,cancel}`, `terminal-setup.{go-to,open-tab,open-here,cancel}`.
- **E2E notes.** Click NSAlert sheet buttons with `app.click(identifier:)` — `app.sheetClick` does not dismiss them. The » menu is never popped up under e2e (`contextMenu(identifier:)` reads it).
  Tests: Core `TerminalSetupsTests` (15: store, damaged / old files, snapshot, fresh ids, session, Open Here, chip fit); e2e `TM5_TerminalSetupsTests` (save, menu line, names, Open in New Tab, Open Here with a
  busy shell, spinner, Go to It, chip menu, relaunch, damaged file, vanished folders, overflow, screenshots `TM5-terminal-setups[-dark].png`).
- **Known limits (hand check).** Busy is polled (≤ 1 s late); a setup open in several tabs spins when any of them is busy; Go to It across macOS Spaces was not tried by hand.

### A setup starts its server and its agent again (TM12: Core `Terminal/ShellProgram.swift`, app `Features/Terminal/RunningPrograms.swift`)

Owner's words: "`ng s` and Claude open on the same context". A tab that is a saved setup comes back (relaunch, or its chip when it is open nowhere) with what its shells ran.
- **Only what is safe to start twice** (`ShellProgram`): a dev server by an allow-list (`ng s`, `npm start`, `vite`…; one plain command, after an optional `cd x &&`; no other shell syntax), Claude Code and
  Codex. Never a deploy, a build or an unknown command. The same rule reads the file, so an edited file cannot name anything else. Options are an allow-list too; a first prompt is never said again.
- **Which conversation:** Claude: `~/.claude/sessions/<pid>.json` of the running process (`--resume <id>`; without a record the agent starts fresh; never while the conversation is open in another process).
  Codex names it nowhere: the interactive record (`~/.codex/sessions/…`) last written since it started, with its folder. Both files are undocumented: re-measure when it stops working.
- **Kept** in `SessionPane.programs` (by shell, reading order). Session = exactly what runs at the quit (setup tabs only). Setup = sticky (`TerminalSetups.remember(forgets: false)`, every 5 s, before a window closes
  and at quit): a stopped server stays the setup's until "Update with This Tab". A second copy of an open setup starts nothing.
- **Started** once, at the shell's first prompt, when its screen first shows, never after the user typed: zsh through a key of our own (`ESC[5734~<line>ESC[201~`, widget `__se_run`, empty first line only), bash typed.
  Other shells start nothing. State: `features.terminalSetups.items[].programs`. e2e `TM12_SetupProgramsTests` (stand-in `ng` and `claude`).

**TM13 — Claude Code and Codex come back in EVERY tab** (the owner, after an update: "did not keep open the claude on terminal"). A tab that is no saved setup brings
back its agents, never its servers (`RunningPrograms.fill`). The session is written when what runs changes (looked at every 5 s), so a crash keeps it too. An agent
that was just quit leaves its conversation only when its SessionEnd hooks are done: the new shell waits up to 60 s for that (5 s lost it), and stops when the user types.
A version older than 0.9.28 recorded nothing, so the update FROM it cannot bring anything back.

### What a chip says: working, waiting, finished (TM6: Core `Terminal/TerminalActivity.swift`, `TerminalSession`, `Features/TerminalSetups`)

Owner's words: "the loading should show only if something is running … if Claude is waiting for an answer the terminal tab should be yellow, and if it is finished
turn green till I open this tab." A chip shows the strongest `TerminalActivity` of the shells of the tabs that are its setup: `waiting` (yellow, `questionmark.circle.fill`)
> `working` (the spinner) > `finished` (green, `checkmark.circle.fill`) > `idle` (the terminal glyph).

- **Who says what a shell does** (`ShellActivity`, Core, pure, the clock handed in; `TerminalActivityTests`), most trusted first:
  1. **The program itself — OSC 7501, Claude Code's status reports** (measured on Claude Code 2.1.352 with a pseudo-terminal; undocumented, so re-measure when it stops working):
     at start it asks `ESC ] 7501 ; ? ESC \`; a terminal that sends the query back gets `7501;state=idle:app=claude-code`, `state=working[:msg=<base64>]`,
     `state=blocked:kind=question|permission:msg=<base64>`, `state=done`, and `state=clear` when it leaves (fields parted by `:`). It then also drops the "✳ / ◐" glyph from the
     window title. `TerminalSession.statusSaid` answers the query (`AgentStatus.reply`, a fixed text) **only while a program has the terminal** (`foregroundJob != nil`: a file
     that is merely printed at the prompt gets nothing typed onto the command line) and at most four times a second, and hands reports to the tracker. `blocked` = waiting,
     `done` = finished-if-unseen, `idle` (start, or the user interrupted) = idle. It works through `ssh` too (the query and the answer pass).
  2. **The window title's first glyph** (`setTerminalTitle` → `titled`): Claude Code without the reports puts "✳" before the title while it rests and "◐ ◑" while it works
     (older builds a braille cell). It cannot say "blocked": the end of work counts as finished.
  3. **What runs** (`observe(job:processor:)`, asked whenever somebody looks): `.command` = a foreground job with the terminal as the shell set it up (`readsWholeLines`: a build, a dev server) —
     working **while it shows it** (X28): it began, printed for more than a moment (lines at most 1.5 s apart), or its process group used 15 % of a core (`ShellProcess.processorTime`, ended
     children included) within the last **10 s**. After that it rests, and a line now and then does not wake it. (It used to be "for as long as it runs, however quiet": a dev server that
     waits for requests — `ng serve` 0.1 %, `php artisan serve` 0 % — kept the tab and the chip spinning for days; so a silent `sleep 600` rests, too. Ended unseen it still turns green, and
     closing it still asks: that question is `runningCommand`'s.) `.interactive` = a program that reads its own keys (raw mode: an editor, a pager, `ssh`, an agent that reports nothing) —
     working only while it has printed **on its own** for 1.5 s without a 1 s pause (never for the echo of a key, 0.4 s, nor for one redraw), done after 1.5 s of quiet.
- **Finished** is a moment (`doneAt`) shown until the tab is looked at after it (`seen`): `TerminalSetupsModel.refresh` marks the shells of the tab in front as seen
  (`tabInFront`: the app is active and the tab shows in the focused window) BEFORE it reads their activity, so work that ends under the user's eyes is never green. A plain
  command shorter than 1 s leaves nothing behind; a program that was resting when it ended neither.
- **A program's words are untrusted**: a report over 4,096 bytes is not read, unknown states are ignored, `app` / `kind` are cut to plain letters, and `msg` becomes one plain
  line (no control or invisible characters, 160 characters) shown only in the chip's tooltip ("… is waiting for your answer: <msg>"). Any program can paint its own chip yellow; nothing else.
- **The look** (`SetupStripButton.setActivity`): the tint is the button's layer background (`systemYellow` / `systemGreen` at 30 %, 55 % under Increase Contrast, re-read when the
  appearance changes), the glyph a palette-coloured SF Symbol; the "»" button takes the tint of the chips behind it and their menu lines a badge (Running / Waiting / Finished).
  VoiceOver: "<name>, running a command" / ", waiting for your answer" / ", finished".
- **Test state.** `features.terminalSetups.items[]`: `activity` (`idle|working|waiting|finished`), `note`, `busy` (= working); `strip.chips[]`: `activity`, `tint` (`yellow|green|""`),
  `glyph`, `tooltip`, `spinner`; `overflowTint`. `features.terminal.terminals[]`: `activity`, `status {state, app, kind, message, reports, replies}`.
  E2E `TM6_TerminalActivityTests`: a stand-in agent (a zsh script in the fixture home that speaks OSC 7501, one key per state) and `quiet.zsh` (a raw-mode program that reports
  nothing); pictures `TM6-chip-waiting`, `TM6-chip-finished`. A negative ("never spins") is asserted with `holds(for:)`, which polls for a few seconds.
- **The tabs in the title bar say it too** (`TabItemView`, TB1's strip): a small spinner in the folder icon's place while a terminal of the tab works, the tab's card
  filled yellow (`questionmark.circle.fill`) while one waits for an answer — the showing tab too — and green (`checkmark.circle.fill`) once one finished unseen, until the
  tab is in front. It is per TAB and needs no saved setup: `TerminalSetupsModel.tabActivity` (the same look at every shell that feeds the chips; its 1 s timer runs while any
  tab has a terminal) reaches the strip through the seam **`TabStripSeams.activity: (BrowserWindowController) -> (state, note)`** (`Features/Tabs/TabStripView.swift`; the
  tabs feature knows nothing of terminals) and `TabStrips.setNeedsReload()` when an answer changes. Tooltip = the folder + "A terminal is waiting for your answer: <msg>";
  VoiceOver label "<title>, A terminal is running a command" / "…waiting for your answer" / "…has finished". Test state `features.terminalSetups.tabs[]` (the focused
  window's tabs in order: `activity`, `tint`, `glyph`, `spinner`, `tooltip`, `label`, `active`); pictures `TM6-tab-waiting`, `TM6-tab-finished`.
- **Not built.** OSC 9;4 progress and OSC 9 / 777 notifications are not
  read (Claude Code sends neither to an unknown terminal). Hand check: the real Claude Code in a real window (the e2e uses the stand-in; the protocol was recorded from the real one).

### A running program outlives its window (TM9: `Features/WindowKeeper`, Core `WindowKeeper.swift`)

Closing a window (red button, ⇧⌘W, ⌘W on a window's only tab) where a terminal shell has a foreground program (`TerminalSession.isBusy`) **puts
the window away** instead: every tab is ordered out and never closed, so no `windowWillClose` runs and `TerminalHostController` keeps the shells,
screens and scrollback alive. No question on this path; a window with no program closes as before. `WindowKeeperRules` (Core, pure) decides
(`closeDecision`, `reopenAction`) and `PutAwayList` orders the Dock menu.
- **State.** `BrowserWindowController.putAwayRecord` (`isPutAway`) on every tab of the group. **AppKit dissolves a tab group whose windows are ordered
  out**, so `PutAwayRecord` keeps the tabs in order, the showing tab and the frame, and `WindowKeeper.reassemble` builds the group again (as
  `WindowManager.restore` does) when the window comes back. `WindowRegistry.tabGroups` / `focused` leave put-away windows out (the driver's
  `state.windows`, R1 / X8's front window, ⌘N, `applicationShouldHandleReopen`); `allTabGroups` / `controllers` have them (session file, Dock menu,
  quit question, TM6 activity). A new "any window open?" test must say which it means.
- **Coming back.** The Dock icon (`applicationShouldHandleReopen` → `bringBackAll`, oldest first so the one that was in front is in front), the Dock
  menu's lines (`addPutAwayLines`), and `WindowManager.show(controller)` (which calls `WindowKeeper.release`). Full screen: `toggleFullScreen` first,
  ordered out when `windowDidExitFullScreen` arrives; it comes back windowed.
- **Still asks (TM2, unchanged):** ⌘W / a tab's ✕ on one tab of several, a pane's ✕ / Close Pane, a smaller layout, Open Here, and Quit — whose
  question also names put-away windows' programs (`TerminalCloseGuard.shouldTerminate`; the window comes back to show it and stays back on Cancel).
- **Session.** A put-away window stays in `SessionRecorder.currentSnapshot` (`allTabGroups`); the last visible window closing never writes an empty file.
- **TM6.** `TerminalSetupsModel` reads put-away windows too (chip and tab state while away); `tabInFront` is false while ordered out, so "finished" stays
  green until the tab is seen.
- **Test seams (`SE_E2E=1`).** `windows.e2e-dock-reopen` (calls `applicationShouldHandleReopen` with no visible window), `windows.e2e-dock-pick-1…3`
  (the Nth line of the Dock menu), state `features.windowkeeper` (`putAway[]` with title, dockTitle, tabs, running, activity, tabActivity, `count`, `puts`,
  `reopened`, `dockMenu`, `waitingForFullScreen`). The driver's `menu` now performs Quit with no window on screen. Tests: Core `TM9_WindowKeeperTests`,
  e2e `TM9_TerminalsOutliveWindowTests` (a stand-in agent that prints a line every 0.2 s and speaks OSC 7501; pictures `TM9-session-back[-dark]`).
- **Review notes (gotchas).** A put-away group has no `tabGroup`: anything that asks "which tab shows" must use `WindowRegistry.selectedTab(of:)` / `putAwayRecord?.selected` (the session snapshot did not, and saved tab 0). The Window menu lists ordered-out windows, so `windowDidBecomeKey` of a put-away tab brings the whole window back through `WindowManager.show`. Putting a window away closes the Quick Look panel it holds; a close during a full-screen transition is dropped (AppKit ignores the toggle), and `windowDidFailToExitFullScreen` ends the wait. `windowWillClose` clears a tab's `putAwayRecord` (no tab ↔ record cycle). Merge All Windows leaves a put-away window alone (`tabsAndMerge`). No way to END a window that runs a program except quitting, ending the program or the pane's ✕ (owner's choice: no "Close" on the window).
- **Hand check:** a real Dock click and Dock menu, and Claude Code itself in a real window.

### Opening a disk image installs the app (X15: `Features/DiskImage`, Core `DiskImage.swift`)

"Open" on a `.dmg` (`LinkOpening`) attaches it out of sight and, with exactly one app at its top, copies the app to
Applications as a transfer, ejects the image and selects the app. An app already there is replaced only after a
question (the old one goes to the Trash; ⌘Z twice brings it back), never while it is open. The copy keeps the download
mark, so macOS still checks the app on first launch. A lone `.pkg` goes to Installer. Everything else — several apps,
plain files, **a licence agreement or a password** (never accepted or typed for the user) — opens as before; Open With ▸
DiskImageMounter still opens any image the old way. The Finder takeover (X8) leaves the window of an installer disk
image to Finder (`TakeoverLeave.installerDisk`): that window is the one with the arrow to Applications.

### Updates (X19: `Features/Updates`, Core `Updates*.swift`)

The app knows when a new version is out, shows it in green, and installs it with one click. Owner's words: "checks the releases on GitHub, shows
somewhere in green that a new update is released, the user clicks the button and it updates automatically, and in Settings a Check for Updates button."

- **Where it looks.** Info.plist `SEUpdateFeedURL` = `https://api.github.com/repos/ValonHajredini/super-explorer/releases/latest` (unauthenticated: 60
  requests an hour per IP; the request sends `User-Agent: SuperExplorer/<version>`, `Accept: application/vnd.github+json` and an `If-None-Match` ETag — a
  304 costs no rate limit; the last answer is kept in `settings/updates.json`). The feed and the asset must be **https** (`UpdateAddress`): plain
  `http` is accepted only for this machine's loopback and only under `SE_E2E=1` (ATS does not apply to a raw IP address, so no Info.plist exception is
  needed). Core `UpdateFeed.parse` skips drafts and pre-releases and picks the first uploaded `.dmg` asset (+ its `digest` `sha256:<hex>`);
  `UpdateCheckOutcome.decide` compares with `AppVersion` (`v` prefix, 0.9.10 > 0.9.9, a missing part is 0, a pre-release suffix is lower than the plain version).
  A newer release without a .dmg is "no download yet" (a failure), an older one nothing.
- **The schedule** (`UpdateSchedule`, `Updater.startSchedule`): first check ~10 s after launch, then every 6 h — **automatic checks run only with the
  preference on (Settings ▸ Updates ▸ Automatically check for updates, default on, `settings/updates.json`) and only in a distribution build**
  (or under e2e with `SE_UPDATE_FEED` set). A development build (`make app`) checks only when asked. An automatic check that fails changes nothing
  (no alert, no capsule, no status — the state is what it was); one by hand shows its error in Settings' status line.
- **The state** (`@Observable Updater.shared`, Core `UpdateState`): idle · checking · upToDate · available(release) · downloading(progress) · preparing ·
  readyToRestart · failed(`UpdateFailure`, whose `words` are the plain-language reason). `known` (the newer release) survives a failed check or a
  failed install, so the capsule keeps offering it. Never block the main thread: the download, `hdiutil`, `ditto` and the signature checks run in
  `UpdateInstaller` (`@concurrent`).
- **The green capsule** — contribution point `titleBarItems` (see the table): `UpdateCapsuleView`, system glass (`NSGlassEffectView`) with a `systemGreen`
  fill (glass alone goes grey in a window that is not the active one) around a plain `NSButton`, identifier **`updates.button`** (the button and its cell):
  arrow-down icon + "Update" · "Updating… 42%" · "Restart to Update", hidden otherwise. Tooltip and VoiceOver label "Super Explorer 0.9.4 is available —
  click to update". A click runs the command `updates.install`: **one click = download + verify + stage + quit + swap + relaunch**, no confirmation.
- **Staging and verification** (`UpdateInstaller.stage`): download to `~/Library/Caches/Super Explorer/Updates/` (under e2e `<SE_USER_DATA>/Updates`; older
  downloads are removed first), SHA-256 against the release's `digest` when GitHub gives one (a redirect to anything but an https address is not followed); attach the image with X15's `DiskImage`
  (`canAttachQuietly`, `attach`, `plan` = exactly one app at its top, `detach`) — never re-implement `hdiutil`; `ditto` the app into **the running app's
  folder under the hidden name `.Super Explorer.updating-<pid>.app`** (same volume → the final rename is atomic); detach; then check **the staged copy**
  (not the image: nothing can change between check and use): Core `UpdateIdentity.refusal` over facts read by `UpdateCodeCheck` (Security framework:
  `SecStaticCodeCheckValidityWithErrors` strict + all architectures + nested code, `kSecCodeInfoTeamIdentifier`, and for a signed running app the
  requirement "anchor apple generic … Developer ID … certificate leaf[subject.OU] = <our team>" — the team text alone proves nothing). Bundle id must equal
  ours, version = the release's and higher than ours; in a distribution build `spctl --assess --type execute` must pass too. Any failure removes the
  staged copy, sets `failed(reason)` and shows an alert in plain words ("… Nothing was changed."). A running app with **no team id is a development build**:
  refused with "development build" — except under `SE_E2E=1`, where an ad-hoc app of the same bundle id may replace an ad-hoc app so the swap can be proven.
- **Where it cannot replace itself** (`UpdatePlacement`: development build outside e2e, a path under `/AppTranslocation/`, a read-only volume or disk image,
  a folder or app the user cannot write) the alert says why and offers **Open Disk Image**: the downloaded .dmg is opened by the system
  (`OpenService.open` = `NSWorkspace`, **not** X15's installer route), nothing is replaced.
- **The swap happens at quit, never before.** `Updater.install()` stages, then asks the app to quit with `NSApp.terminate(nil)`, so every existing guard runs
  (TM2's busy-terminal question, TR1 transfers, the session save). If the quit is cancelled the state is `readyToRestart` and the capsule reads "Restart to
  Update"; the next click asks again, and any later quit swaps too (a Cancel to the quit's question posts `quitWasCancelled`, which takes the reopening back: a quit the user does later swaps WITHOUT reopening). On `NSApplication.willTerminateNotification` (observed by `UpdatesFeature`, no AppDelegate
  edit) Core `UpdateSwap.perform` (unit-tested with every failure, `UpdatesSwapTests`) moves the running bundle to the Trash (`Trasher.system`; under e2e the `SE_TRASH_DIR` folder), renames the staged copy to the
  original path (if that fails the old one is moved back and the hidden copy removed; if the Trash did not say where the old one went, the hidden copy is kept), then — only when the quit was asked for by the update — relaunches: a
  detached `/bin/sh` with the **constant** script in Core `UpdateRelaunch` and the pid and path as **positional arguments** (never interpolated into script
  text) waits for our pid to end and runs `/usr/bin/open <path>`. **Never relaunch by bundle identifier** (it could hand the launch to another copy).
  Under `SE_E2E=1` nothing is ever launched: `<SE_USER_DATA>/e2e-relaunch.json` (`{"path", "pid"}`) is written instead (a relaunched app without `SE_E2E`
  would run on the developer's real folders and defaults). At launch a leftover hidden staging copy of a run that is over is removed (`UpdateStaging.isLeftover`).
- **Settings ▸ Updates** (`settingsPanes`, order 90; stock `Form`): "Super Explorer 0.9.3 (371)" (`updates.version`), **Check for Updates** (`updates.check`),
  the status line (`updates.status`: "Checking…", "Super Explorer is up to date.", "Super Explorer 0.9.4 is available." in green, "Couldn't check for
  updates: …", "Couldn't update: …"), **Update Now** (`updates.install`) and **What's New** (`updates.whats-new`, the release page in the browser) while one
  is available, "Last checked: Today at 14:05" (`updates.last-checked`), the checkbox **Automatically check for updates** (`updates.automatic`).
  **App menu ▸ Check for Updates…** (under About; `AppDelegate.checkForUpdates(_:)` is declared in `Features/Updates` like `showAbout`) shows Settings on
  the Updates pane (`SettingsWindowController.show(paneID:)`) and checks. Commands `updates.check` / `updates.install` run the same.
- **Test state** `features.updates`: `state`, `status`, `currentVersion`, `availableVersion`, `progress`, `lastChecked` (epoch s) / `lastCheckedText`,
  `automatic`, `feedURL`, `failure` (words), `buttonVisible`, `buttonTitle`, `capsules` / `capsulesShowing`, `stagedPath`, `relaunchAfterQuit`, `requests`, `automaticChecks`,
  `swapFailure`, `isDistribution`, `linksOpened` (What's New). E2E: `Tests/E2ETests/X19_UpdatesTests.swift` — feed + image are served by
  `E2EKit.LoopbackServer` (Network.framework, loopback only); the real swap launches a COPY of `dist/Super Explorer.app` in a fixture folder
  (`launch(appBundle:)`), serves a re-signed 99.0.0 image, clicks `updates.button`, waits for the app to quit by itself (`waitForExit`) and reads the disk.
  **A test never touches `/Applications/Super Explorer.app`, the real Trash or the real defaults, and never launches a distribution bundle.**

### Super Drop (NB1: `Features/SuperDrop`, Core `SuperDrop/`, rule book `docs/superdrop/RULEBOOK.md`)

The other computers on the network, on a map with this one in the middle. **The wire rules are the rule book's** (DNS-SD `_sxnearby._tcp`, the hello's TXT keys,
ID = first 20 bytes of SHA-256 of the P-256 public key, the picture, the places, clone detection) and the vectors in `docs/superdrop/samples/` — the Windows app runs the
same ones; change a rule there first. A hello is not proof of identity (NB2's TLS is).

- **The tab is a pane** whose `viewMode` is `superdrop` (`PaneViewMode.superDrop`; a hidden `ViewContribution`, `hidesPreviewPane`): `pane.isSuperDrop`, and `listsFolder` is false
  for it and for terminals — **ask `isTerminal` where the question is about shells, `listsFolder` where it is about a folder listing**. A navigation in a lone map pane makes it a list again
  (`BrowserState.leaveSuperDrop`). Opening (`SuperDropActions.open`): the map already in the window is shown, else a NEW tab right after the current one. Sidebar row `sidebar.superdrop`
  (order 11), command `superdrop.open` (Go ▸ Super Drop, ⇧⌘R, `runWithoutWindow`).
- **`SuperDropService.shared`** (one per app, `@Observable`): key store, announces (`NWListener` + TXT) and browses (`NWBrowser`, `includePeerToPeer = false`) through a `SuperDropTransport`, filters its own ID out,
  holds `peers` with their places (`SuperDropPeerBook`). **It starts the first time the map is opened and at every launch after that** (`settings/superdrop.json` `used`): a user who never opens Super Drop
  announces nothing and is never asked for Local Network access. The key store is chosen by Core `SuperDropKeyStoreChoice`: the Keychain (login keychain generic password, service `app.superexplorer.superdrop.identity`) **only when the running app is signed with a Team ID**
  (`AppTrust.ownTeamID()`, the Developer ID release); every other build (`make app` / `make run`, ad hoc) uses `<user data>/superdrop/identity.json` (0600 in a 0700 folder; `~/Library/Application Support/Super Explorer/…`), and
  e2e uses `<SE_USER_DATA>/superdrop/identity.json` (a test never touches the Keychain). **Measured:** a differently signed ad-hoc build (every rebuild) that reads an item made by an earlier build blocks on a Keychain
  access question (`kSecUseAuthenticationUIFail` does not stop it for the file keychain); the same binary reads silently, a Developer-ID release keeps its access.
- **Transports.** Real app: Bonjour. Under e2e: `SE_SUPERDROP_NETWORK_DIR` = the directory transport (same hello bytes, same decoder; the folder is the "network"), else `silent`; `SE_E2E_REAL_BONJOUR=1` = real Bonjour
  (opt-in suite `NB1_SuperDropRealBonjourTests`, skipped without the variable). `features.superdrop` = `{ me, peers [{id, shortID, name, os, slot}], advertising, browsing, started, transport, keyStore, identityCreated, selected, changes, problem }`.
- **The view** (`SuperDropMapViewController`, SwiftUI in an `NSHostingView`): `superdrop.map`, `superdrop.me`, `superdrop.peer:<ID text>`, `superdrop.empty`; nodes are glass discs on macOS 26 and a material before (X23); arrows walk the nodes.
- Tests `NB1_SuperDropMapTests` (several real apps on one folder: `Net` in the suite), Core `NB1_SuperDropTests` (every sample file).

**NB2 — send one file (`Features/SuperDrop/SuperDropExchanges.swift`, `SuperDropQuestionCard.swift`, Core `SuperDrop/Super*Session` / `*Machines` / `*Frames` / `*Messages` / `*Certificate` / `*TLS` / `*Line`; rule book §8–§10).**
- **The line.** The announced listener is a TLS 1.3 `NWListener` (ALPN `superdrop/1`, mutual TLS); `SuperDropTLS(key:)` builds the identity from the NB1 P-256 key with a
  hand-made DER self-signed certificate (`SuperDropCertificate`, no Keychain) and **both sides verify with ONE function, `SuperDropPeerCheck.check`** (leaf key → ID). The sender
  compares it with the ID it picked; the receiver learns the sender's ID from it. Chain / anchors are ignored on purpose; NB7 adds trust there. Everything is `NWConnection` on
  its own queue; file reading and hashing run `@concurrent`, the main actor only updates `SuperDropIncoming` / `SuperDropOutgoing` (`@Observable`).
- **Conversations are pure machines** (`SuperDropReceiveMachine` / `SuperDropSendMachine`: event in, actions out; `SuperDropOutcome` says how it ended), run by
  `SuperDropReceiverSession` / `SuperDropSenderSession` over a `SuperDropLine` (frames). Frames: 4-byte length, 1 type (1 control JSON, 2 data = 8-byte offset + bytes); limits, hello
  (10 s), 120 s answer, 4 incoming at once, one question at a time per sender (since NB4 the next question may come once the first is accepted): rule book §9. Since NB4 one conversation carries 1…N items (offer = summary, then the file list, then the files: see NB4 below). **No data frame before accept** (the machine closes on it).
- **Receiving**: free space is checked before the card offers Accept (`SuperDropReceiving.hasRoom`, 64 MiB reserve); the file is written under F1's hidden `.se-…` staging name in Downloads
  (`FileOperations.receive`, `StagingLedger`), checked (size + SHA-256), landed with an exclusive rename on the first free name, quarantined (`SuperDropQuarantine`), journaled
  (`JournalOp.receive`, creating op: ⌘Z trashes it while its stamp holds). Under e2e Downloads is `<SE_HOME>/Downloads`.
- **The question** is `SuperDropIncoming: TransferQuestionCard` (`Features/Transfers/TransferQuestions.swift`, the seam): `TransferCenter.questions` makes the toolbar ring appear with a question glyph and
  puts the card at the top of the transfers popover; the map shows the same card on glass (`SuperDropQuestionCard(style: .map)`); `NSApp.requestUserAttention(.informationalRequest)` when the app is in the
  background. Accept / Decline in either place answer both. A transfer in progress is a TR1 transfer (`TransferCenter.beginNetwork(kind: .send/.receive …)`), so ring, row, cancel and the ⌘Q hold are TR1's.
- **Sending**: node → **Send Files…** (`superdrop.send:<ID>`), map right-click, command `superdrop.send-file`; the panel is `NSOpenPanel` taking files and folders (e2e: `<SE_USER_DATA>/e2e-superdrop-pick.json`, `{"paths": […]}` / `{"path": …}` / `{"cancel": true}`, read once).
  Status line `superdrop.status:<ID>`, Cancel `superdrop.cancel:<ID>`. The directory transport (e2e) runs a real TLS listener on loopback, so two app copies exchange real TLS; its record carries the
  listener's port and the pid; a test makes an impostor by editing one record's port to another app's.
- **Test state** `features.superdrop`: `incoming[{transferID, from{id,name,os}, name, size, state (asking|receiving|saved|declined|timedOut|cancelled|failed), bytes, hasRoom, savedPath, quarantine}]`,
  `outgoing[{transferID, to{id,name}, name, size, state (preparing|waiting|declined|noAnswer|sending|sent|cancelled|failed), bytes, reason}]`, `tls{listening, port, handshakes, refused[{reason}]}`, `connections`, `endpoints`, `pid`;
  `features.transfers` gains `questions` and the ring's `question`. Commands (e2e only) `superdrop.test.accept` / `superdrop.test.decline` answer the newest question; a copy slowed with `SE_COPY_THROTTLE_MS` (256 KiB frames) lets a test cancel mid-way.

**NB3 — answer from a system notification, even with no window open (`Features/SuperDrop/SuperDropNotifications.swift`, `SuperDropSystemNotifier.swift`, Core `SuperDrop/SuperDropQuestion.swift`).**
- **One answer (a Core rule).** `SuperDropQuestionState`: `open → answered(accept|decline, via) | expired | withdrawn`; **the first thing that leaves `open` wins**, every later one returns `false` and is ignored
  (`SuperDropQuestionTests` runs all 216 orders of three events). `SuperDropIncoming.questionState` holds it and is set **synchronously** at the first answer (before this, an Accept pressed after a Decline
  — the decline only changes the state when the line ends — could begin a TR1 transfer for a session that ignored it). **The one resolver is
  `SuperDropExchanges.answer(transferID:peer:_:via:)`** (and `answer(_ model, …)`): the card (`.card` on the map, `.popover`), the notification (`.notification`) and the test commands (`.test`) all call it;
  the timeout / sender's cancel / a broken line end an open question in `ended` (`expired` / `withdrawn`, logged with via `system`). Whatever the way out of `open`, `questionsChanged()` tells every
  `SuperDropQuestionPresenter` the list of questions that still wait: the notification is removed (`removeDeliveredNotifications` + `removePendingNotificationRequests`), the card goes (`isOpen`), the badge follows.
- **The seam for NB3b's login helper**: *presenting* = a `SuperDropQuestionPresenter` (`questionsDidChange(open: [SuperDropQuestionInfo])`; `SuperDropNotifications` is the one today, registered in
  `SuperDropExchanges.presenters`); *resolving* = `SuperDropExchanges.answer(transferID:peer:_:via:)`. A helper that receives while the app is quit builds the same `SuperDropQuestionState` and `SuperDropNotificationText`
  (Core) and posts the same category / ids; it needs nothing from the app target.
- **The notification** (`SuperDropNotifier` seam: `SuperDropSystemNotifier` = `UNUserNotificationCenter`, `SuperDropFakeNotifier` under e2e, `SuperDropNoNotifier` for a bare binary with no bundle): id = the transfer's, category
  `superdrop.question`, `threadIdentifier` = the sender's ID, title "“Maya’s MacBook Pro” wants to send you a file", body "Report.pdf · 2.4 MB", default sound, `.active` (time-sensitive would need an entitlement; a Focus
  can hide it, then the card and the Dock badge are what waits), **no attachment, no picture** (previews only from trusted computers, NB7). Actions: **Accept** (no `.foreground`: the app does not come forward) and
  **Decline** (`.destructive`). The sender's name is `SuperDropNotificationText.oneLine` (one line, no control or bidi characters, ≤ 60 characters with "…"). A question with no room for the file posts nothing.
  Questions an earlier run left in Notification Center are removed at launch; all of this run's are removed at quit.
- **The delegate** (`SuperDropNotificationDelegate`, **`nonisolated`**: the system calls it off the main thread and a main-actor `@objc` thunk would kill the app) is set once at launch from `SuperDropFeature.register`.
  `didReceive` turns the response into plain values (`SuperDropNotificationResponse`; `UNNotificationResponse` is not `Sendable`) and hops to `SuperDropNotifications.handle` — Accept / Decline go to the resolver; a tap on a
  question brings the map with its card forward (a window is opened when there is none: `SuperDropActions.open`), a tap on an arrival or **Show** opens a window on the file's folder with it selected. `willPresent` (the app is
  in front) shows a banner unless the map or the transfers popover already shows the card (`SuperDropNotificationRules.showBanner`).
- **After the answer**: when the app is not in front or has no window (`notifyOutcome`), a second notification: "Report.pdf arrived from “Maya’s MacBook Pro”" (category `superdrop.received`, action **Show**), or "… could not be saved"
  with the reason, or "“Maya’s MacBook Pro” cancelled sending Report.pdf" (only for a question that was accepted). The app stays alive with no window (`applicationShouldTerminateAfterLastWindowClosed` is false) and the listener keeps running.
- **Permission is never a surprise.** While it is `notDetermined` the map has one dismissible line under it ("Answer from anywhere: get a notification when someone sends you files." + **Allow Notifications**, the only thing that calls
  `requestAuthorization`); `denied` says "Notifications are off for Super Explorer, so questions wait here." + **Open Notification Settings** (the fixed `x-apple.systempreferences:com.apple.Notifications-Settings.extension`; recorded, not opened,
  under e2e). Dismissal is `SuperDropSettings.notificationsLineDismissed` (settings namespace `superdrop`). The authorization is read again whenever the app comes forward. No Settings ▸ General row (NB9 does Settings ▸ Super Drop).
- **Dock badge**: `NSApp.dockTile.badgeLabel` = the number of questions that wait for an answer ("99+" over 99), whether or not notifications are allowed.
- **Test seams** (only with `SE_E2E=1`): the fake notifier (`SE_SUPERDROP_NOTIFICATIONS`), commands `superdrop.test.notification.accept` / `.decline` / `.tap` (the newest question notification ever delivered, pressed through `handle`, the entry the
  real delegate uses — they work with no window open and also on a notification that is gone: a late press) and `.show` (the newest arrival), `superdrop.test.app-inactive` / `app-active` (the app believes it is in the background).
  State `features.superdrop.notifications` = `{authorization, available, delivered[{id, category, thread, title, body, actions[{id, title}], attachments, hasImage, sound, interruption}], removed[ids], badge, dockBadge, lineShown, lineKind
  (allow|denied|none), lineDismissed, requests, settingsOpened, answers[{transferID, via (notification|card|popover|test|system), outcome (accept|decline|expired|withdrawn)}], appActive, shown}`. Ids `superdrop.notifications-line[.text|.allow|.open-settings|.dismiss]`.
- **Hand checks** (a test cannot): the real banner and its two actions in Notification Center, Focus hiding it, the permission question itself, a signed build's permission entry in System Settings, Accept answering with the app closed to no window.


**NB3b — receive while Super Explorer is closed: the login helper (`Sources/SuperDropHelper/`, `Features/SuperDrop/SuperDropBackground*.swift`, Core `SuperDrop/SuperDropHandOver.swift` / `SuperDropLoginItem.swift`, E2EKit `SuperDropHelperApp`).**
- **Targets and bundle.** `SuperDropHelper` is a SwiftPM executable target that links `SuperExplorerCore` only (the key store, transports, `SuperDropGate`, notification kit and `E2ESocketServer` moved into Core for it; Core still imports no AppKit / SwiftUI).
  `make app` assembles `Contents/Library/LoginItems/Super Drop.app` (Info.plist `Resources/SuperDropHelper-Info.plist`: `LSUIElement`, id `app.superexplorer.SuperExplorer.superdrop-helper`, Local Network keys, the app's version stamp) and signs it **inside-out**
  (`scripts/sign-app.sh`: helper first, then the app, no `--deep`); `verify-dmg.sh` checks the nested helper (signed, same team, arm64, minos 15, stamped like the app); X19's `UpdateCodeCheck` already validates nested code (strict, all architectures, nested).
  The helper's `main` drops every `SE_*` variable in a distribution / Team-ID build, as the app's does.
- **Nothing runs before a yes.** The switch is `SuperDropBackgroundSettings` (own settings file `superdrop-background.json`; **the helper only ever writes `false`**), registered with `SMAppService.loginItem(identifier:)` (`SuperDropSystemLoginItem`; under e2e `SuperDropFileLoginItem`, a recording
  file `<user data>/superdrop/e2e-login-item.json`: `status`, `nextRegister` = what the next register gives, `failNext`, counters). `SuperDropBackground.shared` (app) owns it: `set(_:)`, `reconcile()` at launch (switch off → unregister; on and not registered → register; **a `requiresApproval` item is never registered again**), `ensureHelperRunning()`.
  The map line (`superdrop.background-line.*`) shows only while the notifications line is gone, not dismissed and the switch is off; Settings ▸ Super Drop is `settings.superdrop.*` (approval line + "Open Login Items Settings…" as X8).
- **Hand-over = three `flock` files in `<user data>/superdrop/`** (`SuperDropLocks`; the kernel drops a lock with its process, so a crash never leaves one): `app.lock` (the app holds it its whole life, from `SuperDropFeature.register`), `announcing.lock` (whoever announces holds it), `helper.lock` (one helper per user: a second helper exits).
  The helper looks every 0.5 s (and at once on a `SuperDropHandOverSignal` distributed notification): `SuperDropHandOverRules.role` = `quit` (switch off or its bundle is not the one on disk any more), `idle` (the app's lock is held by another process), else `active`. Going idle: **the helper stops its transport, THEN releases `announcing.lock`**; the app waits for `announcing.lock` (≤ 3 s, then announces anyway) before it announces — under the directory transport both write `<id>.json`, so the order matters.
  A listener's cancel does not kill an accepted connection: **an accepted transfer finishes in an idle helper, a question already asked stays answerable** (`answerable`). On the app's quit (`willTerminate`) it releases both locks, posts `appChanged` and starts the helper if the switch is on.
- **One computer, one ID.** The helper opens the same identity key (`SuperDropMachine.keyStore(environment:teamID:helper:)`): a file store (dev / ad hoc / e2e: `<user data>/superdrop/identity.json`) or, in a Team-ID build, the Keychain item with an **access list of [app, helper]** (`SuperDropKeychainKeyStore(trusting:)`; legacy `SecAccessCreate` + `SecTrustedApplicationCreateFromPath` of the helper's EXECUTABLE). The helper never makes a key and never raises a Keychain dialog (no key = nothing to announce).
  **Measured (macOS 27.2.1, Developer ID, throwaway items):** an item created with an access list [A, B] is read by B without a prompt, by a third app of the same team not on the list with -25293; a default-access item is refused to B; **editing an existing item's ACL in place (`SecKeychainItemSetAccess`) hangs** — never use it; the rebuild path (read, delete, add with [self, helper]) is silent in a throwaway keychain. Not measured: the rebuild in the real login keychain, and the helper `.app` path instead of its executable (hand checks).
- **Files received by the helper are not in the app's undo journal** (`FileJournal` is in memory and per process): ⌘Z cannot take them back; they are staged under the helper's own ledger `<user data>/superdrop/helper-staging.json` (two processes never write one JSON file) and land by the same exclusive rename, quarantine and SHA-256 check (`HelperReceiver`, the same `SuperDropReceiverSession`).
- **Notifications and the menu.** The helper uses the system notifier with the NB3 category `superdrop.question` (Accept / Decline) and `superdrop.received` (Show); permission and the one short browse are first asked after Turn On, never by the app. Show / Open Super Explorer / Super Drop Settings… go to the app through R1's open-from-outside door (`open -a` equivalent; recorded, never launched, under e2e);
  Settings is asked for with the marker file `<user data>/superdrop/open-settings` (the app reads it at launch and on `openSettings`). **Notifications off → the question waits in the status item's menu** (a dot on the icon, `Accept` / `Decline` lines, the same one-answer rule: `SuperDropQuestionState`).
  After an X19 swap a helper whose bundle on disk is another version quits (checked every 5 s); the new app, at launch with the switch on, registers and starts the helper of ITS bundle.
- **Test seam (inert without `SE_E2E=1`).** The helper under e2e: fake notifier (`SE_SUPERDROP_NOTIFICATIONS`), `SuperDropFileLoginItem`, the directory transport (`SE_SUPERDROP_NETWORK_DIR`, `SE_SUPERDROP_NAME`, `SE_SUPERDROP_HARDWARE_ID`), no real `NSWorkspace` launches (`opened`), and a Unix socket (`SE_E2E_SOCKET`, 0600 in a 0700 folder, `E2ESocketServer`) that exits with `SE_E2E_PARENT_PID`.
  Commands `ping state look answer notification menu bundle.pretend-updated quit`; E2EKit `SuperDropHelperApp.launch(userData:home:networkDir:name:hardwareID:env:)` (takes an e2e slot, refuses a distribution bundle; **give it the app's own user data, home, name and hardware ID: that is what makes it the same computer**), `state()`, `waitUntil`, `answer`, `pressNotification(id:_:)`, `pressMenu(_)` (`helper.accept:<id>`, `helper.decline:<id>`, `helper.open-app`, `helper.open-settings`, `helper.turn-off`), `pretendUpdated`, `waitForExit`, `quit` (kills only its own pid).
  `features.superdrop.background` = `switchOn available loginItem loginItemKind registers unregisters loginSettingsOpened helperRunning holdsAppLock holdsAnnouncing launches lineDismissed settingsPaneShown`. e2e `NB3b_SuperDropReceiveWhenClosedTests`, Core `NB3b_SuperDropHandOverTests`.
- **Not checkable here (hand checks):** the real "Background item added" banner and the Login Items approval, the real notification and Local Network prompts for the helper's bundle id, the status item's picture in the menu bar (a menu cannot be clicked in a test), a Developer ID build's Keychain item shared by app and helper, `NSWorkspace` starting the helper, and an X19 update with the helper running.

**NB4 — many files and whole folders as ONE transfer (`Features/SuperDrop/SuperDropExchanges.swift`, Core `SuperDrop/SuperDropWalker` / `SuperDropPaths` (+`SuperDropList`) / `SuperDropTreeWriter` / `SuperDropOfferText` / `FileOperations+Receive`; rule book §9.3–§9.10 and `samples/paths.json`).**
- **The conversation.** `offer` (a summary: counts, total size, top-level names, ≤ 20 shown) → the full entry list in ≤ 64 KiB `list` parts, all before any answer, each part checked by the receiver as it arrives (`SuperDropList`; the
  first bad path closes the line with `error protocol`) → `accept` (goes out with the last part if the person already said yes) → the files in list order with no round trip per file (`file`, data frames with per-file offsets, `fileend` + SHA-256; a 0-byte
  file has no data frame) → `done` → `saved` only when everything is checked and landed. A wrong hash or size = `error` with the file's index and the receiver removes everything. One connection per transfer. A one-file offer keeps the one-file card.
- **Paths are hostile text.** `SuperDropPaths` refuses the WHOLE list before a byte is written: absolute, empty component, `.` / `..`, NUL / control characters, too-long component or path, deeper than 128, a file and a folder of one name,
  two names that are one on APFS (case, Unicode form, full case folding), an entry below a file. `samples/paths.json` holds the cases both apps run (14 ok with their cleaned form, 33+ refused). Leading dots are stripped only from a TOP-LEVEL name
  (a hidden file inside a folder keeps its dot). The walker runs the receiver's own `SuperDropList` over what it is about to offer, so a list the other side would refuse is never offered.
- **Walking** (`SuperDropWalker`, off the main thread, cancellable, "Preparing…"): folders before their contents, sorted by name bytes; symbolic links and aliases are not followed and not sent ("2 links were not sent" on the card); a package is a
  folder of its files; two top-level items of one name are numbered on the wire ("Photos", "Photos 2", "notes.txt", "notes 2.txt"). A file whose size changed after the walk stops the transfer (nothing stays on the other side).
- **Writing** (`SuperDropTreeWriter`): `openat` / `mkdirat` with `O_NOFOLLOW` / `O_EXCL` (+ `O_RESOLVE_BENEATH` where it exists) inside NB2's hidden `.se-…` staging folder (`FileOperations.beginReceive` → `SuperDropHolder`, in the `StagingLedger`), every file
  quarantined. Only after the last file is checked does `landReceived` move each TOP-LEVEL item to the first free name ("Photos 2"); a cancel, a failure or a timeout removes the holder: **the receiver keeps nothing of an unfinished transfer** (NB6 adds resume).
  One `JournalOp.receive` entry with every top-level item (⌘Z sends them all to the Trash while their stamps hold). **NB3b's helper receives the same way but does not journal** (it has no journal; its transfers are not undoable).
- **Progress and Cancel.** Both sides are TR1 transfers (`beginNetwork`): "1.2 GB of 4.8 GB — 12 MB/s — about 2 min left" (`TransferText.progressLine(…, speed:)`, `TransferText.speed`, additive), the current file, the ring and Cancel. Cancel from the row or the map; the
  other side shows "Cancelled by NAME". `ProcessInfo.beginActivity(.idleSystemSleepDisabled)` runs while a transfer runs (`features.superdrop.awake`).
- **The line to one computer.** Sends to the same computer take turns in the order asked (`SuperDropExchanges.pump`: the later one has a transfers row "Waiting for the transfer before it…", `TransferText.waitingForEarlierSend`, and its own Cancel); sends to other computers
  and different senders to one receiver run side by side (NB2's limit of 4 incoming connections stays). A finished send to a computer leaves `outgoing` when the next send to it starts. `IncomingGate.answered` releases "one question at a time per sender" once the question is accepted.
- **Measured** (CoreTests `NB4_SuperDropGateAndSpeedTests`, debug build, loopback, every transfer accepted at once): 10,000 files of 2 KiB (20.5 MB) arrive in 1.16 s (~8,600 files/s) against 0.05 s for one file of the same size: the cost per file is
  open + hash + one control frame, never a round trip.
- **Test state** `features.superdrop`: `incoming[]` / `outgoing[]` gained `items files folders top topNames links current filesDone savedPaths`, outgoing `queued sequence status`, `awake{started,ended,active}`; `features.transfers.transfers[]` `speed inLine`.
  e2e `NB4_SuperDropManyFilesTests` (1,000-file tree, taken names, progress + speed + line + awake, cancel from the sender's map / row and the receiver's row, a waiting send cancelled, two senders / two receivers side by side, the helper receiving a folder);
  a hostile list needs a lying sender, so it is proved in CoreTests (`NB4_SuperDropSessionTests`, `NB4_SuperDropPathsTests`). Pictures `NB4-question-many-items[-dark].png`, `NB4-progress.png` (taken in the VM: no glass).

**NB5 — names and sizes arrive safely on the other system (Core `SuperDrop/SuperDropNameRules.swift` / `SuperDropPaths` (`SuperDropList`) / `SuperDropReceiving`, `Features/SuperDrop/SuperDropNamesView.swift`; rule book §9.3, §9.10, §10.3–§10.4 and the new §11; `samples/names.json`, `paths.json`, `frames.json`).**
- **The sender sends raw names; the RECEIVER writes them by ITS system's rules** (`SuperDropNameRules.mac` / `.windows`, pure). The wire refuses only the hostile things (NUL / control characters, raw `.` / `..`, absolute, empty component, > 1024 bytes, > 128 deep, a parent that is not an earlier folder, the very same raw path twice —
  compared by UTF-8 bytes, so `é` composed and decomposed are two paths). **Mac → Mac is byte for byte**: `:` stays (NB2's `:` → `-` is gone), spaces stay, no Unicode normalisation; only a TOP-LEVEL name loses leading dots (a nested `.gitignore` keeps its dot), controls and bidi overrides go, and a component is cut to 255 UTF-8 bytes keeping a short extension.
  **Windows** (the reference the Windows app implements; here a Mac receiver applies it under `SE_SUPERDROP_RECEIVER_RULES=windows`): `< > : " / \ | ? *` → `_`, trailing dots and spaces removed, reserved names (CON PRN AUX NUL CONIN$ CONOUT$ COM0–9 LPT0–9, COM¹²³ LPT¹²³, any case, any extension) get `_` after the stem, 255 UTF-16 units.
- **No refusal for a name any more.** Two entries that are one name once written (compared by NFC + full case folding + NFD, `A.txt` / `a.txt`, `é` / `e`+U+0301, `ß` / `ss`) get the next free number ("a 2.txt", folders and names without extension "a 2") and count as changed. A path too long for the receiver (Mac 1023 units, Windows 259, counting the Downloads path; 72 kept free, never under 100) is
  SHORTENED component by component (floor 8) at the moment the list is read, never half way; only a list that still cannot fit is refused whole. Numbering against a file already in Downloads (`landReceived`) is NOT reported as a change.
- **Told to both sides.** `SuperDropList.changedCount` / `.changes` (first 100) → the receiver's question card says "N names will be changed to fit this computer", its TR1 row "N names were changed to fit this computer" (never its own name); `saved` carries `names: {n, list:[{from,to}]}` (≤ 100 pairs, ≤ 56,000 bytes) and the sender's row and map status say "N names were changed on OFFICE-PC". Both have **Show** (`SuperDropNamesLine`, a popover:
  `SuperDropNamesList`, old → new, first 100 and "and N more"), identifiers `superdrop.names.<…>.line|show|list`. Additive shared edits: `Transfer.changedNames` / `changedNamesComputer`, `TransferListView`.
- **Size before sending.** The offer carries `largest`; the receiver asks the VOLUME for the most one file can hold (`volumeMaximumFileSizeKey` through `SuperDropReceiving.maxFileSize(in:)`; never guessed from a format name; `SE_SUPERDROP_MAX_FILE_BYTES` overrides under e2e) and declines `size` + `max` BEFORE the card and before any byte; the sender says "OFFICE-PC can’t store files over 4 GB".
  `space` now reads "Not enough space on OFFICE-PC for 4.8 GB". Test state `features.superdrop.incoming[].names` / `outgoing[].names` = `{count, list:[{from,to}]}`, `incoming[].tooLargeLimit`. Core tests `NB5_SuperDropNamesTests` (+ `names.json`, which `make_names.py` makes with code that shares nothing with the Swift); e2e `NB5_SuperDropNamesTests`.

**NB5b — Mac apps, links, Finder tags and Mac-only data arrive as they are (Core `SuperDrop/SuperDropMacData.swift` / `SuperDropMacReader` / `SuperDropLinks`, the walker, tree writer and sessions; rule book §12; `samples/macdata.json`).**
- **Wire format: a structured object `m` on each `list` entry** (not an AppleDouble blob: it is the same bytes on every system, bounded field by field, and Windows can keep it untouched). File `{"p","s","m"}`, folder `{"p","d":true,"m"}`, link `{"p","l":"<target>"[,"m"]}`. `m`: `c`, `t` (created / modified, ms), `o` (permission bits, only when not the default), `f` (1 hidden, 2 locked), `a` (small attributes `{name: base64}`, ≤ 2 KiB each, ≤ 16 KiB an entry), `x` (`[{n, s}]` big attributes of a file: a resource fork, a custom icon), `n` (the true Mac name when a control character was replaced). Unknown members are ignored. Big attributes travel after the file's data in ONE continuous stream (size = data + the big values; the `fileend` SHA-256 covers all of it; the offer size, the progress and the free-space check count it). Limits in `SuperDropMacRules`; the receiver checks every limit before writing anything and refuses the whole transfer (`error protocol`) otherwise.
- **Applying (Mac receiver)**: attributes by `fsetxattr` on the open file; the receiver's own quarantine on every file and folder (links none); mode = `sent & 0o755` with an owner floor (`|0o600` file, `|0o700` folder: a mode the owner cannot read would make the item unusable to its own receiver — a deliberate deviation from "apply the sender's bits"), never s / t bits, never group / other write, no ACL; file dates when the file is finished, folder modes and dates last in reverse order; **locked (`UF_IMMUTABLE`) after landing, children first** (`lchflags`) — a received item with locked content cannot be moved to the Trash: ⌘Z reports it (a test clears the flag before it deletes its fixture). **Deny list** (`SuperDropMacRules.isDenied`): `com.apple.quarantine`, `provenance`, `macl`, `rootless`, `com.apple.system.*` and ACLs are never sent and never applied.
- **Links**: a link is listed only when its target, resolved LEXICALLY against its own folder, stays inside the top-level item and is not absolute; resolution may follow the transfer's own validated links (≤ 16 hops, a loop is refused). **Deviation from the brief ("does not run through another link")**: its own acceptance (`Foo -> Versions/Current/Foo` with `Versions/Current -> A`) needs exactly that; safety is kept because the receiver re-checks every link against the same list, paths are compared with the receiver's name folding (never `lowercased()`), and the writer uses `symlinkat` inside the holder and never follows a link. Links come after the folders in the write order. Other links, sockets, devices and pipes are counted ("1 link was not sent." on the receiver's card `superdrop.question.map.links` and on the sender's row `superdrop.links:<peer id>`). A Finder alias is a file with FinderInfo and bookmark data: Mac data, not a link.
- **`Icon\r`**: a nested name with control characters goes in `p` with each control character replaced by `_` and the true name in `m.n`; the Mac receiver restores `n` only if `substituted(n)` is the last component of `p`, `n` is valid and §11 did not change or number it; Windows writes `Icon_` and keeps `n` in the stream.
- **Windows keeps what it cannot apply in one NTFS stream `superdrop.mac`** and sends it back as it came. The stand-in (`SE_SUPERDROP_RECEIVER_RULES=windows`, e2e only) applies only dates, locked-as-read-only and hidden, writes `0644` / `0755`, writes links as small files and keeps the rest in ONE extended attribute `app.superexplorer.superdrop.mac` (`SuperDropMacStream.standInAttribute`, JSON); the walk with `standIn: true` reads that attribute back and sends only that. `SE_SUPERDROP_HOSTILE_SENDER=1` makes the walker add hostile modes and attributes (`makeHostile`).
- **Cost**: NB4's ten-thousand-small-files measurement was 1.18 s before, 1.33–1.44 s on a loaded Mac after (one `lstat` and one `listxattr` more per entry); an entry with no Mac data adds no member to its list line.
- **Gotchas**: `codesign --verify --deep --strict` fails on ANY copy of an Apple app in `/System/Applications` (its seal has omit rules a copy cannot keep: measured on Calculator, Stickies, TextEdit, Chess, Dictionary), so a system app is compared tree for tree and the codesign proof is a hand-made ad-hoc signed bundle with a framework; **never run a received program in a test** (the receiver's quarantine mark makes the system assess it and a command line has nobody to ask: the test hangs) — the e2e checks the x bits (`access(X_OK)`), the signature and the quarantine attribute only; opening the received app is a hand check. The tag dots of the receiver's list are `features.list.accessories` (names), not `features.tags.dots` (icon view only).
- Test state: `features.superdrop.incoming[].links` / `outgoing[].links`. e2e `NB5b_SuperDropMacDataTests`; Core `NB5b_SuperDropMacDataTests`. Hand checks: a real double-click opening the received app (Gatekeeper's question), Finder drawing the custom icon and the tags, a real Windows PC.

**NB6 — a broken connection continues where it stopped (`Features/SuperDrop/SuperDropExchanges.swift`, Core `SuperDrop/SuperDropResume.swift` + the machines / sessions / line; rule book §13, samples `resume.json` and `frames.json`).**
- **Pause, not failure.** A transfer that was accepted and whose line ends other than by `saved` / decline / cancel / error is *paused* on both sides (`SuperDropIncoming` / `SuperDropOutgoing` states `paused` and `noContact`, the TR1 row's `Transfer.pause`: "Paused — waiting for NAME" / "No contact with NAME for 24 hours"; a paused row has a bar and Cancel, the ring is visible but does not spin, no `beginActivity`). Both speak resume only when both hellos carry `"resume":1`; otherwise it is NB4 as before. Dead line = 15 s of silence (`ping` every 5 s, `SuperDropLine`).
- **The receiver waits, the sender reconnects** (`reconnectIfDue`, a 1 s `tick()`): by the peer's ID on the map (a new address is its new announcement), ≥ 5 s between tries, backoff 5-10-20-40-60 s, at once on a wake / network change (`NWPathMonitor`, `NSWorkspace.didWakeNotification`; `kicks` in the state counts them). The new line must pass `SuperDropPeerCheck.check` with the ID the transfer was agreed with (`SuperDropReceiveBook.answer(id:peer:)`: `proceed` / `unknown` / `later` / `saved`); everything else is "unknown transfer" and writes nothing. Resume never re-asks, never changes the list except by the changed-file rule, never writes past an agreed size.
- **On disk.** The receiver's holder has `list.json` (once, at accept) and `resume.json` (atomic replace, after `fsync`: ≥ every 5 s while data comes, every 32 MiB, on each finished file ≤ 1/s, exact when the line ends); the sender keeps `<userData>/superdrop/outgoing/<id>.json` (list, where each item is, stamps) so ⌘Q and a restart are pauses. A finished transfer leaves a `finished.json` line so a late `resume` is answered `saved`. A damaged or missing record = cannot continue (the holder goes at launch). **The staging ledger keeps a valid paused holder** (`StagingLedger.sweep(keeping:)` + `SuperDropResumeFiles.keeps(holder:)`); a holder with no valid record or 30 days without contact (`keepLimit`) is swept as before. **A new place that removes `.se-…` working folders must go through the ledger, never by pattern.**
- **The helper (NB3b)** receives resumable transfers of its own with the same session code and recovers them at start (`book.recover(ledger:keepUnknownAsLater: true)`); a resume for a transfer it does not hold gets `later`. It does not take over the app's holder.
- **Test seams (`SE_E2E=1` only):** commands `superdrop.test.cut-line` / `restore-line` (no line in either direction while cut, lines already up break), `superdrop.test.wake`, `superdrop.test.network-change`; `SE_SUPERDROP_CONTACT_LIMIT_MS`; a "new address" is an app restart (new port in the directory record). State: `features.superdrop.incoming[i]` / `outgoing[i]` gained `paused`, `pausedText`, `contact`, `attempts`, `state` (`paused` / `noContact`), and `features.superdrop.resume` = `{lineCut, kicks, resumes, reconnects, quitPauses, contactLimit, restored}`. Ids: `superdrop.incoming-status:<ID>`, `superdrop.try-again:<ID>`, `superdrop.cancel-incoming:<ID>` (Remove after 24 h), `superdrop.cancel:<ID>`. **A headless `swift test --filter NB6_` also matches the e2e struct of the same name: always add `--skip E2ETests` (and run e2e only in the VM).**
- Tests: CoreTests `NB6_*` (record, ledger, machines, rules from `resume.json`, two real sessions over loopback TLS with a cut line, `NB6_SuperDropSpeedTests` 1 GiB bench under `SE_BENCH_GB=1`), e2e `NB6_SuperDropResumeTests` (VM). Hand checks: a real cable / lid / Wi-Fi change, two real Macs, Windows.

**NB7 — trust a computer, or block it (`Features/SuperDrop/SuperDropTrustCenter.swift`, `SuperDropQuestionCard`, `SuperDropSettingsView`, Core `SuperDrop/SuperDropPairing` / `SuperDropPairingSession` / `SuperDropTrust` / `SuperDropTrustText`; rule book §14, samples `pairing.json` made by the independent `make_pairing.py`).**
- **Pairing = numeric comparison with a commitment, over the authenticated TLS line** (§14.3): the initiator sends `pair{commit}` (SHA-256 of a domain string, both IDs and its nonce), the responder answers `pairnonce`, the initiator opens with `pairopen`; a nonce that does not open the commitment closes the line. Both sides show the same six digits ("482 913": `SuperDropPairCode`, from both IDs and both nonces). `pairmatch{ok}` carries each person's press. **A computer is trusted only when BOTH pressed "They match"** (`SuperDropPairingMachine`, pure, `NB7_SuperDropPairingTests`); a "They don't match" from either side stores nothing and both say "The codes don't match. Someone may be between you and NAME. Nothing was trusted." 2 minutes (`SE_SUPERDROP_PAIRING_MS` under e2e) then nothing is trusted. A hello with `pair:1` says a computer speaks it; a receiver that does not trust the sender sends `pairwant` after its hello and the sender starts the pairing on the same line as its file. **Files and trust are independent** (accept / decline never depends on trust, a transfer that ends keeps the line until the pairing has its result).
- **Trust with no file** (node ▸ Trust…, File ▸ Trust Computer with Super Drop…): `SuperDropPairingSession` is a line that exists only to pair (hello, `pair{alone}`); the other side shows `SuperDropPairingRequestCard` ("ANNA-MBP wants to trust this Mac — code 482 913", They match / Not now), never a transfer. A `pairwant` that arrives on such a line is ignored (it is a pairing already; found by the e2e). Node commands act on `SuperDropService.shared.selected`: `superdrop.trust`, `superdrop.stop-trusting`, `superdrop.block`, `superdrop.unblock` (File menu `.file(46, …)`, palette, test handle).
- **One store** (`SuperDropTrustStore`, settings namespace `superdrop-trust` = `{trusted: [{id, name, since}], blocked: [{id, name, since}]}`): the app writes, the NB3b helper only reads (`SuperDropHandOverSignal.trustChanged` makes it read again). A trusted computer is its ID, never its name: a rename (seen in the hello) updates the stored name and keeps the check (`noteName`). **Same name, different ID** = `lookalike(of:name:)` (§11.5 name folding, so "STRASSE" / "Straße" and a decomposed `é` count): the map node, the question card and the notification say "Not the OFFICE-PC you trust" and get no check.
- **Block and limits are one decision, `SuperDropAdmitter.admit`, taken before a card, a notification, a badge, a sound or a code exists** (app: `SuperDropExchanges` question + pairing-request admitters; helper: same code, read-only store): blocked first (answered `error busy`, the sender is not told why), a trusted computer is let through, a stranger is counted (3 per computer, 12 all strangers, 600 s sliding window, a refused one is not counted) and over the limit answered `error busy` + `wait` seconds: the sender's row reads "OFFICE-PC isn't taking more questions from you right now. Try again in 9 minutes." (`SuperDropTrustText`). A blocked computer may still be seen on the map, drawn as blocked. Settings ▸ Super Drop has **Trusted computers** (Stop Trusting) and **Blocked computers** (Unblock), each with name, short ID, since.
- **Previews stay off** (no picture or thumbnail from anybody, trusted or not), TLS is unchanged, `proof` / `contact` / `autoAccept` stay reserved. The notification body carries the code ("Report.pdf · 2.4 MB · Code 482 913").
- **Test state** `features.superdrop.trust` = `{trusted[], blocked[] ({id, shortID, name, since}), blockedRefusals, limitedRefusals, lastLimitedWait, lineOutcomes, pairings[{peer, alone, incoming, code, myPress, outcome, message, active, needsPress}], limits}`; the helper's state has `blockedRefusals` / `limitedRefusals`. Identifiers: node `superdrop.trusted:<ID>` / `.blocked:` / `.lookalike:` / `.pair-code:` / `.pair-match:` / `.pair-note:` / `.pair-ok:`, question card `superdrop.question.<map|popover>.{code,match,no-match,lookalike,trusted,pair-message,block,waiting}`, request card `superdrop.pair-request.<map|popover>.{title,code,match,not-now,waiting}`, Settings `settings.superdrop.{trusted|blocked}:<id>`, `…stop-trusting:<id>`, `…unblock:<id>`. Commands (e2e only) `superdrop.test.pair-match` / `pair-no-match`. The e2e picks a node by clicking `superdrop.peer:<ID>` and then runs `app.menu(["File", title])`.
- Tests: CoreTests `NB7_SuperDropPairingTests`, `NB7_SuperDropTrustTests`, `NB7_SuperDropPairingSessionTests` (real TLS sessions on loopback); e2e `NB7_SuperDropTrustTests` (VM; real apps over real TLS, including a twin app with the same name and another hardware ID, and the login helper). Pictures `NB7-code[-dark]`, `NB7-trusted[-dark]`, `NB7-settings` come from the VM: flat, no glass. Hand checks: two real Macs whose people compare the code, and the real notification with the code in its body.

**NB8 — always the fastest road, and the person sees which one (Core `SuperDrop/SuperDropRoad` / `SuperDropLineGovernor` / `SuperDropWorkList` / `SuperDropLaneRegistry`, `SuperDropSenderSession` / `SuperDropReceiverSession`, `Features/SuperDrop/SuperDropExchanges.swift` / `SuperDropService.swift` / `SuperDropMapViewController.swift`; rule book §15, samples `roads.json` / `frames.json`).**
- **Roads (§15.1).** `SuperDropRoadKind` (cable < wifi < other; `token`, `word`, `symbol` `cable.connector` / `wifi`) comes from `NWBrowser.Result.interfaces` (`NWInterface.InterfaceType`: wired Ethernet incl. USB / Thunderbolt Ethernet adapters = cable, Wi-Fi = wifi; a Thunderbolt Bridge is not told: hand check) — never from an address. `SuperDropService.orderedRoads(of:)` / `shownRoad(of:)`: the best one is shown in the node's subtitle and VoiceOver label; none told = no word. `SuperDropRoadProbe.firstThatConnects(_:timeout: 2)` tries the roads best first and drops one that does not connect in 2 s without a word; `requiredInterface` pins the line to its road.
- **Lines (§15.3-§15.5).** Hello capability `lines` (1-4; absent = 1). The receiver hands a token in `accept` / `go`; an extra line is a normal TLS line whose first message is `join {id, tok}`, answered `joined`; anything else (wrong token, wrong computer, a fifth line, a finished or paused transfer) gets `error unknown` and writes nothing. A join is never a question and never counts for NB7's limits. `SuperDropSenderSession` keeps a `SuperDropWorkList`: every file goes out once, whole, on whichever line is free; a line that ends gives its file back (it starts again from its beginning elsewhere); no line left = NB6's pause. `SuperDropLineGovernor` (not a setting, not a guess): add a line after 0.5 s when files are unbegun and at least 1 s of work is left, keep it only if the speed rose by 10 %, never more than 4, no ranges of one big file. A better road appearing opens a line on it at once (`setRoads`); a vanishing road closes its lines (`roadGone`).
- **Many small files (§15.7).** The sender reads ahead (4 MiB a line) and sends `file`, data and `fileend` of small files in one write (≈ 512 KiB / 64 files); the receiver does not write its record after every small file. `make superdrop-bench` (`NB8_SuperDropBenchTests`, `SE_BENCH=1`): 1 GiB 1.7 s; 10,000 x 100 KiB 1.9 s = 1.08-1.2x (2.29x before); 10,000 x 2 KiB 1.3 s.
- **Row and map.** `Transfer.road` / `lineCount`: the speed line reads "12 MB/s over Cable" (`SuperDropRoads.line(speed:road:)`); `SuperDropOutgoing` keeps `lines`, `road`, `peakLines`, `linesOpened`.
- **Test seams (`SE_E2E=1` only).** The directory record may list `roads: [{kind, port}]`, each its own TLS listener (`SE_SUPERDROP_ROADS`); commands `superdrop.test.add-road.<cable|wifi>` / `remove-road.<cable|wifi>` plug / pull a road of THIS computer; `SE_SUPERDROP_ROAD_THROTTLE_MS` slows a kind of road on the sender; `SE_SUPERDROP_LINES=1` makes the receiver an old-style peer. State: `features.superdrop.peers[]` gained `road`, `roadWord`, `roads`; `outgoing[]` `lines`, `peakLines`, `road`, `chosenRoad`, `linesOpened`, `lineRoads`; `incoming[]` `lines`, `peakLines`; `features.transfers.transfers[]` `road`, `lines`. e2e `NB8_SuperDropRoadTests` (VM), Core `NB8_*`.
- **Gotchas.** `evaluateRoads()` runs again after every lane ends: with all lines taken on a worse road the worst one is retired and its place goes to the better road only once it ends. A retired line carries on whenever no other line is alive (the stall seen when the cable line ended first), so the transfer never waits for a line that is gone. A timing test that needs "four lines" needs enough files to still be unbegun when the governor has added three (`NB8_SuperDropLinesTests` uses 120). A round trip per file was the cost of small files, never the hash. **Hand checks (two real Macs):** a real cable plugged in mid-transfer, Wi-Fi + cable at once, a Thunderbolt Bridge, 10 GB on gigabit in about 90 s.

**NB9 — decide who can see this Mac, per network, and where received files go (Core `SuperDrop/SuperDropVisibility` / `SuperDropNetwork` / `SuperDropReceiveFolder`, `Features/SuperDrop/SuperDropVisibilityCenter` / `SuperDropReceiveCenter`, the helper's `HelperController` / `HelperReceiver`; rule book §16, samples `visibility.json` made by the independent `make_visibility.py`).**
- **Three modes** (`SuperDropVisibility`: everyone / trusted / nobody; Settings ▸ Super Drop ▸ "Who can see this Mac", the menu of my own node, File ▸ group 47, commands `superdrop.visibility.everyone|trusted|nobody`). Only trusted: the hello has no `n` and TXT `vis=trusted` (an old reader shows `Computer <short ID>`); a reader draws such a computer only when it trusts the ID, under the name it stored (`SuperDropReader.shown`; the others are counted, never drawn: `features.superdrop.visibility.hiddenByMode`). Nobody: no announcement at all (the transport's `setAnnouncement(nil)`); browsing and sending go on, running transfers finish, a paused one waits (`Transfer.Pause.hidden`). A question, pairing or resume from a stranger is refused by `SuperDropAdmitter` with NB7's limit answer (`SuperDropVisibilityGate`), uncounted, so the wire never tells the mode.
- **Networks.** `SuperDropNetworkFingerprint.make` = first 16 bytes of SHA-256 over `"sd-net-1|<router MAC>|<router IPv4>"` from `SCDynamicStore` (`SuperDropNetworkProbe`): no Location permission, never shown or sent. Wi-Fi name / BSSID need Location and the ARP table is not readable unprivileged — measured. A network that cannot be read counts as new. `SuperDropNetworkBook` (bounded 32, oldest out) keeps one mode per fingerprint in settings namespace `superdrop-visibility`; a never-seen network starts as Nobody and the map shows ONE line "New network. Who can see this Mac here?" with the three choices (`superdrop.network-line[.text|.everyone|.trusted|.nobody]`). `NWPathMonitor` re-reads within seconds. **The app writes the list; the helper reads it and decides with the same `SuperDropVisibilityResolver`.** Windows follows its Public / Private category (rule book only). **Several networks, a cable, a wake-up (review):** each network service is a *link* (`SuperDropNetworkProbe.readAll`, Wi-Fi and Ethernet hardware types only; Core `SuperDropNetworkFingerprint.link`): told (router + hardware address), **pending** (router address without its hardware address, e.g. right after waking: Nobody, no question, re-read every 2 s, unknown after 30 s — `SuperDropPendingTracker`), or unknown. A wired link with **no router** (a cable between two Macs, Thunderbolt Bridge) is one stable network (`sd-net-1|link|wired|selfassigned|local`, so it is asked once); a Wi-Fi link with no router stays unknown (asks every time). With several links the **most restrictive mode wins** and one answer applies to all of them (`SuperDropNetworkBook.state(for: links…)`; rule book §16.5, samples `links` / `networks`). `SE_SUPERDROP_NETWORK_ID` accepts `a,b` (several), `pending`, `offline`.
- **Save received files to** (Settings ▸ Super Drop ▸ `settings.superdrop.receive-folder`, namespace `superdrop-receive`: path + bookmark). Every place that used Downloads (space check, NB5 limits and path budget, NB4 holder, quarantine, NB6 holders, the journal, the helper) asks `SuperDropReceiveStore.resolve`; a folder that is gone / not a folder / not writable → Downloads, one notice (`settings.superdrop.receive-notice`, map line `superdrop.receive-line`), never an error mid-transfer.
- **Accept without asking** per trusted computer: `SuperDropTrustEntry.acceptWithoutAsking` (written by the app only; the helper reads it; stopping trust turns it off), Settings' trusted list (`settings.superdrop.accept-without-asking:<id>`) and the node menu line. `SuperDropAutoAccept.applies` needs the TLS-proved ID to be a trusted entry with the switch; every other check still declines. No card; notification category `superdrop.receiving` ("Receiving 3 items from “OFFICE-PC”", Show / Cancel) and the usual TR1 row.
- **Test seams (`SE_E2E=1` only).** `SE_SUPERDROP_NETWORK_ID` / `<SE_USER_DATA>/superdrop/e2e-network-id` + command `superdrop.test.network-refresh` (the helper reads the same file); `<SE_USER_DATA>/e2e-superdrop-receive-pick.json` (Other… panel); command `superdrop.test.ask-hidden` with `<SE_USER_DATA>/e2e-superdrop-ask.json` (`{"path": file}`: a stranger that already knows a hidden computer's address sends to it; the service keeps `hiddenForTests`). State `features.superdrop.visibility` = `{mode, isNew, fingerprintKnown, stateText, reads, networkChanges, networks, wire, hiddenByMode, republished}`, `features.superdrop.receiveFolder` = `{path, folder, isChosen, unusable, notice, toldAbout, fallbacks, asks, panelAsks}`, `features.superdrop.autoAccepted`; helper state `visibility networkIsNew announcedMode receiveFolder receiveFallbacks autoAccepted`. The map's own state is `superdrop.me.state`.
- **Gotchas.** A Bonjour hello change at runtime recreates the listener (the port changes) — hand check on a real network. The fingerprint sample test pads one-digit MAC parts (`normalized(mac:)`). Tests: Core `NB9_*` (46), e2e `SuperDropVisibilityTests` (VM). Hand checks: a real café / hotspot, a second real network at home, sleep / wake, two real Macs.


**NB10 — arrange the map like your own room (Core `SuperDrop/SuperDropArrangement` / `SuperDropArrangementStore` / `SuperDropLastSeen` / `SuperDropProfile`, `Features/SuperDrop/SuperDropArrange` / `SuperDropProfileCenter`, the map and Settings; rule book §17, samples `placements.json` made by the independent `make_placements.py`, `txt.json` / `identicon.json` extended).**
- **A place is `{angle, distance}`** (angle in turns clockwise from the top, distance in rings 0.5…3), normalised to the map's rings so it survives a resize; `SuperDropArrangement.point(of:)` / `placement(at:)` turn it into a point and back. **Hand placements are NOT NB1's slots**: stored by ID in settings namespace `superdrop-arrangement` (`SuperDropArrangementStore`: 500 IDs, oldest unseen first, with the last-seen date, system and model of each computer), **never sent anywhere**, kept apart from the automatic slot so NB13 can promise "a computer I placed by hand never moves by itself". A computer nobody placed still takes NB1's lowest free slot that is not too close to a hand-placed one (`SuperDropPeerBook.applyPlacements`). Nodes never overlap (150 × 114 blocks, 20 pt tolerance; **no tolerance against my own block**, whose words are never drawn over): `settle` finds the nearest free grid spot (10 pt steps, 700 pt reach). **Reset Arrangement** (right-click on the empty map, File ▸ Reset Super Drop Arrangement…) asks first (`PlainAlert`; `sidebar.alert-default` / `-cancel` in a test).
- **The drag** is a SwiftUI `DragGesture` on the node (a real mouse drag in the e2e reaches it); a drop is `SuperDropService.place(id, at:)`. Keyboard: arrows pick (NB1), **⌥⇧ + arrow moves the picked computer one step (40 pt)** through the commands `superdrop.move-left|right|up|down` (the chord is in each title: "Move Right  (⌥⇧→)"); `superdrop.move-closer|farther` have no chord (palette, VoiceOver), Return = Send Files…, Esc picks nobody. **One list of screen-reader actions** (`SuperDropArrange.actions(for:offline:)`: Send Files…, Trust… / Stop Trusting, Block / Unblock, Move Left / Right / Closer / Farther) feeds both the node's `accessibilityAction`s and the e2e seam `superdrop.test.action` (`<userData>/e2e-superdrop-action.json` `{"id","action"}`), because a test cannot invoke a VoiceOver custom action. The node's label says everything ("ANNA-MBP, Mac, ID …, reached over Cable, trusted, last seen 2 hours ago"); my own node says who can see me.
- **A trusted computer that stops announcing stays, grey** (`SuperDropPeerBook.markOffline`, `isOffline`; built in `SuperDropService.reconcileOffline`): drawn grey (`SuperDropPicture(grey:)`, **drawn grey, not `.saturation(0)`** — the filter is not applied by every renderer), name in the secondary colour, "Last seen 2 hours ago" (`SuperDropLastSeen`, the system's relative formatter; the clock `service.clock` ticks every minute while the map is on screen), Send Files… dimmed with the reason (`superdrop.offline-reason:<id>`); **`SuperDropSend.choose(for:)` and the `superdrop.send-file` command refuse a grey computer**. A paused NB6 transfer still shows. Back on the network = normal at once; a stranger that leaves is gone; an un-trusted gone computer leaves. After a relaunch the trusted ones the last run knew are shown grey (once the network has settled).
- **My name and colour** (`SuperDropProfile` in settings ns `superdrop-me`, `SuperDropProfileCenter`): Settings ▸ Super Drop ▸ Name (`settings.superdrop.name`, cleaned and cut by §2.2 as typed, the 63-byte limit shown) and Colour (`settings.superdrop.colour`: Automatic + the eight hue names), also in my node's menu. The hello carries `c=<hue name>` (only with vis=everyone; the picture's PATTERN stays the ID's, `SuperDropIdenticon(id:chosen:)`). A change re-announces within a second (`meChanged`), in the line's hello and in the NB3b helper (`HelperController`). NB9's trusted-only mode still sends no name and no colour, and a reader ignores a `c` next to `vis=trusted` (review decision, rule book §16.2 / §17.6); NB7's rule stays: a trusted computer's stored name changes only from an authenticated line.
- **The list** (`SuperDropListView`, a SwiftUI `Table`; Map | List segmented control above the map, View ▸ Show Super Drop as List / as Map, `superdrop.show-list|map`, remembered in `superdrop-view`): the same `SuperDropService.peers` (rows are `SuperDropListRow.rows(from:)`, never a second list), sortable by name, picture / name + check or lookalike warning / system / short ID / road / status, same right-click menu (`.contextMenu(forSelectionType:)`), Return = Send Files…. Ids `superdrop.list`, `superdrop.list.name:<id>`.
- **Test state** `features.superdrop`: `peers[]` gained `offline`, `lastSeen`, `colour`, `actions`, `placement`; `arrange {placed, points, shrink, saved, resets, resetAsks, hasHandPlaced, offline, colours, stepNames}`, `profile {name, colour, changes, republished, announcedName, announcedColour}`, `viewMode`, `list[]`. Ids: `superdrop.send:<id>`, `superdrop.offline-reason:<id>`, `superdrop.me`, `superdrop.peer:<id>`. e2e `NB10_SuperDropArrangeTests` (VM, five tests; the list picture shows a road and a grey "Last seen" computer), Core `NB10_SuperDropArrangeTests` (20).
- **Gotchas.** A SwiftUI `.disabled` button is not reported disabled by the driver's AX reader: assert the dimmed state through `actions`, the menu line and the reason text. A VM picture is flat (no glass). The "not placing under my own words" rule needs my block's real height (177, with the visibility line and room under it). Hand checks: a real VoiceOver pass, a real mouse drag on a trackpad, two real Macs.

**NB11 — send from anywhere in the app (Core `SuperDrop/SuperDropMenuList` / `SuperDropHistory`, `Features/SuperDrop/SuperDropSendAnywhere` / `SuperDropHistory`, the map, the Drop Stack card; rule book §18).**
- **No new wire message: every way in ends in ONE funnel, `SuperDropSendAnywhere.send(_ files:, to:, via:)`** → `SuperDropSend.send` → `SuperDropExchanges.shared.send(…)`. Trust, limits, roads, lines, resume and NB9's rules hold unchanged. `via` (`menu`, `file-menu`, `drop`, `dropstack`, `choose`) is only for the test state (`features["superdrop-send"].ways`). **A drop on a computer is always a copy**: the delegates answer `.copy` (or `.forbidden`) and never call `FileDrop.perform`; the sender's files are never moved, trashed or journaled.
- **The computer list** is Core `SuperDropMenuList.build` (trusted-and-announcing by name, other announcing ones by name, grey NB10 ones dimmed last; blocked never; `menuCap` 12, `sidebarCap` 8; `hidden` = the rest). Context menu line `superdrop.send` (a `.lines` contribution in the clipboard group, order 11 — right after Share; **it sits inside Share's block, so a test that expects a divider right after Share skips this line**), File submenu = **fixed slot commands** `superdrop.send-to.1…12` (title from `menuTitle`, `menuHidden`, `when`, `checked` = trusted) plus `superdrop.send-nobody` / `send-others` / `send-open`, so the palette lists them for free. Core `SuperDropSendable.items` decides what may be sent (files, folders, packages that exist and can be read; links no).
- **Never used = untouched (review):** `SuperDropService.isInUse` (= started or used before; observable) gates the sidebar section, the Drop Stack card's Send menu and the "No computers nearby" line. For a person who never opened Super Drop every menu holds only **Open Super Drop** and nothing starts, browses or asks (`features["superdrop-send"].serviceStarts` stays 0 and `inUse` false; `SuperDropService.startCount` counts `begin()`; e2e `neverUsed` builds the right-click menu, File menu, palette and Drop Stack and reads it, then Open Super Drop makes it 1). **A click that cannot send says why** (`SuperDropSendAnywhere.explainRefusal`: a `PlainAlert` and `features["superdrop-send"].refusal` — "“NAME” can’t be reached right now" / "is blocked" / "There is nothing to send"); a drop is refused by its cursor instead. A drag over a computer asks the drag pasteboard once per `changeCount` (`SuperDropComputerDrop.cache`), not on every pointer move.
- **Sidebar seam (additive, SB1):** `SidebarItem.fileDrop: ((WindowContext) -> any DropDelegate)?` and `isDropTarget: (() -> Bool)?` make a row WITHOUT a `url` a drop target of its own (`SidebarView.dropOnRow`: `.onDrop(of: [.fileURL], delegate:)` + an accent frame while `isDropTarget`); D1's folder rows (`url != nil`, `SidebarDropSeam`) are untouched. The section `superdrop-computers` (order 12, hidden until Super Drop was used) has rows `sidebar.superdrop.computer:<id>` and `sidebar.superdrop.more`; a row click opens the map with that computer selected.
- **Map:** nodes take drops (`NodeDrop`: `.onDrop` + lit frame via `SuperDropDropLight`); empty space does nothing; grey and blocked refuse. **Choose mode** (`SuperDropChooseMode`): `superdrop.send-choose` ("Send with Super Drop…", File ▸, palette, no key) and "Other Computers…" open the map with the strip `superdrop.choose.strip` ("Choose a computer to send “Report.pdf”" + Cancel, Esc = `superdrop.choose-cancel`); a click or Return on a node sends and ends the mode. Map | List | History is one switch (`superdrop.view-switch`).
- **Drop Stack (DS1):** the card shows `SuperDropStackSendMenu` (`dropstack.send`, only once Super Drop was used); sending reads `store.roots` and **never changes the store** — the stack keeps its items (e2e proves count stays, and a fan drag onto a computer journals no move).
- **History** (`SuperDropHistoryStore`, Core; settings namespaces `superdrop-history` = the app, `superdrop-history-helper` = the login helper — two processes never write one JSON file; `merged()` = both by date, newest first, at most 100): paths and outcomes only, never contents, never sent. Recorded at the state changes that already exist (`SuperDropIncoming.finish`, `SuperDropOutgoing.set`; the helper in `HelperController.recordHistory`). View ▸ Show Super Drop History (`superdrop.show-history`) and the map's History page (`superdrop.history`, ids `.when|.peer|.what|.outcome|.show|.gone:<id>`, `.clear`). **Show in Folder** = `SuperDropShowPlan.make` (the folder of the first item that is still there, the items in it selected) → a NEW TAB of the front window (`openInNewTab(folder, select:)`); gone items show "Gone". Clear History asks first (`PlainAlert`, `sidebar.alert-default` / `-cancel`); it empties the app's file and stores `clearedAt` in it, so the helper's older entries are hidden without the app ever writing the helper's file. An entry whose date is not a real one (NaN, 1e300, before 2000, after 2200) is dropped when read.
- **Test seams (`SE_E2E=1`):** `features["superdrop-send"]` = `menu`, `menuHidden`, `sidebarRows`, `sidebarMore`, `choose{active,strip,names,chosen}`, `drop{target,accepts,entered}`, `ways`, `historyShown`, `history[]`, `historyShow`. A SwiftUI `Menu` / table `Button` cannot be pressed by the driver, so two e2e-only commands run the SAME code from a job file `<userData>/e2e-superdrop-job.json` (`{"id": …}`): `superdrop.test.stack-send`, `superdrop.test.history-show`. Drops go through D1's `dragdrop.e2e-drop` with a `point` (the SwiftUI `.onDrop` is reached by it). **Driver fix (shared, `E2EDriver+Input.menu`): an exact menu title wins over the ellipsis-insensitive match** — "Send with Super Drop" (a submenu) and "Send with Super Drop…" (a command) differ only by the ellipsis. Several transfers on one test computer: do not read `incoming[0]` — wait on `state` + `name` (`SuperDropSendAnywhereTests.asking` / `saved`).
- **Hand checks (a test cannot):** a real Finder drag onto the sidebar row and onto a node, the real popup of the right-click menu (the VM's `screencapture` of a menu window fails, and the flat in-process picture does not draw the SwiftUI sidebar list, so there is no picture of either: they are asserted by state), the palette typed by hand, glass. e2e `NB11_SuperDropSendAnywhereTests` (struct `SuperDropSendAnywhereTests`, VM, 11), Core `NB11_SuperDropSendAnywhereTests` (14).

**NB12 — "Why can't I see the other computer?" (Core `SuperDrop/SuperDropDiagnosis` / `SuperDropSystemFacts` / `SuperDropAddress` / `SuperDropTypedStore` / `SuperDropConnectSession` / `SuperDropCompat`, `Features/SuperDrop/SuperDropWhy` / `SuperDropConnect`, the map; rule book §19, samples `versions.json` by the independent `make_versions.py`, `txt.json` extended).**
- **The checklist** (`SuperDropCheckID`: running, localNetwork, firewall, network, vpn, visibility, found, versions — always in that order, `SuperDropDiagnosis.checks(for:)`, pure, from `SuperDropDiagnosisFacts`). Each check is ok / problem / unknown with one sentence and at most one fix (`SuperDropFix`); check 7 is "Not checked yet. Fix “<check name>” first." only while running, Local Network or a network is a problem (the firewall, a VPN and visibility are independent facts and never gate; every row names its check, `SuperDropCheckID.name`). The panel is `SuperDropWhyPanel` on the map (an opaque card over the map faded to 15 %; `superdrop.why` link, `superdrop.why.line:<id>`, `superdrop.why.fix:<id>`, command `superdrop.diagnose`). System facts are read **only while the panel is open**, off the main thread, cached up to 30 s (`SuperDropSystemFacts`); `BoundedProcess.run` for every helper process.
- **How each fact is read, measured on macOS 27.2.1 with no root.** Local Network denied **cannot be measured without raising the question**, so it is read from the transport's status: the DNS-SD error `-65570` (policy denied) or `-65555` (no auth) on the listener or the browser (`SuperDropNetworkProblem.isLocalNetworkRefused`, `SuperDropTransportStatus.localNetworkRefused`); never a probe. Firewall: `/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate`, `--getblockall`, `--getstealthmode`, `--getappblocked <app path>` all answer unprivileged (setting needs root: never done). VPN: an unscoped default route over `utun*` / `ipsec*` / `ppp*` / `tun*` / `tap*`, or `scutil --nc list` with a line that says "(Connected)". The guest-network sentence: nobody seen 15 s after checks 1-6 pass, or every connection to a computer on the map failed (`noteUnreachable`).
- **Fixes only open fixed `x-apple.systempreferences:` URLs** (Privacy ▸ Local Network, Network ▸ Firewall, Network / VPN, Super Drop's own settings pane); recorded, never opened, under e2e. Nothing here ever changes the owner's real firewall, VPN or privacy settings, and a never-used user is left alone: the service starts only for an explicit command (`superdrop.connect` starts it because the person asked).
- **Connect by address** (`SuperDropTypedAddress.parse`: IPv4, bracketed IPv6, names like `office.local`, optional port, default 45871; `SuperDropConnectSession` makes the ordinary TLS line, takes the ID from the certificate and the name and versions from the hello, sends nothing). The result is a `SuperDropConnectResult` with words in `SuperDropConnectText` ("Nothing answered at …", "… isn't taking connections from this Mac right now", not a Super Drop). Typed computers are remembered by ID in settings `superdrop-typed` (`SuperDropTypedStore`, at most 32, the one heard from longest ago goes first, lenient decode) and tried again quietly at launch and on a network change (`retryTyped`) **under `SuperDropTypedRetry.mayRetry` (Core; rule book §19.4): never while this Mac is Nobody on this network, only trusted computers while it is "trusted only", only on a network the entry answered on (`SuperDropTypedEntry.networks`, fingerprints, an old entry has none and is not retried by itself), the line expects the remembered ID (`SuperDropConnectSession(expecting:)` → `.wrongComputer`: closed at once, nothing added), and nothing for a user who never used Super Drop** (`features.superdrop.connect.retries` / `retriesSkipped`); on the map they carry "Added by address". **A typed address never skips what the other computer decides** (it may refuse) **and never skips what this Mac decides** (a blocked computer is not added): the receiver's `admitCaller` asks `SuperDropAdmitter.peek` **before saying anything of itself in its hello** — visibility (§16) and block only, nothing counted, answered `error busy` + `wait` — in the app and in the login helper alike. The stranger limit still counts the questions.
- **Default port.** The listener tries 45871 first and any port when it is taken (`SuperDropTransports.preferredPort`); the announcement always carries the real port, so only a typed address depends on it. The directory transport (e2e) applies it only with `SE_SUPERDROP_DEFAULT_PORT`, or two test apps on one Mac would fight for it. 45871 was checked against the local `/etc/services` only; the live IANA registry was not consulted (hand check).
- **"Needs an update."** TXT `av` (app version) and optional `vmin` (the oldest protocol number spoken), hello `av` / `vmin` (`SuperDropAppVersion`, `SuperDropCompatibility.decide`): no number in common = the older one needs the update (`peerNeedsUpdate` / `thisNeedsUpdate`). The map node says "Needs an update" / "Newer version", Send Files… is dimmed with `superdrop.update-reason:<id>` and, when this Mac is behind, **Check for Updates** (`superdrop.check-updates:<id>`, runs X19's check). A `vis=trusted` computer writes no `av`.
- **My own address** on my block, `superdrop.me.address` (the id of a SwiftUI node with two identified lines is joined, `superdrop.me.address-superdrop.me.state`: a test finds both with `identifier.contains`, as NB9's does now).
- **Test seams (`SE_E2E=1`):** `SE_SUPERDROP_PROTOCOLS`, `SE_SUPERDROP_APP_VERSION`, `SE_SUPERDROP_DEFAULT_PORT` (table above); the facts a test cannot make (a refused permission, a firewall, a VPN) are read from `<SE_USER_DATA>/e2e-superdrop-facts.json`; the sheet's field and the typed address from `<SE_USER_DATA>/e2e-superdrop-connect.json` (`superdrop.test.connect-to`). State `features.superdrop`: `why` (checks with status / sentence / fix / details), `address`, `defaultPort`, `connect` (the log of tries), `typed`, `addedByAddress`, `incompatible`, `versions`. Ids `superdrop.connect.field|confirm|cancel`. e2e `SuperDropWhyNotTests` (VM): the order and fixes, the guest network after 15 s, a real typed connection (wrong address, not an address, hidden computer, remembered), an older computer on both maps, pictures. Core `NB12_*` (31). **Review decisions:** a computer that is Nobody listens on any port, not 45871 (§19.3: only a computer that shows itself needs the fixed one); the "Address:" line lists only LAN IPv4s (`SuperDropLocalAddresses`, never loopback outside the e2e network folder); Check for Updates is offered only on the Mac that is the old one; the panel scrolls (`ScrollView`) when the map is short; the two lines under my own node (`superdrop.me.state`, `superdrop.me.address`) are separate accessibility elements in one container.
- **Gotchas.** A flat VM picture draws a sheet transparent unless it is taken with `sheetScreenshot` (the compositor picture of the sheet window); the dark picture has a white sidebar in the VM (flat capture). Peer-check bite checks: the ID check is `SuperDropPeerCheck` (NB2); the typed line learns the ID from the certificate and a later send expects it.
- **Hand checks (a test cannot):** a real Local Network refusal, a real firewall in "block all", a real VPN, a real guest network, two real Macs by address, Windows.

**NB13 — the map arranges itself by distance, over Bluetooth (Core `SuperDrop/SuperDropSignal` / `SuperDropRanging` / `SuperDropLayout` / `SuperDropSignalSession`, `Features/SuperDrop/SuperDropBluetoothRadio` / `SuperDropBluetoothCenter`, the map, Settings, the hello's `sk` / `sig` / `be` / `bt`; rule book §20, samples `signal.json` by the independent `make_signal.py`).**
- **Off until ticked, provably.** `SuperDropBluetoothCenter.shared` makes NO radio until the switch (`superdrop-bluetooth` settings, Settings ▸ Super Drop ▸ `settings.superdrop.bluetooth`, File ▸ `superdrop.bluetooth`, the map's line `superdrop.bluetooth-line[.turn-on|.dismiss]`) is on; the real radio (`SuperDropCoreBluetoothRadio`) calls `noteObjectMade()` twice in `init` (one `CBCentralManager`, one `CBPeripheralManager`), the stand-in does the same, so `features.superdrop.bluetooth.objectsCreated` / `advertisementsStarted` / `scansStarted` stay 0 for a user who never ticks (the e2e asserts it). `NSBluetoothAlwaysUsageDescription` is in `Resources/Info.plist` (`verify-dmg.sh` and `R2_AboutTests` list it) and the app carries the entitlement `com.apple.security.device.bluetooth` (`Resources/SuperExplorer.entitlements`; Apple lists it as an App Sandbox key — whether a hardened-runtime app outside the sandbox needs it is a hand check on a Developer-ID build; since NB15 the login helper has its OWN Info.plist key and entitlement for Bluetooth, see NB15 below, and still no Location key or entitlement). The File ▸ and View ▸ lines of NB13 are `menuHidden` until `SuperDropService.isInUse` (NB11's never-used rule). A refused / off / missing adapter is `problem` + `superdrop.bluetooth-problem[.open-settings]` (fixed `x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth`; recorded, never opened, under e2e). The NB3b helper never touches Bluetooth and never opens `signal.json`.
- **Platform limits (SDK headers only; no probe was ever run on the owner's Mac).** `CBPeripheralManager.startAdvertising` carries only the local name and service UUIDs, so the token rides in ONE 128-bit service UUID: the 4 bytes `"SDB1"` + the first 12 bytes of the 16-byte HMAC token (**deviation from the brief: 12 bytes, not 16**: 96 bits of a 15-minute token are plenty, and the 16-byte token is what the trusted-only `near` message carries). A central sees only that UUID and the RSSI; the system rotates the address. How a real Mac shows the UUID of a backgrounded app is a hand check.
- **The token** (§20.3): `epoch = floor(unix / 900)`, `token = HMAC-SHA256(S, "sd-ble-1" || epoch BE8)[:16]`, S = 32 random bytes in `<user data>/superdrop/signal.json` (0600; **its own file, not with the identity key**: the helper must be able to prove it never opens it, and a trust withdrawal rewrites only it). S is never shown, logged or put in test state. Resolution (`SuperDropSignal.resolve`): (a) a computer that trusts me told me its S in the hello (`sk`, only inside the authenticated line, only to a computer that trusts me) and its token is checked for epochs −1, 0, +1; (b) a computer that may see me on the network told me this exact advertisement (`sig`) for an epoch not over. Anyone else: a stranger, counted (`strangers`), never drawn. **When trust stops** (Stop Trusting, Block): the held S is deleted and a `withdrawal` is sent, so my old tokens cannot be followed any more; the tokens already heard stay in memory only until their epoch ends.
- **From RSSI to a map** (§20.4–§20.8, constants pinned by `signal.json`): path loss `d = 10^((P1m − rssi) / (10 n))` with P1m −59, n 2.3, clamp 0.1–40 m; per-pair running median over 15 samples (needs 5); a 1-D Kalman filter (P0 4.0, Q 0.02, R 1.0); a bounded `near` message (trusted pairs only, every 30 s or when it changed by 0.5 m) so a computer that cannot hear another still learns the distance; weighted SMACOF (me fixed at the centre, 100 iterations, golden-angle start); Procrustes (rotation, optional reflection, one scale, never stretch) to the previous layout and to the person's two anchors. **No trembling:** a node moves only when it changes by more than `max(0.6 m, 20 % of its distance from me)` (`moveThreshold`, `moveRelative`; RSSI noise grows with distance, a flat 0.6 m made the far node tremble in the e2e's still room). Measured on the generator's rooms (mean error): triangle 0.32 m, desks 0.45, office-5 0.38, office-6 with a wall 1.14, open-7 0.84, two rooms 1.21; the concrete-wall room (3.77 m) is a documented stress case. A still room (30 s): 0 node moves.
- **On the map.** `Arrange by distance` (`superdrop.arrange-by-distance`, offered once at ≥ 3 seen computers: `superdrop.arrange-offer`; command in View group 46, checked, remembered): `SuperDropPeer.layoutPlace` (set by `setLayoutPlaces`) is used by `shownPlace` only when no hand placement exists (`placement ?? layoutPlace`), so **hand-placed never moves by itself**; the anchors are the first two computers hand-placed after it is on (`anchors`, cleared by Reset Arrangement). A trusted computer heard but not on the map: `peer.anotherNetwork`, dotted outline, "On another network", Send dimmed with the sentence (`superdrop.another-network:<id>`). VoiceOver "about 3 metres away".
- **Listening only while the map is on screen** (NB15 does the background); advertising while the app runs, the switch is on and visibility is not Nobody.
- **Seams (`SE_E2E=1`).** The three variables in the table; stand-in radio `SuperDropFolderRadio` (a file per computer in `SE_SUPERDROP_BLUETOOTH_DIR`, RSSI from the two `AT` positions with SplitMix64 noise: **a multiplicative generator drifted slowly and made the still room tremble — keep the finalizer**); the clock: command `superdrop.test.bluetooth-clock` reads `<SE_USER_DATA>/e2e-superdrop-clock.json` (`{"seconds": 900}`, once) to move the epoch. State `features.superdrop.bluetooth` = `{enabled, arrange, objectsCreated, advertisementsStarted, scansStarted, radio, advertising, advertisedHex, advertisedEpoch, listening, mapVisible, epoch, known, ranges, strangers, heardTrusted, seen, offerShown, anchors, layoutPlaces, layouts, layoutMoves, moveLog (the last 12 moves, id from→to wanted/shown), held, hasOwnKey, told, signalLinesOpened/Answered, nearsReceived/Sent, keysHandedOver, keysStored, withdrawals, privacyOpened, problem}`. Ids `superdrop.bluetooth-line`, `superdrop.arrange-offer`, `superdrop.arrange-by-distance`, `superdrop.another-network:<id>`, `settings.superdrop.bluetooth[-note|-problem|-open-settings]`.
- **Gotchas.** `tick()` captures `wasDirty` BEFORE `refreshKnown` clears `dirty` (the layout never ran otherwise). A signal line is at most 4 at once, 1 per peer per 20 s, lives 5 s and never counts for NB7's limits. The e2e must give the map room (`setWindowHeight(1000)`) for a picture or the outer ring is cut off.
- **Tests.** CoreTests `NB13_SuperDropSignalTests` (19); e2e `SuperDropArrangeByDistanceTests` (VM, 5: off-by-default counters, nearer-sits-nearer + still room, anchors + hand-placed never moves + Reset, another network + a stranger, Nobody sends nothing + a new token every epoch). Bites proved: fixed token, hand-placed, threshold, a stranger that resolves, Procrustes' mirror.
- **Hand checks (a test cannot).** The real permission question; three real Macs in one room; Bluetooth off / no adapter; battery and Wi-Fi with the map open an hour; a Windows PC; a real-office RSSI recording (run the map with Arrange by Distance on for 10 minutes with the Macs at measured spots and compare `features.superdrop.bluetooth.known` with a tape measure).

**NB14 — share my Wi-Fi with a computer next to me (Core `SuperDrop/SuperDropShareCrypto` / `SuperDropShareMessages` / `SuperDropShareMachine`, `Features/SuperDrop/SuperDropShareCenter` / `SuperDropShareViews` / `SuperDropWifiPlatform` / `SuperDropWifiKeychain` / `SuperDropGattLink`; rule book §21, samples `share.json` by the independent `make_share.py`, which writes P-256, ECDSA with a fixed nonce, AES-GCM and HKDF itself).**
- **Who and where.** `SuperDropShareCenter.canShare(to:)` = trusted, not blocked, shown `anotherNetwork`, no active share with it. The action "Share Wi-Fi…" is a node-menu line, a button `superdrop.share-wifi:<id>`, a VoiceOver action (`SuperDropArrange.actions`) and the command `superdrop.share-wifi` (File ▸ `.file(46, order: 6)`, palette; acts on the picked node). Nowhere else.
- **The channel is not TLS** (the two Macs are on different networks). `SuperDropRadioLink` / `SuperDropLinkRadio` (in `SuperDropBluetoothRadio.swift`, additive to NB13's seam) carry **bytes only**: the stand-in is files in `SE_SUPERDROP_BLUETOOTH_DIR` (`link-<id>.i2r/.r2i`, `connect-<pid>-<id>.json`, markers); the real one (`SuperDropGattLink.swift`) is one GATT service + two characteristics (one to write with response, one to be notified on; neither encrypted, no system pairing; the service exists only while this Mac advertises), **written against the headers and never run on a development Mac** (any run raises the Bluetooth question: hand check on two spare Macs). The frame reader reassembles by length, so pieces mean nothing.
- **Crypto (§21.3, pinned by `share.json`).** Frame `len(4 BE = 1+body) ‖ type ‖ body`, types 1/2 handshake, 3 sealed, body <= 16 KiB. Handshake body `ver ‖ epk(65) ‖ idpub(65) ‖ sig(64 raw)`; the initiator signs `"superdrop-share-v1 init" ‖ ID_R ‖ epk_I` (the ID it EXPECTS), the responder signs both ephemeral keys; `th = SHA-256(domain ‖ body1 ‖ body2)`; per-direction keys = HKDF-SHA256(ECDH x, salt th, info `…i2r` / `…r2i`); AES-256-GCM with an **implicit counter** nonce (`0000 ‖ ctr`) and AAD `03 ‖ dir ‖ ctr`, so replay, reorder and truncation fail to open and end the channel. A key that hashes to another ID than the expected one is `wrongComputer`, at once. The pairing is NB7's `SuperDropPairingMachine` (sharer = initiator) run inside sealed frames, so the six digits are NB7's.
- **The order that keeps the password safe** (`SuperDropShareMachine`, pure): offer + commit -> nonce -> open -> code on both -> both press -> **only on the pairing's `.trusted` does the sharer build the secret message** (binary `01 …`, never a String) -> `wifiack` -> the joiner joins through the platform seam -> `wifijoined`. Every other ending (No, code mismatch, 2 min, broken channel, bad message) is `notSent(reason)` and both read "The password was not sent."; a break after the secret with no ack is `sentUnconfirmed` (the one case the sharer says it WAS sent). `SuperDropWifiSecret` is a redacting wipeable byte box: no `description`, no `Codable`; the machine and the center wipe it at the end.
- **A computer nobody proved (condition of the review).** The GATT service (two characteristics, write and notify, no encryption flag, no system pairing: the channel seals itself, so a passer-by may connect and learns only the advertisement) exists only while the Bluetooth switch is on AND NB9 lets this Mac be seen (`SuperDropBluetoothCenter.sharingAllowed`; the folder stand-in also answers no link while not advertising). `SuperDropShareCenter.incoming(link:)` takes ONE link at a time (`refusedLinks` counts the others); a link whose handshake is not done within 10 s (`SE_SUPERDROP_SHARE_HANDSHAKE_MS`, e2e) is cut off (`handshakeTimeouts`); `SuperDropShareChannel` keeps at most 256 bytes before the handshake (`SuperDropShareFrame.preHandshakeLimit`) and two frames after it; nothing is shown or notified before the handshake proved a trusted ID. The joiner shows `SuperDropShareText.joinerLocationSentence` before it asks for Location (`locationPending`, `superdrop.share.map.location-continue`) and `joinerLocationRefused` when a join fails while it is off. e2e `computerNobodyProved`, `joinerLocation`; stand-in key `scanNeedsLocation` in `e2e-wifi.json`. L2CAP is a documented later option (rule book §21.1, Windows has no L2CAP channels).
- **CoreWLAN and Location, from the SDK headers only (never probed).** `ssid()` / `bssid()` are `nil` without Location authorization, so the sheet shows one sentence first and `Info.plist` has `NSLocationWhenInUseUsageDescription` / `NSLocationUsageDescription` (pinned in `R2_AboutTests` and `verify-dmg.sh`); only **Continue** may ask. Joining is `associateToNetwork(_:password:)` on a `CWNetwork` from `scanForNetworks(withName:)`; the header names no entitlement and no admin prompt, and whether a by-name scan works without Location on macOS 27 is a **hand check**. `SuperDropCoreWifi` (real) is never run here; development, tests and the VM use `SuperDropFolderWifi` through `SuperDropWifiPlatform`. Error codes mapped in rule book §21.8.
- **Keychain rule.** `SuperDropWifiKeychain`: the option "Remember in the Keychain" is shown only when `available` (a Team-ID build), off by default, **never a file**; under e2e the fake store is `<userData>/superdrop/e2e-wifi-keychain.json` (a test-only file, not a product behaviour). The password is typed by the person; the app never reads a saved Wi-Fi password.
- **Nothing about the password is written anywhere.** Not in `app.log`, any settings file, history (a share records NOTHING in NB11's history: decision, §21.9), notifications, or test state. State says `passwordSent` and the SSID. The e2e `leaks(of:in:)` greps `app.log`, every file under the user data, the state of both apps; it bites (printing the secret in `join(...)` made `shareEndToEnd` fail on `app.log`).
- **Seams (`SE_E2E=1`).** `SE_SUPERDROP_WIFI_DIR` (table); commands `superdrop.test.notification.wifi-join` / `wifi-not-now` (the joiner's notification actions), `superdrop.test.share-corrupt-nonce` (the next sharer `pairOpen` carries a different nonce: **consumed only on that message, not the offer**). State `features.superdrop.shareWifi` = `{sessions[{id, role, peer, peerID, ssid, security, portal, code, myPress, phase, outcome (active|joined|notSent:<reason>|joinFailed:<f>|sentUnconfirmed), passwordSent, message, needsPress, established, dismissed}], sheetsShown, refusedLinks, platform{name, location, joinRequests, joined, failures, locationAsks}, keychain{name, available, saves, names}, corruptsNonce, sheet}`. Ids `superdrop.share.sheet.*`, `superdrop.share.<popover|map>.*`, `superdrop.share-wifi:<id>`. Card wording: the code is on the card once ("Code 098 536"), the line under it says "Check that NAME shows the same code."
- **Tests.** CoreTests `NB14_*` (30); e2e `SuperDropShareWifiTests` (VM, 9: end to end incl. file after join, Not Now, sharer cancels, wrong code, enterprise, Location refused, wrong password, Remember in the Keychain, dark pictures). Bite-proofs done one at a time: password sent before the press, a non-matching code accepted, a wrong identity let through the handshake, enterprise allowed (Core tests fail), the password printed to stderr (e2e `leaks` fails).
- **Gotchas.** One share at a time per computer (`canShare` is false while a card for it is open). `questionsChanged()` must include share sessions or the ring / badge / notification never learn of a join question. A SwiftUI `.disabled` Share button is not reported disabled to the driver: assert through the sheet state `problem`.
- **Hand checks (a test cannot).** Two spare Macs sharing a real WPA2 and WPA3 Wi-Fi; the real Location question; the real GATT link and its Bluetooth question; a real enterprise network; a hotel login page; Remember in the real Keychain of a Developer-ID build; what `associateToNetwork` asks on macOS 27; Windows.

**NB15 — the map is ready before I open it (Core `SuperDrop/SuperDropBackgroundWatch` / `SuperDropHelperCache` / `SuperDropHelperCachePlan` / `SuperDropSignalWindow`, `Sources/SuperDropHelper/HelperWatch.swift`, `Features/SuperDrop/SuperDropReadyInBackground`; rule book §22 and §20.3.1).**
- **One question, one switch.** No new switch. The login helper (NB3b) works the radio while the app is closed exactly when NB3b's "Receive files when Super Explorer is closed" AND NB13's Bluetooth switch are on (`SuperDropBackgroundWatch.usesRadio`, pure). Bluetooth on and the background switch off: the map shows ONE dismissible offer (`superdrop.ready-offer[.title|.text|.turn-on|.dismiss]`, `SuperDropSettings.readyOfferDismissed`; it replaces NB3b's own line while Bluetooth is on); Turn On is NB3b's path. Settings says under the switch what it now does (`settings.superdrop.ready-note`). Either switch off: the app rewrites / deletes the window and signals the helper (`SuperDropHandOverSignal`), which stops its radio in under a second.
- **How the helper gets tokens without S (the signal window).** `SuperDropReadyInBackground` (app) writes `<userData>/superdrop/signal-window.json` ONLY while both switches are on (289 epochs = 3 days of 12-byte tokens for me and for each trusted computer, at most 64; atomic, 0600 in 0700) at launch, at quit before the lock is released, on every trust change / Stop Trusting / Block / rotation (the row is gone within 1 s) and every 6 h. The helper reads ONLY this file (`SuperDropSignalWindow.read(from:)` refuses links, another owner, > 1 MiB, damage, another version, a missing own row, a used-up horizon: "no Bluetooth", never an invented token). **A Core source-scan test fails if any file in `Sources/SuperDropHelper/` mentions `signal.json`, `SuperDropSignalStore`, `SuperDropSignalKeys`, `heldKeys` or `ownKey`.** A leak of the window = following those computers for at most 3 days.
- **The helper's watch** (`HelperWatch`): lazy (no radio object until both switches are on, the app's lock is free, `announcing` and the Mac is awake), advertises the token by NB13's visibility rules (Nobody = nothing), listens 2 s in every 30 s (`SE_SUPERDROP_BT_DUTY_MS`), resolves trusted computers only (strangers are counted in a bounded hashed set, never kept), sleeps with the Mac (`NSWorkspace` will / didWake plus the seam command `sleep {asleep}`), no extra Bonjour browse per burst (the transport's continuous browse is reused), no pairing, no Wi-Fi share, no notification about computers. Real radio `HelperCoreBluetoothRadio`; e2e stand-in `HelperFolderRadio` (`adv-<pid>.json` in `SE_SUPERDROP_BLUETOOTH_DIR`).
- **The helper's cache** (`helper-cache.json`, the helper is its only writer; version 1, 64 entries / 64 KiB, atomic, damaged = nothing, trusted computers only, written at most once a second, deleted when a switch goes off). The app reads it at start BEFORE its own discovery answers (`SuperDropService.loadHelperCache`): seen within 60 s = drawn at once (`fromHelper` in the test state), older and trusted = grey with "last seen", older and untrusted = not drawn. NB13's layout starts from the cached distances. **A cached computer is only drawn**: `SuperDropExchanges` makes Send Files… wait up to 8 s (`liveEndpointWaitSeconds`) for a live, TLS-checked endpoint, then says "“NAME” isn't answering right now." NB11's list reads the same peers (proved with `SE_SUPERDROP_DISCOVERY_DELAY_MS`); the never-used rule stands.
- **Hand-over.** Reuses `announcing.lock` / `helper.lock`: the helper stops advertising and scanning, lets the radio go, writes its cache, THEN releases the lock; the app waits up to 3 s, and at quit stops its radio BEFORE releasing its lock. The `!appRunning` condition in `usesRadio` is defence in depth next to the `announcing` guard (a mutation removing only it does not fail a test; removing both does).
- **What macOS asks, and for whom (documentation-based, NEVER probed here).** The helper is its own bundle: `Resources/SuperDropHelper-Info.plist` has `NSBluetoothAlwaysUsageDescription` and it is signed with `Resources/SuperDropHelper.entitlements` (only `com.apple.security.device.bluetooth`; `scripts/sign-app.sh`, checked by `scripts/verify-dmg.sh` and `R2_AboutTests.helperBundleIdentity`) and has NO Location key or entitlement. macOS probably asks for Bluetooth a second time, for "Super Drop" (the plan said once: a known deviation), so the offer and Settings say "macOS may ask once more, for Super Drop." before Turn On. Never trigger a Bluetooth, Location, Keychain or notification question, register a real login item or start the real helper outside the e2e seams.
- **Seams and state.** `SE_SUPERDROP_BT_DUTY_MS`, `SE_SUPERDROP_DISCOVERY_DELAY_MS` (table); helper commands `sleep {asleep}` and the NB3b ones (E2EKit `SuperDropHelperApp.sleep`). State `features.superdrop.ready` (`wanted`, `windowExists`, `windowWrites`, `windowRemovals`, `windowRows`, `lastReason`, `cacheReads`, `cacheEntries`, `cacheNoBluetooth`, `cacheLive`, `fromHelper`, `cacheDrawn`, `cacheConfirmed`, `discoveryHeld`) and the helper's own `state` (see `HelperWatch.testState`).
- **One stand-in air.** The e2e stand-in radio's file format (`adv-<pid>.json`, heartbeat, strength model, seeded noise) is Core's `SuperDropStandInAir`; the app's `SuperDropFolderRadio` and the helper's `HelperFolderRadio` both call it (only the real CoreBluetooth wrapper is duplicated in the helper). Change the format there, once.
- **Tests.** CoreTests `NB15_*` (21); e2e `SuperDropReadyInBackgroundTests` (4) and `SuperDropReadyMapTests` (5), VM only. Pictures `NB15-ready-offer`, `NB15-settings`, `NB15-map-ready` (flat VM, light only). Bite-proofs: helper ignoring window usability, helper advertising under Nobody, app skipping the cache, radio use ignoring both app-running guards: each fails a test.
- **Hand checks (a test cannot).** A real login helper on a Developer-ID build with real Bluetooth and the questions macOS asks (and the "Background item added" banner); the real duty cycle on a laptop (battery, Wi-Fi and Bluetooth audio); sleep / wake on a real lid; two real Macs; Windows tray helper.

**NB16 — a computer out of reach, seen and asked through others (Core `SuperDrop/SuperDropPassOnEnvelope` / `…Relay` / `…Link` / `…Exchange` / `…Settings`, `SuperDropWhoIsNear`, `SuperDropStandInAir`; app `Features/SuperDrop/SuperDropPassOnCenter` + `+Exchange`; helper `Sources/SuperDropHelper/HelperPassOn` / `HelperLinks`; rule book §23 and §14.12, samples `passon.json` made by the independent `make_passon.py`).**
- **Only small messages travel; files never.** Computers with a Bluetooth watch (the app while open, the helper while closed) pass on (1) a "who is near" message (every 15 s: rotating tokens and measured distances, never a name, key or ID; ≤ 24 entries) and (2) **sealed envelopes**. A far computer is drawn only when its passed-on token resolves (NB13's resolver, same epochs) to a computer this Mac **trusts**: "Reached through OFFICE-PC" (relay's name when trusted or visible, else "another computer"); strangers are only counted (`strangersFar`). A far computer's place comes from the passed-on distances as extra SMACOF edges weighted `0.5^(steps−1)` (`SuperDropLayout` `scales`); hand placements and anchors hold. It turns grey (NB10) once its entries (60 s) expire unless another computer passes it on.
- **The envelope** (§23.2–§23.4): 37-byte header `version ‖ type ‖ number(16) ‖ hops ‖ expiry(4) ‖ recipient token(12) ‖ sealedLength(2)` then `epk(65) ‖ AES-256-GCM ‖ tag`; ephemeral P-256 ECDH to the recipient's identity key, salt `SHA-256("superdrop-passon-v1 salt" ‖ epk ‖ R)`, HKDF-SHA256 info `"superdrop-passon-v1 key"` → key 32 + nonce 12; AAD = header minus hops and length; the sender signs inside (ECDSA over `"superdrop-passon-v1 sig" ‖ type ‖ number ‖ recipient ID ‖ message`). ≤ 2048 bytes. **A relay reads only the header** and never opens one that is not for its own token. **Limits chosen (`SuperDropPassOnLimits`):** 3 steps (`hops` starts at 2), 30 s life, 5 s skew, seen-set 512 numbers / 60 s, rates 6 per recipient / 30 in all / 12 own sends a minute, 3 passing links at a time, receiver's replay set 256 / 120 s, ticket life 120 s (16 kept). Core `SuperDropPassOnRelay.decide` is the one decision (parse → time → duplicate → mine → switches → nobody → hops → anyone to pass to → rate) shared by app and helper.
- **Passing links share NB14's link seam** (why: radio, pairing-free connection, the 256-byte pre-handshake cap exist there; no second GATT service). `SuperDropPassOnLink.Dispatcher` reads the first frame's type: 0x10 envelope / 0x11 who-is-near are ours, any other first byte goes to NB14 with every byte so far, an unknown or oversized first frame closes the link, 10 s of silence cuts it, one frame per link; only one link that has not shown its first frame is held at a time, and a holder silent for 5 s (half the cut-off) is evicted by the next arrival (`SuperDropPassOnLink.Admission`, app and helper alike), so a silent passer-by that reconnects every 10 s cannot keep a real link out (`silentEvicted` in the state). Urgent envelopes wait in a queue of 8 when the 3 link slots are busy; who-is-near is dropped.
- **Public keys: how a computer is known.** The NB7 trust entry gained an optional `key` (65 bytes, stored only if it hashes to the ID; rule book §14.12). It is recorded when trust is made from the key `SuperDropPeerCheck` proved and backfilled from any later authenticated TLS line (or opened passed-on message) from an already trusted ID; it goes with the entry on Stop Trusting and on Block (a blocked entry holds no key). No key stored = drawn but cannot be asked through others ("“NAME” can’t be reached right now.", `lastRoute` "no key stored").
- **Sending** (`SuperDropPassOnRoute.choose`): the network first (NB1 discovery or NB12 typed address, the ordinary NB2 path), else a sealed question to a far, trusted computer with a stored key while "Help pass signals on" is on here, else the "can’t be reached" sentence. The far computer runs **exactly the direct admitter** (`trust.admitter.admit`: block, NB9 mode, NB7 limits) and shows the ordinary card / notification; on Accept it tries to reach the sender over a network with the addresses inside the question, makes a **one-time ticket** (bound to sender and `SHA-256("superdrop-ticket-1" ‖ items ‖ bytes)`, 120 s) and answers `accept` sealed; the sender presents it as the offer's `tkt` on the ordinary TLS line, so the question is not asked twice. No road → `noRoad`, and both read "There’s no network between this Mac and X, so nothing was sent." (`SuperDropPassOnText`). Decline travels back sealed.
- **The computer in between** shows nothing and is asked nothing: no card, notification, badge, sound, window; it keeps only counts and the seen-set. Blocking or stopping trust turns that computer's own signal key over (NB15), so a blocked computer's old token for this Mac is dead: a passed-on question from it cannot even be delivered (e2e asserts "never disturbed"); the admitter's block / limit / Nobody branch is defence in depth, covered in Core (`SuperDropPassOnReceiving.judge`, the one rule the app calls; `NB16_SuperDropPassOnReceivingTests` drive the real admitter), and `refusedBlocked` / `refusedLimited` stay 0 end to end.
- **The login helper passes too** (`HelperPassOn`, `HelperLinks`), only while "Help pass signals on" AND both NB15 switches are on, not asleep and not Nobody; it stops at once when one goes off. It holds no key and no S, resolves only the tokens in `signal-window.json` (`SuperDropSignalWindow.ownTokens`), and **never opens an envelope addressed to its own Mac: with the app closed such an envelope is not answered** (the helper has no identity key); it is counted (`envelopesForThisMac`) and the sender reads the "no answer" sentence. The NB15 source-scan test still guards `Sources/SuperDropHelper/`. The helper's real GATT link (`HelperGatt*`, UUIDs `5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D14/…0D15/…0D16`, `floorPiece = 20`) is written against the headers and was never run: a hand check.
- **"Help pass signals on"** (Settings ▸ Super Drop `settings.superdrop.help-pass-on`, note `.help-pass-on-note`; namespace `superdrop-passon` `{help: Bool?}`; default = on only when both NB15 switches are on; dimmed with the reason without the helper; off stops passing in app and helper at once; NB9 Nobody passes and sends nothing; no trust is ever created by passing on).
- **Test seams (`SE_E2E=1`).** `SE_SUPERDROP_BLUETOOTH_RANGE`, `SE_SUPERDROP_PASSON_ADDRESSES` (table); the e2e command `superdrop.test.passon-help` reads `<SE_USER_DATA>/e2e-superdrop-passon.json` (`{"on": Bool}`); the stand-in air's range and strength live in the ONE Core `SuperDropStandInAir`. State `features.superdrop.passOn` = `helpOn`, `defaultChoice`, `passesForOthers`, `carrier{heard, passed, opened, nearHeard, nearSent, linksCut, linksRefused, linksNotOpened, passedDirect, passedViaNearest, passedToNobody, activePasses, dropped, seen, replay}`, `strangersFar`, `reached[{id, via, steps}]`, `exchange{questionsSent, answersGot, questionsGot, answersSent, noRoad, refusedBlocked, refusedLimited, replayRefused, badEnvelopes, ticketsMade, ticketsSpent, expired, pending, asking, tickets, route, sentence}`; a peer item has `via` and `steps`. `lastRoute` is `passOn`, `network`, `not reached through anyone`, `this Mac does not help pass on` or `no key stored`.
- **Tests.** CoreTests `NB16_*` (69 in 8 suites, samples from `passon.json`); e2e `SuperDropPassedOnTests` (8, VM only; stand-in radio A hears B, B hears C, A does not hear C). Bite-proofs: a relay that opens any envelope and a receiver that accepts a replay fail named Core tests; a dropped hop limit crashes the Core run. Pictures `NB16-reached-through[-dark]`, `NB16-no-network`, `NB16-settings`, `NB16-grey-again` (VM: flat; the no-network one is the sheet's own picture).
- **Gotchas.** A passed-on question needs the stand-in room's strength to make the distances; a test that wants a card on the far computer must keep the sender's key in the far computer's trust entry (trust through a real pairing, not by hand). A test must never expect a card on the relay. The relay's `Reached through` line replaces the offline reason line (`reachedThrough == nil` guard in the map).
- **Hand checks (a test cannot).** A real building with three or more Macs and real Bluetooth; real Developer-ID helpers passing on while the apps are closed; the real sleep of the middle Mac (the path must go grey, not stale); a company network of two parts (a road found by the ticket); battery cost of the extra short links; Windows; the helper's real GATT link.

### Welcome and Getting Started (ON1 / ON2: `Features/Welcome`, Core `Welcome.swift` / `GettingStarted.swift`)

The first thing a new user sees. **ON1** is a Welcome window with five steps; **ON2** (below) is the checklist after it.

- **First run is a pure rule** (`FirstRun.decide`, `WelcomeTests`): no `welcome` record AND no saved session AND no `preferences` file = nobody has used this user
  data. `WelcomeStore.decideAtLaunch()` runs in `WelcomeFeature.register`, before the first window and before `SessionRecorder` writes its first file. Somebody who
  already uses the app (an update) gets a record `{origin: existing-user}` at launch and never sees anything by itself. The record `{origin: first-run}` is written
  when the window SHOWS, not when it is finished, so Skip, a close, a quit and a kill half-way all mean "not again". **Under `SE_E2E=1` the rule applies only
  with `SE_FIRST_RUN=1`** (`AppEnvironment.firstRun`): every other e2e test starts with fresh user data and must not meet a window.
- **The window** (`WelcomeWindowController`): a titled window with a transparent title bar, no minimise / zoom, not resizable, `tabbingMode = .disallowed`,
  `isRestorable = false`, never in the session, 680 × 620 on every step (nothing jumps), centred over the first browser window, in front, not modal. It adopts
  `CloseableAuxiliaryWindow` (⌘W closes it, not the tab behind it); Esc, ⌘W, the red button and Skip are the same close; Return = Continue (the default button),
  ← / → step. Stock controls: `.borderedProminent` for the one primary button, a plain "Skip", five small dots. One cross-fade between steps unless Reduce Motion.
- **Copy and shortcuts.** Every string is `String(localized:)` / a `Text` literal. A shortcut shown in Welcome (and, ON2, in the checklist) is **read from the
  registered command** (`WelcomeShortcuts`: `go.edit-path`, `search.focus`, `palette.open`, `preview.toggle`, `quicklook.space`, `view.as-icons … view.as-gallery`,
  `split.single … split.quad`, `launcher.open1 … open9`) and written with `ShortcutGlyphs`, never typed a second time. A new story that changes one of those keys
  changes the window with it.
- **The picture of steps 2 to 4** (`WelcomePicture`) is ONE SwiftUI component, a 420 × 210 schematic of this window, shown at 386 pt on the picture band (`WelcomeBand`: `Resources/welcome/<hero|find|look|work>-<light|dark>.jpg`, 680 × 260, lower 40 pt masked into the window background, copied into `Contents/Resources/welcome/` by `make app` before signing, loaded by `WelcomeArtwork` through `Bundle.main`; a missing file is a plain fill, never a hole; step 5 has no band; `done-*.jpg` is Getting Started's all-done picture; they show the app's folder and are in `TRADEMARKS.md` with the icon) (title bar with a tab, toolbar, sidebar with the
  Drop Stack card, "Open here" bar, rows, preview pane) in system fills; the three things a step explains are in the accent colour with badges 1, 2, 3 that match the
  rows. System shapes and colours only (light, dark, any accent), one accessibility description per step; a badge sits beside what it names, never on it.
- **Folders (step 5, "Allow Access…").** While the first-run window is open `FolderSizeStore` starts no walk: `FolderSizeWalkGate` has named holds (`hold(reason:)`,
  additive; the e2e `hold-walks` is the same gate), taken at launch in `register` (before the first window asks for a size) and let go when the window closes
  (`features["folder-size"].holds`). A held walk reads nothing. So does Quick Look's folder icon (X16, it reads a folder to draw its paper sheet): while the window is open `FolderIcons.holdsPrivacyGuarded`
  keeps the plain icon for those three folders and posts `didChange` for them when it is let go. Nothing else touches them at a first launch on Home in the default list
  view: the icon view's `FolderItemCounts` would (it is not the default) and a selected folder's preview pane counts its items — both only after a user action. The
  button asks the three folders one after the other, off the main thread (`FolderAccessProbe`: `opendir`, which is what makes macOS ask and waits for the answer;
  `EPERM` / `EACCES` = "not allowed"), shows "Desktop — Allowed" / "Documents — Not allowed", offers **Open Privacy Settings…** (`PrivacySettings.open`) when one was
  refused, and then makes every pane that said "no access" list again (`FolderErrorViewController.recheckAccess`). Under e2e the probe is `FakeFolderAccess`
  (`<SE_USER_DATA>/e2e-welcome-access.json`, `{"Documents": "refused"}`, `{"Downloads": "missing"}`; the real folders are never read). A folder that is not there (or cannot be read for another reason than a refusal) gets no line in step 5.
- **The switches are the Settings ones**, bound to the same stores — no second copy of any state: (no Default view: it stays in Settings ▸ General) "Show in
  Finder" (`FileViewerStore`), "Open folders from the Desktop and Finder here" (`takesOverFinderFolders`; ticking asks macOS's Automation question once — that is the only
  permission it asks for; Accessibility for Desktop clicks stays Settings' separate button), "Open at login" (`LoginItems`, with the approval line and the system's refusal).
- **Help menu.** `MenuPlacement.Menu` has a `.help` case (`menu: .help(group, order:)`); `NSApp.helpMenu` and AppKit's search field stay. Commands `welcome.show` "Welcome to
  Super Explorer" and `welcome.getting-started`, both `runWithoutWindow`, so they also show in ⌘K and work with no window open.
- **The key window on a first launch.** AppKit ends every window's key status at an app's first event (`onFirstEvent` → `_NXEndKeyAndMain`), so for the first 2 s the window asks
  for the keyboard back (`WelcomeWindowController.guardKey`; the rule is Core `WelcomeKeyGuard`, unit-tested): at most 6 asks, only while this app is the active one (checked again
  when the ask runs), and the guard ends for good at the first mouse-down or key-down of the user in any of our windows (a local event monitor), when a menu opens, when
  the app resigns active, at the deadline and when the window closes. Nothing is ever taken from the user after that, and the window never orders itself front then. Not provable in
  e2e: a test app's browser windows are ordered front without the keyboard, and the driver's key presses go straight to a window past the monitor.
- **The picture and its shadow.** `WelcomePicture` is drawn at 420 × 210 and shown at 386 (scaled); its shadow belongs to a plain shape BEHIND it, never to the drawing: a shadow
  on the scaled drawing makes SwiftUI flatten it into a 1x bitmap and every round outline came out as an octagon. Steps 2 to 4 are top-anchored with fixed gaps, so the title and
  the first row sit at the same place on all three (asserted).
- **Test state** `features.welcome`: `isOpen`, `windowNumber`, `step` (1…5), `frame`, `isKey`, `keyReclaims`, `keyGuardActive`, `decision` (`show` / `record-existing-user` / `nothing`), `record` (origin), `firstRunPresentation`,
  `holdingWalks`, `holds`, `access` (per folder), `asking`, `asksDone`, `accessReads` (the fake's reads, in order). Drive the window with `app.overlay(windowNumber)`; identifiers
  `welcome.continue|back|skip|start|title|subtitle|dots|picture|allow-access|open-privacy|switch.file-viewer|switch.finder-takeover|switch.login|access.<Folder>|login.approval`.
  E2E: `Tests/E2ETests/ON1_WelcomeTests.swift`; pictures `docs/screenshots/ON1-welcome-1…5[-dark]`, `ON1-welcome-5-refused`.
- **Getting Started (ON2).** After "Start Exploring" a neutral 18 pt capsule "Getting Started  2 of 6" (`GettingStartedCapsuleView`, a `titleBarItems` contribution with order 90, so it sits left of the
  green Update capsule at 100) and a checklist popover (`GettingStartedListView`, 340 pt, `GettingStartedController`) tell the user six things to try. State = `WelcomeRecord.gettingStarted`
  (`GettingStartedState`, Core: phase `not-started` / `active` / `hidden` / `finished`, the ticked lines, `introduced`), written to the `welcome` namespace. **Ticking** is ONE watcher
  (`GettingStartedController.look`, a 0.1 s timer that exists only while the phase is `active`) that reads the facts the lines are about — an address bar being edited, a pane searching, the
  Quick Look panel visible, a second pane in any window, the Drop Stack count, `Palette.isOpen` — and ticks on a transition (`GettingStartedWatch.done(from:to:)`), so any route (key, click,
  menu line, palette) ticks and what was already so at the start (a restored two-pane window) never does. A new line means a new signal in Core plus one read in `currentSignals()`.
  **Show Me** closes the list and puts a tip (`GettingStartedTipView`: title, one sentence with the real shortcut, "Got It") on the real control, found by `TipAnchors` (the path bar view, the
  search item's field or its folded button, the layout segmented control, a `TipAnchorMarker` behind the Drop Stack card, the active pane's view); the palette line just opens the palette.
  A line done while its tip shows closes the tip. The capsule gives way before the tabs (`TabStripView.roomForTrailingItems`: the count goes, then the capsule). Clicking the capsule while the
  list is up puts the list away (the transient popover has already closed on that mouse-down). Help ▸ Getting Started (`welcome.getting-started`, `runWithoutWindow`) brings a hidden or
  finished list back with what is ticked. Test state `features.gettingStarted`: `phase`, `ticked`, `ticks`, `watching`, `capsule` (`visible`, `text`, `fit`, `width`), `popover` and `tip`
  (`windowNumber`, `frame`, the tip's `item` and screen `anchor`); aux windows `gettingstarted-list` / `gettingstarted-tip` for in-process screenshots. A popover is not the key window in an
  inactive test app: Esc does not reach it, close the list with a click on the capsule. E2E: `Tests/E2ETests/ON2_GettingStartedTests.swift`; pictures `ON2-capsule`, `ON2-checklist[-dark]`,
  `ON2-checklist-all-done`, `ON2-tip-address-bar`, `ON2-capsule-with-update`.

### Import favorites from Finder (FI1: `Features/FinderImport`, Core `FinderFavorites.swift`)

A dialog asks **once** whether the folders of Finder's sidebar should come into Favorites: somebody who updated at the first launch of the new version, somebody new
right after Welcome closes (Skip too), before Getting Started's list. File ▸ **Import Favorites from Finder…** (`favorites.import-finder`, `runWithoutWindow`) asks again at any time.

- **Reading Finder's list** (`SystemFinderFavorites`): `LSSharedFileListCreate("com.apple.LSSharedFileList.FavoriteItems")` + `CopySnapshot`, off the main thread, never mounting a disk. Deprecated, but
  measured on macOS 27.2: 10 ms, no privacy question, also from an ad-hoc app of its own; the file behind it (`com.apple.sharedfilelist`) answers "Operation not permitted" without Full Disk Access.
  Swift trap: `kLSSharedFileListItemLast` is a magic pointer — retaining it (`takeUnretainedValue`) crashes; insert from C.
- **What is offered** (`FinderFavorites.offer`, pure): folders on disk that are not pinned yet, in Finder's order; no Recents / saved searches, apps, Trash. iCloud Drive keeps Finder's name as the pin's
  `label`. All ticked except one of our own five defaults (it is only offered because the user took it out). Import appends (`FavoritesStore.importFolders`), never removes or reorders.
- **Once** = `FinderImportRecord` in settings `finder-import` (`shown` written when the dialog shows, then `imported` / `declined`; `nothing-new` when there was nothing to offer). A list that cannot be read
  writes nothing and is tried at the next launch. `FinderImportDecision.decide` is the whole rule. It waits 0.6 s after launch so the restored windows are in order.
- After a first run Welcome's holds (folder walks, Quick Look on Desktop / Documents / Downloads) stay until this dialog closes too (`FinderImport.followsWelcome`, `WelcomeWindowController.releaseWalks`).
  Rows show the sidebar's SF Symbol, never the folder's icon: drawing that reads the folder and macOS would ask.
- Picture: `Resources/welcome/favorites-light|dark.jpg` (Codex, prompts beside it).
- **Test seam:** under `SE_E2E=1` Finder's list is `<SE_USER_DATA>/e2e-finder-favorites.json` (`[{"name","path"}]`); without the file nothing is asked, so no other test meets the dialog. State `features.finderImport`
  = `{isOpen, windowNumber, record, rows[{path, title, ticked}]}`; ids `finder-import.row:<path>`, `.import`, `.not-now`. e2e `FI1_FinderImportTests`.

### The picture and video viewer (X17: `Features/ImageViewer`, Core `ImageViewer.swift`)

Double-click (⌘O, ⌘↓, Open) on a picture **or a video** opens **one reusable viewer window**: a standard titled window with a unified glass toolbar
(‹ › as a navigational group at the leading side; zoom, turn, trim, share, Open With ▸, Open in Preview / QuickTime Player, inspector, trash and the filmstrip toggle at the trailing side — X18; the toolbar is customizable and **a tool that does not apply is disabled, never hidden**), `window.title` = the file name, `window.subtitle` = "3 of 12". ← → step, Home / End jump, no wrap; ‹ › glass
buttons appear over the picture's edges on hover (`NSGlassEffectView`); a filmstrip (bottom accessory, `GalleryTileView` tiles and the
thumbnail cache the gallery fills) keeps the picture on show in the middle; Esc leaves full screen, else closes; ⌘W closes. Full screen is
black with the bars and the filmstrip hidden. The viewer is **not a browser window**: no tabs (`tabbingMode = .disallowed`), not in
the session, its own remembered frame. Q1's "no viewer of our own" is about Space / Quick Look, which stays the system panel.

- **Which items** (`ViewerKinds` + `ImageSequence`, Core, pure): a **picture** is `PreviewKinds.isImage` (anything conforming to public.image: every
  camera RAW, HEIC, AVIF, WebP, JPEG XL, SVG, PSD, EXR …), a **video** is `PreviewMediaKinds.kind(…) == .video` (`.ts` stays text, a small `.mts` is
  not a video, audio and `.m3u` are neither); they are interleaved in the pane's order. Rules: *one* picture opened = every picture of the folder in the pane's order (sort, hidden
  files and filters as the pane shows them — `PaneEntries.display`); *several* selected = exactly those; search or tag results (an
  overlay / override pane) are fixed sets too. `ViewerKinds.kind(of:)` / `kind(url:size:)` decides (`ImageViewerCoordinator.kind(of:)` adds the size for `.mts`). The coordinator
  (`ImageViewerCoordinator.take(steps, in:)`, called from `LinkOpening.apply` before the open steps run) takes the picture URLs out of
  the open and hands them to the viewer; the other files of the same Open go their own way as before.
- **Follows the folder:** a `DirectoryListing` subscription (a fixed set subscribes to at most 16 parent folders). Added / deleted /
  renamed pictures join / leave / rename in the sequence (`ImageSequence.apply`); the one on show going away shows the next one;
  nothing left closes the viewer. App-made renames arrive through `FollowMoves` (id `image-viewer`) so the picture stays on show under
  its new name. **The pane follows the viewer**: the picture on show is the pane's selection (debounced 120 ms after a step).
- **Presentations** (`ViewerPresentation`, state `presentation`): `image` (ImageIO, the zoomable canvas), `quicklook` (ImageIO cannot decode it but
  `QLThumbnailGenerator` makes a real thumbnail → the system's `QLPreviewView`; `QuickLookDrawable`), `video` (`ImageViewerVideoViewController`: `AVPlayerView`,
  `.floating` controls, Picture in Picture, `allowsVideoFrameAnalysis` = Live Text on a paused frame), `message` (`ViewerUnavailableView`: the file's icon, P6's
  words for a video macOS cannot play / "This picture can't be shown…", and an **Open With…** pop-up with the right-click menu's list), `empty`. An item
  that cannot be shown stays in the sequence. HDR: `ImageDecoding.decodeForPreview(hdr: true)` keeps a gain-mapped photo's range and the canvas asks
  `preferredImageDynamicRange = .high` (hand-check on an HDR display).
- **Video playback:** a video **starts playing when shown** and stops (item released) when the viewer steps away, closes, the app hides or the displays
  sleep — the viewer's player is `MediaPlayback.external` (`ExternalMediaPlayer`, an additive protocol in P6's `MediaPlayback.swift`), so "one player
  sounds at a time" and the window / app events cover it. **Space plays / pauses**; ← → Home End Esc are taken in `ImageViewerWindow.sendEvent`
  before the player or Quick Look see them (a player would seek). Under e2e it is always muted (`MediaPlayback.silenced`: muted, volume 0). The header
  is read with P6's `MediaProbe.probe` (refuses network references).
- **Filmstrip:** a video's tile has a play badge and, once its header is read, its duration (`VideoBadgeView`; state `filmstripBadges` path → text, "" while unread).
- **Decoding** (`ImageViewerLoader`): the current picture's quick pass (`ImageDecodePlan.viewerQuickSide` = 2048 px) is shown at once,
  full detail follows 150 ms later; the previous and next pictures are decoded ahead *after* the current one's first pass is on screen
  (the decoder's gate is newest-first, so prefetch must not starve what is on show). Never on the main thread; `ImageDecoding` is the
  preview pane's. Zoom is the preview pane's renderer idea (`NSScrollView` magnification + `CenteringClipView`, `ImageZoom` steps, smart
  zoom, drag to pan, GIFs play); the next picture opens fitted.
- **Menus and keys while the viewer is key** (`App/CommandHandlingWindow.swift`): `CommandDispatcher.currentContext()` is nil while
  `KeyWindowCommands.current` is a window that conforms to `CommandHandlingWindow`, so **no browser line, shortcut or palette command
  acts on the browser window behind the viewer**. The viewer `answers` the shared lines `preview.zoom-in/out/fit/actual` (⌘+ ⌘− ⌘9 ⌘0
  — same ids and chords as the preview pane), `tab.close` (⌘W) and its own `imageviewer.previous/next/first/last` (Go ▸ Previous /
  Next / First / Last Item) and `imageviewer.filmstrip` (View ▸ Show / Hide Filmstrip), which are registered with `when: { _ in false }`
  so only the viewer can run them. A new auxiliary window that must own the menus does the same by conforming to the protocol. The Dock icon brings a browser window back when no browser window is open, even while the viewer (or Settings, Get Info) is visible (`applicationShouldHandleReopen`).
- **Settings:** Settings ▸ General ▸ "Open pictures and videos in Super Explorer's viewer" (`settings.image-viewer`, `AppPreferences.opensPicturesInViewer`,
  default on). Off = a picture opens in its default app as before. Window frame and filmstrip are in the settings namespace `image-viewer`
  (`ImageViewerMemory`) — not NSWindow autosave, which would write the real defaults under e2e.
- **X18 — what Preview does (`ImageViewerActions`, `…Inspector`, `…Slideshow`, `…Trim`, `…LiveText`, `ViewerMenuKeys`, `ViewerRotateUndo`, `ViewerPrint`, `ViewerOpenWithMenu`; Core `ImageOrientation*`, `ViewerInspector`, `ViewerSlideshow`).**
  - **Rotate Left ⌘L / Right ⌘R** (View ▸, toolbar group). A JPEG, HEIC, TIFF or PNG is turned **in the file without re-encoding**: `ImageOrientationFile.turn` copies the
    image source with the new `kCGImageDestinationOrientation` (`CGImageDestinationCopyImageSource`; a `tiff:Orientation` merge does not work for HEIC), keeps tags,
    permissions, xattrs, the hidden flag, dates, and lands by `rename(2)` (refused first when the file is locked (`uchg`) or read-only; refused at the end when another app changed the file meanwhile — `stamp(of:)`; a picture whose auxiliary images (HDR gain map, depth, mattes) cannot be copied — `CopyImageSource` fails on such a HEIC — is **screen-only**, never flattened) — **not** `FileManager.replaceItemAt`, which resets the mode to 0600. Each turn is one `FileUndo` step
    (`ViewerRotateUndo`, the T1 `TagUndo` pattern, guarded by the orientation the file must still hold). The screen turns at once, writes are serialized, a failed write rolls the
    screen back. GIF, WebP, AVIF, BMP, RAW, SVG … cannot store a turn: the picture is only turned on screen and `ViewerNoticeView` says so in words. `canvas.turnsNotInFile` is what Copy/Print apply.
  - **Menu chords while the viewer is key** (`ViewerMenuKeys`): the browser's Edit Path ⌘L, Show in Enclosing Folder / Show Original ⌘R and New Tab ⌘T sit earlier in the menu bar and AppKit
    stops at the first line with a chord, even a dimmed one — so `claim()` moves the chords to the viewer's lines on `windowDidBecomeKey` (and `imageviewer.test.make-key`) and `release()` restores them.
    The viewer also answers **`file.trash` ⌘⌫, `file.get-info` ⌘I (Show/Hide Inspector), `file.share`, `search.reveal`** (Show in Enclosing Folder) with the same ids as the browser's lines; Edit ▸ Copy / Undo / Redo are
    window actions (`ImageViewerWindow.copy/undo/redo`). New: `imageviewer.rotate-left/right`, `imageviewer.print` ⌘P, `imageviewer.desktop-picture`, `imageviewer.open-editor`, `imageviewer.slideshow` ⇧⌘F, `imageviewer.trim` ⌘T.
    Go ▸ lines read Previous / Next / First / Last **Item**.
  - **Move to Trash** = `FileOpsRunner.trash([url], on:completion:)` (journal, `SE_TRASH_DIR` under e2e, ⌘Z puts it back); the viewer moves to the next item at once (`removeFromSequence`).
  - **Inspector ⌘I**: `NSSplitViewItem(inspectorWithViewController:)` with a SwiftUI list (`ViewerInspectorViewController`, remembered in `ImageViewerMemory.showsInspector`); read off the main thread
    (`PictureMetadata.read`, `MediaProbe` + `estimatedDataRate`) for the item on show; a step cancels the read. One `Grid` for every section (one label column, right-aligned, as Preview's inspector and Get Info). Numbers go through `Locale` (`ViewerInspector.number`, a `locale:` parameter on every worded fact; Core tests pass `en_US`, e2e reads either separator). Rows are Core `ViewerInspector.sections` (ids `dimensions kind size created modified dpi color-model profile depth make model lens date-taken exposure aperture iso focal-length flash latitude longitude altitude`; video: `duration frame-rate codecs data-rate`). No map (it would go online).
  - **Share** → `SharePresenter.share(_:from:source:)` (recorded in `features.share.offers` with `source: "viewer"`), **Open With ▸** (`ViewerOpenWithMenu`) and **Open in Preview / QuickTime Player** go through `OpenService` (`features.openwith.opened`);
    **Set Desktop Picture** = `OpenService.setDesktopPicture` (recorded under e2e, never changes the wallpaper); **Show in Enclosing Folder** selects the item in the origin browser window, or opens a window there if it is gone.
  - **Copy** puts the file URL and a lazily rendered image (turns applied) on `ClipboardState.shared.pasteboard` (`SE_PASTEBOARD` under e2e); a paused video copies the frame on show. **Print** = `NSPrintOperation` over `PrintPictureView`, fitted and centred; under e2e it is not run, `printed` records it.
  - **Slideshow ⇧⌘F**: full screen on black (toolbar, filmstrip, inspector and edge buttons put away), 3 s per item (`Slideshow.interval`), a playing video until it ends, **loops at the last item**; ← → step, Space pauses (and the video), Esc ends it first and leaves full screen only if the slideshow entered it. Reduce Motion = no cross-fade (`Slideshow.transition`). **`SE_SLIDESHOW_INTERVAL_MS`** (e2e only) shortens the interval.
  - **Live Text and Visual Look Up**: VisionKit `ImageAnalyzer` + `ImageAnalysisOverlayView` as a subview of the canvas (it zooms and pans with the picture). The analysis gets the **decoded bitmap plus an orientation** — never the turned `NSImage` (its drawing handler touches the main actor; VisionKit draws on its own queue and the app crashed). Under e2e only `.text` is analysed (Look Up would ask Apple). Where VisionKit is unsupported the test state says `supported: false`.
  - **Trim ⌘T** (videos): `AVPlayerView.beginTrimming`; "Trim" exports **a copy** `name (trimmed).ext` (`VideoTrim.copyName`, first free name through an exclusive rename; passthrough preset when the format allows) with a progress panel and Cancel; **`JournalOp.trim`** (a creating op: ⌘Z trashes the copy); the copy joins the sequence through the folder change. The original is never touched. e2e seam `imageviewer.test.trim-export` trims the middle half.
  - Toolbar ids (`toolbar.<id>`): `imageviewer.previous/next`, `zoom-out/in/fit`, `rotate-left/right`, `trim`, `share`, `open-with` (menu), `open-editor`, `inspector`, `trash`, `slideshow` (customization palette), `filmstrip-toggle`. The window opens at least 640 pt wide (`ImageViewerLayout.minContentSize`); a narrow window folds the tools it cannot hold into the toolbar's own » menu (‹ › is `visibilityPriority = .high`, so it stays) — never widen the minimum to hide that. e2e: a test that clicks a far toolbar button first runs `imageviewer.test.widen` (`narrow` goes to the minimum; `X18_ViewerToolsTests.narrowWindow`).
  - Test state adds: `inspectorShown`, `inspector{path, loading, sections[]}`, `turnsWritten`, `screenOnlyTurns`, `notice`, `printed`, `enclosingShown`, `desktopPictures`, `copy`, `slideshow{running, paused, advances, interval, transition, reduceMotion, waiting}`, `trim{phase, progress, copy, finished, trimmable}`, `liveText{supported, analyzing, path, textFound, text, analyses, cancelled}`, `menuKeysClaimed`, `toolbarItems`. Driver commands: `imageviewer.test.slideshow-start/-end`, `reduce-motion-on/-off`, `inspector-toggle`, `trim-export`, `trim-cancel`; `app.toolbarMenu(_, pick:, target: "imageviewer")`. Suite: `X18_ViewerToolsTests`.
  - **Hand checks on an active Mac:** the real share sheet, Preview / QuickTime opening, the print panel, Live Text selection with a real pointer and Visual Look Up badge, the system trim bar and a long trim's progress / Cancel, Reduce Motion cross-fade, slideshow on a second display, Set Desktop Picture on a spare Space.
- **Tests**: `state.features.imageviewer` (`kind` `picture` | `video`, `presentation`, `playing`, `message`, `player{phase, playing, muted, volume, seconds, duration, path}`, `filmstripBadges`, `open`, `windowNumber`, `title`, `subtitle`, `path`, `index`, `count`, `items`, `source`
  `folder` | `fixed`, `folder`, `canStepBack` / `canStepForward`, `filmstrip`, `filmstripPaths` / `filmstripCurrent` / `filmstripVisible`,
  `fullScreen`, `isChangingFullScreen`, `background` `black` | `default`, `frame` / `rememberedFrame`, `ready` / `running` / `aheadRequests`,
  `opensInViewer`, `isKeyForCommands`, `requests`, `liveControllers` (viewer controllers alive: 1 while open, 0 a moment after it closed — a leak shows here), `shownCount`, `zoom{state, path, fit, zoomPercent, zoomLabel, natural, shown, …}`,
  `hover{hovering, previousVisible, nextVisible}`). The viewer is registered as the aux window `imageviewer` (`screenshot {target}`) and is
  driven through `app.overlay(windowNumber)`: `key("right")`, `click(identifier: "toolbar.imageviewer.next" | "entry:<path>" with role AXCell)`;
  the hover buttons carry labels "Show Previous / Next Picture" (no identifier reaches the tree). **An e2e app is never active, so no window
  is key**: driver commands `imageviewer.test.make-key` / `release-key` (the viewer counts as the key window for menus and shortcuts),
  `hover-on` / `hover-off` (the pointer over the picture), `full-screen`, `resize`. **The first mouse click into a never-key window is
  spent on making it key** (and a viewer that was clicked IS the key window for ⌘W / Close Tab, as in real use — a test that wants the browser's
  tab closed with the viewer open must not click into the viewer first) — a test clicks the picture once before clicking a toolbar button (see `X17_ImageViewerTests.open`). Check by hand
  on an active Mac (the videos' suite is `X17_MediaViewerTests`): sound and the floating controls of a playing video, Picture in Picture, Live Text on a paused frame, an HDR photo on an HDR display, hover arrows under a real pointer, pinch, smart zoom (two-finger double-tap), full screen from the green button, Dock
  reopen with only the viewer visible.

## Rules of the road (every feature)

- **Accessibility identifiers are the test API.** Every interactive element and every row gets one, stable and
  derived from what it is, never from its position:
  `entry:<absolute path>` on a list row (its `selected` flag is the row's selection), `column:<id>` on a header, `sidebar:<path>`
  on a sidebar row, `toolbar.<item id>` on a toolbar button (the driver derives it from the item), `status.<name>`
  on status-bar items, `<feature>.<element>` for your own controls (`search.field`, `launcher.slot-1`). SwiftUI:
  `.accessibilityIdentifier("…")`; AppKit: `view.setAccessibilityIdentifier("…")`. A control without an identifier cannot be
  tested — and neither can it be driven by VoiceOver users, so also give icon-only buttons an accessibility label.
- **Everything the user can do is a `Command`** (so it gets a menu line, a shortcut, a test handle and, later, a
  palette entry). Do not wire an `NSButton` action straight to model code.
- **Keep logic pure.** Decide in Core (`Sorting`, `BrowserState`, `Formatting`…), test it in CoreTests, let the view just
  show the result. A bug found in the UI gets a Core test first when the logic can be separated.
- **Expected failures are states, not crashes.** An unreadable or vanished folder is `PaneEntries.loadState = .message(…)`
  (plain words), never a `try!`.
- **Never block the main thread** with file system work; use `@concurrent` / the directory service.
- **`NSWindow.isVisible` is true for a tab behind another one** (measured on macOS 27: it is not ordered out). "Does the user see this tab?" is `NSWindow.isShown`, "tell me when that
  changes" is `observeShown` (`Shell/ShownWindow.swift`, X28). Work that only the eye needs — painting, measuring, watching — asks it: the owner has a dozen tabs with an agent
  in each. (`occlusionState` never says "visible" in the e2e VM: only for something that may just as well stand still.)
- **Keep controls, never remake them in an update (X28).** AppKit leaves about 2.5 KB behind for every control that was in a window and is dropped — a button, a label, an image
  view, a segmented control, a pop-up, a text view (`NSKeyValueDependency`, `NSKeyValueDependencyContext` and two blocks each, hanging on the WINDOW until it closes; measured
  on macOS 27.2.1 with a bare `NSButton`). Once per click nobody notices; in an update path it is the app's memory. So a view that shows a changing list keeps its controls,
  refills them and hides the spare ones (`LauncherBarView`, the preview pane's `KeptButtons`), and SwiftUI is never told that the same row is a new one (`.id(…)` on something that
  changes with the selection makes every AppKit control in it anew). To see it: `heap <pid>` before and after a hundred times the same action, in the VM.
- **Swift 6 strict concurrency stays clean** — no blanket `@unchecked Sendable`, no `nonisolated(unsafe)` unless the
  reason is in a comment (FSEvents' C callback and its box are the only ones).
- **Never use `file://` strings built by hand**; use `URL(fileURLWithPath:)` and `PathUtil.normalize`.
- **Never let an Objective-C exception unwind through Swift.** AppKit raises `NSRangeException` & co. for an out-of-range
  column / row (`NSBrowser.parentForItems(inColumn:)`, `item(atRow:inColumn:)`, `selectRowIndexes(_:inColumn:)`…) and Swift
  cannot catch it; AppKit's run loop does, silently — and Swift's executor bookkeeping is left dangling, so the app crashes
  LATER, somewhere unrelated (`_checkExpectedExecutor` / `SuperExplorerApplication.isActive` / an isolated `deinit`). If a
  crash report shows a segfault in `swift_task_isCurrentExecutor…`, look for an exception earlier, not at the crash site:
  re-read `lastColumn` / `numberOfRows` after every call that can change them and guard every index (V2 lost an afternoon).
  Measured on macOS 27: `parentForItems` / `item(atRow:)` / `frame(ofRow:)` / `scrollRowToVisible` with a column past `lastColumn` raise;
  `selectRowIndexes` with a row the column does not have asks the delegate for child **−1** (so `child:ofItem:` must guard both ends);
  `frame(ofRow:)` / `scrollRowToVisible` with a too-large row and `selectedRowIndexes` / `frame(ofColumn:)` / `width(ofColumn:)` /
  `reloadColumn` past the last column are harmless. Reading `NSEvent.clickCount` of a key event raises too (an action that arrow keys
  also send — `sendsActionOnArrowKeys` — must not ask it).
  `JSONSerialization` raises too, on a NaN or infinite number (`try?` does not help): write JSON that holds geometry with Core
  `FiniteJSON.data` (`CGRect.null` has an infinite origin; SwiftUI nodes not yet laid out report it). The driver's `elements`
  leaves such nodes out. Under `SE_E2E=1` the exception and where it was thrown are in `app.log` (`SE-E2E swallowed exception`).

## Test driver and E2EKit (how a story proves itself)

E2E drives the **real `.app` bundle**. `make e2e` builds `dist/Super Explorer.app`; `E2EKit` spawns its binary with the
`SE_*` environment (a fixture as start folder, a fixture home, a fresh user-data folder, appearance pinned) and talks to
it over a Unix socket. The app side is `Sources/SuperExplorer/E2E/` (compiled into the app, **inert unless
`SE_E2E=1`**). Everything happens **inside the app process**, so it needs **no Accessibility and no Screen Recording
permission** and cannot touch any other app:

| Driver command | Parameters | Does |
|---|---|---|
| `state` | `light?` | **windows** (each a visible window = a native tab group: `frame`, `isFullScreen`, `onScreen`, `tabBarVisible`, `isRestorable`, `tabbingIdentifier`, `frameAutosaveName`, `toolbarCustomizable`, `sidebarCollapsed`) → **tabs** (the window controllers of the group in tab-bar order, `active` = the one showing, `title`) → panes (path, history, selection, `visibleNames`, `loadState`, sort, flags), toolbar items with their enabled state, `features.<id>` from `testState` (`light: true` leaves out `visibleNames` and a selection of more than 50 paths and gives `visibleCount` / `selectionCount` instead — use it for folders of thousands of entries; E2EKit `app.state(light: true)`, `waitUntil(light: true)`), and `app` (pid, feature classes, command ids, `opened` = what `NSWorkspace` was asked to open, watched folders, cached listings, `screens` = the connected displays' visible frames, `tabCount`, userData, home, `mainMenu` = the menu bar as titles + shortcuts, `otherWindows` = visible non-browser windows such as Settings) |
| `elements` | `window?`, `tab?`, `verbose?` | the window's accessibility tree, flattened: `{ role, identifier, label, value, frame (window coords, top-left origin), enabled, selected, depth }`. Table rows and column headers are synthesised (`entry:`/`column:`) because AppKit's row proxies are opaque |
| `click` | `identifier` \| `label`[+`role`] \| `x`,`y`; `count`, `modifiers` (`shift`,`cmd`,`opt`,`ctrl`), `button` (`left` · `right` · `back` · `forward` = the mouse's extra buttons 3 / 4), `hold` (ms: keep the button down — a press-and-hold), `index`, `timeout` (ms, default 3000), `window?` | a **real mouse event** at the element's centre through the app's event queue. Waits up to `timeout` for the element to exist (like Playwright) |

| `elements` | `window?`, `tab?`, `target?`, `verbose?` | the window's accessibility tree, flattened: `{ role, identifier, label, value, frame (window coords, top-left origin), enabled, selected, depth }`. Table rows and column headers are synthesised (`entry:`/`column:`) because AppKit's row proxies are opaque |
| `click` | `identifier` \| `label`[+`role`] \| `x`,`y`; `count`, `modifiers` (`shift`,`cmd`,`opt`,`ctrl`), `button`, `index`, `timeout` (ms, default 3000), `window?`, `target?` | a **real mouse event** at the element's centre through the app's event queue. Waits up to `timeout` for the element to exist (like Playwright) |
| `press` | `identifier` \| `label`[+`role`], `index`, `timeout`, `window?` | the element's own accessibility **press** (VoiceOver's activate) — for what a mouse click cannot reach: a hover-only button (a sidebar section's `Hide` / `Show`, role `AXUnknown`) |
| `key` | `key` (`"cmd+down"`, `"return"`, `"cmd+shift+."`, `"a"`), `window?` | a real key event: menu key equivalents first, then the KeyRouter, then the first responder. Answers `{via: menu|router|responder}` |
| `type` | `text` | one key event per character into the first responder |
| `swipe` | `direction` (`left` · `right` · `up` · `down`), `identifier` \| `label`[+`role`] \| `x`,`y`, `window?` | the navigation-swipe gesture (`NSEvent.EventType.swipe`) as a trackpad or a mouse driver posts it: a "began" event with no direction, then one with it (left = `deltaX` +1 = Back). E2EKit `app.swipe(.left, …)`. `click` also takes `buttonNumber` (any extra mouse button: E2EKit `app.mouseButton(5, …)`) |
| `drag` | `from {x,y}` \| `{identifier}` \| `fromIdentifier`, `to` likewise, `modifiers`, `steps` (default 8), `escape` (Esc just before the release), `capture` (a PNG path: a screenshot while the button is still down at `to` — E2EKit `drag(…, screenshotWhileDown: "<name>")`), `window?` | a real press at `from`, `steps` mouse-dragged events along the line, a real release at `to`, all queued through the app's event queue (`app.drag(fromX:fromY:toX:toY:…)`, `app.drag(from: .point(x:y:) \| .element(identifier:), to:, modifiers:, steps:, pressEscape:)`, `SuperExplorerApp+Drag.swift`): a collection view's rubber band, a slider knob, a column divider, a table's drag, a selection rectangle. A header drag-to-**reorder** does not work with synthetic events (AppKit reads the real mouse) |
| `menu` | `path` (`["Go","Enclosing Folder"]`), `perform` (default true) | finds the **real menu bar item**, validates it, performs it; answers `{found, enabled, checked, performed, title, key}` |
| `toolbarMenu` | `item`, `index?` | the menu behind a toolbar item (an `NSMenuToolbarItem`: Back / Forward's history), built as AppKit does when it opens (`menuNeedsUpdate`); answers `titles`, and with `index` chooses that line (a native menu cannot be clicked: tracking is modal) |
| `popUp` | `identifier` \| `label` \| `x`,`y`; `pick?` (a line's title), `window?` \| `windowNumber?` | the `NSPopUpButton` there (a SwiftUI menu `Picker` is not one). Never popped up: answers `titles` (separator = `"-"`) and `selected`; with `pick` chooses that line as the menu would. E2EKit `app.overlay(n).popUp(identifier:pick:)` |
| `contextMenu` | `identifier` \| `label` \| `x`,`y`, `pick?` | the context menu a right-click there would open, **never popped up**: the view under the point is asked for `menu(for:)` with a real right-mouse-down event. Answers `titles` (separator = `"-"`) and `hasMenu`; with `pick` chooses that line |
| `command` | `id` | runs a registered command (skipped if its `when` is false); `{performed}` |
| `screenshot` | `path`, `method` (`compositor` default \| `in-process`), `scale` (in-process only), `target?` | the whole window — title bar, toolbar, sidebar, list, status bar — as a PNG. `compositor` = `screencapture -l <window>`: the real picture, **with Liquid Glass**; `in-process` = AppKit renders a bitmap, flat. The answer's `method` says which one you got (the driver falls back to in-process if the capture fails) |
| `tokens` | – | every Hap colour token as `{light, dark, current}` under the window's appearance (the window's `appearance` name is also in `state`) |
| `setFrame` | `x`,`y`,`width`,`height` (screen coordinates, origin bottom-left), `window?`, `tab?` | moves / resizes a window as a drag would (the delegate callbacks run, so the session notices) |
| `moveTab` | `to`, `window?`, `tab?` | the tab goes to this position of its window's tab bar (what dragging it within the bar does) |
| (the Tags… popover) | – | a popover is a window of its own: the tags state reports its `windowNumber` and E2EKit aims at it as an overlay window (G1's `app.overlay(number)`) — `tagsPopover()`, `popoverElement`, `popoverClick`, `popoverKey`, `popoverType`, `popoverScreenshot` (`SuperExplorerApp+Popover.swift`). Its screenshot is the compositor capture of the popover's window, which comes out as the browser window with the popover over it (the in-process render draws the popover's glass as noise) |
| `quit` | – | terminates the app (through `applicationShouldTerminate`, so the session is saved — from a run-loop timer, so a delegate that answers `.terminateLater`, a transfer being cancelled, can finish; see "Transfers (TR1)") |

Every command that acts on a window takes `window` (an index into `state.windows` — a visible window, i.e. a tab group) and `tab` (an index
into that window's tabs); with neither it means the focused window's showing tab. A window that is not a browser window (G1's group popover) is named with `windowNumber` instead (`click`, `press`, `key`, `type`, `elements`, `screenshot`; E2EKit `app.overlay(number)`). Only the showing tab of a window has a visible view
tree, so `elements`, `click` and `screenshot` mean that one. `menu` and `command` also work with no window open (File ▸ New Window).

**Sheets** (`window.beginSheet`, `presentAsSheet`): the driver sees an attached sheet. `elements` lists its controls after the window's, with frames in the
window's coordinates; a `click` inside the sheet's frame is posted to the sheet (in its own coordinates); `key` and `type` go to the sheet while one is
attached. A visible **child window** (the path bar's suggestions dropdown, a borderless non-key `NSPanel`) is handled the same way for `elements` and `click`
(`E2EDriver.overlayWindows(of:)`), but keys still go to the main window — the field keeps the keyboard; `screenshot` draws it where AppKit rests it (centred, hanging from the toolbar). An AppKit **control** (`NSTextField`, `NSButton`) is seen through its cell:
give the identifier to both — `control.setAccessibilityIdentifier(id)` **and** `control.cell?.setAccessibilityIdentifier(id)` (see `GoToFolderViewController.identify`).

**Back / Forward's history menu** opens when the toolbar button is held down (`NSMenuToolbarItem`) and on a right-click (`HistoryRightClick`, a local
monitor that finds the button the way VoiceOver does; with no history the click stays the toolbar's own Customize menu). Under `SE_E2E` the right-click's menu is
recorded in `features.navigation.rightClickMenus` instead of popped up (a context menu is modal).

**Typing a path (N1)** has two faces over one model. `Features/PathBar/PathEntryModel` is the UI-agnostic part — tickets, debounce, queued ↓ / ↑, "Enter goes
exactly where you typed" (Q2.12) — and `PathSuggestionList` is the shared suggestions table. `GoToFolderViewController` (⇧⌘G sheet) and `PathBarView`'s in-place
field (⌘L, or a click on the bar's empty space; Esc / a click elsewhere gives the crumbs back) both drive them; the field's suggestions live in
`PathSuggestionDropdown`, a glass child `NSPanel` above the bar that is **created on first use** (an unused extra window makes AppKit show the native tab bar)
and `tabbingMode = .disallowed`; its highlighted row is drawn in the accent colour like every system completion list (`SuggestionRowView`: the table never
has the keyboard, so AppKit alone would draw it grey). A new place that takes a typed path should reuse `PathEntryModel`, never re-implement the tickets.
**A hidden bottom accessory is only slid behind the status bar** — its view stays in the window, so VoiceOver would still read it: a `bottomBars` controller
hides its contents too when it hides (`PathBarView.setBarHidden`).
`PathInput.resolve` (Core) reads `~`, `~name` (that user's home, `getpwnam`), relative paths, quotes and `file://` URLs, and hands back the folder **as the disk
spells it** (`asSpelledOnDisk`: case and Unicode form per name, symlinks NOT resolved) — a pane must never be at `/users/me/documents`, or its title, its sidebar row
and Up's selection name a folder no listing has.

**`target`** (`click`, `elements`, `screenshot`): the name of a window that is not a browser window and that a feature registered with `E2EAuxiliaryWindows.register` (today `"transfers"`, the
popover) — the request goes to that window instead of a browser window; it errors while that window is not open. A `screenshot` of a target is the window's content on the window background (an
`NSPopover` frame is a blur material that cannot be drawn into a bitmap). SwiftUI `Button`s show up as `AXButton` with their label and frame.

E2E-mode quirks you will otherwise lose hours to (all handled by the driver — do not "fix" them in app code):
the app is an `.accessory` and reports itself active (an inactive app ignores row clicks); a context-menu popup is
**modal** and blocks the main thread, so an e2e app does not show it: `ContextMenuBuilder.menu(for:)` answers `nil` and keeps the menu it built —
read it through `features.contextmenu` and run its real items with the driver's `menu` verb and the path `["Context Menu", …]` (see "The right-click menu (C1)"); two clicks on the same spot inside `NSEvent.doubleClickInterval` are a double-click to an NSTableView whatever
their `clickCount` says, so the driver waits that interval between separate clicks on one spot and before any double-click;
an inactive app still gets a key window from AppKit once launching ends (not necessarily the one just shown), so `WindowManager.restore`
brings the saved front window forward on the next run-loop turn;
a plain click on a row inside a multi-selection collapses the selection only after that interval (the driver waits it out);
shifted letters need an upper-case `charactersIgnoringModifiers` (else ⇧⌘H is ⌘H = Hide); the SwiftUI accessibility tree
only exists after `AXEnhancedUserInterface` is set (the app does it under `SE_E2E`); a menu item with no target (Hide Sidebar, Select All) is validated by the driver against the focused window's responder chain, because an e2e app has no key window; a process that dies takes its app with it
(`SE_E2E_PARENT_PID`; the kernel tells the app, so it also goes while its main thread is busy).
Two quirks the driver does NOT handle: the driver waits out the double-click interval only after a click on the *same* spot as the
last one, but a table (an `NSBrowser` column too) also takes a second mouse-down on the same row within the interval as a
double-click when other clicks came in between — on a Mac set to a slow double-click speed that is seconds; reach a row a second time
with the keyboard instead (`V2_ColumnViewQuickLookTests`). And the display must be awake (`.needsAwakeDisplay`, above): with it asleep
the Quick Look panel does show, but never finishes zooming open and ignores `orderOut` — a test times out on "closed", not on "open"
(measured on 27.2 between "Display is turned off" and "on" in `pmset -g log`).

**The driver is private.** It starts only under `SE_E2E=1` (pinned by `E2EGateTests`), listens on a socket of mode `0600`
inside a `0700` folder E2EKit makes per run (`/private/tmp/se-e2e-run-<id>/`), refuses a folder anyone else can enter,
never unlinks anything that is not a socket, and drops a connection from another user (`getpeereid`). No command of the
driver or of E2EKit goes through a shell (`Process` with an argument array only).

### Writing an e2e test (Swift Testing, `Tests/E2ETests/<StoryId>*.swift`, depends on `E2EKit` only)

```swift
import E2EKit
import Testing

@Suite("S0.1 · Open Super Explorer and browse your folders")
struct WalkingSkeletonTests {
    @Test func upSelectsTheFolderYouCameFrom() async throws {
        let fx = try Fixture.make(["Alpha/inner.txt": "x", "Beta": .folder, "notes.md": "# n"])   // /private/tmp/se-fixture-<id>
        defer { fx.delete() }                                                                    // always clean up your fixture
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in                          // launches, always quits
            let alpha = "entry:\(fx.path)/Alpha"
            try await app.doubleClick(identifier: alpha)                                         // real mouse events
            try await app.waitUntil("Alpha is open") { $0.pane.path == fx.path("Alpha") }
            try await app.key("cmd+up")
            try await app.waitUntil("Alpha is selected") { $0.pane.selectedNames == ["Alpha"] }
            let els = try await app.elements()
            #expect(els.text(identifier: "status.item-count") == "3 items")
            try await app.screenshot("S0.1-walking-skeleton")                                     // docs/screenshots/<name>.png
        }
    }
}
```

`SuperExplorerApp` (an actor): `withApp` / `launch(startPath:home:userData:appearance:env:)` (pass the same `userData` to a second `launch`
to test a relaunch — **the session comes with it**: the second launch brings the first one's windows back and ignores `startPath`. A test
that reuses the folder only for a *setting* and wants a fresh window removes `<userData>/settings/session.json` in between, as
`V1_IconViewTests.eachFolderRemembersItsView` does), `state()` (`windows[i].tabs[j]`, `.tabTitles`, `.frame`, `.isFullScreen`, `.onScreen`; `state.screens`, `.tabCount`),
`elements()`, `element(identifier:)`, `tokens()`, `click / doubleClick / rightClick`, `drag`, `key`, `type`, `menu`, `command`, `setFrame`
(all take `window:` and `tab:`), `screenshot`,
`waitUntil(timeout:_:_:)` (polls `state`, the timeout message carries the last pane), `waitForElement`, `waitForText`,
`quit`, `lastScreenshotMethod`, `logTail()` (the app's stdout/stderr — a crash reason lands there), `socketPath`. An app that dies under a test fails
it with `E2EError.appDied` (how it ended + its last log lines) instead of "connection closed"; a request the app does not
answer within 60 s (its main thread is stuck — usually a modal menu or alert the test opened) fails with that reason
instead of hanging the suite (`FLK_ScreenshotHangTests` proves it with a driver request held by a capture that never ends); `quit()` gives
the app 5 s, then SIGKILLs its own pid and waits at most 10 s more before it releases the machine slot. **Dragging** is `app.drag(fromX:fromY:toX:toY:modifiers:steps:)` (points in window coordinates, the same space as
`click(x:y:)` and an element's `frame`), `app.drag(fromIdentifier:toX:toY:…)` or `app.drag(fromIdentifier:toIdentifier:…)`; the call shape is
shared by several stories — extend it only by adding defaulted parameters. Helpers on the `[UIElement]` list:
`with(identifier:)`, `text(identifier:)`, `subtree(of:)`, `cells(ofRow:)`, `identifiers(withPrefix:)`.
`Fixture.make([relative path: .folder / "text" / .data / .sized(bytes)])`, `Fixture.makeHome()`; `fx.path("Beta/b.md")`;
`fx.write / mkdir / remove / rename` act on the disk while the app runs (live-update tests); `fx.delete()` removes the fixture —
call it in a `defer`. The app's own home / user-data folders, socket and log are removed by `quit()`; anything stale (> 30 min) under
the `se-*` names is swept at the next launch.
- **A drive for a test is a `DriveFixture`** (`E2EKit/DriveFixture.swift`, FLK): `let drive = try DriveFixture.attach(); defer { drive.delete() }` makes a 4 MB HFS+ disk image and mounts it, hidden from Finder
  (`-nobrowse`), at `/private/tmp/se-fixture-drive-<id>/Drive` (`drive.mountPoint`, `drive.path("report.txt")`); `drive.eject()` is the plain `hdiutil detach` a test asserts on (refused while something keeps the
  drive busy); the volume name is unique (`SEDrive-<id>`) unless the test passes one (`attach(volumeName:)` twice with the same name and the same files = two look-alike drives, `I1_GetInfoTests.aWindowNeverFollowsItsItemOntoALookAlikeVolume`).
  **A mounted image outlives its process**: a test process that is killed mid-test (an agent stopped, a timeout) runs no `defer`, and its drive used to stay mounted for every later run in every worktree. So each
  fixture holds `<folder>/owner.lock` with `flock` for as long as it lives — the kernel drops the lock when the process dies, however it dies, so no process id is compared — and `attach` (and the once-per-process
  `Cleanup.sweepOnce`) first runs `DriveFixture.sweepStale()`: a `se-fixture-drive-*` folder that is older than 2 minutes and whose lock is free has its image detached with a **plain `hdiutil detach`, never
  forced**, and is removed; a folder with no lock file (made by a test from before FLK) counts as nobody's only after an hour, because a test may wait 45 minutes for a slot with its drive already mounted; a drive
  that is busy stays for the next sweep. The sweep detaches nothing but `/private/tmp/se-fixture-drive-<id>/<folder>` (`isOurs(mountPoint:)`), and never removes a folder that still has a volume inside (that would
  empty the volume) — which is also why the generic 30-minute sweep of `se-fixture-*` now skips these folders. A new test that mounts an image uses `DriveFixture`, never its own `hdiutil` calls
  (`FLK_DriveFixtureTests` pins all of this on real images, with no app; D1's `TestVolume` — `/private/tmp/se-D1-mnt-*` — predates it and still leaks when its process is killed).
- **Test through the UI, assert on state and pixels.** Drive with clicks and keys, wait with `waitUntil` (never
  `sleep`), assert on `state` (`pane.path`, `selectedNames`, `visibleNames`) and on elements (`cells(ofRow:)`). **No
  fixed sleeps** — poll.
- **Screenshots show fixtures only** (names like `se-fixture-1a2b3c4d`, `Alpha`, `invoice-2026-11.pdf`), never the
  developer's real folders; the e2e helper pins `SE_HOME` to a fixture for exactly that reason.
- **Prove a new test bites:** break the feature on purpose, watch the test fail, restore. S0.1's mutations (hidden
  filter, Up selection, FSEvents, packages, sorting, sidebar, appearance) are the pattern.
- An app that a test leaves behind is a bug in the test: use `withApp`, or call `app.quit()` in a `defer`-like path.
  **Kill only a PID you started** — never `pkill`/`killall`.
- Machine-wide limit: **2 concurrent e2e apps** (slot locks). Don't launch more by hand from a script.

## Parallel-work rules (STRICT — many agents work at once in git worktrees)

1. **Stay in your lane.** Create/modify files in your own feature folder(s). Anything else is a shared file:
   minimal, additive edits only, and list them in your report.
2. **Never reformat** files you did not author.
3. **No new dependency without need.**
4. **Do not push and do not merge into `main`.** Commit on your branch. Before reporting done, `git rebase main`,
   fix conflicts, re-run the gates.
5. Commit messages: `feat(<area>): <user-visible behaviour> [<story-id>]`.
6. **Never kill by pattern** (`pkill`, `killall`, `pgrep … | xargs kill`, even with `-u`/`-t` filters): on macOS a
   filtered pkill once terminated ~60 of the owner's app processes. Kill only a PID you started and recorded.
7. **Never use `git stash`.** It is one stack shared by every worktree of the repo. Set work aside with
   `git diff > /private/tmp/<story>.patch` + `git checkout -- <file>`, or a WIP commit you amend later.
8. **Disk is tight** (the Mac has ~40 GB free). Never copy `.build/` around; one `.build` per worktree only.

## Definition of done (every story)

- [ ] Every acceptance criterion in `docs/plan/slices.md` works in the running app.
- [ ] `make build`, `make test`, `make app` and `make e2e` pass (say the counts in your report).
- [ ] An e2e test `Tests/E2ETests/<StoryId>*.swift` exercises the main AC through the running app and passes.
- [ ] The e2e saves a screenshot `docs/screenshots/<story-id>-<slug>.png` showing the feature (fixture folders
      only — never the developer's own folder names).
- [ ] UI matches the design artboard named in the story for **layout, content, hierarchy and copy**, and looks like Finder on this macOS for
      everything else (stock controls, system colours, SF Symbols) — light and dark.
- [ ] Keyboard accessible; VoiceOver labels on icon-only buttons.
