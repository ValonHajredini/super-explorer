# Super Explorer — vertical slices

Super Explorer is the native macOS successor of **Hap** (the Electron app in
`/Users/valonhajredini/Documents/Projects/Home/FileExplorer`, GitLab `hap-file-explorer`, now frozen). It gets
**every feature Hap has** — the logic and the UX, never the code: read the Hap stories named under each slice
(Hap's `docs/plan/slices.md`, `docs/plan/status.md`, its code and e2e specs) for what the user sees, the copy,
the edge cases and the decisions already taken, then build it the native way. Never translate TypeScript line
by line.

**Native first, Liquid Glass.** Super Explorer must blend in with macOS: stock AppKit/SwiftUI controls, the
Liquid Glass toolbar and floating sidebar, system colours, SF Symbols, Finder's menus and shortcuts. Where macOS
already does something (Quick Look, drag images, spring-loading, window tabs, Finder tags, NSWorkspace, PDFKit,
AVKit, the share sheet, state restoration), use it instead of rebuilding Hap's version. The artboards in
`docs/design/` give layout and content; macOS gives the style.

Every story is a **vertical slice**: when it is done a user can do something new in the running app.
Waves: a wave's stories run in parallel git worktrees (`../SuperExplorer-worktrees/<id>`) and only depend on
earlier waves. Each story lists its **lane** (the feature folders it owns) so parallel stories never collide.

---

## Wave 0 — walking skeleton

### S0.1 · Open Super Explorer and browse your folders
*Partly a foundation story (it also lays the structure every slice uses: feature auto-discovery, the registry,
the test driver) — but it ends in something a user can exercise.*
- One window like the Main artboard: Liquid Glass toolbar (back / forward / up, folder name), floating sidebar
  (Favorites), the file list (Name with real icons, Date Modified, Kind, Size), a status bar ("12 items").
- Double-click opens folders / files (packages like `.app` open, never entered); the list updates itself when
  files change; hidden files hidden; light / dark follow macOS; `make app` builds `dist/Super Explorer.app`.
- Hap reference: S0, E14.2, E12.1 (bundle), Q2.0 (a file that appears as the folder opens is never missed),
  Q2.1 (packages are files).

---

## Wave 1 — the core explorer

### N1 · Back, forward, up and the path bar
- ⌘[ ⌘] ⌘↑ (+ toolbar, mouse back/forward buttons, two-finger swipe); Back/Forward restore the scroll position
  and selection; Up selects the folder you came from. A path bar (`NSPathControl`) — click a crumb, right-click
  for the folder's menu; ⇧⌘G / ⌘L to type or paste a path with completion, Enter goes exactly where you typed.
- Lane: `Features/Navigation`, `Features/PathBar`. Hap reference: E1.1, E1.2, P2 (swipe), P3, Q2.12.

### N2 · Tabs and windows that come back
- ⌘T opens a native window tab at the current folder, ⌘W closes it, ⇧⌘[ / ⇧⌘] / ⌃Tab switch; ⌘N a new window;
  each tab keeps its own history, selection and view. Quit and relaunch: every window and tab is back with its
  folder, size, place (full screen too); an unplugged display is handled.
- Lane: `Features/Tabs`, `Features/Windows`. Hap reference: E1.5, E14.1, E14.4, Q2.8.

### L1 · A list you can sort, read and select fast
- Click any header to sort (again = reverse; Name / Date / Kind / Size, Finder order), resize columns (double-click
  a divider fits), reorder and hide columns from the header's menu; a cut-off name shows in full in a tooltip.
- Click / ⌘-click / ⇧-click / ⌘A / arrows / Page Up / Page Down / Home / End; type a name to jump (accents
  ignored: "resume" finds "Résumé"); drag from empty space to select a range; ⌘↓ opens. Sort and column
  choices are remembered per folder.
- A 100,000-file folder shows its first rows in well under a second and scrolls without a hitch.
- Lane: `Features/ListView`. Hap reference: E1.3, E1.4, Q2.6 (accents), Q2.7, E13.1, E1.8.

### V1 · Icon view with real thumbnails
- ⌘1 / the view switch: a grid of icons with Quick Look thumbnails that keep their shape, item counts under
  folders, an icon-size slider, drag a rectangle to select, keyboard navigation in 2-D; layout like the
  GridView artboard. The view choice is remembered per folder.
- Lane: `Features/IconView`, `Features/Thumbnails`. Hap reference: E3.1, Q2.3, E1.8, P3 (grid header).

### V2 · Column view
- ⌘3: Finder-style columns, ← / → move between columns, a preview column for a selected file, columns resize;
  ⌘2 is the list. Lane: `Features/ColumnView`. Hap reference: E3.2.

### P1 · The preview pane: folders, images and file info
- ⇧⌘P shows a preview pane on the right like the Preview artboard: an image (fit / zoom, dimensions), a folder
  card (items, size), and for anything else the info card (icon, kind, size, dates, where). One steady width,
  resized by dragging its edge and remembered. Preview renderers plug in by registry (Wave 2 adds kinds).
- Lane: `Features/Preview`, `Features/PreviewImage`. Hap reference: E4.1, Q2.2, Q2.9 (info card polish).

### F1 · Copy, cut, paste, duplicate, rename, new folder / file, trash
- ⌘C / ⌘X / ⌘V (⌥⌘V = move, as in Finder) through the system pasteboard — works both ways with Finder; names
  are never overwritten ("Report 2.pdf"); a cut item looks dimmed until pasted. ⌘D duplicates ("name copy").
  ⇧⌘N new folder and ⌥⌘N new text / Markdown file, both in rename mode. Enter / slow click / File ▸ Rename
  renames in place (the extension left out of the selection). ⌘⌫ moves to the Trash with the system sound.
  Copies keep everything Finder keeps (tags, extended attributes, dates, permissions). Failures say why.
- Lane: `Features/FileOps`, `Features/Clipboard`. Hap reference: E2.1, E2.2, E2.8, E2.12.

### SB1 · Sidebar: your Favorites, Locations and disk space
- Favorites you pin: drag a folder in, ⌃⌘T, reorder by dragging, remove from the right-click menu; a pin whose
  folder is missing is dimmed. Locations lists the Mac and every volume with an eject button; the disk card at
  the bottom shows used / free like the Main artboard. Sections can collapse.
- Lane: `Features/Sidebar*`, `Features/Volumes`. Hap reference: E15.1, E10.1, P1 (drives), P5.

---

## Wave 2 — previews, search, drag and drop, undo

### P2 · Preview text, code and Markdown
- Code with syntax colours and line numbers, plain text, Markdown rendered (headings, lists, task lists, tables,
  code blocks, quotes; no scripts, no remote content) with a Rendered / Source switch.
  Lane: `Features/PreviewText`. Hap reference: E4.2.

### P3 · Preview PDFs
- PDFKit: page thumbnails strip, "Page N of M", find in the PDF, zoom; like the Preview artboard.
  Lane: `Features/PreviewPDF`. Hap reference: E4.8.

### P4 · Preview HTML and look inside ZIP archives
- HTML in a locked-down web view (no JavaScript, no network, readable on dark). A ZIP lists its contents without
  extracting; Extract Here / Extract To… (never overwrites).
  Lane: `Features/PreviewHTML`, `Features/Archives`. Hap reference: E4.3, E4.6, Q2.9.

### P5 · Preview spreadsheets
- XLSX / XLS / ODS / CSV as a table with sheet tabs and the formulas' values. Lane: `Features/PreviewSheet`.
  Hap reference: E4.4.

### P6 · Preview video and audio
- AVKit player for video and audio (AIFF too), sound on hover where Hap had it, poster frame.
  Lane: `Features/PreviewMedia`. Hap reference: E4.5, Q2.9.

### Q1 · Quick Look with Space
- Space opens the system Quick Look panel for the selection, ← / → step through files, Space / Esc closes.
  Lane: `Features/QuickLook`. Hap reference: E4.7.

### D1 · Drag and drop like Finder
- Drag files onto folders, the other pane, tabs, sidebar items and into Finder / Mail / any app; drag in from
  Finder (copies); ⌥ copies, other volumes copy; the real drag image with a count badge; folders spring open
  when you hold over them (folders, crumbs, tabs, sidebar); dropping where the items already are does nothing.
  Lane: `Features/DragDrop`. Hap reference: E2.3, E2.9, E2.11, D3.

### S1 · Search this folder and below
- ⌘F: the toolbar search field searches as you type by name (accents ignored), scope This folder / This folder
  and below / This Mac (Spotlight), results like the Search artboard with their folders; Esc / Back returns to
  the folder. Lane: `Features/Search`. Hap reference: E5.1, E5.2, Q2.6, Q2.9 (Back closes search first).

### S2 · Search inside files and filter the results
- "Name and contents" search, filters by kind / date / size, the scope bar like the Search artboard.
  Lane: `Features/SearchContents`. Hap reference: E5.3.

### T1 · Colour tags
- Finder tags as dots (two dots when a file has two), set from right-click ▸ Tags ▸ (checkmarks) and Tags…;
  the sidebar Tags section lists every file with a tag. Lane: `Features/Tags`. Hap reference: E11.1, E11.2,
  Q2.9, Q2.11.

### U1 · Undo and redo every file operation, and follow moved folders
- ⌘Z / ⇧⌘Z undo and redo copy, move, rename, new folder / file, duplicate, trash (put back from the Trash),
  compress, extract — Edit ▸ Undo says what ("Undo Move of 3 Items") and is dimmed when there's nothing; one
  history for the app. A renamed or moved folder is followed by tabs, Favorites, groups, the Drop Stack and
  launcher sets. Lane: `Features/Undo`, `Features/FollowMoves`. Hap reference: E2.4, E2.5, P4, Q2.11.

### TR1 · A big copy shows its progress and can be cancelled
- Copies and moves that take more than a moment show a progress card (bar, "1.2 GB of 4.8 GB — about 2 min
  left", current file, Cancel); several transfers run side by side unless they touch the same folders; a cancel
  leaves no half file; quitting mid-copy cancels cleanly. Lane: `Features/Transfers`. Hap reference: E2.10.

### C1 · The right-click menu like Finder's
- Open, Open With ▸ (the apps macOS lists, default first, Other…), Open in New Tab / Window, Show Package
  Contents, Get Info, Rename, Duplicate, Compress, Share, Copy, Paste, Copy Path, Tags ▸, Move to Trash — in
  Finder's order and grouping; the background menu has New Folder / New File / Paste / view options; aliases
  and symlinks show their arrow badge and resolve. Lane: `Features/ContextMenu`, `Features/OpenWith`.
  Hap reference: Q2.11, E16.1, Q2.1.

---

## Wave 3 — Hap's own ideas and the rest of the Mac

### SP1 · Split the window into up to four panes
- Split right / down / four (toolbar + View menu), jump between panes from the keyboard, drag the gaps (keyboard
  too, remembered per tab), drag files between panes, each pane its own folder and view like the SplitView
  artboard. Lane: `Features/SplitView`. Hap reference: E9.1, E9.2, E9.3.

### LB1 · "Open here" launcher bar
- A bar of apps (Terminal, VS Code, Xcode…) that open the current folder (⌥1–⌥9); choose the apps per folder
  like the LauncherSetup artboard; apps show only where they fit (an Xcode project…); custom commands.
  Lane: `Features/Launcher`. Hap reference: E6.1, E6.2, E6.3, Q2.11.

### G1 · Groups of folders
- Make a group of folders (right-click ▸ New Group, or ⌘-drag a folder onto a folder), see it above the list,
  open it Android-style like the GroupOpen artboard; groups hide the folders they hold.
  Lane: `Features/Groups`. Hap reference: E7.1, E7.2, E7.3.

### DS1 · Drop Stack
- Collect files from many folders in the Drop Stack (drag in, right-click ▸ Add to Drop Stack), then drag or
  move / copy the whole stack at once, like the DropStack artboard. Lane: `Features/DropStack`.
  Hap reference: E8.1, E8.2, D3.

### TM1 · A terminal inside the window
- ⌃` / right-click ▸ Open Terminal Here opens your real shell in a pane on the right (light / dark, your
  prompt, history and aliases); files dropped on it type their quoted paths.
  Lane: `Features/Terminal`. Hap reference: E19.1.

### TM2 · The terminal and the files follow each other; several terminals; asks before closing a busy one
- `cd` in the terminal moves the file pane and the other way round ("Follow folder"); several terminals per
  window, ⌃` toggles; closing a pane / tab / window / ⌘Q while a command runs asks "Close the terminal?".
  Lane: `Features/Terminal`. Hap reference: E19.2, E19.3, E19.4.

### I1 · Get Info
- ⌘I: kind, size (folders counted live), where, dates, dimensions, tags, owner, permissions, default app —
  like Finder's Get Info. Lane: `Features/GetInfo`. Hap reference: E16.2, Q2.9.

### I2 · Share, compress and rename many
- Share ▸ (system share picker: AirDrop, Mail, Messages…) from right-click, File and the preview; Compress makes
  a ZIP next to the items; Rename many items at once (replace text, add text, format with numbers) with a live
  preview. Lane: `Features/Share`, `Features/Compress`, `Features/BatchRename`. Hap reference: E18.1, E2.6, E2.7.

### K1 · The command palette
- ⌘K: every command with its shortcut, Favorites, recent folders and open tabs, fuzzy matched.
  Lane: `Features/Palette`. Hap reference: E17.1.

### K2 · Settings (⌘,)
- A native Settings window: where new windows / tabs open, show hidden files, default view, sidebar sections.
  Lane: `Features/Settings`. Hap reference: E14.3.

### FS1 · Folder sizes
- A selected folder's size in the status bar, preview and Get Info (computed in the background, live); View ▸
  Show Folder Sizes (⌥⌘S) fills the list's Size column and sorts by real size.
  Lane: `Features/FolderSize`. Hap reference: E10.2, E10.3.

### R1 · Feels at home: open from outside, permissions, a folder that vanishes
- Folders dropped on the Dock icon, `open -a "Super Explorer" <folder>` and Finder ▸ Open With open as new tabs;
  permission prompts explain themselves; a folder you may not read says so in plain words with "Open Privacy
  Settings"; a folder deleted under you steps back to its parent (or follows it if renamed).
  Lane: `Features/OpenFromOutside`, `Features/Access`. Hap reference: E14.5, Q2.4.

### R2 · Ship it
- `make dmg` builds a DMG with the app and an Applications link; About window, version, icon; the README says
  how to install and what Super Explorer does. Lane: `scripts/`, `README.md`. Hap reference: E12.1.
