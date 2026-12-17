# Super Explorer — tasks

Status as of Sunday 13 December 2026, after the restart. All 37 planned stories are done, on GitLab main and installed
plus 19 extra items (D2, FLK, CR1, DS2, FIX, MS1, X1, X2, X3, X4, X5, X6, X7, X8, X8b, X9, X10, X10b, X11). Version 0.9.0.
X7 (13 December): Settings ▸ General ▸ "Use Super Explorer for “Show in Finder”" (global NSFileViewer). 1430 unit tests,
e2e K2 (2), R1 (27), X7 (4) pass after review; the full e2e was not rerun. macOS 27 locks the default app for folders, so a
Desktop double-click needs X8.
X8 (13 December): Settings ▸ General ▸ "Open folders from the Desktop and Finder in Super Explorer" + "Open Super Explorer at
login": a watcher (only while Finder is in front) hands Finder's new folder window over to Super Explorer, which comes to the
front via activate(from: Finder) (15/15, ~0.7 s). Review fixed two highs (an old minimised / other-Space window could be taken;
our own Show in Finder bounced back with X7 on) and made every error path take nothing. 1482 unit tests; e2e X8 (11), K2 (2),
R1 (27), R2 (2), X7 (4), P1 (20) pass; the full e2e was not rerun. Hand checks left: a real Desktop double-click, ⌥, the
Automation prompt.
X8b (13 December): the live check found X8 took nothing on the real Mac — macOS reports no launchDate for Finder and the
"unknown Finder start → take nothing" rule fired every tick. Fallback to the kernel's process start time. Live, signed dev build:
Finder window 0.20 s, Super Explorer in front 0.46 s, Finder window closed 0.79 s, existing windows untouched. 1486 unit tests;
e2e X8 (12), K2 (2). Install with SIGN_ID="Developer ID Application: …" (an ad-hoc build loses the Automation permission).
X9 (13 December): Finder's window shows ~0.17–0.18 s instead of ~0.45 s (60 Hz watch while Finder is in front, one-window
query, close first; the rest is Finder's own fade). A taken folder opens in a NEW window; a window already showing it comes
forward. Review fixed: a Finder error read as "no folder", an unopenable folder lost after close-first (now back to Finder).
1491 unit tests; e2e X8 (14), K2, R1, X7 (47 in all). Live on installed build 297: new window at 0.47 s, same folder brings it
forward.
X10 (13 December): "it opens a small window first, then it resizes to bigger" — Finder's 920 × 436 window faded and ours opened
~0.2 s later at 1,400 × 700 elsewhere, zooming in. Now the folder opens IN Finder's window's place: Finder's own bounds (read in
the same Apple event; the window server's rectangle is mid-zoom), no open animation, ordered right above Finder's window, and
Finder's window is closed only once ours is up (it fades underneath; an unopenable folder leaves it alone). Valon confirmed on
build 301: "fixed — no resize".
X10b (13 December): after a takeover macOS's activation + Space switch handed the focus back to an OLDER window of ours (live: 180 ms
after the taken window became key). For 2 s the taken window wins it back from an older browser window — never from a click or key
press of the user's, a sheet, an alert, Settings or Quick Look.
X17 (15 December): double-click a picture or a video and it opens in Super Explorer's own viewer, a window of its own (Windows
Photos-style): ← / → / Home / End step through the folder's pictures and videos in the pane's order (PDFs, text, audio, folders
skipped; several selected = only those), ‹ › in the toolbar and on hover, "3 of 12", a filmstrip, Preview's zoom keys, full screen,
Esc closes; the pane's selection follows, the viewer follows the folder. Every kind of picture (RAW, HEIC, AVIF, WebP, SVG, HDR
with its gain map; Quick Look draws what ImageIO cannot) and every video macOS plays (AVPlayerView, autoplay, Space, PiP); an
unplayable one says so with Open With…. Settings ▸ General ▸ "Open pictures and videos in Super Explorer's viewer" (on).
Review fixed Quick Look never closed, a held Space, a minimised viewer, Dock reopen with only the viewer open. e2e X17 20 + 7.
X18 (15 December): the viewer keeps Preview's tools: Rotate ⌘L / ⌘R written into the file without re-encoding (JPEG, HEIC, TIFF,
PNG; a gain-map HEIC, GIF, WebP, RAW turn on screen only), Move to Trash ⌘⌫, Inspector ⌘I (camera, exposure, GPS in words; video
facts), Share, Open With ▸, Open in Preview / QuickTime Player, Copy, Print, Set Desktop Picture, Show in Enclosing Folder,
Slideshow ⇧⌘F (loops, Esc ends), Live Text / Look Up, video Trim ⌘T to a copy; ⌘Z undoes turn, trash and trim. Review fixed a
first turn drawn twice, a file changed by another app being overwritten, the hidden flag, the inspector's columns, a 980 pt
minimum window (now 640, the toolbar folds natively). 1591 unit tests; on merged main e2e X17 + X18 43/43; F1, U1, I1, I2, P6,
C1, K2, N2 pass on the branch. Released as 0.9.3 (build 369, notarized, GitHub v0.9.3, website updated) and
installed. Hand checks left: video sound / PiP / trim bar, share sheet, print panel, Live Text with a pointer, an HDR photo, pinch.
X16 (14 December): folders look like Finder's. A folder with something in it shows the white paper sheet, an empty one
does not, in the list, icon, column and gallery views, search results, the preview card, tabs and crumbs; the sheet follows the
contents within ~1 s, also for changes made outside the app. Right-click / File ▸ Folder Color ▸ (No Color + Finder's 7
colours) recolours folders; Finder shows the same colour because on macOS 27 a folder's colour IS its colour tag (the last
coloured tag wins), ⌘Z undoes. Icons come from Quick Look's .icon (the only public API with the sheet and the tint).
Review fixed tab / Drop Stack / crumb icons that never repainted, a retry loop on failure, stale bare-path icons and
over-eager SwiftUI redraws. 1539 unit tests; e2e X16 (10) on merged main; related suites pass alone. Left: a hung network
volume can hold up to 12 Quick Look requests with no timeout; a dropped-event rescan in the icon grid does not re-ask child
sheets. Released as 0.9.2 (build 343, notarized, GitHub v0.9.2, website updated) and installed.
X14 (14 December): typing a name selects it with no click first, in icon, list, column and gallery view and in search results:
"h" selects the first H-name, "home" selects Home. When no name starts with what was typed, the nearest name is selected
instead of nothing — the longest shared start first, then the fewest typos ("hoem", "homx" → Home), then the alphabetical
neighbour. A ~1 s pause starts a new word; Space in a name is typed, Space alone is Quick Look; a held key types once. AppKit's
own type-select in the list and columns skipped the row the word began on, so all four views share GridTypeSelect now.
Review fixed a stale search start after a refresh between keys. 1522 unit tests; e2e X14 (9) on merged main; related suites
L1, V1, V2, V3, Q1, S1, MS1 pass, with 2 load-sensitive L1 budgets passing on rerun. Installed build 322 (Developer ID).
X11 (13 December): the installer (DMG) window has a background picture drawn with Codex + a caption; Finder now also applies the
layout's 128-point icons (its icvp needs the background colour keys — before, a real Finder showed 48). Version 0.9.0.
X3 (13 December): the bar fills the toolbar (121 related e2e tests rerun after that change). 1421 unit tests pass; full e2e run in two halves (646 tests), 6 failures: 3 from X3, fixed and their
suites rerun; 3 intermittent (two drops, one speed budget), passing alone.
X2 (13 December): 1421 unit tests and the 46 related e2e tests pass; the full e2e was not rerun for it.
X1 (13 December): a second window is visible over a full one, app memory and a terminal button in the sidebar.
Its full e2e run: 644 tests in two halves, 1 failure caused by X1, fixed and its suite rerun; 1421 unit tests pass.

1417 unit tests pass (run on the merged tree). Full e2e on build 254: 638 of 642 passed; the three failing suites were
rerun alone twice, the second time all 45 tests passed. The release build was signed and checked, not launched by a test.

To decide: closing a terminal does not ask when a job is only in the background or paused (Mac Terminal would).

Open:
- Intermittent e2e tests: file-operations rename cancel, Quick Look from the preview corner icon, gallery preview
  aspect and new-file-in-strip, list column resize and selection rectangle, the 100,000-item speed budgets. A folder's
  change watcher sometimes never reports a change.
- Old .xls files are not previewed. Column view draws no selection rectangle.
- A batch rename is not waited for on Quit. A name over 251 bytes cannot be compressed.
- Not tried by hand: typing in the terminal on a German keyboard, vim / top in it, logout with a busy terminal.

## Done: on GitLab main (53)

- [x] S0.1 — app window, file list
- [x] SB1 — sidebar
- [x] L1 — fast big folders
- [x] V1 — icon view
- [x] V2 — column view
- [x] V3 — gallery view
- [x] N1 — address bar
- [x] N2 — tabs and windows
- [x] Q1 — Quick Look (Space)
- [x] ST1 — status bar
- [x] S1 — search
- [x] S2 — search inside files
- [x] F1 — copy, move, rename, trash
- [x] G1 — folder groups
- [x] D1 — drag and drop
- [x] D2 — drag and drop everywhere
- [x] LB1 — launcher bar
- [x] I1 — Get Info / Inspector
- [x] C1 — right-click menu
- [x] TR1 — copy progress, Cancel
- [x] U1 — undo / redo ⌘Z
- [x] P1 — preview pane ⇧⌘P
- [x] R2 — DMG, About, release
- [x] T1 — colour tags
- [x] FLK — test-reliability fixes
- [x] DS1 — Drop Stack
- [x] SP1 — split view, 4 panes
- [x] CR1 — content search crash fix
- [x] DS2 — View ▸ Hide Drop Stack
- [x] P3 — PDF preview
- [x] R1 — open from Dock / Finder (Dock drop, `open -a`, Open With, privacy prompt: check by hand)
- [x] P2 — code / text / Markdown preview
- [x] P6 — video / audio preview
- [x] FIX — a PDF no longer crashes the app
- [x] FS1 — folder sizes
- [x] P5 — spreadsheet preview (old .xls files are not supported)
- [x] P4 — HTML + ZIP preview (scripts run, no network)
- [x] MS1 — mouse back/forward buttons + easier selection rectangle (try with the MX Master)
- [x] TM1 — terminal (⌃`, right-click ▸ Open Terminal Here)
- [x] TM2 — terminal follows folder, several terminals, asks before closing a busy one
- [x] TM3 — split the terminal right and down as often as you like (View ▸ Terminal, ⌃⌘\ and ⌃⌘-)
- [x] TM4 — opening a terminal never turns a file pane into the terminal (the tab grows, a full tab gets a shell, four file panes say so)
- [x] TM5 — save a window's panes and terminals as a setup: chips in the footer, Open in New Tab / Open Here, a spinner while one is busy
- [x] K1 — command palette (⌘K)
- [x] K2 — Settings (⌘,)
- [x] I2 — share, compress, rename many
- [x] X1 — new windows over a full-screen one, app memory + terminal button in the sidebar
- [x] X2 — the title menu navigates in the app, not the Finder
- [x] X3 — address bar in the toolbar, edited in place (the bottom path bar is gone)
- [x] X4 — Developer ID signed, notarized disk image (make notarized-dmg)
- [x] X5 — new app icon
- [x] X6 — version 0.8.0
- [x] X7 — "Show in Finder" in other apps opens in Super Explorer (Settings checkbox)
- [x] X8 — double-click a folder on the Desktop and it opens in Super Explorer (Settings checkbox, open at login)
- [x] X8b — the takeover works with the real Finder (macOS reports no launch date for it)
- [x] X9 — Finder's window flashes ~0.17 s only; a Desktop double-click opens a new window (or brings the one showing it forward)
- [x] X10 — a Desktop double-click no longer shows a small window that then grows: Super Explorer's window opens in Finder's window's place
- [x] X10b — the taken window keeps the focus when macOS switches another display's Space
- [x] X11 — the installer window has a background picture (Codex) and 128-point icons; version 0.9.0
- [x] X16 — folders show Finder's paper sheet when they hold something; Folder Color ▸ (the colour tag Finder shows)
- [x] X17 — double-click a picture or a video: a viewer window, ← / → through the folder (0.9.3)
- [x] X18 — the viewer keeps Preview's tools: rotate, trash, inspector, share, Open in Preview, slideshow, Live Text, trim (0.9.3)
- [x] X19 — updates: finds new GitHub releases, a green Update capsule in the title bar installs them with one click (download,
  checksum, same-team Developer ID check, swap at quit, reopen); Settings ▸ Updates with Check for Updates; App menu ▸ Check for
  Updates…. On local main, not released: live only from the first release that carries it (older copies update by hand once)

## Not done (1)

- [ ] SV1 — "Save As…" (⇧⌘S, right-click): built on branch slice/SV1-save-as, not merged. To try by hand: press Save,
  "Replace?" and New Folder in the real panel (no test can click it)

## Hardening (security review, 15 December 2026)

- [x] H1 — Get Info never follows a movie to the network (no leak reproducible on macOS 27.2; hardening)
- [x] H2 — a disk image auto-installs only an app Gatekeeper accepts, with an intact signature
- [x] H3 — same-name replacement compares bundle identifier and developer
- [x] H4 — non-distribution builds cannot be packaged
- [x] H5 — owner-only settings files; hostile-file pass over the parsers
- [x] X20 — a folder double-clicked on the Desktop opens here with no Finder window at all (Accessibility permission; the click is
  caught before Finder). Released in 0.9.4 without a separate code review (the owner's call); hand-checked against the real Finder.
- [x] X21 — the toolbar's buttons are Finder's size: 36 pt tall, 8 pt above and below (were 28 pt with 6 / 7.5)
- [x] X22 — toolbar buttons are real Finder-size controls: single ones are circles with centred icons, the highlight in a group is inset alike all round

## Onboarding (16 December 2026)

- [x] ON1 — a Welcome window on the first run: five steps that show where things are and set the app up; Help ▸ Welcome to Super Explorer
- [x] ON2 — Getting Started: a checklist in the title bar that ticks itself when the user does the thing; Show Me points at the control
