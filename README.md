# Super Explorer

**A file explorer for macOS — Finder's calm, Explorer's power.**

Super Explorer is a native Mac app (Swift 6, SwiftUI + AppKit; its one third-party library draws the terminal) that looks like part of macOS 26: the
system's Liquid Glass toolbar and floating sidebar, stock lists and controls, SF Symbols, your accent colour, light and dark.
It keeps what Finder does well (Quick Look, tabs, the sidebar, Finder's shortcuts) and adds what Windows Explorer and a
power user want: search scoped to the folder you are in, groups of folders, big folders that stay fast, and more on the way.

It is the native successor of Hap, the Electron prototype this started as; Hap's behaviour is the specification.

![Super Explorer: files in the list view, with tabs in the title bar, the path bar and the "Open here" bar](docs/screenshots/README-files.png)

| | |
|---|---|
| ![A terminal beside the files, split into three shells](docs/screenshots/README-terminal.png) | ![A spreadsheet previewed beside the files](docs/screenshots/README-spreadsheet.png) |
| **A terminal beside your files**, split right and down as often as you like (dark mode) | **Every kind of file previewed** — here a spreadsheet, with its sheets, values and formulas |

## What it does today

Everything in this list is on `main` and has an end-to-end test that drives the real app.

| | |
|---|---|
| **Browse** | Back / forward / enclosing folder (⌘[ ⌘] ⌘↑; going up selects the folder you came from), Go ▸ Home / Desktop / Documents / Downloads / Applications with Finder's shortcuts, hidden files hidden until you ask (⇧⌘.), packages (`.app`) open instead of being entered. The list updates itself when files change on disk. |
| **Four views** | List (⌘2), Icons (⌘1, Quick Look thumbnails, an icon-size slider), Columns (⌘3, with a preview column), Gallery (⌘4, a big preview and a strip). The choice is remembered per folder. |
| **A list you can read and sort** | Click a header to sort (Finder's order: "file2" before "file10"), resize / reorder / hide columns, type a name to jump (accents ignored), drag a rectangle to select, a folder of 100,000 files shows its first rows at once. |
| **Tabs and windows** | Native window tabs (⌘T, ⌘W, ⇧⌘[ ⇧⌘], ⌃Tab), ⌘N for a new window. Quit and relaunch: every window and tab is back with its folder, size and place, full screen too. |
| **Files** | Copy, cut, paste (⌘C ⌘X ⌘V, ⌥⌘V moves) through the system pasteboard, so it works both ways with Finder; names are never overwritten; ⌘D duplicates; ⇧⌘N new folder, ⌥⌘N new text file; Return renames in place; ⌘⌫ moves to the Trash. |
| **Sidebar** | Favorites you pin (drag a folder in, ⌃⌘T), Locations with every volume and an eject button, a disk card with free space, collapsible sections. |
| **Search** (⌘F) | Searches the folder you are in **and its subfolders** by default, with "This Folder Only" and "This Mac" (Spotlight) one click away; results show where each file lives. Esc returns to the folder. |
| **Groups** | Put folders into a group (like an Android home-screen folder), see the strip above the list and the sidebar's Groups section, open, rename and colour a group. |
| **Drag and drop** | Drag files out to Finder, Mail or the Desktop and back in; drop on a folder, the list background, a sidebar row or a column. Moves on the same disk, copies across disks or from other apps (⌥ copies, ⌘ moves); folders spring open while you hover. |
| **"Open here" launcher bar** | A bar of apps above the list (Terminal, Xcode, VS Code…, ⌥1–⌥9) that open the folder you are in. Each folder can have its own set, and its subfolders use it too; apps show only where they fit (Xcode beside a project); your own commands run in the folder. |
| **Terminal** (⌃`) | Your own shell in a pane beside the files, started in the folder you are in (or right-click a folder ▸ Open Terminal Here). Files dropped or pasted on it type their quoted paths; ⌘K clears, ⌘C / ⌘V copy and paste as in Terminal. Split it right (⌃⌘\\) and down (⌃⌘-) as often as you like; opening it never takes a file pane's place. **Save Setup** keeps a window's panes, splits and folders as a chip in the footer that spins while a command runs. |
| **Quick Look** | Space opens the system Quick Look panel; ← → step through the files. |
| **Status bar** | "7 items, 3 groups" · "1 selected (3.2 GB)" · the selection's path as crumbs · free space. |
| **Welcome** | The first time it opens, five short steps show where the address bar, search, the command palette, the preview pane, panes and the Drop Stack are, and set the app up (folder access, default view, "Show in Finder", open at login). A small "Getting Started" checklist in the title bar then ticks itself as you try the address bar, search, Quick Look, two panes, the Drop Stack and the command palette, and "Show Me" points at each control. Help ▸ Welcome to Super Explorer and Help ▸ Getting Started bring them back. |
| **About** | Super Explorer ▸ About Super Explorer: the system About panel with the version and build number. |

| | |
|---|---|
| ![Gallery view](docs/screenshots/V3-gallery.png) | ![Search](docs/screenshots/S1-search.png) |
| ![Column view in dark mode](docs/screenshots/V2-column-view-dark.png) | ![Groups](docs/screenshots/G1-groups-strip.png) |

(The folders and files in every picture are test fixtures.)

### Coming

Planned and designed, not on `main` yet (`docs/plan/slices.md` has every story): an editable path bar, the right-click menu
like Finder's with Open With / Get Info / Share / Compress, colour
tags, undo for every file operation and progress for big copies, the preview pane (images, code, Markdown, PDF, HTML, ZIP,
spreadsheets, video), search inside files, split panes, the Drop Stack, a terminal in the window,
folder sizes, a command palette, a Settings window, and opening folders handed over from the Dock or Finder.

## Install

Requires a Mac with **Apple silicon** running **macOS 15 (Sequoia) or newer** (macOS 26 and later get Liquid Glass; macOS 15 gets the same app with the system's older look).

1. Open `Super Explorer-<version>.dmg`.
2. Drag **Super Explorer** onto **Applications** in the window that opens, then eject the disk image.
3. Open Super Explorer from Applications or Spotlight.

A disk image built with `make notarized-dmg` is signed with a Developer ID and notarized by Apple: it opens without the
"unidentified developer" warning. macOS still asks once whether to open an app downloaded from the Internet; click **Open**.

A plain `make dmg` is signed ad hoc and **not notarized**. A copy of that one which reached another Mac by download, AirDrop or chat
is stopped at "“Super Explorer” Not Opened": click **Done**, open **System Settings ▸ Privacy & Security** and click **Open Anyway**.

The first time you open your Desktop, Documents or Downloads folder, an external drive, a network volume or a folder of a cloud
storage app, macOS asks whether Super Explorer may access it; allow it to browse that place.

## Build it

Needs Xcode 27 (Swift 6.2 or newer, macOS 27 SDK) and nothing else — there is no `.xcodeproj`; `Package.swift` is the project.

```sh
make app        # build + assemble dist/Super Explorer.app (debug, ad-hoc signed)
make run        # make app, then open it
make release    # optimised dist/release/Super Explorer.app, ad-hoc signed, marked as an installed app
make dmg        # make release + dist/Super Explorer-<version>.dmg (the app and an Applications link)
make notarized-dmg SIGN_ID="…" NOTARY_KEY_ID=… NOTARY_ISSUER=…   # the same, notarized (uploads to Apple)
make verify-dmg # attach the .dmg read-only, check its signature, Info.plist and layout, detach
```

- **Version:** the `VERSION` file (e.g. `0.1.0`) is stamped into the app as its version; the build number is the number of commits
  (`git rev-list --count HEAD`, so build from a full clone, not a shallow one). Bump `VERSION`, nothing else.
- **Signing:** ad hoc by default. `SIGN_ID="Developer ID Application: …"` signs with that identity, with the hardened runtime
  and `Resources/SuperExplorer.entitlements`. Only `make notarized-dmg` uploads anything (`scripts/notarize.sh`).
- **The installed app ignores every `SE_*` environment variable** (below), so no test hook can switch on in it.
- `dist/` is git-ignored.

## Tests

```sh
make test       # unit tests (Swift Testing, pure logic, ~0.02 s)
make e2e        # builds the app, then drives the real bundle with real clicks and keys (needs a logged-in GUI session)
swift test --filter R2_AboutTests    # one e2e suite, after a make app
```

The end-to-end suite launches `dist/Super Explorer.app` against fixture folders (never your real ones) and talks to a driver inside
the app over a private socket; it needs no Accessibility or Screen Recording permission. At most four test apps run at once on a
machine. On a locked or sleeping screen the tests that need a real picture or the Quick Look panel are skipped, and screenshots
fall back to a flat render without Liquid Glass — run those again on an unlocked Mac. Screenshots land in `docs/screenshots/`.

## Environment variables

For development and tests; an installed app (`make release` / `make dmg`) ignores all of them.

| Variable | Effect |
|---|---|
| `SE_START_PATH` | folder the first window opens (default: the home folder) |
| `SE_USER_DATA` | settings and session folder (default `~/Library/Application Support/Super Explorer`) |
| `SE_HOME` | what Favorites and `~` mean (tests point it at a fixture) |
| `SE_APPEARANCE` | `light` or `dark` pins the appearance; unset follows macOS |
| `SE_E2E=1` | test mode: starts the test driver, no Dock icon, no focus stealing. The next variables work **only** with it |
| `SE_E2E_SOCKET`, `SE_E2E_PARENT_PID` | where the driver listens; the test process the app exits with |
| `SE_TRASH_DIR`, `SE_PASTEBOARD` | "Move to Trash" and ⌘C / ⌘V use this folder / pasteboard instead of the real ones |
| `SE_VOLUMES_DIR`, `SE_SPOTLIGHT_ROOT` | fixture volumes for Locations; a folder walk instead of Spotlight for "This Mac" |
| `SE_WATCH_START_DELAY_MS`, `SE_THUMBNAIL_DELAY_MS`, `SE_GALLERY_DELAY_MS` | make timing gaps deterministic for a test |
| `SE_ICON_BENCH_SPEED`, `SE_GALLERY_BENCH_SPEED` | speed of the scripted benchmark scrolls |

`CLAUDE.md` has the full list and what each one does.

## Project layout

```
Package.swift  Makefile  VERSION
Resources/             Info.plist (template), icon.icns / icon.svg
scripts/               stamp-version, sign-app, make-dmg (+ dmg-layout.swift), verify-dmg
Sources/
  SuperExplorerCore/   pure Foundation logic: sorting, paths, sessions, search, file operations — unit-tested
  SuperExplorer/       the app: App/ (registry, menus, commands), Shell/ (window, toolbar, sidebar, status bar),
                       Features/<Name>/ (one folder per feature, discovered at launch), E2E/ (the test driver)
  E2EKit/              the test client: launches the app, drives it, takes screenshots
Tests/
  CoreTests/           unit tests (make test)
  E2ETests/            end-to-end tests against the real bundle (make e2e)
docs/
  plan/slices.md       every story ("slice"), what is done and what is next
  design/              the design canvas the layout and copy come from
  screenshots/         what the end-to-end tests saved (fixture content only)
CLAUDE.md              the conventions: architecture, extension points, test driver, release builds
```

Each feature is a folder in `Sources/SuperExplorer/Features/` that registers what it contributes (toolbar items, views, commands,
menu lines, sidebar sections) with the app's registry; the shell only renders what is registered. `CLAUDE.md` explains how.

## Licence

The code is open source under the [MIT licence](LICENSE): use it, change it and share it, for yourself or at work,
for free. The **Super Explorer** name, the app icon and the install-window artwork are not part of that licence, so a
fork you publish needs its own name and icon. [TRADEMARKS.md](TRADEMARKS.md) lists what is allowed.

If a paid Super Explorer Pro comes, it will be a separate product whose code is not in this repository. What is
published here stays MIT. Pull requests are accepted under the same MIT licence. The bundled terminal library,
SwiftTerm, keeps its own MIT licence (`Resources/ThirdPartyNotices.txt`).
