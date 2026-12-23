# Super Explorer for Windows

The Windows version of Super Explorer: C# and WinUI 3 (Windows App SDK). The finished macOS app in this repository
(`Sources/`, `CLAUDE.md`) is the specification — the logic and the behaviour are ported, never the Swift code. The tasks
are in [`windows_tasks/`](../windows_tasks/README.md).

## Decisions

| Question | Decision |
|---|---|
| Where the code lives | This repository, under `windows/` (not a second repo). |
| Language and UI | C# with WinUI 3 (Windows App SDK), .NET 9. |
| Lowest Windows version | Windows 10 version 1809 (build 17763); Windows 11 too. |
| Backdrop | Mica where the OS has it (Windows 11); the plain system background on Windows 10. |
| Packaging | Unpackaged, Windows App SDK self-contained: the build output runs as it is, no installer (that is w_21). |

**Tested on Windows 10 Pro 22H2 (build 19045) only. Windows 11 — and with it the Mica backdrop — is not verified yet.**

## Tools

| Tool | Version | Notes |
|---|---|---|
| .NET SDK | 9.0.321 (`global.json` pins 9.0.3xx) | `dotnet` on PATH, or in `C:\Program Files\dotnet` |
| Windows App SDK | 1.8.260921001 (NuGet) | restored by the build; nothing to install. The 2.x line was not evaluated (1.8 is known to support Windows 10 1809) |
| Windows SDK | 10.0.26100 installed; the projects target `net9.0-windows10.0.19041.0`, minimum 10.0.17763 | the .NET projection comes from NuGet |
| Visual Studio | not needed | the Build Tools 2022 are installed on the build machine, the build itself is `dotnet build` |

## Commands

Run from this folder, in PowerShell:

| What | Command |
|---|---|
| Build | `.\build.ps1 build` (`-Configuration Release` for an optimised build) |
| Unit tests | `.\build.ps1 test` — the `*.Tests` projects except e2e; no app is started |
| Run | `.\build.ps1 run` |
| E2E | `.\build.ps1 e2e` — builds, then drives the built app (it opens real windows, on fixture folders only) |
| One test | `.\build.ps1 e2e -Filter "FullyQualifiedName~W01"` |
| Clean | `.\build.ps1 clean` |

Plain `dotnet build SuperExplorer.sln` and `dotnet test` work too (build number 0).

The version is the repository's `VERSION` file (the one the Mac build stamps); the build number is the commit count on
HEAD. Both end up in every assembly (`0.9.1 (212)` as the informational version, `0.9.1.212` as the file version).
Bump `VERSION`, nothing else.

## Projects

```
windows/
  SuperExplorer.sln  build.ps1  Directory.Build.props (version stamp, package versions)  global.json  nuget.config
  SuperExplorer.Core/         pure rules: no UI, no Windows API. Everything in it is unit-tested
  SuperExplorer.Shell/        Windows API calls (Win32 and the shell, through CsWin32). No UI framework
  SuperExplorer.App/          the WinUI 3 app (SuperExplorer.exe)
  SuperExplorer.E2EKit/       the test side: launches the built app on fixture folders and drives it
  SuperExplorer.Core.Tests/   xUnit, pure logic
  SuperExplorer.E2E.Tests/    xUnit, drives the built app through E2EKit (depends on E2EKit only)
  docs/screenshots/           what the e2e tests save (fixture folders only)
```

## Adding a feature

The same shape as the Mac app. Add a `Feature` subclass in `SuperExplorer.App/Features/<Name>/`; it is found at launch
and contributes to the `AppRegistry` (`Extensibility/`): `Commands` (menu line, shortcut and test handle from one
definition), `SidebarSections`, `SidebarFooters`, `Views`, `PaneOverrides`, `StatusItems`, `ContextMenuItems` (the app's lines of the right-click menu), `ToolbarItems`
(controls at the right end of the toolbar). Pure rules go in `SuperExplorer.Core`
(`BrowserModel` → `PaneEntries` is what views follow).

Automation ids (the test API): `list`, `entry:<absolute path>`, `column:<id>`, `sidebar:<path>`, `status.item-count`,
`pane.message`, `list.empty`, `menu.<name>`, `command:<command id>`; in the details list `column-grip:<id>` (a column's width, settable)
and `header-menu:<line>`. With `SE_E2E=1` the list also has `list.test`, a hidden box whose text runs what a test cannot do without
the real mouse and keyboard (the selection rectangle, Home / End, opening a header's menu, a scroll benchmark). Navigation adds `toolbar.go.back|forward|enclosing`, `history:<index>`,
`pathbar`, `crumb:<path>`, `pathbar.field`, `pathbar.go`, `pathbar.error`, `suggestion:<path>`; file operations `rename.box` and
`dialog` (its buttons `PrimaryButton` / `CloseButton`), test state `features.fileops` (`busy`, `cut`, `journal`, `rename`).
The sidebar adds
`sidebar.section:<id>` (a header), `sidebar.menu:<open-in-new-tab|open-in-new-window|pin|remove|eject>`, `sidebar.eject:<path>` and `sidebar.disk-card.name|bar|caption`.
The status bar is `status.item-count`, `status.selection` (help text: the spoken size), `status.crumb:<folder>`,
`status.crumbs.name`, `status.crumbs.collapsed` (the "…") with `status.crumb-menu:<folder>`, and `status.volume`; test state
`features["status-bar.details"]` (wording, texts, hidden crumbs). Its rules are in `Core/StatusBar` (`StatusFit` chooses long or
short wording from measured widths, `CrumbFit` what goes behind the "…"); View ▸ Status bar (Ctrl+/) hides it.
The icon view adds `icon-grid`,
`icons.empty`, `toolbar.view.as-list|as-icons`, `status.icon-size`, and under `SE_E2E=1` the box `icons.test`
(`SE_THUMBNAIL_DELAY_MS`, only then, makes every thumbnail wait that long). Tabs are `tabs` (the strip) and
`tab:<index>`. Ids repeat from tab to tab, but only the chosen tab's are in the UI Automation tree.

Windows and tabs live in `Features/Tabs`: each tab has its own `WindowContext`, `BrowserModel` and shell (`Chrome/ShellView`), so
a feature that builds UI per `WindowContext` works per tab with no code of its own. A timer or a subscription to an app-wide
store that such UI makes must be let go of in `WindowContext.WhenClosed` (a closed tab is not reliably told by its elements).
Files dropped on a tab go into its folder (Core `TabDrop`). They are written to
`<user data>\settings\session.json` (Core `Session`) and brought back at the next launch; give a new field there a default.
The driver's `state` lists windows → tabs → panes, and a request's `"window"` picks a window (its chosen tab).

Environment variables: `SE_START_PATH`, `SE_HOME`, `SE_USER_DATA`, `SE_APPEARANCE`, and with `SE_E2E=1` also
`SE_VOLUMES_DIR` (its folders stand in for the drives), `SE_E2E_SOCKET` (the driver's pipe name) and `SE_TRASH_DIR`. Under
`SE_E2E=1` the window does not take the focus, files are not opened (the line `open <path>` goes to `<user data>/app.log`), the
drives can be faked, and the clipboard and Recycle Bin are private ones in the user data folder.

The sidebar under `SE_E2E=1` never reads the user's Quick access, network locations or cloud folders: `SE_QUICK_ACCESS` (a file,
one folder per line), `SE_NETWORK_SHORTCUTS_DIR` and `SE_CLOUD_DIRS` (folders separated by `;`) stand in, and without them
there is nothing. In a `SE_VOLUMES_DIR` drive, the files `.fixed` / `.network` set the kind, `.capacity` holds "free total" in
bytes and `.busy` makes the eject fail. Quick access is only ever read; the list is saved in `settings\favorites.json`.

**A release build ignores every `SE_*` variable** and has no test driver compiled in (MSBuild property `SETestSeams`, false for
Release; `build.ps1 e2e` sets it, so `e2e -Configuration Release` works).

## Testing the app

E2E tests (`SuperExplorer.E2E.Tests`) use E2EKit only: `Fixture.Make`, `SuperExplorerApp.WithAppAsync`, `WaitUntilAsync` (UI tree) /
`WaitUntilStateAsync` (app state), `Screenshot`. Never sleep for a fixed time: wait for what you expect.

| To | Use | How it works |
|---|---|---|
| read the app | `StateAsync`, `Elements` | the in-app driver (a named pipe for this user only) / UI Automation |
| choose a menu line, run a command | `MenuAsync`, `CommandAsync` | the driver; no input, no focus |
| activate or select without input | `InvokeAsync`, `SelectAsync` | UI Automation patterns |
| click, type, drag | `ClickAsync`, `DoubleClickAsync`, `KeyAsync`, `TypeAsync`, `DragAsync`, `HoldAsync` (press-and-hold); `ClickAsync(button: MouseButton.Back / Forward)` for the mouse's side buttons | real `SendInput`, which takes the focus for a moment |
| scroll, add to a selection, set a text box, press Home / End / arrows without input | `ScrollTo`, `AddToSelection`, `SetText`, `PostKey` | UI Automation patterns / a key message posted to the app's own window |

Fixtures are made under `C:\Users\Public` (`%PUBLIC%`), not the temp folder: the address bar shows the whole path, and the committed
screenshots must name no account.

Real input is held under the mutex `Local\SuperExplorerE2EInput`, only goes into the app's own window, and gives the previous
window and pointer back. Wrap steps that belong together in `WithInputAsync`. Prefer the rows above it when they prove the same
thing. At most 4 test apps run at once on the machine (`SE_E2E_SLOTS`, `SE_E2E_SLOT_WAIT`).

**Test state:** `app.TestStates.Add(new TestStateContribution("<id>", order, window => new { … }))` shows up as
`state.Feature("<id>")`. **Test-only commands:** `app.TestCommands.Add(new TestCommandContribution("<feature>.e2e-…", order,
async (window, request) => …))`, called with `app.SendAsync("<feature>.e2e-…", parameters)`. An ordinary `Command` needs
neither: `CommandAsync` runs it by id.

## Listings, links and names

`DirectoryStore` (Core) is the app's one listing per folder: every `PaneEntries` subscribes to it, the folder is watched while
someone does (`FolderWatcher`, Shell) and a folder seen before shows at once while it is listed again. Shortcuts, symbolic links
and junctions are `FileEntry.Link`; `ShellLinks` says where they lead. A name a user types goes through `FileNaming`; a path handed
to a Win32 call goes through `PathUtil.ForApi`.

A watched folder holds a handle: a folder above it cannot be renamed, nor its removable drive ejected, while it is shown. Whoever
adds such an operation wraps it in `using (Directories.ReleaseWatches(paths))`, which closes those watches and afterwards watches
and lists again.

## File operations, clipboard and journal (w_09)

`Shell/FileOps/FileOperations` does the work with Explorer's engine (`IFileOperation`, on an STA thread of its own) and answers a
`FileOpResult` (what was done, what failed, whether the user cancelled); it knows nothing of the UI. The pure rules are in
`Core/FileOps` (`FileOpNames`, `PastePlan`, `ClipboardPlan`, `FileOpFailure`, `DropFiles`, `FileJournal`).
`App/Features/FileOps/FileOpsService` (one per window, `FileOpsFeature.For(window)`) is what the commands call.

Safety rules, to be kept by whoever adds to this:

- A copy or a move never carries a "don't ask" flag: a name clash brings Windows' Replace / Skip / Keep both dialog.
- Delete goes as `EngineVerb.Recycle`: an item Windows says the Recycle Bin will not take is refused, never deleted instead.
  Only Shift+Delete (after the app's own question, safe answer first) deletes for good.
- A path the shell would read as another one (a name ending in a dot or a space) is refused; `PathUtil.Normalize` keeps such names.
- A folder never goes into itself (compared by resolved paths). Drive roots, the user's folder and Windows are never moved or removed.
- Under `SE_E2E=1` the Recycle Bin is a folder (`SE_TRASH_DIR`) and the clipboard a file; a test never touches the real ones.

For the tasks that follow:

- **Progress and cancel (w_10):** see "Transfers" below. New work that copies or moves runs through `TransferCenter`.
- **Context menu (w_11):** run the commands `edit.cut|copy|paste`, `file.new-folder|new-text-file|new-markdown-file|rename|duplicate|delete|delete-permanently`.
- **Drag and drop (w_12):** drop through `FileOpsService.TransferAsync(pane, paths, folder, move)`, which journals, selects and
  reports; `DropFiles` builds the `CF_HDROP` block.
- **Undo, follow moves:** every operation ends in `AppServices.Journal` (`FileJournal.Recorded`), once, with from and to per item;
  `TargetExisted` marks an item that replaced or merged into something.
- **Another view** (icons): implement `IRenameableView`, register it with `RenameViews`, and draw `CutMarks` faded.

## Transfers (w_10)

Every paste, move and duplicate runs through `App/Features/Transfers/TransferCenter`: `Begin(kind, sources, folder)` the moment
the user acts (it fixes the order), then `RunAsync(transfer, tracker => …)`, which starts when it is the transfer's turn
(`Core/Transfers/TransferLanes`: transfers that touch the same folders wait for each other, others run side by side). Record the
journal inside that callback. The `TransferTracker` goes to `FileOperations.PasteAsync` / `DuplicateAsync`: `Shell`'s
`ProgressDialog` then stands where Windows' progress window would (`IFileOperation.SetProgressDialog`), so the app gets bytes and
the current file and can cancel, while Windows' Replace / Skip and elevation questions still appear. Delete and Recycle keep
Windows' window.

A cancel removes the file being written; finished files stay. Cancelled inside a folder, the folder keeps what was finished (as in
Explorer) and a copy of it is in the journal. Closing the last window cancels everything, and the process stays until the engine
has cleaned up. Test state `features.transfers`; `SE_COPY_THROTTLE_MS` (only with `SE_E2E=1`) pauses a copy that long per
256 KiB. Ids: `toolbar.transfers`, `transfers.title|line|current|cancel:<row>`; command `transfers.show`.

## Drag and drop (w_12)

`Core/DragDrop/DropRules` decides a drop (pure, unit-tested on a fake disk): Ctrl copies, Shift moves, Alt (or Ctrl+Shift) makes a
shortcut; with no key a drop within a drive moves and one from another drive copies. A key the source does not allow is no drop. A
folder never goes into itself or its own subfolder, and what is already in the folder is left alone (Ctrl in the folder an item is
in makes a copy beside it). **Identity is the volume serial + the file id** (`Shell/DragDrop/FileProbe`, through `IFileProbe`), never a
path string; a drive without ids falls back to the resolved path. `SpringLoader` is the pure "rested long enough" clock.

`App/Features/DragDrop`: `DropService` (one per window: decide, perform, log, spring timer, the lit folder), `DropTargets.Attach`
(makes any element take files; the caller says where a drag at a point would drop), `ViewDrops.Attach` (the details list and the icon
grid: one call from the view), `FileDragSource` (drag out: the icon and name are the file, 6 px starts it, a row of the selection takes
the whole selection, `DragImage` draws icon + name + "+N"). A drop is `FileOpsService.TransferAsync` (so progress, Cancel, journal and
selection are w_09 / w_10's) or, for Alt, `FileOpsService.LinkAsync` (`Shell/DragDrop/Shortcuts`, "name - Shortcut.lnk", journaled as
a new file). The sidebar's rows take files in the middle half of the row (the edges are the section's own: pin / reorder), address-bar
crumbs and the tab strip (Core `TabDrop`, w_07) take them too. A drag resting 700 ms on a folder row, sidebar row or crumb opens it.

- The source is told **Copy** for a drag from another program, also when the app moves: a source told "move" may delete what it
  believes were copied. Our own drag is told the truth (Move) for the right cursor. `DragEventArgs.OriginalSource` is the list, not the
  row: find rows by where the pointer is (`DropTargets.Under`).
- Under `SE_E2E=1`: `dragdrop.e2e-drop` (`paths`, `target` = `background` | `entry:<path>` | `sidebar:<path>` | `crumb:<path>`, `keys`,
  `offered`, `phase` = `drop` | `hover` | `leave`) hands the target what the system hands it; it does not wait for the transfer.
  `SE_SPRING_DELAY_MS` sets the spring delay. State `features.dragdrop`: `log`, `springs`, `hovering`, `lastDrag` (count, image size).
  `DropFilesAsync(paths, id, down:)` is a real OLE drag from another program; `DragAndDropAsync` a real own drag (modal: last act of a test).
- Undo (w_28) reads what a drop journals. Not wired yet: the status bar's crumbs as drop targets.

## The right-click menu (w_11)

- **A helper process shows it.** The app's executable started with `--menu-host` (`Shell/ContextMenu/MenuHost`, `App/Program.cs`)
  hosts Windows' `IContextMenu`, the Open with list and the Properties windows, so other programs' shell extensions are never
  loaded into the app. One that does not answer within 5 s, or that crashes while the menu is built, costs only the helper: the
  app ends the process it started, starts another and shows its own lines alone.
- **What is not guarded:** an extension that hangs while the open menu is on screen (a submenu filling itself) freezes that menu
  until the next right-click, which ends the helper; an extension can do anything the user can, in the helper as in Explorer.
- **The app's lines** are `ContextMenuContribution`s: a block (`Core.ContextMenuGroup`), an order in it, a command. Order and
  separators are `ContextMenuLayout`. In the block `Extras`: New group takes order 10, Add to Drop Stack 20, Set apps 30;
  Add to Sidebar is 40, Copy as path 50.
- **Windows' lines** are told by their verb (`ContextMenuRules.Classify`): the app removes the ones it has itself (Open, Open
  with, Copy as path), does Cut, Copy, Paste, Delete, Rename and Properties itself, and lets Windows run the rest.
- A name ending in a dot or a space, and a selection of more than 5,000 items, get the app's lines only.
- **Tests** build the menu without showing it (`contextmenu.build`, `contextmenu.choose`, `contextmenu.sidebar`; state
  `features.contextmenu`). A test never chooses another program's line.

## Open from outside (w_15)

One app per user data folder (`Features/OpenFromOutside/SingleInstance`: a mutex and a pipe for this user only). `SuperExplorer.exe
<folder>` (or `/select,<file>`) from a second launch is sent to the running app and the second process exits. Every hand-over, the
launch's own too, goes `HandOver` → `OutsideRequests.Receive` (read off the UI thread: `Core/OpenPaths.Classify`) →
`OpenQueue`, which holds it until `WindowManager.StartAsync` has brought the saved windows back, then `WindowManager.OpenTargets`
opens tabs after the current one (a window when none is open). A feature that wants to open a folder from outside calls
`OutsideRequests.Shared.Receive(new HandOver([path], cwd))`. Test seams: command `open-from-outside.e2e-deliver` (`args`, `cwd`),
state `features["open-from-outside"]` (`ready`, `held`, `batches`), E2EKit `LaunchAsync(args: …)` and `SecondLaunchAsync(args)`.

## Search (w_17)

Ctrl+F focuses the search box at the right of the toolbar (`search.field`; the button beside it, `search.scope`, picks the scope and
the heavy-folder switch). Typing searches the active pane's folder and below as you type (150 ms debounce; every keystroke cancels the
walk before it). Esc, an emptied box, Back, Up or any navigation end the search and bring the folder back with its selection.

- **The state is the pane's**: `PaneState.Search` (`SearchSpec`: text, scope, skip-heavy); non-null means searching. `BrowserModel`
  rules for Back / navigate / session live in Core (`PaneSearch.cs`, `SearchTests`).
- **The hits are the pane's entries**: `PaneEntries.SetOverrideAsync` (like the Mac's `setOverride`), so the details list, the status
  bar, Open, Copy, Rename, Delete, drag and the context menu work on results with no code of their own. The list adds a Folder column
  (`ListColumnId.Folder`, only while searching) and draws the matched part of each name in bold (`NameFolding.MatchRanges`).
- **The walk** (`SearchEngine`, Core): level by level with 6 workers, batches of 64 hits / 50 ms, capped at 5,000 (status line says
  so), junctions and symlinks (reparse points) are never entered, hidden and system items only when hidden files are shown,
  `HeavyFolders` skipped while the switch is on. `SearchStore` (App) publishes at most every 250 ms and searches again after our own
  file operations (`FileJournal.Recorded`).
- **This PC** asks the Windows Search index (`Shell/WindowsSearchIndex`, ADODB `Search.CollatorDSO`). Under `SE_E2E=1`,
  `SE_SEARCH_ROOT=<folder>` makes this PC a walk of that folder instead (a test never asks the real index).
- **Test state** `features.search` (`pane`: active, text, scope, running, count, truncated, status, started, cancelled; `list`: rows
  with `bold` runs and `where`; `boxText`, `boxFocused`). Commands `search.focus`, `search.cancel`, `search.scope.subfolders|folder|pc`,
  `search.skip-heavy`. Ids `search.field`, `search.scope`, `status.search`, `column:folder`.
- **Limits**: changes made by other programs are not followed (only our own operations re-run the search); the real index query and
  Ctrl+F / Esc with a real keyboard are hand-checked (the latter has an input test).

## Search inside files and filters (w_18)

While a pane searches, a strip under the address bar (`SearchFilterBar`, a `TopBars` contribution, `search.bar`) offers **Search by: Name |
Name and contents** (`search.match.name|contents`), **Add filter** (`search.filter.add`) and one row per filter: Kind (Folder, Image, PDF,
Document, Code, Archive, Audio, Video), Date modified (Today, Last 7 / 30 days, This year, Custom with two date pickers) and Size (is
larger / smaller than N KB / MB / GB). Every control only asks `SearchStore`, which restarts the walk at once; the same changes are
commands in Edit (Search by ▸ Name / Name and contents, Ctrl+Shift+F for the latter; Add search filter; Clear search filters). The match
and the filters live in `SearchSpec` (`Match`, `Filters`, compared by value) and in the store's `DefaultMatch` / `DefaultFilters`, so they
**survive ending a search** (the next one starts with them; memory only, like the scope). The rows scroll sideways in a narrow window and
never widen it.

- **Pure rules in Core** (`Search/SearchContents.cs`, `SearchFilter.cs`, `SearchFilterLabels.cs`; tests `SearchContentsTests`,
  `SearchFilterTests`): `TextSniffer` (extension list never opened; a NUL or known header or > 5 % control bytes in the first 8 KB = binary;
  UTF-8 with / without BOM, UTF-16 LE / BE **with a BOM only**, else **Windows-1252** for bytes that are not valid UTF-8; UTF-32 not
  read), `ContentScanner` (case, accent and Unicode-form folding through `NameFolding`; count, first line, snippet of about 28 characters
  before and 90 after, whitespace collapsed, "…" where cut; a line of megabytes is looked at in 16 KB pieces), `ContentReader` (a file over
  8 MB is not read and counted; one search reads at most 500 MB and says so; filters judge a file before it is opened).
- **Files are opened read-only with `FileShare.ReadWrite | Delete`** (a file another program has open is still read, and never locked),
  and a **reparse point (link, junction) or a cloud placeholder is never followed or read** (reading it would download it).
- **Filters** (`SearchFilterSet`): AND, at most one per attribute (`SearchFilters.Normalized`), a folder passes Kind Folder and a date but
  never a size, "Last N days" roll from now, dates are local days, a custom range is whole days both ends in (either order). **Sizes use
  1,024 bytes per KB, like the Size column on Windows** (the Mac's are decimal). Kind is by extension (a table; an unknown extension is no
  kind, there is no UTI fallback on Windows).
- **The walk** (`SearchEngine`): the filters run before a file is read; in contents mode a file is a hit by name **or** by text, and a name
  hit also gets its snippet when the text holds the query. Hits carry their note in `SearchEvent.Notes`; `SearchSummary` carries the
  too-large count and whether the budget ran out. The list shows a **Found text** column (`ListColumnId.Match`, only while a contents
  search runs, after Folder, not sortable) with the match in bold and the tooltip "3 matches, the first on line 12"; the pane's notes
  are `SearchNotes` (Core). The status line adds the filters ("12 results in Downloads and below · Images · last 7 days"); the strip shows
  the note "1 file over 8 MB was not searched inside." (`search.note`).
- **This PC** with contents adds `OR CONTAINS('"text"')` to the Windows Search query (`WindowsSearchIndex.Sql`), applies the filters to the
  answers and reads each readable hit for its snippet; under `SE_E2E=1` the `SE_SEARCH_ROOT` walk does it all.
- **Test state** `features.search`: `pane` gains `match`, `filters` (`kind:image`, `modified:last7Days`, `modified:custom:2026-01-01:2026-02-01`,
  `size:largerThan:1:megabytes`), `filterSummary`, `note`, `tooLarge`, `limited`, `withText`, `defaults`; `bar` (`shown`, `match`, `addEnabled`,
  `rows`, `note`); list rows gain `found`, `foundBold`, `foundTip`. Ids `search.match.name|contents`, `search.filter.add`,
  `search.filter.attribute|value|operator|amount|unit|from|to|remove:<row>`, `search.note`, `column:match`. A test-only command
  `search.test.filters` (`filters: [...]`) sets filters in words, because a test cannot pick from a pop-up list.
- **Measured** (debug build, 20,000 small files in 100 folders, `W18_SearchContentsTests`): all 2,000 hits of a text found in 1.6 s; the
  longest UI stall 526 ms during the search and 180 ms while filtering / narrowing (budget 700 ms).
- **Hand checks**: the real index with contents (`CONTAINS`), a very narrow window with three filter rows, the strip with Narrator.

## Default file manager and Settings (w_16)

Settings (File > Settings…, Ctrl+,) is a window with pages (`SettingsPageContribution`) and sections of controls on them
(`SettingsSectionContribution`); `SettingsContext.Shown` fires when it opens or is activated. The General page holds "Open folders
in Super Explorer": it writes **only current-user registry keys, only under `Software\Classes\Directory`, `...\Drive` and the Win+E
class** (`Core/FolderHandler`; `RegistryGuard` refuses every other key). Rules for whoever touches it: the state is read from the
registry every time, never remembered; another program's value is never overwritten or removed; every test and every `SE_E2E=1` run
uses the file `<user data>\e2e-registry.json` (`FileRegistryStore`), never the real registry, and Explorer is never started (the line
goes to `e2e-explorer.log`). `SuperExplorer.exe --remove-folder-handler` removes what is ours (for the uninstaller, w_21). A launch
carrying `--folder-handler` is decided before the single-instance step (`FolderHandlerEntry`): Alt, or a place that is no folder of a
disk, goes to `explorer.exe`. **The real effect on Windows (double-click, Win+E) is unverified: see the hand check in
`windows_tasks/w_16_default-file-manager.md`.** Env: `SE_ALT_DOWN=1` (e2e only).

## Folders you can't open, and folders that vanish (w_20)

- **The sentence** is Core `FolderError.Describe` (Win32 error code → words: access denied, not found, a file instead of a folder, a
  drive not ready / an empty card reader (`NoMediaInDrive`) / a device not connected, a network location that can't be reached,
  in use by another program, anything else + the system's words small). `Access/AccessFeature` is the pane override that shows it,
  with **Try again** (`access.retry`, the command `view.refresh`) and, only for a denied folder and only when the app is not already
  elevated, **Retry as administrator** (`access.retry-admin`, command `access.retry-as-administrator`). It never runs by itself:
  it starts a second, elevated copy of the exe with `--elevated-view "<folder>"` (`ElevatedLaunch`, `ElevatedRelaunch`): its own
  user data in `<user data>\elevated`, its own instance, so it never writes over the real session. Under `SE_E2E=1` nothing is
  started; the log line `elevate <folder>` and `features.access.adminAsked` say it was asked.
- **A folder that vanishes** (`Features/Vanished/VanishedHost`, one per window, made by the new `Overlays` contribution point: a
  floating element over the file area, that takes no clicks). A pane whose listing says "not found" (a light check twice a second
  asks the pane to list again when its folder is no longer a folder: a watched folder that is renamed or deleted does not always
  fail its own listing) waits the **settle** (600 ms; `SE_VANISHED_SETTLE_MS` under `SE_E2E=1`), then Core
  `VanishedFolder.Resolve` decides, off the UI thread: the nearest existing parent; a **rename found by file identity** (volume
  serial + file id, `FileProbe`; a drive without lasting ids cannot tell a rename from a delete); a lost drive (nothing above it
  exists, or only where `SE_VOLUMES_DIR` mounts drives) goes home. A folder that is back by the end of the settle stays and is
  listed afresh (`ReviveGate`: at most once per 10 s per folder). Panes move through `BrowserModel.FollowMovesAsync` (path, history,
  selection follow: Back still leads into it) / `FollowGoneAsync` (the dead places leave the history) / `ReplaceAsync` (home); these
  are small and w_28 can grow them. **While a move transfer runs nothing steps away** (`TransferCenter`): the settle starts over.
  A notice says “X” was moved or deleted / Followed “X” to “Y” (5 s, `vanished.notice`, announced to a screen reader).
- **Test state** `features.vanished` (`steps`, `settling`, `identified`, `identityReads`, `heldForMoves`, `revived`, `notices`,
  `noticeOnScreen`), `features.access` (`screens`, `adminAsked`). Denied is tested with a real ACL on a fixture folder, put back in a `finally`.
- **Not verified** (hand): the real UAC prompt and the elevated copy, an empty card reader and a disconnected network drive (the
  sentences are unit-tested by code), a move to another drive with a pane inside the folder (the hold is in the code, not in an e2e).

## Settings choices (w_19)

Settings (Ctrl+,) holds the app's choices as `Core/Preferences.cs` `AppPreferences` (`<user data>\settings\preferences.json`; a field that
cannot be read is its default, and every default is what the app did before the setting existed). `App/Services/PreferencesStore`
(`AppServices.Preferences`) is the one copy: `Update(change)` writes and raises `Changed`; the code that owns the thing a setting
changes listens. Controls are in `Features/Preferences` (sections of the General and Sidebar pages, added through the w_16 contribution points).

| Setting | Where it works |
|---|---|
| New windows and tabs open: current / home / a chosen folder | `WindowManager.NewTabAsync` / `NewWindowAsync` (Ctrl+T, the + button, Ctrl+N) through `Core/NewWindowRules`; a chosen folder that is gone opens the current folder and says so (a dialog; `features.preferences.lastNotice`). "Open in new tab/window" and drops name their folder and ignore it |
| New tabs start in: same view / Details / Icons | `WindowManager.StateFor` and `Fresh` (open tabs keep theirs; a folder's remembered view still wins) |
| Show hidden files | every open pane at once (`WindowManager.OnPreferences`), new windows start with it; Ctrl+H still changes one pane |
| Show file extensions | `Core/NameDisplay`: the rows and tiles write the name without it (a folder, `.gitignore`, search results always whole); rename, the automation name and the tooltip keep the whole name |
| Sidebar sections | `SidebarSectionContribution.IsOff` (`PreferencesStore.SectionOff(id)`); Favorites is always there |
| Start at sign-in | `IStartupRegistration`: the real `HKCU\...\Run` value "Super Explorer" (`Shell/RunKeyStartup`) in a normal run, the file `<user data>\e2e-startup.json` under `SE_E2E=1` and in every test. The box reads the entry every time Settings opens |

The choices out of several are radio buttons (`settings.new-windows:current|home|folder`, `settings.default-view:same|list|icon`), the
rest check boxes (`settings.show-hidden`, `settings.show-extensions`, `settings.start-at-sign-in`, `settings.sidebar:<section id>`);
`settings.new-windows.choose` asks for a folder (under `SE_E2E=1` the answer is `<user data>\e2e-settings-pick.json`, `{"path": …}`, none = cancel).
Test state `features.preferences`.

## The "Open here" launcher bar (w_23)

A strip above every pane's files with the apps that open the folder, Alt+1…Alt+9, and a sheet to set the apps per folder.
Rules are Core (`SuperExplorer.Core/Launcher/`, pure, tested in `LauncherTests`); the UI is `Features/Launcher`.

- **Shared seam: `PaneTops`** (`Extensibility/PaneTops.cs`): `PaneTopContribution(Id, Order, Create(PaneContext))`; `PaneHost` stacks the strips (by `Order`) above the view. The launcher is order 10; `Create` may return null.
- **Sets** live in `settings\launcher.json` (`LauncherSettings`: folder path -> items + `inherit`). The nearest saved set wins: a folder's own set always, an ancestor's only when its `inherit` is on. The default set (Windows Terminal, else PowerShell; VS Code, Visual Studio, GitHub Desktop, Fork, Git Bash when installed) is derived by `LauncherApps` (App Paths, known install folders, `vswhere`) and never saved.
- **Show when**: globs (`*.sln, *.csproj`) match the TARGET folder's names, read off the UI thread; only the matched patterns reach the UI. The target is the one selected folder, else the pane's folder. The bar is collapsed while the pane searches.
- **Launching never builds shell text from the folder** (`LauncherCommand`): the folder is the process's working directory (terminals get nothing else; wt treats `;` as a separator). A custom command runs as `powershell -NoLogo -NoExit -Command <the user's text>`; the text is the user's, the folder never in it. Tested with real PowerShell in hostile folder names.
- **Fit** (`LauncherBarFit`): origin text is cut then dropped, then buttons lose their names, then overflow into the `»` menu, the title last.
- **Menu**: File lines "Open Here in <App>" (`launcher.open1`…`9`, hidden while there is no Nth app: `Command.MenuTitle` / `MenuHidden`), `launcher.setup`, `launcher.add-app`.
- **Test seams (`SE_E2E=1` only)**: nothing is ever started, a launch is recorded in `features.launcher.launches`; `SE_LAUNCHER_DEFAULTS` (comma ids, `installed` = real detection; E2EKit sets `terminal`, whose stand-in program is cmd.exe); the Add app picker reads `<user data>\e2e-launcher-pick.json` (`{"path": …}`, used up).
- **Ids**: `launcher.bar`, `launcher.chip:<id>`, `launcher.add`, `launcher.overflow`, `launcher.origin`; sheet: `launcher.source.same|custom`, `launcher.add-app`, `launcher.add-command`, `launcher.row:<id>`, `launcher.when:<id>`, `launcher.pattern:<id>`, `launcher.up|down|remove:<id>`, `launcher.inherit`, `launcher.reset`. State: `features.launcher`.
- **Hand checks**: a real launch of each app, the real file picker, Visual Studio / Git client detection on another PC.

## The preview pane (w_31) — the renderer contract

Alt+P (View ▸ Preview pane) docks a pane at the right edge of the window (`Features/Preview`, a `PreviewDock` column of `ShellView`).
It follows the **active pane's** selection: one item → the best renderer for the file, else the pane's own card (shell thumbnail or big
icon); several → a count, stacked icons and the files' total size (folders not included, said so); nothing → the folder the pane is in.
Rules are Core (`Preview/PreviewPaneRules.cs`, `ImageZoom.cs`, unit-tested); the pane starts **hidden** (unlike the Mac).

- **One width.** 300 px (260 in a window under 1100 px or with four panes), dragged between 240 and 640 by the pane's left edge
  (`preview.splitter`, also Left/Right keys, double-click = default), never wider than leaves the panes 320 px. What is selected never
  changes it. Dragging past the minimum closes the pane (not saved). Settings file `preview.json` = `{visible, width}` (`PreviewStore`).
- **Room.** Measured against `WindowContext.ContentArea` (everything right of the sidebar): the pane steps aside when the panes would
  have less than 320 px (the split minimum in a split tab) and comes back 24 px later; the user's wish (`userWants`) is kept. A view with
  `ViewContribution.HidesPreviewPane`, or a pane whose view a `PaneOverrides` entry replaces (search results), takes it away too.
  **A pane nobody sees holds no renderer.**
- **A renderer** = `PreviewRendererContribution(Id, Order, Match, Make)` on `app.PreviewRenderers`. `Match(FileEntry)` is a score
  (image 20; 0 = not mine; highest wins, the earlier order on a tie; nobody → the card) decided from the entry alone — never touch the
  disk there. `Make(PreviewRendererContext)` returns an `IPreviewRenderer` (`Element`, `Update(entry)`, `TestState`, `Dispose`).
  Optional interfaces: `IPreviewZoomable` (View ▸ Zoom commands, Ctrl+= Ctrl+- Ctrl+9 Ctrl+0) and `IPreviewRotatable`.
- **Lifetime** (`PreviewRendererLifetime`): the controller is kept while the same file stays selected and unchanged; when its size or
  modified time changes the pane calls `Update(entry)` (refresh in place, keep zoom/scroll, return true; false = replaced by a fresh
  `Make`); the moment the selection moves on the renderer is **disposed**. Start work in the constructor, cancel it in `Dispose`;
  never read the disk on the UI thread, bound the work with a `LifoQueue` (newest first, a cancelled waiter leaves the queue unread) —
  `Features/PreviewImage/ImageDecoding.cs` is the pattern. The pane gives the element exactly the room it has (`ContentHost` clips):
  wrap or scroll inside; a renderer can never widen the pane. Errors are plain words in the middle of the element, never a throw.
- **Info rows** `app.PreviewInfoRows` (`Label`, `Priority`, `Value(entry)` → `PreviewRowValue.Text` / `FolderLink`, null = none): rows with
  the same label collapse to the highest priority that has a value; shown in `Order`. Baseline: Created 10, Modified 20, Size "--" for
  a folder 25, Where 30 (a link: that folder, item selected). w_27 replaces the folder Size row; images add Dimensions (15).
  Call `PreviewHub.InvalidateRows()` when a value changes without the file changing.
- **Sections** `app.PreviewSections` (`When?`, `Create(window, entry)` → `UIElement`) sit under the rows, above the buttons.
- **Actions** `app.PreviewActions` (`Placement` Button / More / Header, `Title`, `When?`, `Run(PreviewActionContext)`): the bar reads
  Open · Open with · More… (Add to Drop Stack, Copy as path, Show in File Explorer, Properties); Header = small icon buttons beside the
  title (never over the content). Run commands or services — not `Process.Start` directly (the baseline ones record under e2e).
- **Images** (`Features/PreviewImage`): the Windows Imaging Component (`Shell/ImageFile.cs`, scaled decode, EXIF orientation applied
  in Core) at the size drawn: 1280 px first, then ≤ 4096 px after the picture rested 150 ms; > 64 MP is drawn by the shell thumbnail;
  never enlarged past 100 % by Fit; Ctrl+wheel and the toolbar zoom in 25 % steps (25–800); double-click toggles Fit / 100 %; Rotate turns the
  VIEW only. 2 decodes at once, newest first: holding ↓ through 1,000 photos decodes the one you stop on. Not done: crisp pixels from
  200 %, animated GIF (first frame), SVG (shell thumbnail only), cloud-only files (a message, never downloaded).
- **Test state**: `features.preview` (`shown`, `userWants`, `width`, `savedWidth`, `target` none/single/multiple/folder, `title`, `subtitle`,
  `rows`, `renderer`, `rendererState`, `actions`, `hasRoom`, `areaWidth`), `features.preview.recorded` (`revealed`, `openWith`),
  `features.preview-image` (`requests decoded cancelled failed inFlight peakInFlight liveRenderers`). Ids: `preview.pane`, `preview.title`,
  `preview.subtitle`, `preview.row:<label>`, `preview.action:<id>`, `preview.more`, `preview.splitter`, `preview.image.*`. Test command
  `preview.e2e-action` (id) runs an action; env `SE_PREVIEW_DELAY_MS` (only with `SE_E2E=1`) makes every decode wait, cancellably.

## Text, code and Markdown in the preview (w_32: `Features/PreviewText`, Core `Preview/Text/`)

One renderer, `preview.text` (order 30), for every file `TextKinds` calls text. **Scores** (`TextKinds.ScoreOf`): code 15, Markdown 15, plain text 5, HTML 8 (a web renderer
may beat it later); `.csv/.tsv/.svg/.rtf` are never claimed; a file with no extension is "guessed" text and the sniff decides. The Mac tables are ported, plus Windows files
(`.bat .cmd .ps1` shell, `.reg .inf` ini, `.xaml .csproj .props .resx …` xml).

- **Core is pure and unit-tested** (`PreviewTextTests.cs`, 51 tests): `TextKinds` (classify, 28 `SyntaxLanguage`s, fence names), `TextDecoding` (BOM, strict UTF-8, Windows-1252 /
  Latin-1 fallback, UTF-16 with BOM, binary sniff, line split, the caps), `TextFileReader` (regular files only, `FileShare.ReadWrite | Delete`, cloud-only files are not downloaded),
  `SyntaxHighlighter` + `SyntaxScanners` + `SyntaxLanguages` (one forward pass over UTF-16, no regex, **linear time**: a scanner that looks ahead for a closer remembers a failed search;
  `PathologicalInputIsLinear` scans 25 hostile patterns in every language at 100,000 and 25,000 characters), `MarkdownParser` (Markdig → `MarkdownBlock` model, nesting capped at 24,
  deeper is flattened iteratively), `MarkdownTableBudget` (24 columns, 2,000 cells a table, 10,000 a document; the rest is shown as rows of text), `MarkdownLinks.Offered`.
- **Caps** (`TextDecoding`): read 1,000,000 bytes (the half last line is dropped), show 20,000 lines, cut a line at 4,000 characters with "…", colour the first 200,000 characters,
  render Markdown from the first 300,000. The note under the text says which applied ("Showing the first 1 MB" beats "Showing the first 20,000 lines"); the "Lines" row is "18,421+" only
  when the read was cut. Binary = "Binary file", empty = "This file is empty.", unreadable = "This file can’t be read." (all inside the renderer, id `preview.message`).
- **The view.** Code and plain text are a virtualized `ItemsRepeater` with a row per line (gutter number + a `TextBlock` of coloured `Run`s, so a wrapped line is numbered once and
  20,000 lines cost only the screenful that is mounted — `rendererState.mounted`). Plain text and rendered Markdown have no gutter. Colours are in `TextPalette` (a light and a dark
  table). Rendered Markdown is an `ItemsRepeater` of blocks built by `MarkdownView` from ordinary text elements: headings, paragraphs, lists with ☐ / ☑ tasks, tables as a grid (within the
  budget), quotes, rules, code blocks coloured as their fence language, raw HTML as monospace text, an image as "[Image: alt]" (**never loaded**), strikethrough by combining marks.
- **Links are shown, never followed without asking.** Only `http`, `https` and `mailto` (with a host, no control characters, at most 2,000 characters) are links; anything else
  (`javascript:`, `file:`, `\\server\share`, a relative path) is plain text. A click opens a `ContentDialog` ("Open in browser / Copy link / Cancel"). Under e2e nothing is launched or
  copied; the answer is in `rendererState.lastLink`.
- **Rendered / Source** is a `SelectorBar` under the text for Markdown only, plus **View ▸ Show Markdown source** (`preview.text.toggle-markdown`); the choice is remembered for every
  Markdown file in `settings\previewtext.json` (`{"markdownMode": "rendered|source"}`, `TextStore`).
- **Find** (`preview.text.find`, Edit ▸ Find in preview, no key — Ctrl+F is Search's — and the magnifier button under the text): a bar with the box, "3 of 12", previous / next (Enter,
  Shift+Enter), close (Esc). Case-insensitive over the shown lines, off the UI thread, first 5,000 matches, matches highlighted with `TextHighlighter`. In rendered Markdown, Find
  switches to Source (the text is there).
- **Copy text** is a line of More… (`preview.text.copy`; under e2e the clipboard is untouched, `features.preview-text.copies` counts). Info rows "Lines" and "Encoding" (only when not UTF-8)
  arrive once the file is read (`PreviewHub.InvalidateRows`).
- **Reading** is `TextLoading`: two at a time through a `LifoQueue`, newest first; a renderer that was let go cancels its request. `SE_PREVIEW_DELAY_MS` (e2e only) delays each read.
- **Test state** `features.preview.rendererState` = `state` (loading / ready / binary / empty / unreadable), `kind`, `language`, `mode` (code / plain / rendered / source), `encoding`,
  `lines`, `shownLines`, `byteLimited`, `lineLimited`, `linesCut`, `note`, `message`, `string` (first 6,000 characters), `gutter`, `tokens` (runs per kind), `markdown` {headings, tables,
  tablesCut, tablesAsText, codeBlocks, tasksOpen, tasksDone, quotes, lists, rules, links, inertLinks, images, htmlBlocks}, `find` {open, query, count, current, label, highlighted},
  `lastLink`, `asked`, `linkQuestionOpen`, `scrollOffset`, `mounted`; `features.preview-text` = loader counters. e2e-only test commands: `preview.text.click-link`, `preview.text.answer-link`
  (`answer` = open | copy | cancel), `preview.text.e2e-find` (`query`, `step`).
- **Known limits.** Text can be selected within one line (or one Markdown block), not across lines: **Copy text** copies the whole file. Find does not search inside rendered Markdown (it
  goes to Source). The rendered Markdown's table counts are of the whole document, built once off screen for the state. The real Ctrl+F in the pane and the look in both themes were not checked by hand.

## PDFs in the preview pane (w_33)

**The choice: `Windows.Data.Pdf` draws the pages, and this app's own reader (Core, `Preview/Pdf`) reads the rest.** The Edge / WebView2 viewer was rejected: its PDF
engine runs its own script engine and form actions, "nothing in a PDF runs" could only be argued from settings and not proven, it has no match-count API and it
cannot be driven or inspected from a test. `Windows.Data.Pdf` renders bitmaps and nothing else (no script, no action, no network), so "nothing runs" is true by
construction; what is left to police is only what this app does itself with a link, and that is one small pure function.
- **Core (pure, unit-tested, `PdfPreviewTests`):** `PdfPreview.WebLink` (the P3 rule: `http` / `https`, a real host, no `user:password@`, no `@` anywhere in the
  authority, no backslash, space or control character, at most 8,192 bytes), `PdfLinkPolicy.Decide` (only a URI action that passes opens; Launch, JavaScript, GoToR,
  Named, GoTo, `file:`, `mailto:`, app schemes are refused), `PdfFindState` (cap 2,000, "1 of 2000+"), page / zoom rules, `PdfGeometry` (a link rectangle to the drawn
  page, with /Rotate and the page box), and the reader: `PdfReader` (xref tables and streams, object streams, Flate / ASCIIHex / ASCII85, the standard security handler
  R2-R4 with RC4 and AES-128 for a password, 64 MB stream cap, loops and bombs bounded), `PdfText` (text for Find), `PdfFind`. Fixtures are written byte by byte by
  `E2EKit/PdfFixtures.cs` (also linked into Core.Tests), hostile ones included.
- **App (`Features/PreviewPdf`):** renderer `preview.pdf` (score 20) = pages in an `ItemsRepeater` (only pages near the view exist; a 2,000-page file opens in
  well under a second), a page bar ("Page 2 of 12", previous / next, fit, zoom), a find bar (Ctrl+Alt+F, F3 / Shift+F3, count "3 of 12"), a locked state (password box,
  "That password isn't right."). Pages are drawn through `PdfLoading` (a `LifoQueue` of 2, newest first, cancelled when the selection moves on). A file up to 48 MB is read
  into memory once; a bigger one is opened by path and read lazily (`PdfFileSource`). A damaged file: "This PDF can't be shown. It may be damaged or unsupported."
- **Links are our own transparent buttons over the page.** A click (or Enter) goes to `PdfLinkOpener.Activate` and nowhere else: it asks `PdfLinkPolicy`, hands a passing
  address to the default browser and counts everything else in `blockedActions`. Under `SE_E2E=1` nothing is launched; the address goes to `openedLinks`. The document's
  own `/OpenAction` and `/AA` are never read as actions, so nothing happens when a file is opened.
- **The password** is read from the box, the box is cleared at once, and it goes to the open call and nowhere else: not stored, not logged, not in the test state
  (the e2e greps state, log and user-data files for it). Choosing another file and coming back asks again.
- **Limits, said plainly:** AES-256 locked files (R5 / R6) are drawn by Windows but have no Find and no links; no LZW / RunLength / DCT text; composite fonts without a
  ToUnicode map give no text; scanned PDFs have no text; Find moves to the match's page but does not highlight it; an unreadable cross-reference is not rebuilt (that
  file shows the damaged sentence for links and Find, though Windows may still draw it).
- **Test state** `features.preview.rendererState`: `state`, `pageCount`, `page`, `pageLabel`, `fit`, `zoomPercent`, `zoomLabel`, `find {query,label,count,current,currentPage,searching,capped}`,
  `locked`, `lockError`, `message`, `openMilliseconds`, `inMemory`, `realizedPages`, `renderedPages`, `links`, `openedLinks`, `blockedActions`, `blocked`. `features.preview-pdf` = loader
  `requests / opened / failed / cancelled / inFlight / peakInFlight / liveRenderers`. Ids: `preview.pdf.page-label`, `.next-page`, `.previous-page`, `.fit`, `.zoom-in`, `.zoom-out`,
  `.find.field`, `.find.count`, `.find.next`, `.find.previous`, `.password`, `.unlock`, `.link:<page>:<n>`. Commands: `preview.pdf.find`, `.find-next`, `.find-previous`, `.next-page`,
  `.previous-page`; e2e-only `preview.pdf.e2e-goto`. `SE_PREVIEW_DELAY_MS` also delays PDF opening and drawing under e2e. No dependency was added.

## A terminal inside the window (w_41: `Features/Terminal`, `Assets/terminal`, Core `Terminal/`, Shell `PseudoConsole.cs`)

A terminal is a pane whose view mode is `terminal`; the pane's path is the folder its shell is in, so splits and the session work on it unchanged (a restored terminal pane starts a new shell). The behaviour is the Mac's (CLAUDE.md, "Terminal (TM1)").

- **Open:** Ctrl+` (files to the tab's terminal and back; View menu), "Open terminal here" on a folder's and the background's right-click menu, a path bar crumb, a sidebar row, File and View menus. Where it goes is `TabState.PlaceTerminal` (split right, else the neighbouring file pane, else the tab grows, else the nearest terminal).
- **Shell:** PowerShell (7 when installed, else Windows PowerShell), Command Prompt or a WSL distribution, in Settings > General; kept in `settings\terminal.json`. A change applies to terminals opened from then on.
- **The process:** ConPTY (`PseudoConsoleSession`), the shell and everything it starts in one Job Object with kill-on-close. Ending a terminal closes the pseudo console, waits 1.5 s and ends the job; nothing is ever ended by name.
- **The shell's folder:** a small prompt hook (never written into the user's files) sends a private OSC code with a per-shell secret. It also says when the shell waits for a command, which is what "busy" and "may a `cd` be typed" rest on (`TerminalStatus`): nothing is typed into a running command or a half-typed line.
- **Text:** dropped or pasted files type their paths quoted for the shell (`TerminalText`), with no Enter.
- **Keys:** every key is the shell's except `TerminalRules.AppChords`. Ctrl+C copies a selection and interrupts without one; Ctrl+V / Ctrl+Shift+V paste; Ctrl+Shift+A selects all; Ctrl+Shift+K clears; right-click copies the selection, else pastes. Clear also has the shell redraw (Ctrl+L, or `cls` in cmd at an empty prompt), because ConPTY keeps a screen of its own.
- **Closing** a pane, a smaller layout, a tab, a window (also its X button) or the app while a command runs asks first (`TerminalCloseGuard`). A new way of ending a pane must go through it.
- **Preview** stays away while the tab has a terminal; "Preview pane" brings it for that tab without changing the saved choice.

**The terminal control is [xterm.js](https://github.com/xtermjs/xterm.js)** (6.0.0 with the fit 0.11.0 and unicode11 0.9.0 add-ons), MIT licence, the files and licences under `SuperExplorer.App/Assets/terminal`, drawn in a WebView2. Why: it is a mature, widely used VT parser and renderer (VS Code's terminal), handles selection, scrollback, wide characters, IME and ConPTY's quirks, and WebView2 is already used by the preview pane, so nothing new has to be installed. Alternatives: Windows Terminal's control is not published as a supported library; writing a VT renderer is a project of its own. Nothing is fetched at run time. The page has a `default-src 'none'` policy, cannot navigate, open windows, download or get any permission, and no clipboard or web-link add-on is loaded, so a program in the terminal cannot read or set the clipboard: copy and paste are done by the app.

One workaround in `terminal.js`: for characters sent as `VK_PACKET` (emoji panel, on-screen and remote keyboards, the tests' typing) Chromium names every key press after the first one; the page takes the character from the key press event instead.

Tests run the shells without profile scripts (`SE_TERMINAL_PROFILE` names a fixture script for PowerShell, cmd gets `/D`), use a private clipboard file, and read the screen from the test state `terminal`. `SE_E2E_CONFIRM_QUIT=1` makes the driver's quit ask like the user's Exit.

## Dependencies (and why)

| Package | Why |
|---|---|
| Microsoft.WindowsAppSDK | WinUI 3 — the owner's choice of UI |
| xterm.js 6.0.0, addon-fit 0.11.0, addon-unicode11 0.9.0 (MIT; vendored files, not a package) | the terminal's VT parser and renderer (w_41), see "A terminal inside the window" |
| Microsoft.Windows.CsWin32 | generates the Win32 / shell signatures we call, instead of hand-written P/Invoke (build-time only) |
| BouncyCastle.Cryptography 2.7.0 (MIT) | Super Drop's TLS 1.3 line (w_45): Windows 10's own TLS (`SslStream`) has no TLS 1.3, and the protocol allows nothing older |
| Markdig | reads Markdown (CommonMark plus pipe tables, task lists, strikethrough, bare links) into the block model of the text preview (w_32), in pure Core: it only parses — no HTML is produced, nothing is fetched or run |
| xunit, xunit.runner.visualstudio, Microsoft.NET.Test.Sdk | the test framework (test projects only) |

Nothing else. A new dependency needs its reason written here.

## Release package, installer and About (w_21)

`windows\installer\build-installer.ps1` builds the Release app (no test seams, every `SE_*` variable ignored) into `installer\out\stage`,
a portable zip, and — **when Inno Setup 6 is installed** — a per-user `SuperExplorer-<version>-setup.exe` (no admin, Start menu, "Apps &
features", optional "Open in Super Explorer" folder verb, the uninstaller runs `--remove-folder-handler`). `installer\verify-package.ps1`
checks the result (version equals `VERSION`, contents, no test seams, signature status). Signing only with `SIGN_PFX` /
`SIGN_PFX_PASSWORD`; unsigned is reported and SmartScreen will warn. Winget manifests are prepared in `installer\winget`, not published.
Help ▸ About Super Explorer shows name, version, build and the licence. Decision, limits and the hand check: `windows_tasks\w_21_installer-and-release.md`.
The setup wizard's pictures (side panel on the Welcome and Finish pages, small tile on the others) were drawn by Codex (no words in them) and are cut to the BMP sizes for 100-200 % scaling by `installer\wizard\make-wizard-images.ps1`. The setup.exe is built and its Welcome page looked at (`docs\screenshots\w_21-installer-welcome.png`); **nothing was installed, signed or uploaded.**

## Folder sizes (w_27)

View > Show folder sizes (Ctrl+Alt+S, off by default, remembered in `settings\folder-size.json`) fills the details list's Size cell of a folder:
"Calculating…", then the size. Sizes are measured in the background and kept current; nobody calls "measure this": each window says what it wants.

- **Core, pure and unit-tested** (`SuperExplorer.Core\FolderSize\`): `FolderSizeScheduler` (a value-like type with an explicit `now`: selected folders tier 0 settle 0.3 s,
  rows on screen tier 1 settle 0.15 s, the rest of a list only while it is sorted by Size; at most 3 walks, a walk nobody wants is cancelled, a running walk is never
  pre-empted; `Invalidate` marks a folder and every ancestor stale, re-measured after max(0.5 s, 10x its last walk), never later than 30 s after the first change; `Distrust` for a
  watch that was let go), `FolderSizePolicy` (selection limit 200, a drive root or a mount point is manual only, the disk card's target), `DiskBar` (used / folder slice / free,
  "too small to show"), `FolderSizeText`, `FolderSizeRanking` (an unmeasured folder is -1 and sorts last in both directions, inside the folders block), `FolderSizeSettings`.
- **One walker** (`SuperExplorer.Shell\FolderWalker`): `FindFirstFileEx` with `FIND_FIRST_EX_LARGE_FETCH`. Logical bytes from the find data, allocated size from
  `GetFileInformationByHandleEx(FileStandardInfo)`, a file with several links counted once by (volume serial, file id), junctions and symbolic links not followed,
  cancellable, with progress ("Calculating… 1.2 GB"). `RecursiveFolderWatcher` is one `ReadDirectoryChangesW` stream per watched root.
- **App** (`Features\FolderSize`): `FolderSizeStore` (one per app; runs the walks off the UI thread, keeps answers in a thread-safe mirror `Bytes(path)`, 80 ms coalesced
  `Changed`, watches the demanded roots with a reference count — never a drive root —, batches watcher events 400 ms, follows the file journal at once), `FolderSizeDemand`
  (per window: the selected folders and the folder the disk card names; with the setting on the folder rows on screen, and all folders while sorted by Size; re-sorts in steps),
  `FolderSizeCard` (under the sidebar disk card: "Selected folder" / "This folder", its size, its slice in a bar of its own, the legend, and **Calculate** for a drive root).
- **Seams added to other lanes (all additive):** `ListSizeSeam` (the Size cell of a folder row, redrawn in place; the visible rows of a list), `PaneEntries.FolderSizes` /
  `BrowserModel.FolderSizes` + `EntryPipeline.Display(..., folderSizes)` (sort by Size with real sizes), `StatusBarSeams.FolderSizes` (the selection total counts measured folders),
  `DiskCardSeams.Footers`, `FileEntry.HasMeasurableSize` (a link to a folder is not measured).
- **Test seams:** commands `folder-size.test.hold-walks` / `release-walks` (walks wait at a gate), state `features.folder-size` (`store.running`, `results`, `walks {started, finished,
  cancelled, peak, peakInFlight, waitingAtGate}`, `watch`, `diskCard`, `cells`). Ids: `folder-size.card.*`.
- **Hand checks:** a real drive root ("Calculate" on C:), OneDrive placeholders (counted by their logical size, not followed when offline), hard links on a real volume.
## Drop Stack (w_25)

A card at the top of the sidebar (a new `SidebarHeaders` contribution point, set as the NavigationView's `PaneHeader`) that collects files from many folders (references only: nothing is ever moved by collecting) and moves, copies or drags them out together. Rules are Core (`SuperExplorer.Core/DropStack`: `DropStack`, `DropStackMoves`, `DropStackSummary`, `DropStackCheck`, `DropStackOutcome`, `DropStackDrag`; ported from the Mac's DS1 with its tests); `Features/DropStack` holds the store (`DropStackStore`, app-wide, `settings\dropstack.json`), the card (`DropStackCard`, built in code from stock controls and system brushes) and the commands.

- **Ways in:** a drop on the card (answers Copy, never Move), File ▸ Add to Drop Stack, the right-click line "Add to Drop Stack" (Extras block, order 20), the command `dropstack.add`. A repeat, a non-absolute path and anything past 10,000 items are left out (with a sentence).
- **Card:** empty = a dashed zone ("Drag files here to collect them, then move them together"). With items: the fan of the last three icons with the count on it (`dropstack.fan`: pressing and moving starts ONE drag of every available top-most item), "N items from M folders · size" (files only; the tooltip says folders are not counted), Show/Hide items, Clear, a list of at most five rows high (more scroll; at most 300 rows are built, then "and N more") with a remove button each, Move all to… / Copy all to…, "Keep the stack after moving", and a status line. View ▸ Drop Stack (or the card's right-click ▸ Hide Drop Stack) switches it off (`settings\dropstack-card.json`): no card, nothing collects, the items stay saved.
- **Move all / Copy all** run as `TransferCenter` transfers (progress, Cancel, turns): `FileOperations.PasteAsync(..., renameOnCollision: true)` (new optional parameter: a taken name becomes the shell's "name - Copy", never an overwrite). The journal is recorded and the outcome applied to the stack **and saved in that same callback**. Items that are not there (missing, or on an unplugged drive) are left out; a move into the folder the item is in is "already there", not an error; with Keep on the items follow to where they went, off they leave; a copy changes nothing; a cancel keeps what it did not reach.
- **Staying correct:** items follow moves and renames made in the app (the journal), leave when recycled or deleted; a journal `Move` of exactly what the stack's own drag carried (judged by `DropStackDrag`, drag counter `FileDrag.Started` in place of the Mac's pasteboard change count, 6 s grace, and only while the drag's own transfer runs) makes the items leave when Keep is off. Outside the app: every 2 s (10 s above 2,000 items), only while a window shows the card, the items are looked at off the UI thread (`File.GetAttributes`, one `Directory.Exists` per drive root). An item that is gone shows "Missing — removing" for 1.8 s (`SE_DROPSTACK_LINGER_MS`, e2e only), is looked at again, then leaves with a line saying so; nothing is let go while a Move transfer runs. An item on a drive or share that is not there stays, dimmed, "Drive not connected", and is left out of a transfer.
- **Test seams:** `features.dropstack` (items with state `present|missing|offline`, `vanishing`, summary, `keep`, `expanded`, `hidden`, `notice`, `saved`, `checks`, `available`, `lastAsk`, `dragging`, `card`). Ids: `dropstack.card|empty|fan|count|summary|toggle-items|clear|list|move-all|copy-all|keep|notice`, `dropstack.row:<path>`, `dropstack.remove:<path>`. Commands: `dropstack.add|move-all|copy-all|clear|keep|toggle-items`, `view.toggle-drop-stack`. The folder picker answers (under `SE_E2E=1`) from `<user data>\e2e-dropstack-pick.json` (`{"path": …}`, used up; none = cancelled). Test commands `dropstack.e2e-drop` (`paths`: what a drop on the card adds) and `dropstack.e2e-drag` (`phase: begin|end`, `moved`: the begin and end of the stack's own drag, so a following `dragdrop.e2e-drop` with `own: true` is judged as its drop). The real drag out is the last act of its test (`W25_DropStackTests.ADragFromAnotherProgram…`).
- **Hand checks:** dragging the fan into Explorer or another program (a move done there is not in our journal; it is learned by the look at the items), a real unplugged USB drive / network share, the real folder picker, VoiceOver on the card.

## Groups of folders (w_24)

A group shows folders together as one tile above the list of the folder it lives in; nothing moves on disk. Mac story G1.

- **Rules** are Core (`Groups/GroupBook.cs`, tests `GroupsTests.cs`): a folder lives in ONE group (adding it to another takes it out of the
  first), `SuggestedColor` (blue, orange, green, purple, red, yellow, gray: the first the folder does not use), `UniqueName` ("New group",
  "New group 2"), a blank rename is ignored, `Forget` (recycled / deleted: a group that lost its last folder this way goes, one the user
  emptied stays), `Apply` (a look-up's answers: moved, gone, waiting; a group whose own folder was renamed behind our back follows its
  folders), `GroupMoves.Rebase` (innermost move wins, never a chain), lenient `FromJson` (a damaged group is dropped, an unknown colour is blue).
- **Tracking** (`GroupResolver`, pure; the disk is asked through functions): each folder carries its NTFS file id (`FolderIdentity.Of`, made
  in the background right after it joined, by the first look-up). The id answers before the path: a stranger that took the name is never the
  member (ours is found by id, or is gone). A drive without lasting ids falls back to the path. Gone only when the nearest place above that
  can be asked says so; a place that cannot (a drive that is not there, no permission) waits and the group is shown "away" (dimmed, "· away").
  `GroupsStore` (one per app, `settings\groups.json`) looks everything up every 2 s while a window is open (nothing is asked with no group)
  and on `FileJournal.Recorded`: Move / Rename rebase, Recycle / Delete forget, at once.
- **Seams I added** (shared, additive): `PaneTops` (`Extensibility/PaneTops.cs`, `PaneTopContribution(Id, Order, Create)`: strips above a pane's
  view, stacked by order by `PaneHost`; the groups strip is order 20), `BrowserModel.EntryFilter` + `RefilterAsync()` / `PaneEntries.EntryFilter`
  (narrows a listing, not a search's rows; a refilter lets go of a selected entry the filter hides), `StatusBarSeams.GroupCount`.
- **UI** (`Features/Groups`): File ▸ New group with selection (**Ctrl+Alt+G**, command `groups.new`, selected folders only; also the right-click
  line, block Extras order 10); the list and icon views hide the folders a group holds (`GroupViews`); the strip "Groups in <folder>" (`groups.strip`,
  tiles `groups.tile:<id>`, `groups.new-tile`, no height without a group or while searching) opens a flyout: name (click or pencil renames in
  place, Enter / Esc), "N folders · in <folder>", the folders (open, X takes out), Add folder… (the folder picker; under e2e the file
  `<SE_USER_DATA>\e2e-groups-pick.json` `{"path": …}`), seven colour swatches, Show in sidebar, Ungroup. A new group opens its flyout with the name
  ready to type. The sidebar's Groups section (order 25, hidden while empty; rows `sidebar:group:<id>`; a click goes to the group's folder and opens it).
  The status bar says "7 items, 3 groups".
- **Test state** `features.groups`: `groups` (id, name, color, parent, folders {path, id}, showInSidebar, away), `strip`, `hiddenHere`, `lookups`;
  test command `groups.test.look-up` (one look-up now). e2e: `W24_GroupsTests`.
- **Hand checks**: the real folder picker; a group on a drive that is unplugged (away) and comes back; ReFS / exFAT drives; Windows 11.
- Not built (as on the Mac, D2): dragging folders onto a folder or tile to make or fill a group.

## Split panes (w_22)

A tab shows one, two or four panes (`TabLayout` single / right / down / quad), each a full browser with its own folder, view, selection, history,
sort and search. The rules are Core's and pure (`SplitLayout.cs`, `SplitLayoutTests`): `TabState.SetLayout` (new panes copy the active pane's folder, view
mode, sort and hidden flag; a smaller layout keeps the active pane plus the earliest others), `ClosePane` (never the last; a grid of four keeps its shape
with three; the active pane hands over to the one before it), `SplitShape` (rows of pane ids, `Next` / `Previous` wrap), `SplitSizes` (0..1, a damaged number
reads 0.5), `SplitRatio` (240 x 160 minimums, 2 % key steps) and `SplitMetrics.MinimumSize`. `BrowserModel.SetLayoutAsync / ClosePane / SetSplitSizes / ActivatePane`
raise `LayoutChanged` and `ActivePaneChanged` (a separate event: `PaneChanged` would disturb scroll restoration). The session keeps `layout`, `activePane`,
`splitCol`, `splitRow` per tab; a file without them reads as one pane at 50 / 50.

- **UI.** `Chrome/PaneGrid` owns a custom `SplitPanel` (only positions the panes, so a layout change never re-parents a view) and one `PaneHost` per pane.
  `PaneHost` stacks the **pane tops** above the view (`PaneTops`, a contribution list: `PaneTopContribution(Id, Order, Create)`; w_23 / w_24 add strips there)
  and draws the accent frame of the active pane. A click anywhere in a pane, or the keyboard going into it, activates it. Dividers: drag, double-click = half,
  arrow keys when focused; the share is written to the model when the drag ends. Everything in the window chrome (address bar, status bar, sidebar highlight,
  view switch, search, disk card, commands) follows the **active** pane.
- **Header** (`Features/SplitView/PaneHeader`, a pane top of order 0, hidden with one pane): number badge, Back of this pane, "parent > folder", "N items - M selected", close.
- **Keys** (View > Split): Ctrl+Alt+1 / 2 / 3 / 4 = single / right / down / four panes, Ctrl+Alt+Right / Left = next / previous pane, Ctrl+Alt+W = close the active pane,
  **Tab / Shift+Tab** = next / previous pane while the keyboard is in the files (never while a text box is edited), toolbar switch `toolbar.split.*`.
  Commands `split.single|right|down|quad`, `split.close-pane`, `split.next-pane`, `split.previous-pane`, `split.go-1..4`, `split.equalize`, `split.divider-left|right|up|down`.
- **Window minimum.** With more than one pane the window's minimum size (`OverlappedPresenter.PreferredMinimumWidth/Height`) is the chrome plus the panes' minimums; a smaller window grows. One pane resets it.
- **Test state** `features.split`: `layout`, `paneCount`, `active`, `sizes`, `panes[{number, id, active, path, marked, frame}]`, `dividers`, `windowMinimum`. Ids: `split.header:N`, `split.badge:N`, `split.crumbs:N`, `split.count:N`,
  `split.back:N`, `split.close:N`, `split.divider:column|row`. The drop seam `dragdrop.e2e-drop` takes an optional `pane` (1..4; default the active one).
- **Hand checks:** a real Tab walk with Narrator, high contrast and dark mode looks, a window on a second monitor at its minimum, Windows 11 (built and tested on Windows 10 only).


### Type to select in every view (w_29: `Features/TypeSelect`, Core `TypeSelect.cs`)

Typing a name selects it the moment a file view has the keyboard (no click first): the first name that starts with the word, ignoring case,
accents and Unicode form (`NameFolding`, the one folding of search; a name that matches as typed beats one that only matches without its accents,
top of the list first); when none does, the **nearest** name (longest shared start, then Damerau / optimal-string-alignment distance to the best
start of the name, then the alphabetical neighbour, then the higher one; only the first 32 letters count: "hoem", "homx", "xome" find Home).
- **Pure rules** (Core, `TypeSelectTests`): `TypeSelect.Accepts` (control characters never; a Space only inside a word), `TypeSelectBuffer` (a pause of
  1 s starts a new word), `TypeSelectSession` (buffer + narrowing: a word that grows is searched from where the shorter one first matched; a changed
  list drops it), `NameFolding.FirstMatch / NearestMatch / HasFoldedPrefix`. 100,000 names: a prefix scan is a few ms.
- **One engine** (`TypeSelector`): `PreviewKeyDown` (a held key types once: `KeyStatus.WasKeyDown`; Space inside a word is taken there, because a handled
  KeyDown types no character and the stock list would toggle the row) and `CharacterReceived` (layout and Shift right; Ctrl / Alt / Win ignored, AltGr
  allowed; marked handled so the control's own type-ahead never sees it). Not taken while a TextBox / AutoSuggestBox / ComboBox has the focus (rename, search,
  path) or a dialog is up (the focus is outside the view). It selects through the view's own path (`SelectOnly`: status bar, preview follow; the Shift
  anchor becomes that item) and scrolls into view.
- **Hook up a view in one line** (columns w_38: done in `ColumnsView`, gallery w_39: done, `GalleryPane`): `TypeSelector.Attach(element, window, new TypeSelectHost(() => count, i => shownName(i), () => listVersion, i => selectOnlyAndReveal(i)))`;
  `Version` must change whenever the list does (the views use the identity hash of their shown list). Details list and icon view do it today.
- **Space alone is peek's** (w_35): a Space with no word under way is not taken; peek asks `TypeSelector.TypeSelectInProgress(window)`.
- **Test state** `features.type-select` = `{word, inProgress, selections, ignored, lastIndex, lastName}`. e2e `W29_TypeToSelectTests` (real SendInput keys in the
  details list and the icon view, pauses, accents, nearest, Space in a word, rename box not hijacked); screenshot `w_29-type-to-select.png`.
- **Hand checks:** a real keyboard layout with AltGr letters, an IME, a key held down for a long time, and the gallery view once it exists.

## The command palette (w_26)

Ctrl+Shift+P (Go > Command palette…, command `palette.open`): one search box over the commands that can run now, the favourites, the recent folders and the open tabs. Mac story K1.

- **Rules** are Core (`SuperExplorer.Core/Palette`, tests `PaletteTests`): `FuzzyMatch` (subsequence match ignoring case, accents and Unicode form; a prefix beats word starts beats scattered letters; several words must all match; marks are text-element offsets, `FuzzyMatch.Ranges` makes UTF-16 ranges), `PaletteModel` (sections and limits: commands 8, folders 6, tabs 5, recent commands 5, recent folders 8; a word may also name the menu or the path but only from the start of one of its words; recent items get a lift of up to 6 points; an empty query lists recent commands then recent folders, the folder you are in left out), `PaletteRecents` (settings `palette.json`: 12 commands, 20 folders, follows moves, forgets what is gone).
- **Commands are read from the menu bar's contributions** (`Command.Menu` set, not `MenuHidden`, `When` true): the title is `MenuTitle` when there is one, the hint is the menu ("View > Split"), the shortcut the first key, the check mark `Checked`. A new command with a menu placement therefore appears by itself; a command with no menu line is not listed.
- **Dialog** (`Features/Palette/PaletteDialog`): a stock `ContentDialog` with a `TextBox` and rows; Up/Down move, Enter or a click runs, Esc closes. While it is up `WindowContext.ModalOpen` is true for every tab of the window: `RunAsync`, the key router and the test driver's `command` refuse. The chosen row runs after the dialog closed, in the pane it was opened from (a folder: navigate there, or say it is gone and forget it; a tab: `TabWindow.ShowTab`).
- **Recents** (`PaletteStore`, app-wide): every folder a pane arrives in; folders that no longer exist are dropped when the palette opens (looked at off the UI thread, 1.5 s at most); renames and moves in the app follow, recycled / deleted ones are forgotten (file journal).
- **Test state** `features.palette`: `open`, `dialog {query, focused, selected, sections[{kind, rows[{kind,id,title,hint,shortcut,tag,checked,marks}]}]}`, `recents`, `ran`, `opened`. Ids: `palette.field`, `palette.list`, `palette.row:<command id | path | tab:W.T>`, `palette.empty`, `palette.section:<kind>`. An inactive e2e window does not give the box the keyboard by itself: a test that sends Esc sets its text first.
- **Hand checks**: Ctrl+Shift+P on a real keyboard (the key goes through the same router as every shortcut), the box taking the keyboard in an active window, Windows 11 look.


## Undo, redo and follow moved folders (w_28)

Ctrl+Z / Edit ▸ Undo takes back any copy, move, rename, new folder or file, duplicate and delete (to the Recycle Bin) made in the
app; Ctrl+Y and Ctrl+Shift+Z redo. The line names the step ("Undo Move of 3 items", "Undo Rename", "Undo Delete", "Undo Copy of
“a.txt”", "Undo New folder"). A text box being typed in keeps its own Ctrl+Z. Delete for good is not undoable.

- **Core (`Core/Undo`, pure, unit-tested; the disk behind `IUndoDisk`):** `UndoCapture` turns a `FileJournal` entry into an `UndoStep`
  (who each item is: volume serial + file id; for created items a `FileStamp`, a hash of the names, sizes and times under it);
  `UndoEngine.Apply(step, direction, disk)` does it and answers an `UndoOutcome` (done items, `UndoFailure`s in plain words, `IsStale`,
  `Retry`, the replay entries to journal); `UndoHistory` is the one history (50 levels, memory only; a new step clears Redo; a stale step
  leaves it; a refusal that may pass — taken name, missing folder — leaves it as it was; nothing runs while a step runs);
  `UndoWording` is Explorer's wording. Rules: items are found by identity (also when renamed next to where they were left), never by
  name; nothing is overwritten (exclusive `MoveFileEx`, a taken name refuses); an undone copy / duplicate / new item goes to the
  Recycle Bin only while its stamp still matches ("has changed since it was made, so it was left alone"), and Redo brings it back
  from the bin; a delete is put back from the bin; across drives a move is copy, check the stamp, remove; a swap or shifted series of
  names is done in two phases. A merge into something that was already there (`TargetExisted`) is not undoable.
- **Shell:** `UndoDisk` (real files; with `SE_TRASH_DIR` the Recycle Bin is a folder). The real bin is the shell's own: the bin
  path `IFileOperation` reports (`$Recycle.Bin\<SID>\$R…`) is found again by identity and restored with `Shell.Application`'s
  "undelete" (`RealBin`); `RealRecycleBinTests` (set `SE_REAL_RECYCLE_BIN=1`) checks it against the real bin with one throwaway file.
- **App (`Features/Undo`):** `UndoCenter` (one per app) listens to `FileJournal.Recorded`, captures off the UI thread in journal
  order, runs steps off it, journals the undo as replay entries (`isReplay`), selects what was put back in the active pane and tells the
  user what could not be done in a dialog. Commands `edit.undo` (Ctrl+Z), `edit.redo` (Ctrl+Y), `edit.redo-alt` (Ctrl+Shift+Z; no
  menu line). Test state `features.undo`: `canUndo`, `canRedo`, `undoTitle`, `redoTitle`, `busy`, `levels`, `redoLevels`, `recorded`,
  `captured` (wait on it, never sleep), `told`, `log`.
- **Follow moved folders (`Core/FollowMoves`, `Features/FollowMoves`):** `services.FollowMoves.Register(id, onMoves, onTrashed,
  immediate)` is the one seam. A move or rename (an undo's and redo's too) calls every `onMoves(moves, entry)`; Recycle and Delete call
  `onTrashed`. Handlers run on the UI thread in registration order, posted a turn later unless `immediate` (the Drop Stack, which holds
  back its own transfer's entries). Rebase paths with `PathRebase.Rebase` (innermost move wins, never a chain, whole components
  only). Wired: panes of every tab (path, history, selection; a pane in a trashed folder goes up), favourites, groups, the Drop Stack,
  launcher sets, per-folder view, sort and column memories. A new store that keeps paths adds one `Register` call in its own code.
- **Limits / hand checks:** a restore from the real Recycle Bin on another drive and a localized Windows (the "undelete" verb is
  found by name) are not tested; the Recycle Bin of a drive Windows refuses (network) has nothing to restore. Batch rename does not
  exist yet; the engine already undoes one entry with several renames as one step.

### Compress, extract, rename many, share (w_30: `Features/Archives`, `BatchRename`, `Share`, Core `Archives/`, `FileOps/BatchRename|RenameRunner`)

- **Compress** (`file.compress`, File menu and right-click): `ZipCompressor` builds `name.zip` (a file loses its extension, a folder keeps its name; several items = `Archive.zip`) in a hidden `.se-compress-*` folder beside the first item and lands it on the first free name (`Archive (2).zip`), never over anything. A transfer (kind Compress) with Cancel; journal op `Compress` (a creating step: Ctrl+Z recycles the zip).
- **Extract** (`archive.extract-here`, `archive.extract-to`; only for zip, jar, war, ear, apk, ipa, epub, xpi, crx, nupkg, whl): Core's own reader (`ZipReader`, central directory only; ZIP64, stub in front, cp437 / UTF-8 names) and **plan-then-write** `ZipExtractor`: the whole archive is judged first (`ZipPaths`: `..`, absolute / drive / `:stream` names, `\` as a separator, device names, links that leave or run through another link, encrypted entries, bad CRC, bombs) and refused whole with a sentence (`ArchiveText`); nothing is written. A lone top folder is the result, else a folder named after the archive; always one new folder (`name (2)`), built in a hidden `.se-extract-*` holder that is removed whatever happens. The archive's `Zone.Identifier` stream is copied onto every extracted file. Archive symlinks are made only when Windows allows it (Developer Mode); otherwise they are skipped and counted (`ExtractResult.LinksSkipped`, said in a sheet). Transfer kind Extract, journal op `Extract`.
- **Rename many**: F2 with more than one item opens `BatchRenameDialog` (Replace text / Add text / Format, live preview, problems flagged: invalid, same name twice, taken). `RenameRunner` (Core, against `IUndoDisk`) renames all-or-nothing with exclusive renames, rings and shifted series via a visible aside name, and records ONE `Rename` journal entry, so one Ctrl+Z undoes the batch. Shared edit: `file.rename` in `FileOpsFeature` hands several items to the dialog.
- **Share** (`file.share`, files only): the Windows share window through `IDataTransferManagerInterop`. Under e2e nothing is shown or sent; the offer is recorded in `features.share`.
- Test state: `features.archives` (jobs, picker), `features.batchrename`, `features.share`; the Extract to… picker reads `<userdata>/e2e-extract-pick.json` under e2e. Not done: no ledger / sweep for working folders left by a crash; RAR / 7z / tar are not read.

## HTML and ZIP in the preview pane (w_34: `Features/PreviewHtml`, `Features/PreviewArchive`, Core `PreviewHtml/`, `Archives/ZipTree.cs`)

Two `PreviewRendererContribution`s (score 20): `preview.html` (`.html .htm .xhtml`) and `preview.archive` (`ZipNames.IsArchive`).

**HTML** is drawn in a WebView2 with a Rendered / Source switch (commands `preview.html.rendered|source`, no menu line). Scripts run (the owner's decision on the Mac) and the page is still untrusted. The eight walls of the Mac's P4 were **re-derived on WebView2 and measured**, not assumed. A wall can be taken away for a test with `SE_HTML_WALLS_OFF` (comma list of `csp, rules, proxy, input, lockdown, folder`) and the browser's proxy pointed at a listener of the test's with `SE_HTML_PROXY_PORT`: both only honoured under `SE_E2E=1` (a release build scrubs every `SE_*`), read once when the web environment is made.

1. **Own host instead of `file://`**: the page is `https://se-preview.invalid/<abs path>?v=<mtime>`, answered from `WebResourceRequested` (`.invalid` never resolves). Core `HtmlResourceResolver`: the document, and css / js / mjs / pictures / svg / fonts **under the page's own folder** only; refused: `..`, `%5C`, `:`, device names, trailing dot or space, control characters, unknown extensions, any junction or symlink component (a link out of the folder is 403), more than 16 MiB per file, 2,000 files or 256 MiB per showing. e2e: a `mklink /J` below the page's folder leading out is refused; with `folder` off a relative `../outside.png` reads.
2. **Content-Security-Policy header + `sandbox allow-scripts` (no `allow-same-origin`)**, `connect-src 'none'`, no frame, worker, object, form, `<base>`.
3. **Request blocking**: every request not for the virtual host is answered 403 in `WebResourceRequested`.
4. **Non-persistent user-data folder + black-hole proxy**: `--proxy-server=socks5://127.0.0.1:<port the app holds bound and never listens on>` with an empty bypass list (loopback is proxied too).
5. **Navigation guard**: exactly one navigation (the document); links, `location =`, form posts, meta refresh, frames, pop-ups, downloads, external schemes, permissions and basic-auth are cancelled and counted.
6. **Lockdown**: muted, WebRTC UDP off (`--force-webrtc-ip-handling-policy=disable_non_proxied_udp`), host objects and web message off, DevTools / context menu / dialogs off, and a guard script before the page's own removing `RTCPeerConnection`, `WebSocket`, `XMLHttpRequest`, `Worker`, `AudioContext`, `speechSynthesis.speak`, `sendBeacon`, `EventSource`, with in-memory stand-ins for storage and cookies.
7. **No clicks, keys or keyboard**: the web view is not hit-testable, not a tab stop, hands the focus back to the file list, and the guard script ignores trusted input; the wheel is forwarded as `scrollBy`.
8. **The process ends with the preview**: `HtmlProcesses.End` reads the renderer pids (`GetProcessExtendedInfosAsync`) before closing, waits 2.5 s and only then kills a surviving `msedgewebview2` **by pid** (never by name).

**Measured** (WebView2 Evergreen runtime 158.x, Windows 10 19045, `W34_PreviewHtmlTests`; a page that tries 24 ways out to a loopback TCP server and to a UDP port, WebRTC STUN and TURN included). Every wall alone (all the others switched off), what reaches the listener:
- **All up**: 0 TCP connections, 0 UDP datagrams; the proxy's listener hears 9 connects (the page's requests all end at the black hole, nothing reaches the server). The page ran and found the doors shut (`xhr`, `WebSocket`, `Worker`, WebRTC, sound, speech throw).
- **All down (control)**: 19 TCP connections (stylesheet, script, img, fetch, xhr, WebSocket, beacon, EventSource, iframe, worker, audio, object, embed, prefetch, location...) and 15 UDP datagrams. The test bites.
- **CSP alone**: stops every fetch, image, script, frame, form, socket and worker; does **not** stop a top-level navigation (`location=` reached the server), `preconnect` (3 bare connects) or WebRTC (15 datagrams).
- **Request filter alone**: answers the page's sub-resources, frames and `fetch`/`XHR` itself (403), but is not a firewall: WebSocket, beacon, EventSource, audio, `newimage` and WebRTC still reach the server; `preconnect` too (3 bare connects).
- **Proxy alone**: 0 TCP connections to the server, everything lands on the proxy's port; **WebRTC still sent 15 UDP datagrams** (a SOCKS5 proxy takes TCP only).
- **Lockdown alone**: 0 UDP (WebRTC gone); the guard script's removals also stop WebSocket / beacon / EventSource / XHR / Worker, but plain sub-resource loads (img, script, stylesheet, iframe, fetch, location) still reach the server (14 connections).
- So WebRTC is the one thing that leaves past CSP, request filter and proxy: only the lockdown stops it (same as on the Mac), and `preconnect` is stopped only by the proxy.
- **Input wall**: with it up a real click and a real key do not reach the page (title stays "quiet"); with it down the same click and key arrive (`keyup`).
- **A page that loops forever** burned a whole core (1,047 ms CPU per second); the renderer process was gone 0.2 s after the selection moved on.
- Arrowing through six pages makes at most 3 web views (120 ms rest). A document over 8 MiB is "too big"; its Source still shows (first 1 MB).
- Not used: WebView2 InPrivate (a throwaway user-data folder `<userData>\html-preview\<pid>` is, swept for dead pids and removed at exit). The WebView2 Evergreen runtime is a system component, not a new dependency of the app's package list.
- Source is a read-only text box (first 1 MB / 20,000 lines), not w_32's text renderer; a page is not scaled to a 1280 px layout.
- Test seams: state `features.preview.rendererState` (mode, title, served, blocked, popupsBlocked, allowed, muted, hostObjects...), `features.preview-html` (webViewsMade, liveWebViews, wallsOff, processes), commands `preview-html.e2e-renderers`, `preview-html.e2e-script`. The e2e UI Automation client fails on a changing Chromium tree, so under e2e the web view's host shows no children to UIA (`QuietGrid`) and `SuperExplorerApp.Elements()` retries; tests read the page through the state (its `title`).

**ZIP**: the contents as a lazily populated `TreeView` (Name + Size, folders first, a lone top folder opened), "Inside the archive (not extracted)", read from the central directory only (`ZipReader`, w_30's), `__MACOSX` and `._*` hidden and not counted, at most 10,000 entries then "and N more" (`ZipTree.Build`, Core), depth limit 32, saturating total size. Buttons `preview.archive.extract-here` / `extract-to` run w_30's `archive.extract-here` / `archive.extract-to` (File menu lines, right-click, same code); nothing is extracted to look. A damaged archive is one sentence. A zip-slip archive lists fine and is refused by w_30's extractor. State `features.preview-archive` (requests, opened, failed, cancelled, liveRenderers).

**Not verified**: actual sound output (only the muted flag and the missing `AudioContext` are asserted), Windows 11, a real symbolic link (a junction is tested; creating symlinks needs Developer Mode), VoiceOver / Narrator reading of the preview.

## Spreadsheets in the preview pane (w_35: `Features/PreviewSheet`, Core `Preview/Sheet/`)

One `PreviewRendererContribution` `preview.sheet` (score 25) for `.csv .tsv .tab .xlsx .xlsm .xltx .xltm .ods .ots .xls` (w_32's text renderer never claims csv / tsv). A read-only grid: column letters in a header strip, row numbers in a gutter that stays put while the grid scrolls sideways (one shared `TranslateTransform` moved by the list's own scroll viewer), the first row bold when it reads as a header (all text, no formula), numbers and dates right-aligned, sheet tabs for a workbook with several visible sheets (`preview.sheet.tab:<n>`), a status line (`5 rows × 4 columns`, `Showing the first 66,667 rows`, `Empty sheet`) and a Values / Formulas switch for a sheet that has formulas. The grid is a virtualised `ListView` of fixed 24 px rows, so 100,000 rows cost the screenful that is mounted (`mountedRows`). Column widths fit the first 200 rows within 44 to 220 px (`SheetLayout`); a column cannot be dragged wider (not built). The info rows gain Sheets, Delimiter and Encoding once the file was read.

- **No dependency, readers in Core** (`SheetWorkbook.Open(path, format)` then `Table(i, cancel)`, both blocking, called through a `LifoQueue` of 2 so arrowing through workbooks opens the newest and drops the rest): `SheetCsv` (RFC 4180, CRLF / LF / lone CR, ragged rows, `sep=;`, delimiter detected from the first 40 records among `, ; tab |`, a quoted delimiter does not vote) and `SheetTextDecoding` (UTF-8 with or without BOM, UTF-16 by BOM or by the zero-byte pattern, else Windows-1252, which never fails); `SheetXlsx` (workbook + relationships, hidden sheets skipped, the 1900 / 1904 date system, shared strings with rich-text runs joined and phonetic runs dropped, styles to `SheetNumberFormat`, shared formulas moved to their own cell by `SheetFormulaShift`); `SheetOds` (one pass over `content.xml`, repeat counts clamped, display text from `text:p`, `table:formula` for the Formulas view). `SheetNumberFormat` translates Excel's format codes by hand (General = 10 significant digits, `0.00`, `#,##0`, `%`, `E+`, quoted literals, sections, dates, times, `[h]:mm`); the names of months and the separators are the culture's. **A formula cell shows the value the file cached; nothing is ever calculated**: a formula with no cached value is an empty cell that reads `=A1+B1` in the Formulas view.
- **ZIP**: w_30's `ZipReader` gives the table of contents; `SheetZip` inflates ONE part at a time under a cap (`min(limit, declared size)`, so a bomb whose header lies stops at the declared size; a small part that declares more than 8 MB is refused before one byte is inflated: `TooLarge`). An encrypted entry or an OLE container with an `.xlsx` name is "protected with a password".
- **XML** has one door, `SheetXml`: `DtdProcessing.Prohibit` (a DOCTYPE, which is how every entity trick starts, throws and is refused as damaged), `XmlResolver = null`, a part that declares an encoding other than UTF-8 / UTF-16 is refused before the parser sees it (UTF-7), relationships with `TargetMode="External"` are never followed. Every failure is a `SheetException` with plain words (`SheetText.Message`); nothing throws at the user.
- **Limits** (`SheetLimits`): xlsx / ods 200,000 cells a sheet (every cell a row stores up to its last filled one, and every formula) and 50 MB of inflated XML, 4,000,000 cells for a whole .ods; csv / tsv 1,000,000 cells and the first 50 MB of the file (a cut file drops its last half record); 200 columns drawn; a cell is cut at 1,000 characters; 1,048,576 rows. A cut table says `Showing the first N rows` (or columns). The old binary `.xls` is recognised and not read ("Preview not available for this format.").
- **Tests**: `SheetPreviewTests` in Core.Tests (71: csv, encodings, number formats, xlsx, ods, hostile: XXE, entity bomb, DOCTYPE in the workbook, UTF-7, ZIP bomb with a lying size, 20 MB part that claims to be small, encrypted, OLE, damaged, 20,000-deep XML); `W35_PreviewSheetTests` (csv grid and screenshot, workbook tabs with the Values / Formulas switch, 70,000-row cut and a 100,000-row csv, hostile files, arrowing past workbooks). State `features.preview.rendererState` (`state`, `format`, `sheets`, `activeSheetName`, `tabsShown`, `rows`, `columns`, `headerRow`, `status`, `truncatedRows`, `formulasAvailable`, `showFormulas`, `columnLetters`, `firstRows`, `mountedRows`, `visibleRowNumbers`, `gutterWidth`, `numericRight`, `delimiter`, `encoding`, `message`) and `features.preview-sheet` (`requests`, `opened`, `tables`, `cancelled`, `failed`, `peakInFlight`, `liveRenderers`). Test commands `preview.sheet.e2e-tab {index}` and `preview.sheet.e2e-mode {formulas}`; `SE_SHEET_DELAY_MS` (e2e only) slows opening. Cells are UI Automation text `preview.sheet.cell:<A1>`, letters `column:c<n>`.

**Not verified / not built**: Narrator reading of the grid; dragging a column wider; Windows 11; a password-protected file is recognised only by its OLE container or an encrypted ZIP entry (an .ods encrypted with a manifest entry is tested, a real Excel-encrypted file was not available).


## Video and audio in the preview pane (w_36: `Features/PreviewMedia`, Core `Preview/Media/PreviewMedia.cs`)

One `PreviewRendererContribution` `preview.media` (score 18: below images and pages at 20, above text) for the extensions of `PreviewMediaKinds` (video: mp4 m4v mov qt mkv webm avi mpg mpeg mpe m2v mts m2ts 3gp 3g2 flv wmv asf ogv; audio: mp3 m4a m4b m4r aac wav aif aiff flac ogg oga opus amr ac3 mid midi wma au snd mka). `.ts` / `.tsx` are never media (TypeScript wins, whatever the system guesses), an `.mts` under 1 MB is a source file, a playlist is not media. Mac story P6; the rules are Core and unit-tested (`PreviewMediaTests`).

- **Player**: the stock `MediaPlayerElement` with its own transport controls (`preview.media.player`), `AutoPlay` off. **Video** shows its poster (`PosterSource`): the frame a tenth of the way in, at most 1 s in, taken by `MediaComposition.GetThumbnailAsync` (the shell's thumbnail when that fails), decoded ≤ 640 px. **Audio** is a card (cover from the tags through the shell's music thumbnail, a note glyph when the file has none; title, artist, album; ids `preview.media.cover|title|artist|album`) above the compact player. A file with a picture track shows as video whatever its extension says, one without as audio.
- **Probe, off the UI thread** (`MediaLoading`): `StorageFile` properties (`System.DRM.IsProtected`; music / video properties for duration, tags, rotation), `MediaEncodingProfile.CreateFromFileAsync` (codecs, size, frame rate: it fails for a file Windows cannot decode) and one frame / the cover. Through a `LifoQueue` of 2, **newest first**: holding ↓ through 40 files probes the first and the last (`features.preview-media.probe`: requests / probed / failed / cancelled / inFlight / peakInFlight; `SE_PREVIEW_DELAY_MS` slows it for a test). Results are kept (64) for the info rows. An online-only (cloud placeholder) file is never fetched to look at it.
- **Rows** (`previewInfoRows`): Duration (whole seconds, `m:ss` / `h:mm:ss`), Dimensions (rotation applied), Frame rate ("10 fps", "29.97 fps"), Codecs ("H.264, AAC": Windows' subtypes mapped by `PreviewMediaFormat.CodecName`). Sentences instead of a player: "This video can’t be played. It may be damaged or in a format Windows does not support." (audio likewise), "…is copy-protected (DRM) and can’t be played here." A file the profile read but the player later refuses (`MediaFailed`) says the same.
- **Nothing autoplays; a new file starts paused at 0:00.** The pane makes a fresh renderer for every selection and disposes it (pause, release the player and the file) when the selection moves on or the pane is hidden. A hidden tab (its shell collapsed) and a minimised window are noticed by a 250 ms watch that runs only while something plays (`AudienceGone`: the element is not loaded, or an ancestor is not visible, or the window is minimised / not visible) and pauses it; coming back never resumes. **One player sounds at a time**: any player that starts (its own button too, through `PlaybackStateChanged`) pauses every other in the app (`MediaPlayback`).
- **Test mode is silent**: under `SE_E2E=1` the player is muted with volume 0 and `VolumeChanged` / `IsMutedChanged` put that back. The rule is Core `PreviewMediaRules.IsSilent`.
- **Command** `preview.media.play-pause` (View > Play / Pause, Ctrl+Alt+Enter; enabled while a media file is shown and probed): the same call as the player's button. Space stays the file list's.
- **Test state**: `features.preview.rendererState` = `phase` (loading / ready / failed), `presentation` (video / audio / message), `playing`, `state`, `position`, `starts`, `ended`, `lastStop` (why it last stopped: user, ended, tab, minimised, other player, changed), `stopsByWatch`, `muted`, `volume`, `silenced`, `autoPlay`, `posterVisible`, `hasCover`, tags, `durationText`, `dimensions`, `frameRate`, `codecs`, `message`; `features.preview-media` = `playing` (players sounding in all windows), `live`, `probe`. e2e-only commands `preview-media.e2e-minimize` / `e2e-restore` (the minimise button's call). Features state is window 0's; drive another window with `"window": n`.
- **e2e `W36_PreviewMediaTests`** (8): poster + rows + paused + muted; cover and tags (MP3 with an ID3v2.4 tag and a PNG cover, no cover, WAV); another selection and a new file; the pane hidden; another tab and a minimised window; one player at a time across two windows; unplayable / truncated / `.ts`; 25 quick ↓ keys. Fixtures are made in the test: WAV and MP3 are written byte by byte; the one MP4 (2 s, 160 × 96, 10 fps, H.264 + AAC, 6.5 KB) is kept as base64 in `W36_MediaFixtures.cs` because a bare Windows has no video encoder (made once with ffmpeg's test pattern). Screenshots `w_36-video`, `w_36-audio`, `w_36-unplayable`.
- **Not built**: Mac's "Sound on hover" option (the task does not ask for it). **Not verified**: sound output on real speakers (test mode never makes any), DRM (no fixture can be made; only the rule is unit-tested), Windows 11, MKV / WebM / FLAC playback on a Windows without the codecs (the probe says "can’t be played" then), an MP4 shot upright (rotation is in the rules and tested there, not on a file), the Windows N editions without the Media Feature Pack.

## Peek at a file with Space (w_37: `Features/Peek`, Core `Preview/Peek/PeekRules.cs`, Shell `PreviewHandlerHost.cs`)

Windows has no Quick Look, so the app brings its own large window (Mac Q1). **Space** (key router, command `peek.space`, no menu line) opens it on the selection — nothing selected = the folder the pane shows; **Space or Esc closes it**; **Ctrl+Space** / View ▸ Peek (`peek.toggle`, checked while open, PowerToys Peek's key) is the menu route. Space is peek's only while the keyboard is in the file view, **no word is being typed** (`TypeSelector.TypeSelectInProgress`: "my n" keeps its Space) and no text box is edited (rename, path, search: their Space and Esc stay theirs). `peek.close` (Esc, order 28, before search's) works wherever the keyboard is while peek is open.
- **A panel over the file area, not a second top-level window**: a `PeekPanel` per tab in the shell's `Overlays` grid, 80 % of the file area (`PeekRules.Size`, at least 420 × 300), centred, with a close button. It **never takes the keyboard**, so the arrows, type-to-select and Space stay the file view's: the arrows move the selection and the panel follows (`SelectionChanged` / pane events). Several selected = the first, the title says "(+N more selected)". It closes by itself when its tab is hidden or the window is minimised (250 ms watch while open) and when the tab closes.
- **Picture sources, in order** (`PeekRules.Choose`): (1) the preview pane's renderers (`PreviewRenderers`, the same scoring and lifetime rules: same file kept, changed file `Update`d, new file a fresh renderer, disposed when it moves on); (2) **Windows' own preview handler** — `IPreviewHandler` registered for the type (`shellex\{8895b1c6-…}` under the extension, its ProgID, `SystemFileAssociations\<ext>` and the perceived type: Office, RTF, …), hosted by `Shell/PreviewHandlerHost` in a child window of the app window placed over the panel's slot (CoCreateInstance local/in-proc server, initialised by stream, file or item, `SetWindow` / `DoPreview`; moved with `SetRect` when the panel moves, `Unload` on every change and close). Programs (`.exe .dll .lnk` …) are never handed to a handler (`NeverUsesHandler`). A handler that will not load the file falls back to (3) the info card (`CardRenderer`: shell thumbnail or large icon). A handler is third-party code: every failure is only "no preview".
- **Test state** `features.peek` = `{open, source (renderer|shellhandler|card), renderer (contribution id | handler | card), path, title, subtitle, selected, width, height, handler {clsid, name, drawn, bounds}, handlerNote, rendererState, opens, closes, follows}`. Ids `peek.window`, `peek.title`, `peek.subtitle`, `peek.close`, `peek.content`. e2e `W37_PeekTests` (4: Space / arrows follow / Space and Esc close; folder and card; an `.rtf` through Windows' RTF previewer; a Space inside a word and in the rename box) with real SendInput keys; screenshots `w_37-peek-text`, `w_37-peek-card`, `w_37-peek-handler`.
- **Not verified / limits**: the screenshot of the handler (`PrintWindow`) does not capture the handler's own window (it is drawn by another process), so `w_37-peek-handler.png` shows an empty panel; the test asserts `handler.drawn` (the handler made its window inside ours) instead — a real look at it is a hand check. Office handlers (not installed here), a handler that hangs (it is called on the UI thread, as Explorer's pane does), dark-theme colours inside a handler, Quick-Look-style stepping through several selected items with ← / → (the arrows move the selection instead), and a peek that follows a window dragged to another monitor with a different DPI.

## The column view (w_38: `Features/ColumnView`, Core `ColumnLayout.cs`)

View id `column`, **Ctrl+Shift+3** (`view.as-columns`, View ▸ Columns, ticked while shown; toolbar button `toolbar.view.as-columns`), `HidesPreviewPane` (the view previews the selection in its own last column, so the preview pane steps aside as long as it is the active pane's view). Miller columns built from one virtualised `ListView` per column in a horizontal `ScrollViewer`; there is no Windows control for them.

- **Rules are Core's** (`ColumnLayout`, `ColumnPlan`, `ColumnWidths`; `ColumnLayoutTests`, 17, ported from the Mac): `Root` (the first column's folder stays while the pane is inside it), `Folders`, `ColumnPlan.Make(root, path, selection, selectionIsFolder)`, `PaneTarget` (the pane is in the folder of the deepest column that has a selection and selects what that column selects), `Matches`, `ColumnWidths` (one width per depth, 120 to 600, standard 220, saved in `settings\column-view.json`).
- **The model stays the truth.** `ColumnsView.Show()` draws a plan from the pane (`PaneChanged` / `SelectionChanged`); a user's selection in a column is turned back into a pane state through the same plan (`Choose`: `SetListedSelection`, or `NavigateAsync` with the selection). Rows that come and go under a list (`Replace`) are never read as the user's choice. The column of the pane's folder shows `context.Entries` (so rename, new folder and the clipboard see the same rows); every other column has a `DirectoryStore` subscription of its own, so **a change on disk reloads that column only** (`features.column-view.columns[].reloads`).
- **Keys:** Right on a selected folder goes into its column, Left goes back (the first column has nowhere to go), Up/Down/Home/End/Page keys are the list's, Enter opens, type-to-select is `TypeSelector` per column. A click on the folder already selected brings the pane back to it. A file shows the **preview column** (280 px: picture, name, kind, size, created, modified), thumbnail through `ThumbnailService`, icon until it arrives.
- **Widths:** a 9 px divider at each column's right edge (`column-divider:<depth>`, a RangeValue provider like the details list's grips); a drag changes that column, the widths are saved per depth.
- **Rename** is the `IRenameableView` seam (the name of any column's row, even one scrolled out sideways), **right-click** selects as the other views do and then asks `ContextMenus.RightClickAsync` (empty space of another column makes that folder the pane's), **drag out** is `FileDragSource` per column, **drop** goes onto the folder under the pointer, else into the column's own folder (`DropTargets`). A folder that vanishes under the columns is w_20's: the pane steps back and the columns follow.
- **Shared files touched (additive):** `DragDrop/FileDragSource.cs` and `ViewDrops.cs` (`Marquee` may be null: columns draw no rectangle), `DragDrop/DragDropFeature.cs` (`SiteOf` knows a folder shown in a column as an `entry:` target), `ContextMenu/ContextMenus.cs` (`RightClickAsync` is `internal`), `DetailsList/DetailsListFeature.cs` (Select all also in `column`).
- **Test state** `features.column-view`: `shown`, `hidesPreviewPane`, `root`, `pane`, `plan`, `columns[]` (`folder`, `followsPane`, `count`, `reloads`, `width`, `names`, `selected`, `message`, `hasFocus`), `preview` (`name`, `kind`, `size`, `created`, `modified`, `hasPicture`, `hasThumbnail`), `savedWidths`, `widthsSaved`. Tests: `W38_ColumnViewTests` (walk with arrows and preview, picture preview and one-column reload, widths dragged and remembered after a relaunch, type-to-select, rename and drop in columns, a folder vanishing).
- **Not built / hand checks:** the scroll position is not remembered through Back / Forward (no `IScrollStateful`); the stock `ListView` selection is slower than the details list on folders of tens of thousands of entries; the Ctrl+Shift+3 chord was picked next to Ctrl+Shift+1/2 and may need a look next to the gallery's (w_37).

## Gallery view (w_39: `Features/GalleryView`, Core `Gallery.cs`)

View id `gallery`, **View ▸ Gallery (Ctrl+Shift+8**, command `view.as-gallery`; Icons are Ctrl+Shift+2, Details Ctrl+Shift+6), a third toggle in the view switch. A big picture of the item on show, its **name** and **"type · size"** under it ("PNG image · 24 KB", a folder "Folder · 12 items") and under that a 90 px **strip of thumbnails** with the item on show in the middle. The preview pane is left as the user had it (`HidesPreviewPane` false).

- **Rules in Core** (`GalleryLayout`, `GalleryFocus`, `GalleryCaption`, 13 tests): the strip's left / right padding is `CenteringInset` so the first and last tile can be centred, `CenteredOffset` is the scroll offset that centres a tile, `Fit` is the big picture's frame (own proportions, never past one point per pixel for a decoded picture), `DecodePixels` the size to decode at (the frame in pixels, rounded up to 256 px steps, at most 3072), `Neighbours` the items prefetched. `GalleryFocus.PreviewItem` = the item last clicked / stepped to, else the anchor, else the last selected; `InitialSelection` selects the first item once per folder; `Replacement` is what gets selected when the item on show is deleted.
- **The strip is a `TileGridView`** (one row, horizontal scroll, no scroll bar; the icon view's `TileItem` / `TileList` / selection code, grey selection). A vertical wheel scrolls it sideways. Left / Right step (Shift extends from the anchor), Home / End / PageUp / PageDown, Up / Down do nothing, Enter / double-click opens, type to select (`TypeSelector`), tiles drag out and take drops (`ViewDrops`, with an inert marquee: a press beside the tiles draws no rectangle); the area round the big picture is a drop target for the pane's folder. **A click centres its tile only after the double-click time** (`GetDoubleClickTime`: moving the strip under the pointer would send the second click to another tile); keys and the model centre at once.
- **The big picture** (`GalleryPreviewLoader`): off the UI thread through a `LifoQueue` of 2, decoded by WIC **at the size it is drawn at** (orientation applied; images over 64 megapixels and every non-image type go to the shell thumbnail at that size instead of being decoded here — the Mac's limit is 120 MP, WIC's is lower), a 96 MB cache keyed by path + mtime + size + box in 256 px steps + scale. The previous picture stays up 140 ms before the big icon replaces it; folders, links and empty files show the big icon; the **next and previous items are prefetched** after the current one is on screen; **a load for an item the user already stepped past is cancelled** (`loader.cancelled`).
- **Rename** is on the caption (`IRenameableView`: `LocateName` first selects the item if it is not the one on show; the box is laid over the name text). **Right-click** on the big picture or beside the tiles is about the item on show (`ItemMenuTarget` in `Root.Tag`, honoured by `ContextMenus.Source()` — a small additive hook).
- **Test state** `features.gallery`: `shown`, `entries`, `selection`, `visibleTiles`, `tilesWithThumbnail`, `stripOffset`, `stripWidth`, `inset`, **`centerError`** (how far the item on show is from the strip's middle, px), `prefetched`, `workingSetMB`, `preview {content none|icon|picture|shell, path, frame*, pixel*, natural*, area*}`, `caption {name, detail}`, `loader {requests, cacheHits, decoded, shell, noPicture, cancelled, failed, inFlight, peakInFlight, waiting, cacheMB}`, `tiles[]`. Ids: `gallery.preview`, `gallery.name`, `gallery.detail`, `gallery.strip`, tiles `entry:<path>`. Test box `gallery.test` ("step right|left|end [n]", "bench-scroll", "scroll-to-end", "scroll-to-start", "select-all"). Env (only with `SE_E2E=1`): `SE_GALLERY_DELAY_MS` (every big-picture load waits this long, cancellably), `SE_GALLERY_BENCH_SPEED` (points per second of the scripted scroll, default 4000; the 5,000-image test uses 20000).
- **Not built:** dragging the big picture out (the strip's tiles drag), the Mac's QuickLook zoom source, sort commands on the strip.
- Tests: `W39_GalleryViewTests` (centring and stepping with real keys, the picture at the size drawn and the prefetch, fast stepping cancels, caption + rename, 5,000 pictures scroll). Screenshot `docs/screenshots/w_39-gallery.png`.

## Colour tags (w_40: `Features/Tags`, Core `Tags/`, Shell `Tags/TagFiles.cs`)

Ported from the Mac story T1 (Finder colour tags): the logic and the words, not the storage. Windows has no tags of its own, so these are
the app's, and **Explorer does not show them**.

- **Storage decision (made first).** A file's tags live in an **NTFS alternate data stream named `SuperExplorer.Tags` on the file or folder
  itself** (`TagFiles`, Shell: `CreateFile("<path>:SuperExplorer.Tags")`, `BACKUP_SEMANTICS` so a folder can be tagged too). The stream is
  UTF-8 text, one tag per line, `N<TAB>name` with N = 0 none, 1 gray, 2 green, 3 purple, 4 blue, 5 yellow, 6 red, 7 orange (`TagCodec`, Core;
  a bare line is a tag with no colour; **a stream that is not valid UTF-8 is "unreadable" and never rewritten**). Writing it changes neither
  the file's content nor its modified date. It travels with a rename or move on the same drive and with a copy made by Explorer's own engine
  (measured: `IFileOperation` copies the stream), and is lost by FAT / exFAT, a ZIP and most uploads — said so in the app, never hidden.
  **"Files tagged X" needs no walk of the disks**: the app keeps an index (`settings\tags.json`: tag name → paths, plus the colours it learned
  for named tags) filled as files are tagged or read. The index is only a lead: every path is read again before it is listed, and a file
  that lost the tag, or is gone, leaves the index. A file tagged by another program, or on a drive the app has never seen, therefore
  shows up in a list only once something has read it (a folder of it drawn in a list, or a tag edit).
- **A drive that cannot hold tags says so in a sentence** (`TagWording`): "“Backup (E:)” uses the exFAT file system, which can’t keep tags. Tags
  need a drive formatted as NTFS or ReFS." as a dialog under "The tags of “a.txt” can’t be changed."; the files that can be tagged still are.
  The check is the volume's `FILE_NAMED_STREAMS` flag (and the file system name for the wording), not a guess from the drive letter.
- **Pure rules in Core, tested** (`TagsTests`): `TagCodec`, `TagNames` (NFC + case-insensitive; control characters stripped; 100 chars),
  `TagEdit` / `TagEditOp` (add, remove, set, clear — a read-modify-write per file, so a tag the editor does not show survives),
  `TagCoverages` (all / some / none; **never "all" when some files' tags are not known** — a ⌘A of 100,000 files), `TagSuggestions`,
  `TagSidebar.Rows` (the seven colours, then the named tags in use, most files first, at most 12), `TagIndex`, `TagWriter.Apply` /
  `Restore` (undo writes back only a file that still holds what the edit left), `TagWording`.
- **`TagStore` (App, one per app)** is the one seam every view uses: `TagStore.For(services).Look(path)` → the file's tags (colours
  resolved), or null while the first read is on its way; `Changed(paths)` follows. Reads are batched (≤ 400) off the UI thread and happen
  **only for rows that are drawn**. `ApplyAsync(window, op, paths)` writes off the thread (one write lane for the whole app), updates the
  cache and index, registers one undo step and tells the failures. A copy or duplicate made in the app is read again (`Learn`); a rename or
  move rebases the cache and index through `FollowMoves.Register("tags", …)`; a trashed folder leaves them.
  **Never keep a `DispatcherQueueTimer` in a local variable** — it can be collected before it ticks (a read that never came was this).
- **Dots and the Tags column.** `TagDotsStrip` (a `Canvas`, ≤ 3 distinct colours overlapping, collapsed with no height while the file has
  none) sits at the end of a details row's name and in front of the size line of an icon tile; both views ask the store when a row / tile is
  drawn and again on `Changed`. The details list has a **Tags** column (`ListColumnId.Tags`, key `tags`, hidden by default, not sortable
  — as on the Mac; a saved layout from before the column keeps it hidden) that writes the names. A new view needs only those two calls.
- **Edit and read.** File ▸ Tags ▸ Red … Gray (checked while every selected file has it; choosing it adds, or takes it off when all have it),
  **Tags…** (`tags.edit`) and **Remove all tags** (`tags.clear`); the same lines are the right-click menu's **Tags** submenu (group `Extras`,
  order 45). The Tags… editor (`TagEditor`, a `ContentDialog`): a text box (Enter adds the typed name; one that matches a known tag takes
  its colour), and the list of tags to click with a check / dash / empty box; **a change is applied as it is made** (each one is its own
  undo step); Done only closes. Named tags in use are in the editor and the sidebar, not in the context submenu (a submenu line is a registered
  command; named tags are not).
- **Sidebar ▸ Tags** (order 40): the seven colours in Explorer-neutral order, then named tags in use, each with a coloured dot
  (`SidebarItem.TintRgb` / `Hollow` for a tag with no colour; `IsCurrent` highlights the row of the list the pane shows — all additive).
  A click shows **Files tagged X**.
- **"Files tagged X" is a pane state, not a view.** `PaneState.TaggedFiles` (Core `Tags/PaneTags.cs`) is the second overlay a pane can
  have besides a search; at most one is open (starting one ends the other). `TagPanes` (per window) puts the checked files into
  `PaneEntries.SetOverrideAsync`, so the list, icons, selection, Open, Copy, drag and the status bar work on them with no code of their own;
  a tag edit adds or removes a file at once. **Back, Esc (`tags.close`), the banner's ✕ and any navigation close it first**; the selected
  files that are directly in the folder stay selected, else the old selection comes back (`closeOverlay` rule shared with the search). The
  banner "Files tagged “Urgent” · 2 items" is a `PaneTops` strip; the session never saves a list's selection as the folder's.
- **Ctrl+Z.** A tag edit is no file operation (the journal has no op for it), so it registers a **foreign** step on the app's one history:
  `UndoStep.Foreign` (`ForeignUndo(wording, run)`, `JournalOp.Tags`), worded "Undo Add tag “Red”", "Undo Remove tag “Red”", "Undo Edit tags",
  "Undo Remove all tags". `UndoEngine.Apply` hands such a step to its owner; a file whose tags changed since is left alone and said so
  ("The tags of “a.txt” were changed since, so they were left alone."), and a step none of whose files still holds the edit drops out.
- **Shared files touched** (all additive): `JournalOp.Tags`, `UndoStep.Foreign` / `ForeignUndo`, `UndoEngine.Apply` (one line),
  `UndoWording.Action` / `Sentence`; `BrowserState` (`CanGoBack`, `GoBack`, `Navigate`, `Go` close a tag list), `PaneSearch.SetSearch`,
  `Session` (overlay selection), `BrowserModel` / `.Navigation` (`HasOverlay`); `ListColumns` (`Tags`, and a saved layout keeps new columns
  hidden); `DetailsListView(.xaml)`, `IconsView(.xaml)`, `SidebarBuilder`, `SidebarItem`, `SearchStore.End`, `GroupsStrip`,
  `LauncherController` (hidden while a tag's list is shown, as for a search). `W11` expects the new Tags line.
- **Test state** `features.tags`: `store` (`reads`, `batches`, `writes`, `rereads`, `undoRestores`, `files`, `told`, `failures`, `trace`),
  `sidebar` (rows with colour and `current`), `inUse`, `pane` (`tag`, `count`, `loading`, `banner`), `editor` (`open`, `title`, `field`, `rows` with
  `all | some | none`). The details list's `search.list.rows[]` has `dots` and `tags`; the icon view's tiles have `dots`. Test commands (inert
  without E2E): `tags.test.refuse-drive {prefix}` (every path under it behaves as on a drive that keeps no streams), `tags.test.flush`,
  `tags.test.forget-all`. Ids: `tags.editor`, `tags.editor.field`, `tags.editor.row:<name>`, `tags.banner`, `tags.banner.close`,
  `sidebar:tag:<name>`.
- **Not verified here (hand checks):** a real exFAT / FAT drive (mounting one needs administrator rights; the NTFS path is tested on real
  files and the "no streams" path through an injected check — `TagFiles.SupportOverride` — and the e2e `refuse-drive` stand-in; what the real
  volume check answers for FAT is only covered by the file-system-name rule `TagSupport.ForFileSystem`); ReFS; a network share; the tag dots
  with Windows high-contrast themes; how Explorer's own copy to another NTFS volume treats a stream on a very old Windows 10 build.

## Super Drop (w_44 to w_60)

Send files to the other computers on the network, Mac or Windows, with the same wire as the Mac app. The contract is `docs/superdrop/RULEBOOK.md`
and the vectors in `docs/superdrop/samples/*.json`; the plan, decisions and safety rules are `windows_tasks/superdrop_brief.md`. What each task
has and has not is in `windows_tasks/README.md`; what only a person can check is `windows_tasks/superdrop_hand_checks.md`.

### What the user has

- **Go ▸ Super Drop (Ctrl+Shift+R)**, or the sidebar row: a tab with this PC in the middle and the computers found around it (picture, name, system, short ID), as a map or a list, plus a History page. Nothing runs, listens or announces until it was opened once.
- **Send files… / Send folder…** on a computer (its menu, the right-click menu, the File menu, a drop on its sidebar row, node or map, the Drop Stack's Send menu, the palette). The other side gets a card (or a toast with Accept / Decline) and answers; a file or a whole tree is one transfer with progress, speed, time left and Cancel on both sides. It arrives in the receive folder, checked, marked as downloaded (`Zone.Identifier`, `ZoneId=3`), never over another file, undoable with Ctrl+Z.
- A broken line pauses the transfer and it continues by itself; quitting is a pause too; after 24 hours without contact: Try again or Remove.
- **Trust** (the same six digits on both screens, both press "They match"), block, "Accept without asking" per trusted computer. **Who can see this PC** (Everyone here / Only computers I trust / Nobody) per network; a Public network starts as Nobody. A folder of your choice for received files. Name and colour of this PC.
- Drag computers on the map or move them with the keyboard; a trusted computer that left stays grey with "Last seen". "Don't see a computer?" shows the checklist (running, firewall, network, VPN, visibility, found, versions), **Connect to a computer by address…** adds one by typing it.
- Optional: receive while Super Explorer is closed (tray helper), Bluetooth to arrange the map by distance, share this PC's Wi-Fi with a trusted computer next to it (see the hand checks for what is unverified).

### Architecture

| Layer | Folder | Holds |
|---|---|---|
| Core (pure) | `SuperExplorer.Core/SuperDrop` | the rules, no sockets and no UI: ids, hello / TXT, identicon, frames and messages, send / receive machines (events in, actions out), names, paths and list, Mac data, pairing, resume records, trust and admission, visibility, versions, typed addresses, arrangement, history, checklist, signal / ranging / layout, share crypto, pass-on, the stand-in air for tests |
| Shell (no UI framework) | `SuperExplorer.Shell/SuperDrop` | `SuperDropEngine` (one per process: listener, sessions, per-computer queue, resume, connect), `SuperDropIdentity` (key), TLS (`SuperDropTls*`), transports (`SuperDropDnsSdTransport`, `SuperDropDirectoryTransport` for tests), `SuperDropWalker` / `SuperDropTreeWriter` / `SuperDropFinisher` (disk), probes (`SuperDropProbes`, `SuperDropAdapters`), `Radio/` (Bluetooth, Wi-Fi, stand-ins), `Helper/` (tray, hand-over files) |
| App | `SuperExplorer.App/Features/SuperDrop` | `SuperDropService` (peers, trust, arrangement), `SuperDropExchanges` (the engine's options and the question / transfer UI), the map, list and history views, notifications, settings, send-anywhere, the checklist; `Near/` (Bluetooth, Wi-Fi share, pass-on); `Helper/` (the helper's role) |

- **The engine** (`SuperDropEngine`, `SuperDropEngineOptions`) is the one thing the app and the tray helper both make. It is given identity, name, endpoints by ID, admission, trust, receive folder, clock and capabilities, and offers `Send`, `Cancel`, `Answer`, pairing presses, `StartTrustAsync`, `ConnectAsync`, `PauseAllAsync`, `TryAgain` / `Remove`. `SuperDropIncoming` / `SuperDropOutgoing` are observable with one `Changed` event; the first answer to a question wins. A capability goes into the hello only when it is complete (`pair:1`, `resume:1`; `lines` is not said). A callback of the options that throws falls back to a safe value and an event handler that throws is caught and logged, so a transfer always ends in a sentence.
- **Sessions** run one loop each (posted closures), a reader task and a ticker; the file data path is read-ahead on the sender and write-behind on the receiver (`SuperDropFinisher`: files up to 256 KiB are kept in memory and hashed, written and dated by workers).
- **Receiving records** (§13): the working folder `.se-…` holds `.list.json` and `.resume.json`; the sender keeps `<user data>\superdrop\outgoing\<id>.json`; finished ids are in `finished.txt`. A record never names a file finished before its data is on disk and its hash is checked: the half-written file is flushed, `SuperDropTreeWriter.MakeFinishedDurable()` flushes the files finished since the last record (in parallel, at most about once a second), then the record is written; a cut line waits for the workers before the last record; `saved` is sent only after every worker finished without error.
- **The helper** is a role of the app's own exe (see "The tray helper" below); it makes its own engine, with `AnswerUnknownResumeAsLater` on (a resume for a transfer it does not hold gets `later`, not `unknown`, §13.8).

### Seams for the rest of the app

- **Panes.** `PaneViewModes.SuperDrop` ("superdrop") is the map. `PaneState.IsTerminal` is the question about shells, `ListsFolder` the one about folders (false for a terminal and for the map), `IsSuperDrop` the map, `Title` what a tab says. `PaneViewModes.IsFolderView(mode)` is true for the modes a folder can be shown in: "New tabs start in", the remembered view of a folder and a new tab copy only those. A folder question asked of the map goes to the file pane beside it (`BrowserModel.FilePane`, like a terminal's); with none, the map becomes the list of its folder again. The session keeps the mode. The preview pane stays away while the map is active; dropping files on its tab does nothing.
- **Transfers.** `TransferCenter.BeginExternal(key, ExternalState, cancel?, weight)` gives an `ExternalTransfer` (`Update`, `Stay` = over or on hold, stays until `Dismiss`): shown at once, outside `TransferLanes`, buttons from `ExternalState.Actions`, Cancel tells its owner. `SetQuestion(key, make)` / `RemoveQuestion(key)` put a question at the top of the list (the button shows a question glyph when nothing else runs). `AddPauseHook` is called where the last window closing cancels file transfers (external rows are not cancelled). Wording: `TransferText.Speed`, `ProgressLine(done, total, speed, timeLeft)`, `Overall`. Test state `features.transfers.external|questions|ringFraction|log`; test command `transfers.e2e-external`.
- **Journal.** `JournalOp.Receive`: the top-level items of one transfer, one creating step ("Undo Receive of “x”" / "of N items").
- **E2EKit.** `SuperExplorerApp.LaunchManyAsync / WithAppsAsync(AppLaunch[])` takes all slots at once or none (`SlotLock.AcquireManyAsync`: never waits holding a part); each app has its own home, user data and `Env`.

### The tray helper (w_56, w_59)

`SuperExplorer.exe --superdrop-helper` receives files while the app is closed: no window, no WinUI, a tray icon with a menu (questions with Accept / Decline, Open Super Explorer, Super Drop settings, Turn off). It exists only when the person turns on Settings ▸ Super Drop ▸ "Receive files when Super Explorer is closed" (off by default), which writes the helper's own value (`Super Explorer Super Drop`) in the current user's Run key. Hand-over is three exclusive lock files in `<user data>\superdrop\` (`app.lock`, `announcing.lock`, `helper.lock`; Windows drops them with the process) plus a named event; the app has priority and the helper stops its transport before it releases `announcing.lock`. Under `SE_E2E` the Run key is the file `e2e-helper-run.json` and the helper has its own pipe (`SE_E2E_SOCKET`; an app passes `SE_SUPERDROP_HELPER_PIPE` on to the helper it starts). The uninstaller's `--remove-folder-handler` removes the value and asks the helper to leave. The helper's radio watch, signal window and cache (w_59) are in `Features/SuperDrop/Helper` (`SuperDropHelperController.Watch.cs`, `SuperDropReadyInBackground.cs`) and `Core/SuperDrop/SuperDropBackground.cs`.

### Variables and seams for tests

Every `SE_SUPERDROP_*` variable is honoured only with `SE_E2E=1`; a release build ignores them all. Under e2e nothing real is touched: no DNS-SD, no listener outside loopback, no radio, no Wi-Fi change, no toast, no Run key, no Downloads folder of the user.

| Variable | Does |
|---|---|
| `SE_SUPERDROP_NETWORK_DIR` | a shared folder is the network (`SuperDropDirectoryTransport`: a file per computer, a real TLS listener on loopback); without it an e2e app uses the silent transport |
| `SE_SUPERDROP_NAME`, `SE_SUPERDROP_HARDWARE_ID` | the computer's name; the hardware identity (two apps with one identity file and different ids are a clone) |
| `SE_SUPERDROP_NETWORK_ID` | the network this PC is on (`a,b` several, `pending`, `offline`); a file in the user data changes it at run time |
| `SE_SUPERDROP_NOTIFICATIONS` | the stand-in notifier's permission: allowed, denied, notdetermined |
| `SE_SUPERDROP_ANSWER_TIMEOUT_MS`, `_PAIRING_MS`, `_CONTACT_LIMIT_MS`, `_ROW_SECONDS` | shorten the 120 s question, the 2 minute pairing, the 24 h "no contact", the 8 s wait for a cached computer's address |
| `SE_SUPERDROP_FREE_BYTES`, `_MAX_FILE_BYTES` | the free space and the biggest file the receive volume takes |
| `SE_SUPERDROP_DEFAULT_PORT` | the port tried first instead of 45871 |
| `SE_SUPERDROP_BLUETOOTH_DIR`, `_AT`, `_STATE`, `_RANGE` | the stand-in radio: a shared folder is the air, this PC's place `x,y` in metres, the adapter's state (`poweredOff`, `unauthorized`, `unsupported`, `listenOnly`), how far it reaches |
| `SE_SUPERDROP_WIFI_DIR`, `_SHARE_HANDSHAKE_MS` | the stand-in Wi-Fi (`networks\<ssid>.json`); how long a share channel may take to finish its handshake |
| `SE_SUPERDROP_BT_DUTY_MS` | the helper's Bluetooth duty `burst:period` in ms (default 2 s in every 30 s) |
| `SE_SUPERDROP_HELPER_PIPE` | the helper's own pipe under a test (the app passes it on to the helper it starts) |
| `SE_REAL_MDNS=1` | opt-in only: `SuperExplorer.exe --superdrop-real-check <user data> [seconds]` runs the real DNS-SD composition for a throwaway identity |

Test state is `features.superdrop` (map, peers, incoming / outgoing, trust, visibility, bluetooth, shareWifi, ready, helper).

### How to test

- **Unit** (`.\build.ps1 test`): `SuperExplorer.Core.Tests/SuperDrop*Tests.cs` (every sample file is read from the repository and must run all its vectors), `SuperExplorer.Shell.Tests/SuperDrop*` (TLS, identity, DNS-SD logic, tree writer, walker, probes, directory transport, composition).
- **Engine**: `dotnet test SuperExplorer.Shell.Tests --filter "FullyQualifiedName~SuperDropEngine&FullyQualifiedName!~Bench"`. Two or three real engines in one process over real TLS on loopback, real files in throwaway folders, a raw hostile peer (`RawPeer`), a `LineProxy` that cuts and restores a line, a restart over the same folders, and a simulated kill (`CrashAndRestartAsync`). Includes 24 random cuts of one big file plus 80 small ones with the records read right after each cut.
- **Several apps**: `.\build.ps1 e2e -Filter "FullyQualifiedName~W45"` (and W44, W46, W47, W50, W52 to W59): real copies of the app, each with its own home, user data and `SE_SUPERDROP_*`, taking all their slots or none (`SuperExplorerApp.WithAppsAsync`).
- **The opt-in real check**: `SE_REAL_MDNS=1`, `W44_RealMdnsCheckTests` (two real processes find each other over the system's DNS-SD).
- **The bench**: `SE_BENCH=1` with `SE_BENCH_ONLY=floor|big|small|mid` and `-c Release`, `--filter FullyQualifiedName~SuperDropEngineBench`: the disk floor (the same file operations with no network), one 1 GiB file, 10,000 files of 2 KiB and of 100 KiB.

### Decisions that differ from the Mac, and why

- **TLS 1.3 is BouncyCastle** (managed, MIT): Windows 10's `SslStream` cannot do TLS 1.3 (measured on 19045). TLS 1.3 only, ALPN `superdrop/1`, both certificates checked; no 1.2 fallback.
- **DNS-SD through windns.h, one registration per road adapter**, each with its own IPv4: a registration on every interface publishes an A record for each address including Hyper-V's, and a Mac may try one nobody can reach. Browsing uses the PTR with its SRV / TXT / A records, and resolves explicitly per road interface (never "any").
- **No lines and no roads yet (w_51):** one line per transfer; `lines` is not said in the hello, so a Mac sends over one line. The best road is used (cable before Wi-Fi) and the map says which.
- **Networks come from Windows** (Network List Manager); roads and addresses only from adapters with a gateway (a real cable without one counts), never the Hyper-V / WSL switches. The person's choice is kept by the §16.5 fingerprint; the Public / Private category only gives the default of a network not in the list.
- **The identity** is `<user data>\superdrop\identity.json`, the private scalar protected with DPAPI (current user), the hardware identity beside it in clear; the Mac's Keychain is not used.
- **The tray helper is a role of the same exe** (`--superdrop-helper`), started from the current user's Run key, not a second program.
- **`win` in the hello**: the Mac app reads and sends `mac` or `win` (`SuperDropOS`); the line's hello says `win`, and `windows` is also read (`SuperDropPeerOs.Canonical`). The rule book says so now.
- **Receiving**: names by §11's Windows column; what Windows cannot apply of a Mac file (permissions, tags, resource data) is kept in the stream `superdrop.mac` (dates, hidden and read-only are applied); a link arrives as an empty file with that stream; never written through a reparse point.

### Gotchas found building it

- **Hyper-V and WSL adapters** look like Ethernet and carry addresses nobody else can reach; they are neither roads, addresses nor networks (`SuperDropAdapters`: name, description, type, MAC prefix 00-15-5D). A resolve on "any" interface answers on a Hyper-V one about nine times in ten.
- **Single instance race:** a launch that finds the old copy still closing waits for the place (up to 15 s) instead of opening a second app; the helper's state has one owner (one lock) because two threads read it.
- **Theme brushes:** a brush looked up in code answers the app's theme, not the pinned theme of the window (a dark window with light text), so the map writes Windows' own light and dark values out (`SuperDropLook`).
- **Durable before record:** a resume record that names a file as finished must come after the file's data and dates are on disk; a per-file fsync cost 3 ms a file (33 s for 10,000 small files), so files are remembered and flushed together just before a record, and a locked (read-only) file is flushed with its flag lifted for that moment.
- **Resolve per interface** (see DNS-SD above), and **a Windows firewall question is raised by the first listen**: it is expected when Super Drop is first opened (not seen on a clean machine here); a declined question leaves a block rule for the exe, which the checklist reads (`SuperDropProbes`).
- **The bench**: the engine's cost per small file is about two to three times the same operations on the plain disk; see `windows_tasks/README.md` for the numbers measured.
