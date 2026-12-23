# Super Explorer for Windows — tasks

Tasks for building the Windows app, numbered `w_01` to `w_41`. Each task is a vertical slice: when it is done, a user can do
something new in the running app. The plan and the feature map behind them: https://claude.ai/artifact/Usxr2PPwid8ysYcpMiWtBm

**Rules for every task** (the Mac repo's rules, on Windows):

- Port the logic and the behaviour, never the Swift code line by line. The Mac story named in each task, its code and its
  tests are the specification.
- Pure rules go in `SuperExplorer.Core` with unit tests; anything that needs a window goes in the feature's own folder.
- Everything the user can do is a command (menu line, shortcut, test handle).
- Stock Windows controls and system colours; it must look like part of Windows, light and dark.
- Never block the UI thread with file work. Expected failures are sentences, not crashes.
- Tests use fixture folders only, never real ones; never kill a process by name.
- A task is done when its acceptance criteria work in the running app, unit and e2e tests pass, and an e2e saves a screenshot.

Sizes are estimates: **S** a few days, **M** one to two weeks, **L** several weeks. Tick the Done column and set the task's
Status line when a task is finished.

## Phase 1 · Skeleton

| Task | What the user gets | Size | Mac story | Done |
|---|---|---|---|---|
| [w_01](w_01_project-setup.md) | Project setup: the solution builds and an empty window opens | S | (none: Package.swift, Makefile) | ☐ |
| [w_02](w_02_walking-skeleton.md) | Open the app and browse your folders | M | S0.1 | ☑ |
| [w_03](w_03_test-driver.md) | Test driver and E2EKit: tests drive the real app | M | Test driver, E2EKit | ☑ |
| [w_04](w_04_navigation.md) | Back, forward, up and an address bar you can type in | M | N1 | ☑ |
| [w_05](w_05_details-list.md) | A details list you can sort, read and select fast | L | L1 | ☑ |
| [w_06](w_06_windows-paths-and-live-update.md) | Windows paths and names done right, and the list follows the disk | M | S0.1 (directory service), F1 (naming) | ☐ |

## Phase 2 · Core explorer

| Task | What the user gets | Size | Mac story | Done |
|---|---|---|---|---|
| [w_07](w_07_tabs-windows-session.md) | Tabs in the title bar, and windows that come back | M | N2, TB1 | ☑ |
| [w_08](w_08_icon-view.md) | Icon view with real thumbnails | M | V1 | ☑ |
| [w_09](w_09_file-operations.md) | Copy, cut, paste, duplicate, rename, new folder, Recycle Bin | L | F1 | ☐ |
| [w_10](w_10_transfers.md) | A big copy shows its progress and can be cancelled | M | TR1 | ☐ |
| [w_11](w_11_context-menu.md) | The right-click menu, Open with and Properties | L | C1, I1 | ☐ |
| [w_12](w_12_drag-and-drop.md) | Drag and drop like Explorer | M | D1 | ☑ |
| [w_13](w_13_sidebar.md) | Sidebar: Quick access, drives, eject and disk space | M | SB1 | ☑ |
| [w_14](w_14_status-bar.md) | A status bar that tells you everything | S | ST1 | ☑ |

## Phase 3 · Default and daily use

| Task | What the user gets | Size | Mac story | Done |
|---|---|---|---|---|
| [w_15](w_15_open-from-outside.md) | Folders handed over by Windows open as tabs | S | R1 (open from outside) | ☑ |
| [w_16](w_16_default-file-manager.md) | Make Super Explorer the default file manager | M | X7, X8 (replaced) | ☐ |
| [w_17](w_17_search.md) | Search this folder and below | M | S1 | ☑ |
| [w_18](w_18_search-contents.md) | Search inside files and filter the results | M | S2 | ☑ |
| [w_19](w_19_settings.md) | Settings | S | K2 | ☑ |
| [w_20](w_20_access-and-vanished.md) | Folders you can't open say why, and folders that vanish are followed | S | R1 | ☑ |
| [w_21](w_21_installer-and-release.md) | Installer, signing, updates and About | M | R2 | ◐ (package, verify, About, winget files; setup.exe and install not run) |

## Phase 4 · Power features

| Task | What the user gets | Size | Mac story | Done |
|---|---|---|---|---|
| [w_22](w_22_split-panes.md) | Split the window into up to four panes | M | SP1 | ☑ |
| [w_23](w_23_launcher-bar.md) | "Open here" launcher bar | M | LB1 | ☑ |
| [w_24](w_24_groups.md) | Groups of folders | M | G1 | ☑ |
| [w_25](w_25_drop-stack.md) | Drop Stack | M | DS1 | ☑ |
| [w_26](w_26_command-palette.md) | The command palette | S | K1 | ☑ |
| [w_27](w_27_folder-sizes.md) | Folder sizes | M | FS1 | ☑ |
| [w_28](w_28_undo-and-follow-moves.md) | Undo and redo every file operation, and follow moved folders | L | U1 | ☑ |
| [w_29](w_29_type-to-select.md) | Type a name to select it, in every view | S | X14 | ◐ (details and icons; columns and gallery when w_36 / w_37 land) |
| [w_30](w_30_compress-extract-rename-share.md) | Compress, extract, rename many, share | M | I2, P4 (extract) | ☑ |

## Phase 5 · Previews and extras

| Task | What the user gets | Size | Mac story | Done |
|---|---|---|---|---|
| [w_31](w_31_preview-pane.md) | The preview pane: file info, folders and images | M | P1 | ☑ |
| [w_32](w_32_preview-text.md) | Preview text, code and Markdown | M | P2 | ☑ |
| [w_33](w_33_preview-pdf.md) | Preview PDFs | M | P3 | ☑ |
| [w_34](w_34_preview-html-zip.md) | Preview HTML safely and look inside ZIP archives | L | P4 | ☑ |
| [w_35](w_35_preview-sheets.md) | Preview spreadsheets without Office | M | P5 | ☑ |
| [w_36](w_36_preview-media.md) | Preview video and audio | S | P6 | ☑ |
| [w_37](w_37_peek.md) | Peek at a file with Space | M | Q1 | ☑ |
| [w_38](w_38_column-view.md) | Column view | L | V2 | ☑ |
| [w_39](w_39_gallery-view.md) | Gallery view | M | V3 | ☑ |
| [w_40](w_40_tags.md) | Colour tags | L | T1 | ☑ (dots in the details, icon, column and gallery views — see below) |
| [w_41](w_41_terminal.md) | A terminal inside the window | L | TM1, TM2 | ☑ |

## Phase 6 · Super Drop

The shared plan, decisions and safety rules: [superdrop_brief.md](superdrop_brief.md).

| Task | What the user gets | Size | Mac story | Done |
|---|---|---|---|---|
| [w_44](w_44_superdrop-map.md) | See the other computers on a map | M | NB1 | ◐ (done; the real LAN and a click on the sidebar row untested) |
| [w_45](w_45_superdrop-send.md) | Send a file; the other person accepts or declines | M | NB2 | ◐ (done between Windows apps; a Mac never tried; no-answer and no-space only in the engine tests) |
| [w_46](w_46_superdrop-notifications.md) | Answer from a Windows notification | M | NB3 | ◐ (the real toast and "Show" not verified) |
| [w_47](w_47_superdrop-many-files.md) | Send many files and whole folders | M | NB4 | ◐ (speed and time left not asserted) |
| [w_48](w_48_superdrop-names.md) | Names and Mac data arrive safely | M | NB5, NB5b | ◐ (done in the engine and Core; a Mac never tried) |
| [w_49](w_49_superdrop-resume.md) | A broken connection continues | M | NB6 | ◐ (done in the engine; a Mac never tried; Try again / Remove buttons not tested) |
| [w_50](w_50_superdrop-trust.md) | Trust a computer, or block it | M | NB7 | ◐ (done; the green check not asserted) |
| [w_51](w_51_superdrop-roads.md) | The fastest road | M | NB8 | ☒ not built (one line, best road only) |
| [w_52](w_52_superdrop-visibility.md) | Who can see this PC, and where files go | M | NB9 | ◐ (Accept without asking not asserted) |
| [w_53](w_53_superdrop-arrange.md) | Arrange the map | M | NB10 | ☑ |
| [w_54](w_54_superdrop-send-anywhere.md) | Send from anywhere, and the history | M | NB11 | ◐ (sidebar computer rows not built; drop, Drop Stack, palette not asserted) |
| [w_55](w_55_superdrop-why.md) | Why can't I see the other computer? | M | NB12 | ◐ (Needs an update not asserted on screen) |
| [w_56](w_56_superdrop-tray-helper.md) | Receive while Super Explorer is closed | M | NB3b | ◐ (real tray icon and sign-in start not seen) |
| [w_57](w_57_superdrop-bluetooth.md) | Arrange by distance | M | NB13 | ◐ (stand-in radio only) |
| [w_58](w_58_superdrop-share-wifi.md) | Share my Wi-Fi | M | NB14 | ◐ (stand-ins only; no real Wi-Fi) |
| [w_59](w_59_superdrop-ready.md) | The map is ready before I open it | M | NB15 | ◐ (stand-ins only) |
| [w_60](w_60_superdrop-pass-on.md) | Computers that are out of reach | M | NB16 | ◐ (far computers drawn on windows/sd_near, not merged; asking through another computer not built) |

### Super Drop: where things stand (checked 2026-12-23)

Each task file ends with a "Status" section: every acceptance point as done (with the test), done but unverified (what a person must check) or not built. What only a person can check is collected in [superdrop_hand_checks.md](superdrop_hand_checks.md). ◐ means built, with something named in the file not asserted or not tried for real; nothing was ticked on a report alone.

- **Never run against a real Mac or a real second PC.** Every transfer, pairing and resume was proven between Windows engines (real TLS on loopback, or several real app copies on one PC). The rule book, the sample vectors and an OpenSSL 3.5 interop run are the only evidence about the Mac's side.
- **Not built:** several lines and roads (w_51); asking and answering through another computer (w_60's sealed exchange, switched off); computer rows in the sidebar to drop on (w_54); a "Check for updates" button for an out-of-date computer (w_55).
- **Not on `windows/superdrop` yet:** the far-computer drawing of w_60 is on `windows/sd_near` (`291b3cf`).
- **The speed bench** (Release, 2026-12-23, one run each, one PC with a Public Wi-Fi): 1 GiB in one file 16.9 s (61 MB/s); 10,000 files of 2 KiB 20.0 s (500 files/s); 10,000 files of 100 KiB 56.9 s. The plain-disk floor measured in the same session for the same file operations with no network: 2 KiB files 6.1 s plain, 9.9 s with the Zone.Identifier stream, 13.3 s with dates and attributes; 100 KiB files 18.6 s plain, 27.0 s with dates and attributes; 1 GiB one file 0.4 s unflushed, 3.8 s flushed. So the receiver costs about 1.5 to 3 times the plain disk and the 100 KiB case is 3.4 times the 1 GiB run (the aim was 3 times); the floor itself swings by a factor of two between runs. The 100 KiB figure came from a separate run a few minutes after the floor, not from the same minute.
