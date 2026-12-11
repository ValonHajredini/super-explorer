# Super Explorer — vertical slices

Super Explorer is the native macOS successor of **Hap** (the Electron app in
`/Users/valonhajredini/Documents/Projects/Home/FileExplorer`, GitLab `hap-file-explorer`). Same product,
same design (`docs/design/`, 9 artboards), rebuilt in **Swift with SwiftUI + AppKit** so it feels and
performs like a first-party Mac app — **native macOS look with Liquid Glass** (glass toolbar, floating glass sidebar,
glass controls, system colours, SF Symbols). The artboards give layout and content; macOS gives the style.

Every story below is a **vertical slice**: a user can do something new in the running app when it is done.
Each story names the **Hap reference** — the Hap story whose behaviour, copy and edge cases it ports. Read
that story in Hap's `docs/plan/slices.md`, its code and its e2e spec before building; Hap is the
specification, the native app may do better where macOS gives it for free (real Quick Look, real drag
images, Finder tags, NSWorkspace, PDFKit, AVKit, spring-loading, window tabs…).

Waves: a wave's stories run in parallel in git worktrees (`../SuperExplorer-worktrees/<id>`). A story only
depends on stories of earlier waves.

---

## S0 · Walking skeleton — Wave 0 (foundation)

### S0.1 · Open Super Explorer and browse your folders
*Partly a foundation story (it also lays the project structure every later slice uses) — but it ends in a
slice a user can exercise.*
- Launch Super Explorer: one window like the Main artboard — sidebar (Favorites: Home, Desktop, Documents,
  Downloads, Applications), toolbar (back / forward / up, path title, view switch placeholder), the file list
  (Name, Date modified, Kind, Size; folders and files with their real icons), status bar ("12 items").
- Double-click a folder to open it; double-click a file to open it in its default app; the sidebar
  navigates; the list updates by itself when files change on disk; hidden files are hidden.
- Dark mode follows macOS. The app builds into `dist/Super Explorer.app` (ad-hoc signed) with an icon.
- Hap reference: S0, E1.1 (basics), E12.1 (app bundle), E14.2 (dark mode).

---

## Wave 1 — the core explorer

### N1 · Back, forward, up and the path bar
- ⌘[ ⌘] ⌘↑, toolbar buttons, mouse back/forward buttons and two-finger swipe; a breadcrumb path bar
  (click a crumb, right-click for the folder menu), ⌘L / ⇧⌘G to type a path with completion; Up selects the
  folder you came from. Hap reference: E1.1, E1.2, Q2.12.

### N2 · Tabs and windows
- ⌘T new tab at the current folder (native macOS window tabs), ⌘W, ⌘N new window, ⌘⇧[ ⌘⇧]; tabs and windows
  come back after relaunch with their folders, size and position. Hap reference: E1.5, E14.1, E14.4.

### L1 · A list you can sort and select
- Click headers to sort (Name / Date / Kind / Size, folders first option), resize and reorder columns,
  click / ⌘-click / ⇧-click / ⌘A / arrows / Page Up/Down / type-to-select (accents ignored), Enter to rename,
  ⌘↓ to open; a 100,000-file folder opens instantly and scrolls smoothly. Hap reference: E1.34, E13.1, Q2.7.

### V1 · Icon view with real thumbnails
- ⌘1 / view switch: a grid of tiles with Quick Look thumbnails (keeping their shape), a size slider, the
  selection rectangle, group headers like the GridView artboard. Hap reference: E3.1, Q2.3, E1.8.

### V2 · Column view
- ⌘3: Finder-style columns (NSBrowser-like) with a preview column for a selected file. Hap reference: E3.2.

### P1 · Preview pane for images and folders
- ⇧⌘P toggles a right preview pane like the Preview artboard: folder card (items, size), image preview
  with zoom, file info (kind, size, dates, where). One stable width, resizable by its edge.
  Hap reference: E4.1, Q2.2.

### F1 · Copy, cut, paste, rename, new folder, trash, undo
- ⌘C / ⌘X / ⌘V (system pasteboard — Finder interop both ways, never overwrite: "name 2"), F2 / Enter
  rename in place, ⇧⌘N new folder, ⌥⌘N new text file, ⌘D duplicate, ⌘⌫ move to Trash, ⌘Z / ⇧⌘Z undo
  every one of them; tags and metadata kept on copy. Hap reference: E2.1, E2.2, E2.8, E2.4, E2.12.

### SB1 · Sidebar: Favorites you pin, Locations, disk space
- Drag a folder to Favorites or ⌃⌘T to pin it, reorder, remove; Locations lists volumes with free space and an
  eject button; the disk card at the bottom like the Main artboard. Hap reference: E15.1, E10.1.

---

## Wave 2 — previews, search, drag and drop

### P2 · Preview text, code and Markdown
- Code with syntax colours and line numbers, Markdown rendered (headings, lists, tables, code, task lists)
  with a Rendered / Source switch. Hap reference: E4.2.

### P3 · Preview PDF, HTML, video, audio, spreadsheets, archives
- PDFKit with page thumbnails and find; HTML in a locked-down web view (no scripts, no network); AVKit for
  video/audio (incl. AIFF); CSV/XLSX as a table; ZIP contents listed. Hap reference: E4.3–E4.6, E4.8, Q2.9.

### Q1 · Quick Look with Space
- Space opens the system Quick Look panel for the selection; arrows move through files. Hap reference: E4.7.

### D1 · Drag and drop like Finder
- Drag files onto folders, other panes, tabs, the sidebar, Finder and other apps (real drag images, ⌥ copies,
  cross-volume copies), drag in from Finder; spring-loaded folders. Hap reference: E2.3, E2.9, E2.11.

### S1 · Search this folder and below
- ⌘F: search by name as you type (accents ignored), scope This folder / Whole Mac (Spotlight), name +
  contents; results like the Search artboard; Esc returns. Hap reference: E5.1–E5.3, Q2.6.

### T1 · Colour tags
- Finder tags shown as dots, set from the context menu (Tags ▸) and ⌘-number; sidebar Tags list every file
  with a tag. Hap reference: E11.1, E11.2.

---

## Wave 3 — Hap's own ideas

### SP1 · Split the window into up to four panes
- Split right / down / four, ⌘1–⌘4 to jump, drag the gaps, drag files between panes. Hap reference: E9.1–E9.3.

### LB1 · "Open here" launcher bar
- A bar of apps (Terminal, VS Code, Xcode…) that open the current folder (⌥1–⌥9), per-folder sets that fit
  the project, set up like the LauncherSetup artboard. Hap reference: E6.1–E6.3.

### G1 · Groups of folders
- Make a group of folders (⌘-drag folder onto folder), open it Android-style like the GroupOpen artboard.
  Hap reference: E7.1–E7.3.

### DS1 · Drop Stack
- Collect files from many folders in the sidebar Drop Stack, then move or copy them all at once.
  Hap reference: E8.1, E8.2.

### TM1 · A terminal inside the window
- ⌃` opens a real terminal (your shell) in a pane on the right, following the folder; several terminals;
  asks before closing a busy one. Hap reference: E19.1–E19.4.

### I1 · Get Info, Open With, Share, compress, rename many
- ⌘I info panel, Open With ▸ (real app list), Share ▸ (system share sheet), Compress, Rename many items.
  Hap reference: E16.1, E16.2, E18.1, E2.6, E2.7.

### K1 · Command palette and Preferences
- ⌘K palette (commands, favourites, recent folders); ⌘, Settings (new tab location, hidden files, default
  view, sidebar sections). Hap reference: E17.1, E14.3.

### FS1 · Folder sizes
- See a selected folder's size in the status bar and preview; View ▸ Show Folder Sizes fills the list's
  Size column and sorts by real size. Hap reference: E10.2, E10.3.

### R1 · Ship it
- `make dmg` builds a signed-ad-hoc DMG; the app opens folders from the Dock / `open -a`; permission prompts
  explain themselves. Hap reference: E12.1, E14.5, Q2.4.
