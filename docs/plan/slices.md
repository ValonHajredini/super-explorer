# Super Explorer — vertical slices

Super Explorer is the native macOS successor of **Hap** (the Electron app in
GitLab `hap-file-explorer`, frozen and archived since 2026-12-17). It gets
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
  for the folder's menu. **The address bar is editable** (Windows Explorer): click the path bar's empty space or
  press ⌘L and it turns into a text field ("⌘L to type a path") where you type or paste a path, with suggestions of
  matching subfolders (Tab / ↓ completes); ⇧⌘G opens Finder's Go to Folder too. Enter goes exactly where you typed.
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
  folders and sizes under files, a kind badge on file tiles (PDF, MD, XLSX…), an icon-size slider ("Icon size",
  bottom right), drag a rectangle to select, keyboard navigation in 2-D; a header line "4 folders · 5 files" with a
  sort menu ("Sort: Kind, then name ▾"), sections ("Folders and files"; "Groups" once G1 exists); layout like the
  GridView artboard. The view choice is remembered per folder.
- Lane: `Features/IconView`, `Features/Thumbnails`. Hap reference: E3.1, Q2.3, E1.8, P3 (grid header).

### V2 · Column view
- ⌘3: Finder-style columns, ← / → move between columns, a preview column for a selected file, columns resize;
  ⌘2 is the list. Lane: `Features/ColumnView`. Hap reference: E3.2.

### P1 · The preview pane: folders, images and file info
- ⇧⌘P shows a preview pane on the right like the Preview artboard: an image (fit / zoom, dimensions), a folder
  card (items, size), and for anything else the info card (icon, kind, size, created, modified, where, tags). The
  image toolbar has its dimensions, Fit, −, + and Rotate; the header has "Open full size (Space)"; the action bar
  is Open · Open With · Add to Drop Stack (once DS1 exists) · Copy Path. One steady width,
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
  the bottom shows "412 GB free · 582 GB used of 994 GB" with a bar like the Main artboard. Sections can collapse.
- Lane: `Features/Sidebar*`, `Features/Volumes`. Hap reference: E15.1, E10.1, P1 (drives), P5.

---

## Wave 2 — previews, search, drag and drop, undo

### V3 · Gallery view
- ⌘4 / the view switch: Finder's gallery view — a large preview of the selected item with a strip of thumbnails
  below it, ← / → step through; the design's feature list names "column + gallery views".
  Lane: `Features/GalleryView`. Hap reference: E3.1 (thumbnails), design FEATURES.txt.

### ST1 · A status bar that tells you everything
- The status bar reads like the artboards: "7 items, 3 groups" · "1 selected (3.2 GB)" (the selection's total size,
  folders counted once FS1 exists) · "Macintosh HD · 412 GB of 994 GB free"; the selection's path as crumbs in the
  middle; never overlapping in a narrow window (short wordings). Lane: `Features/StatusBar`.
  Hap reference: S0, Q2.8, E10.2, design FEATURES.txt ("item count, selection size, free space").

### P2 · Preview text, code and Markdown
- Code with syntax colours and line numbers, plain text, Markdown rendered (headings, lists, task lists, tables,
  code blocks, quotes; no scripts, no remote content) with a Rendered / Source switch.
  Lane: `Features/PreviewText`. Hap reference: E4.2.

### P3 · Preview PDFs
- PDFKit: page thumbnails strip, "Page N of M", find in the PDF, zoom; like the Preview artboard.
  Lane: `Features/PreviewPDF`. Hap reference: E4.8.

### P4 · Preview HTML and look inside ZIP archives
- HTML in a locked-down web view: the page's own scripts run (owner decision), with no network, nothing read outside its
  folder, no sound or prompts; readable on dark, Source in the text preview's view. A ZIP lists its contents without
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
- ⌘F: the toolbar search field ("Search in <folder> + subfolders") searches as you type by name (accents
  ignored). **Search is scoped to the current folder and its subfolders by default**; the "This folder ▾" menu
  switches to This folder only / This Mac (Spotlight). While searching the scope bar takes the launcher bar's place.
  Results like the Search artboard with their folders; Esc / Back returns to the folder. Lane: `Features/Search`. Hap reference: E5.1, E5.2, Q2.6, Q2.9 (Back closes search first).

### S2 · Search inside files and filter the results
- "Name and contents" search, filters by kind / date / size, the scope bar like the Search artboard.
  Lane: `Features/SearchContents`. Hap reference: E5.3.

### T1 · Colour tags
- Finder tags as dots (two dots when a file has two), set from right-click ▸ Tags ▸ (checkmarks) and Tags…;
  the sidebar Tags section shows your tags (colours and named tags like "Urgent", "Clients") and lists every file
  with that tag. Lane: `Features/Tags`. Hap reference: E11.1, E11.2,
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
- An "Open here" bar of apps (Terminal, Xcode, VS Code, Fork…) that open the current folder (⌥1–⌥9), "Add app";
  choose the apps per folder like the LauncherSetup artboard — **a folder's set is inherited by all its subfolders**
  ("Set on <folder> · used by all subfolders"); apps show only where they fit (an Xcode project…); custom commands.
  The preview's folder card says "Apps for this folder — uses the launcher from <folder>" with "Set apps for a
  folder…".
  Lane: `Features/Launcher`. Hap reference: E6.1, E6.2, E6.3, Q2.11.

### X26 · The "Open here" bar shows its apps as icons
*The owner said (19 December 2026), with a picture of a bar whose five named buttons (Terminal ⌥1, ChatGPT ⌥2, Claude ⌥3, Blender ⌥4,
Visual Studio Code ⌥5) cut "Add app" off: "show as icon".*
- Every app in the "Open here" bar is its icon alone, in a wide window and in a narrow pane alike; hovering it says the app and its key
  ("Open “Projects” in Claude (⌥3)"), and VoiceOver reads "Open here in Claude".
- A custom command keeps its name while there is room (its icon is only a terminal glyph), and so does "Add app"; with the room the icons
  leave, "Set on Projects · used by all subfolders" shows beside them again. ⌥1…⌥9, the » menu and Add app work as before.
- Lane: `Features/Launcher` (`LauncherBarView`), Core `LauncherBarFit.showsName`.

### G1 · Groups of folders
- Make a group of folders (right-click ▸ New Group, New Group with Selection ⌃⌘G (the design's ⇧⌘G is Finder's Go to Folder — owner decision), or drag a folder onto another), see the strip
  "Groups in <folder>" above the list and the Groups section in the sidebar, open a group Android-style like the
  GroupOpen artboard (rename, colour, remove); groups hide the folders they hold; dropping a file on a group moves
  it into the group's first folder; the status bar counts "3 groups".
  Lane: `Features/Groups`. Hap reference: E7.1, E7.2, E7.3.

### DS1 · Drop Stack
- The Drop Stack card at the top of the sidebar ("Drag files here to collect them, then move them together"):
  collect files from many folders (drag in, right-click / preview ▸ Add to Drop Stack), then drag the stack out or
  "Move all to…" / "Copy all to…", with "Keep the stack after moving", like the DropStack artboard. Lane: `Features/DropStack`.
  Hap reference: E8.1, E8.2, D3.

### TM1 · A terminal inside the window
- ⌃` / right-click ▸ Open Terminal Here opens your real shell in a pane on the right (light / dark, your
  prompt, history and aliases); files dropped on it type their quoted paths.
  Lane: `Features/Terminal`. Hap reference: E19.1.

### TM2 · The terminal and the files follow each other; several terminals; asks before closing a busy one
- `cd` in the terminal moves the file pane and the other way round ("Follow folder"); several terminals per
  window, ⌃` toggles; closing a pane / tab / window / ⌘Q while a command runs asks "Close the terminal?".
  Lane: `Features/Terminal`. Hap reference: E19.2, E19.3, E19.4.

### TM3 · Split the terminal right and down, as often as you like
- In a terminal, View ▸ Terminal ▸ Split Terminal Right (⌃⌘\) / Split Terminal Down (⌃⌘-), the two buttons in the terminal's strip, or
  right-click ▸ Split Terminal Right / Down: a new real shell starts beside / below the one you are in, in the same folder, and has
  the keyboard. Split any shell again, as many times as the window has room for (a shell keeps at least 160 × 80 pt; a split that
  would leave less just beeps). Every shell runs its own commands and shows only its own output.
- Click a shell, or ⌃⌘] / ⌃⌘[ (next / previous) and ⌃⌘ + arrows (the shell beside it) to move; the shell that has the keyboard has a quiet
  frame in the system's focus colour. Drag a divider, double-click it for 50 / 50, ⌃⌘= makes every shell the same size.
- `exit` closes only that shell and its neighbour takes the room; ⌃⌘W closes the one you are in. The last shell's exit closes the pane as
  before. A busy shell asks first — closing a split asks about that shell only; closing the pane, a smaller layout, the tab, the window or
  quitting ask about every busy shell, naming how many.
- Only the pane's first shell follows the files beside it ("Follow folder"); if it is closed the next one takes over. After a relaunch
  every shell is back where it was, each in its folder, with the same dividers.
  Lane: `Features/Terminal`, Core `Terminal/TerminalSplitTree`.

### TM4 · Opening a terminal never turns a file pane into the terminal
- ⌃` / Open Terminal Here / Open Terminal in New Pane never replace a file pane. With two file panes open (say, two different
  folders), the terminal appears as a third pane across the bottom and both file panes still show their folders — from the right pane
  as from the left; with three panes the terminal is the fourth.
- With four panes and a terminal among them, Open Terminal in New Pane (and Open Terminal Here on a folder no terminal is in) starts
  a new shell beside the focused one in the nearest terminal, in the folder you asked for, and gives it the keyboard; when that
  terminal has no room for another shell it just comes to the front, with a quiet beep.
- With four file panes and no terminal nothing is replaced: a quiet beep and "All four panes are in use. Close one to open a
  terminal." — close a pane and ⌃` works.
  Lane: `Features/Terminal`, Core `Terminal/TerminalPane`.

### TM5.1 · Save a window as a setup and bring it back from the footer
- With a terminal in the tab, the footer shows a small "Save Setup" button (also View ▸ Terminal ▸ Save Setup…). The user clicks it, names
  the setup (the first file pane's folder is suggested) and sees a chip with that name and a terminal glyph in the footer — in every window.
  The tab's own chip is shown selected, and the button is gone for that tab.
- Clicking a chip of a setup that is open nowhere asks "Open “mybenpapi”?": Open in New Tab brings back the layout, each file pane's folder
  and view, and every terminal with its splits and each shell's folder; Open Here turns this tab into the setup (a shell that would end asks
  first when it is busy). Shells are fresh login shells; nothing is run or typed.
- Right-click a chip: Rename…, Update with This Tab, Remove (nothing that is open is closed). Many chips scroll into a » menu; the
  footer's other items keep their place. After a relaunch the chips are there and the tab is still its setup.
  Lane: `Features/TerminalSetups`, Core `Terminal/TerminalSetups`.

### TM5.2 · Live chips: a spinner while a setup is working, and Go to It
- The user starts a command in a shell of a saved setup and sees the setup's chip spin — in every window — until the
  command ends (Ctrl-C) and the spinner goes. (Since X28 only while the command shows that it works: `php artisan serve` waiting for
  requests spun for days, which read as "stuck on an infinite refresh"; it now stops after ten quiet seconds.)
- Clicking the chip of a setup that is open in another tab or window asks "“mybenpapi” is open in another tab.": Go to It brings that
  window forward and selects that tab; Open in New Tab opens it once more; Cancel does nothing. Clicking the chip of the tab you are in
  only gives its terminal the keyboard.
  Lane: `Features/TerminalSetups`.

### TM6 · A chip says what its terminal is doing: working, waiting for an answer, finished
- An agent (Claude Code) that sits at its own prompt in a setup's terminal no longer makes the chip spin: the chip spins only while
  something works — the agent, or a plain command such as a build. An editor, a pager or `ssh` that waits for keys does not spin, nor
  (X28) a server that waits for requests.
- While the agent has stopped to ask (a question, a permission) the chip is yellow with a question mark — in every window — and its
  tooltip says what is asked. It stays yellow until the question is answered.
- When work ends in a tab the user is not looking at, the chip turns green with a check mark and stays green until that tab is in
  front (clicking the chip ▸ Go to It, or selecting the tab). Work that ends under the user's eyes is never announced.
- The tab itself, in the title bar, says the same for its terminals — whether the tab is a saved setup or not: a spinner in the
  folder icon's place while something works, a yellow tab with a question mark while a program waits for an answer, a green tab with a
  check mark when it finished while another tab was in front, until the tab is opened.
  Lane: `Features/TerminalSetups`, `Features/Terminal`, Core `Terminal/TerminalActivity`; the seam `TabStripSeams.activity` in `Features/Tabs`.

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
- A selected folder's size in the status bar, preview and Get Info (computed in the background, live), and in the
  sidebar's disk card: "Selected folder · Documents · 3.2 GB" (or "This folder" when nothing is selected), drawn as
  a light-blue part of the disk bar ("Light blue in the bar = Documents"). View ▸ Show Folder Sizes (⌥⌘S) fills
  the list's Size column and sorts by real size.
  Lane: `Features/FolderSize`. Hap reference: E10.2, E10.3.

### R1 · Feels at home: open from outside, permissions, a folder that vanishes
- Folders dropped on the Dock icon, `open -a "Super Explorer" <folder>` and Finder ▸ Open With open as new tabs;
  permission prompts explain themselves; a folder you may not read says so in plain words with "Open Privacy
  Settings"; a folder deleted under you steps back to its parent (or follows it if renamed).
  Lane: `Features/OpenFromOutside`, `Features/Access`. Hap reference: E14.5, Q2.4.

### R2 · Ship it
- `make dmg` builds a DMG with the app and an Applications link; About window, version, icon; the README says
  how to install and what Super Explorer does. Lane: `scripts/`, `README.md`. Hap reference: E12.1.

---

## Extras — asked for after the plan

### SV1 · Save As…
- With exactly one file or folder selected, File ▸ Save As… (⇧⌘S), the right-click line and ⌘K open the system's
  save panel as a sheet: full browser with sidebar and New Folder, the name and the Finder tags filled in, in the
  current folder.
- Save makes a copy under the chosen name, place and tags; the original is untouched. A big copy shows progress and
  can be cancelled; the copy is selected when it lands in the folder shown; ⌘Z removes it.
- A taken name is replaced only after the panel's "Replace?"; the old item goes to the Trash, and the same ⌘Z brings
  it back. Saving an item onto itself, a folder into itself, or over the folder that holds the item is refused.
- Lane: `Features/SaveAs`, Core `FileOperations+SaveAs.swift`. No Hap story.

### TB1 · Tabs in the title bar
- The tabs sit in the title bar beside the traffic lights, above the toolbar, as in a browser: folder icon and name,
  the showing tab joined to the toolbar, "+" after the last one. A window with one tab shows it too.
- Click a tab to switch, × (on hover) or the middle button closes it, drag it to reorder, pull it away for a window of
  its own. Files dragged onto a tab go into its folder; resting on a tab shows it.
- Lane: `Features/Tabs`. Hap reference: E1.5; layout: `docs/design/Main.dc.html` (title bar + tabs). The owner asked
  for it with a picture, so this one place is drawn by the app, not by AppKit.

### X15 · A disk image installs itself
- Double-clicking a `.dmg` that holds one app installs it in Applications, ejects the image and shows the app selected.
- An app that is already installed is replaced only after "Replace?"; the old one goes to the Trash.
- Images with a licence, a password or anything but one app open as before. A `.dmg` opened outside Super Explorer keeps
  Finder's drag-to-Applications window.
- Lane: `Features/DiskImage`, Core `DiskImage.swift`. No Hap story.

### X16 · Folders look like Finder's: the paper sheet and a colour of their own
- A folder with anything in it shows the white sheet in its icon, as in Finder; an empty folder shows none. This holds in
  the list, icon, column and gallery views, the search results and the preview pane. Putting the first item into a
  folder, from the app or from outside, shows the sheet within about a second; emptying the folder takes it away.
- Right-click one or more folders ▸ Folder Color ▸ offers "No Color" and Finder's seven colours, each with its colour
  chip; the folder's current colour is ticked (a dash when the selected folders differ). Choosing one recolours the
  folders at once in every view, and Finder shows the same colour, because on macOS 27 a folder's colour IS its colour
  tag (the last tag that has a colour wins). Choosing a colour replaces the folder's other standard colour tags; tags
  with names of their own are kept. "No Color" takes the standard colour tags off. ⌘Z undoes it.
- Special folders (Downloads, Applications…) keep their glyph, and a folder with a custom icon keeps its icon.
- Lane: `Features/FolderIcons` (new), Core `FolderColor.swift`; small additive seams in `Services/IconProvider`,
  `Features/IconView/BakedIcons` and the views that draw rows. No Hap story; the owner asked for it with a picture of
  Finder's folder.

### X17 · Double-click a picture or a video: a viewer window that steps through the folder
*The owner asked (14 December 2026): in a folder with pictures, PDFs and other files, double-clicking a picture opens a picture
viewer in a window of its own, as on Windows, where ← and → go to the folder's other pictures — without losing what macOS's own
picture preview does (X18 brings those tools in).*
- **Every kind of picture and every kind of video** (owner, 15 December: "this should work for all kinds of images and videos").
  Pictures: JPEG, PNG, HEIC / HEIF, AVIF, WebP, JPEG XL, TIFF, BMP, GIF, SVG, PSD, ICO / ICNS, TGA, EXR / HDR and every camera RAW
  (CR2, CR3, NEF, ARW, DNG, RAF, ORF, RW2 …) — anything the system calls an image; animated GIF / PNG / WebP play; HDR photos show
  in HDR, as in Preview. What ImageIO cannot decode is drawn by Quick Look (`QLPreviewView`); only what nothing can draw shows its
  icon and "This picture can't be shown" with Open With…. Videos: MP4, MOV, M4V, HEVC, ProRes, 3GP, MPEG … — anything the system
  calls a movie (`PreviewMediaKinds`, `.ts` stays text) — in the system's player (`AVPlayerView`, floating controls: play / pause,
  scrubbing, volume, Picture in Picture, Live Text on a paused frame). A video starts playing when it is shown (as in Quick Look and
  Windows) and stops when you step away; Space plays / pauses. A video macOS cannot play (MKV, AVI, WebM with a codec it lacks)
  stays in the sequence and says so in P6's words, with Open With…. Audio files are not part of the viewer.
- Double-click (or ⌘O / ⌘↓ / Open) on a picture or a video in any view — list, icons, columns, gallery, search results — opens it in
  Super Explorer's viewer: a separate standard window (not a tab, not inside the browser), titled with the file's name, sized to
  the picture within the screen. A second double-click on another picture shows it in the same viewer and brings it to the front.
- ← / → (and the toolbar's ‹ › buttons, and ‹ › glass buttons that appear at the picture's left and right edges on hover, as in
  Windows Photos) show the previous / next **picture or video** of the same folder, in the order the pane shows (its sort, hidden
  files, filters); PDFs, text, audio, folders and other files are skipped. Home / End go to the first / last. At either end it stops (no wrap).
  "3 of 12" is shown in the toolbar. Opened with several pictures / videos selected, the viewer steps through exactly those.
- A filmstrip of the items' thumbnails (a video's with a play badge and its duration) runs along the bottom; the one on show is highlighted and kept in view; clicking one shows
  it. View ▸ Hide / Show Filmstrip, remembered.
- Zoom like Preview: pinch, smart zoom (two-finger double tap), ⌘+ / ⌘− in steps, ⌘0 Actual Size, ⌘9 Zoom to Fit; a zoomed picture
  pans by scrolling or dragging; the next picture opens fitted again. Animated GIFs play. Stepping feels instant: the neighbours are
  decoded ahead, a huge camera picture shows a quick pass first, then full detail.
- Full screen (green button, ⌃⌘F) shows the picture on black with the bars hidden; ← / → keep working. Esc leaves full screen, and
  closes the viewer when it is not in full screen; ⌘W closes it.
- The pane follows the viewer: the picture on show is selected in the folder, so closing the viewer leaves you on it. The viewer
  follows the folder: a picture added, renamed or deleted (here or by another app) joins, renames or leaves the sequence; if the
  one on show goes away the next one is shown, and the viewer closes when no picture is left.
- While the viewer is the key window, the browser's menu lines and shortcuts (Back, Move to Trash…) do not act on a browser window
  behind it; its own lines (View ▸ Zoom In / Zoom Out / Actual Size / Zoom to Fit / Show Filmstrip / Enter Full Screen, Go ▸ Previous /
  Next Picture) are in the menu bar. The viewer remembers its size and place; it is not part of the saved session.
- Settings ▸ General ▸ "Open pictures and videos in Super Explorer's viewer" (on by default). Off: they open in their default app
  (Preview, QuickTime Player) as before. Open With ▸ any app still works either way.
- Lane: `Features/ImageViewer` (new), Core `ImageViewer.swift` (the sequence: which entries are pictures, stepping, ends, following
  the folder). Small additive seams: `LinkOpening.apply` (as X15's), the Settings General pane, `CommandDispatcher.currentContext`
  (no browser context while a viewer is key). No Hap story; reuses `PreviewImage` decoding, Core `ImageZoom` / `ImageDecodePlan`,
  `ThumbnailService`, and P6's `Features/PreviewMedia` (probe, poster, messages) and Core `PreviewMediaKinds`.

### X18 · The picture viewer keeps what macOS's picture preview does
*Second slice of the owner's request: nothing that Preview / Quick Look offer for a picture is lost in the viewer.*
- Rotate Left ⌘L / Rotate Right ⌘R (Preview's keys; toolbar buttons): the turn is saved into the file without re-encoding (the
  orientation tag, for JPEG / HEIC / TIFF / PNG), so Finder, Photos and Preview see it; ⌘Z turns it back. A format that cannot store
  a turn is turned on screen only and the viewer says so.
- Move to Trash ⌘⌫ (toolbar button): the picture goes to the Trash through the app's own trash (journal, ⌘Z puts it back), the next
  picture is shown.
- Show Inspector ⌘I: a panel with the picture's facts as Preview's inspector shows them — dimensions, file size, kind, created /
  modified, colour profile, camera, lens, exposure, ISO, focal length, date taken, and the place it was taken (when the file has it).
- Share (toolbar, the system's share menu), Open With ▸ (any app that opens pictures), and **Open in Preview** (a toolbar button
  with the pencil-tip symbol, "Edit, mark up, crop or export in Preview") — hands the file to Preview for Markup, Adjust Color, crop,
  resize and export, the editing a viewer of our own cannot reach (macOS has no public Markup API).
- Edit ▸ Copy ⌘C copies the picture; File ▸ Print ⌘P prints it; Set Desktop Picture; Show in Enclosing Folder (selects it in the
  browser window it came from, opening one if needed).
- View ▸ Slideshow (⇧⌘F): the folder's pictures full screen, one every 3 s; ← / → step, Space pauses, Esc ends.
- Live Text and Visual Look Up, as in Preview and Quick Look: text in the picture can be selected and copied, a subject can be
  lifted (right-click ▸ Copy Subject) and looked up (VisionKit).
- Videos, as in Quick Look and QuickTime Player: Trim (⌘T, the player's own trim bar; the trimmed clip is saved as a copy next to the
  original, which is untouched; ⌘Z removes the copy), Share, Open With ▸ / Open in QuickTime Player, Move to Trash, and the Inspector
  shows duration, dimensions, frame rate and codecs. Edit ▸ Copy copies the frame on show while paused.
- Lane: `Features/ImageViewer`, Core `ImageViewer*.swift`. No Hap story.

## Hardening — from a security review (15 December 2026)
*The owner passed on a review with four points: media metadata read without a reference restriction; a disk image's app
installed without checking who made it, and replaced by file name alone; non-distribution builds that still honour the test
variables; and folder paths stored in plain text by an unsandboxed app.*

### H1 · Get Info reads a movie without ever following it to the network
- Get Info on a movie or sound file shows the same size, length and codecs as before, and a file that points at media on
  the network is not followed. One place builds every `AVURLAsset`, with the restriction set; a test fails if another appears.
- Lane: `Features/GetInfo`, `Features/PreviewMedia/MediaProbe`.

### H2 · A disk image installs by itself only an app macOS can vouch for
- Double-clicking a `.dmg` whose one app passes Gatekeeper (notarized Developer ID, the App Store or Apple) with an intact
  signature installs it as before.
- Any other app (unsigned, ad hoc, changed after signing, not notarized) is not copied: an alert says that macOS can't check
  who made it, and offers to show the disk image instead. Nothing in Applications changes.

### H3 · Replacing an installed app looks at who it is, not only at its name
- Same bundle identifier and same developer: "Replace?" as before.
- Anything else under the same name: the alert says it is a different app (or from another developer), names both, and
  replacing it takes a click: Esc cancels and Return does nothing.

### H4 · A build that obeys test variables cannot be packaged
- `make dmg` / `make notarized-dmg` / `scripts/make-dmg.sh` refuse an app that is not stamped as a distribution build, in
  plain words, and make no disk image. Release builds are unchanged.

### H5 · Your folder paths are readable only by you, and hostile files do not take the app down
- The settings folder and its files (session, Favorites, history) are readable by their owner only, including the ones an
  earlier version wrote.
- The app's own parsers of files from elsewhere (ZIP, spreadsheets, CSV) are tried against hostile input; what crashes,
  hangs or writes outside its target is fixed, with a test each. The app stays unsandboxed (it is a file manager).

### X19 · Updates: the app knows when a new version is out, shows it in green, and installs it with one click
*The owner asked (15 December 2026): "a system that knows when an update is available — checks the releases on GitHub — and shows
somewhere in green that a new update is released; the user clicks the button and it updates automatically; and in Settings a
button that says Check for Updates."*
- **It looks by itself.** An installed copy asks GitHub for the latest release of Super Explorer about 10 s after it starts and then
  every 6 hours while it runs. A release whose version is higher than the running one (0.9.10 is higher than 0.9.9) and that carries a
  disk image is an update; drafts and pre-releases are not. No network, GitHub's rate limit or an answer that cannot be read is
  silent on an automatic check (no alert, no button) and is tried again at the next one.
- **Green, where you see it.** While an update is available, every browser window shows a green **Update** capsule (an arrow-down
  icon and the word "Update") at the right end of the title bar's tab row. Its tooltip and VoiceOver label say "Super Explorer 0.9.4
  is available — click to update". Nothing is shown while the app is up to date.
- **One click updates.** Clicking the green button downloads the new version; the capsule shows the progress ("Updating… 42%"). The
  download is checked — the file matches the checksum GitHub publishes for it, the app inside is Super Explorer at the release's
  version, its signature is valid and made by the same developer as the running copy — then it takes the running app's place and
  Super Explorer reopens as the new version, with its windows and tabs as they were. The old copy goes to the Trash.
  If quitting is held back (a busy terminal asks, and the user says Cancel), the new version waits: the capsule reads
  **Restart to Update**, and the update finishes on the next click or the next quit.
- **When it cannot update, it says why, in plain words, and changes nothing**: the download failed, the checksum or the signature
  is wrong, the app's folder cannot be written to (installed by another user, run from the disk image or from Downloads). Where it
  cannot replace itself it offers to open the downloaded disk image, so the user can drag the new version to Applications.
- **Settings ▸ Updates** (a pane of its own): "Super Explorer 0.9.3 (369)", a **Check for Updates** button and a status line —
  "Checking…", "Super Explorer is up to date.", "Super Explorer 0.9.4 is available." in green with **Update Now** and
  **What's New** (the release page in the browser), or "Couldn't check for updates: <the reason>" — and "Last checked: Today at
  14:05". The checkbox **Automatically check for updates** (on) turns the automatic checks off; checking by hand always works.
  App menu ▸ **Check for Updates…** (under About) opens that pane and checks.
- A development build (`make app`, `make run`) checks only when asked and never replaces itself with a release: it says it is a
  development build and offers the disk image.
- Lane: `Features/Updates` (new), Core `Updates*.swift`. Small additive seams: Info.plist (the release feed), the title bar tab row
  (`Features/Tabs`, a trailing place for the capsule), the App menu line, `AppEnvironment` (test seams). No Hap story.

### X20 · A folder on the Desktop opens here without Finder's window
*The owner said (15 December 2026): "when I double-click on a folder from the Desktop it opens first a Finder on that folder, then
opens Super Explorer over that Finder" — and chose "no Finder window", for one permission.*
- With "Open folders from the Desktop and Finder in Super Explorer" ticked and Super Explorer allowed in System Settings ▸ Privacy &
  Security ▸ Accessibility, a double-click on a folder of the Desktop opens it in a Super Explorer window at once, in front, on the
  display that was clicked. No Finder window shows, not even for a moment. A window that already shows the folder comes forward.
- The folder is not renamed, moved or opened twice by it, wherever the double-click lands (icon or name), and no key is left "held".
- Everything else is as before, with Finder's window showing for a moment (X8–X10): folders opened from the Dock, from a Finder
  window or with `open`, a double-click the app was not sure about, and all of it when the permission is not given. ⌥ (and ⌘ ⇧ ⌃)
  keep the folder in Finder; files, apps, aliases, the Trash, several selected items and installer disks are Finder's.
- Settings ▸ General says which of the two is in effect and, while the permission is missing, offers **Open Desktop Folders
  Directly…**, which shows macOS's own question. Nothing is asked unasked. Switching the permission off in System Settings, or
  unticking the box, gives Finder its clicks back at once.
- A folder Super Explorer cannot open (gone, no access) opens in Finder after all.
- Lane: `Features/FinderTakeover` (`DesktopClickTap`, `FinderTakeover+DesktopClicks`), Core `DesktopClick.swift`. Small seams:
  `WindowManager.takePlace` and `ReplacedWindow` (number 0 = no window to replace). No Hap story.

### X21 · The toolbar's buttons are as big as Finder's
*The owner said (15 December 2026), with a picture of the toolbar: "the padding on this needs to be bigger, just like on the Finder".*
- The toolbar's buttons — back / forward / up, the sidebar button, the address bar, the view and layout switches, search, the
  preview button — are 36 pt tall with 8 pt of room above and below, the measures of a Finder window's toolbar on this macOS
  (they were 28 pt with 6 and 7.5 pt).
- The tabs above keep their look (2 pt shorter); the green Update capsule keeps its size. A new window is 8 pt taller, so the
  files keep their room.
- Lane: `Features/PathBar` (the height every toolbar button follows), `Features/Tabs` (the padding above the toolbar), `Theme/Metrics`.

### X22 · The toolbar's buttons have Finder's proportions
*The owner said (15 December 2026), after X21: "padding left and right is wrong — even the one with one icon looks like an oval".*
- A button that stands alone — the sidebar button, search, the preview button — is a circle, 36 × 36 pt, as in Finder (they were
  31.5 to 34 pt wide and 36 tall: upright ovals).
- The icon sits in the middle of its circle, and in a group the highlight keeps the same distance from the capsule's end as from its
  top and bottom (it used to touch the end).
- Lane: `Shell/ToolbarController` (`ToolbarItems.useFinderSize`): the toolbar's controls get the control size Finder's have.

### X24 · The files stay on screen beside a terminal
*The owner said (18 December 2026), with a picture: "sometimes is not showing the files, it has to do something with terminal" — a file
pane in icons beside a terminal that said "165 items", had its scroll bar, and showed no file.*
- A pane in icon view always shows its files: when a terminal opens beside it, when the preview pane slides away, when panes are
  rearranged — whatever the window does around it for a moment, the tiles are there afterwards without leaving the folder and coming back.
- List, columns and gallery keep showing theirs through the same moment (they already did; now a test says so).
- Lane: `Features/IconView` (`IconViewController.putBackOnAxis`); the test seam `split.e2e-impossible-insets` in `Features/SplitView`.

### TM11 · What is selected in a terminal stays selected while a program prints
*The owner said (27 December 2026): ⌘C should work to copy in the terminal, too.*
- Select a word while a server or a build goes on printing: it stays selected, also when it has scrolled away, and ⌘C copies it. Before,
  the next line of output took the selection away and ⌘C copied nothing.
- When the selected text itself changes (written over, another program's screen, a full history that moved up) the selection goes, so
  ⌘C never copies something that was not selected.
- Follows from TM10: ⌃C copies while something is selected, so with a selection it takes a second ⌃C to interrupt a program that prints.
- Lane: `TerminalPaneView.show(_:)`. Test `TerminalCopyE2ETests/selectionLivesThroughOutput`.

### TM10 · Selecting in a terminal never copies
*The owner said (26 December 2026): a double-click or a selection in the terminal sometimes puts the text on the clipboard by itself. It
should only be copied with ⌘C, and with ⌃C.*
- Double-clicking a word or dragging over text in a terminal selects it and leaves the clipboard alone.
- ⌘C copies what is selected. ⌃C copies it, too, while something is selected, and lets the selection go; with nothing selected ⌃C
  interrupts, as ever.
- In a program that has the mouse and selects by itself (Claude Code's full screen) ⌘C reaches the program, which copies its own
  selection. Before, Edit ▸ Copy was dimmed there and ⌘C did nothing.
- Not the app's to change: Claude Code copies on select by itself until its `/config` ▸ Copy on select is off.
- Lane: Core `TerminalCopy`, `TerminalPaneView`. Tests `TM10_TerminalCopyTests`, `TerminalKeysTests`.

### TM9 · A running session survives closing the window
*The owner said (19 December 2026): when Claude Code is working in a terminal pane and takes a while, and the window is closed with the
red button, opening the window again should bring back that same Claude session, still running, instead of ending it.*
- The red button, File ▸ Close Window (⇧⌘W) and ⌘W on a window's only tab **put the window away** when a program runs in one of its
  terminals (Claude Code, a dev server, a build): the window goes off screen, nothing is asked and nothing ends.
- The Dock icon brings it back, in front, with the same terminal: screen and scrollback intact, what the program printed while the window
  was away already on screen, the session carrying on (or finished) as if the window had stayed open. The Dock icon's menu also lists each
  put-away window by its title above New Window.
- The tab and the footer chip show the session's real state after it comes back (working, waiting for an answer, finished). A window whose
  terminals only rest at their prompts closes as before.
- Explicit ends still ask: ⌘W or a tab's ✕ on one tab of several, a pane's ✕ and Close Pane, a smaller layout. Quitting asks too, and the
  question names the put-away windows' programs; Close quits and ends them.
- A put-away window stays in the saved session; ⌘N with only put-away windows opens a new window. A window in full screen leaves full
  screen before it is put away and comes back windowed.
- Lane: `Features/WindowKeeper`, Core `WindowKeeper.swift`; small additive hooks in `TerminalCloseGuard`, `BrowserWindowController`,
  `AppDelegate`, `WindowManager`, `WindowRegistry` and `SessionRecorder`.

### X25 · One toolbar dropdown for view and layout
*The owner said (19 December 2026): "The toolbar has two groups of buttons side by side: the view switch (Icons, List, Columns, Gallery) and the
pane layouts (Single Pane, Split Right, Split Down, Four Panes). Put them together in one dropdown with two groups inside it: one for the view, one for the layout."*
- The toolbar shows **one button** where the two groups were. Its picture is the active pane's view (grid, list, columns, gallery); VoiceOver and the
  tooltip say "View and layout: List, Split Right". It is a stock pull-down with the system's chevron.
- Opening it shows two groups with a divider: **as Icons / as List / as Columns / as Gallery**, then **Single Pane / Split Right / Split Down /
  Four Panes**. The current view and the current layout are ticked, and the ticks follow however they changed (a click, ⌘1–4, ⌃⌘1–4, the View menu, the palette).
- Choosing a line does what the buttons did: it switches the active pane's view or the tab's layout. ⌘1–4 and ⌃⌘1–4 work as before.
- A window whose toolbar was customised before keeps its arrangement: the saved configuration is rewritten once, the new button taking the place of the old items.
- Lane: `Features/ViewSwitch` (`ViewLayoutMenu`); the pure rewrite is Core `ToolbarConfigMigration`. The layout buttons' toolbar item is removed from `Features/SplitView`.

### X28 · Quiet when nothing happens, and a click always lands
*The owner said (25 December 2026): "Super Explorer is somehow stuck on an infinite refresh, and also sometimes when I select the terminal or
the part of the files it is not making that window active; please check for mistakes and make it work smoother" — and "why is it taking so
much memory" (39.5 GB, after some days with thirteen tabs).*
- When nobody touches the app it does nothing: no core busy, the memory line stays where it is, however many tabs with an "Open here" bar are
  open and however many folders were visited.
- A tab or a footer chip spins while something in its terminal **works**: a command that has just begun, prints, or uses the processor. A server
  that waits for requests stops spinning after ten seconds (closing it still asks). Work that ended while nobody looked still turns green.
- One click anywhere in the files or in the terminal — a row, empty space, the strip on top, the launcher bar, the rim of a shell — makes that
  part the active one and gives it the keyboard, whatever had it before: the other part, the search field, the address bar, the preview.
- It stays there: after ⌘F the search field does not take the keyboard back from the files or the terminal. ⌥⌘1–4 and ⌥⌘← / → work from the
  search field and the address bar, too, and whoever goes to a folder from there (Back, a row of the sidebar) can use the arrow keys at once.
- A click that only comes back to the files (from the terminal, from another window) never starts renaming the item under it. Whoever clicks the
  name of the selected file, or makes a new folder, and goes on to the terminal or the search field at once stays there: the name does not open behind them.
- Files that change on their own — an agent renames or deletes the one that is selected, or the folder itself — never take the keyboard from the terminal, the
  search field or the address bar (in the column view they did, every time; a folder that was renamed, deleted or written anew did in every view).
- After Tab in a name that is being edited the name is kept and the arrow keys move through the files again (they were dead until a click).
  A new folder's name opens for editing in the column view as well.
- With nothing selected in the icon view, an arrow key selects the first item (↑ / ←: the last).
- What gets selected can be seen: in the icon view, too, the files scroll to a name that is typed, a new folder, a pasted or renamed file and the
  folder ⌘↑ comes from (they were selected out of sight, and a new folder's name could not be typed).
- After a search or a look through another view the folder is exactly where it was, the same file selected (the icon view stood at the top, the list sometimes at an
  old place, and the gallery sometimes had the first hit of the search selected instead). The file also stays in sight when a terminal opens beside the icons, the window
  gets narrower or an agent adds files before it.
- A file that was renamed in the list stays highlighted, and the arrow keys go on from it (they went to the top of the list).
- A name that is refused because it is taken comes back with what was typed, also when the user had kept it by a click into the terminal.
- A name that is being typed is never lost, and never lands on another file. However the user goes on — a click on another file, a folder or a tag in the sidebar, ⌘↑, another
  view — it is kept (the list and the icon view threw it away, the gallery left its field open over the next folder). When something happens beside it — the terminal closes by itself, the
  window gets wider, the user scrolls away — the field goes on with every letter (the icon view gave the name to another file).
- A copy, an archive or a new name that is done only after the user has picked another file leaves that file selected; it used to jump to what had just arrived.
- A folder that gets another name — in the app, from outside, while the user is in another folder — or is away for a moment shows the same file selected, in sight.
- When a project's folder is renamed in a terminal, the tabs inside it stay where they are (they were thrown out to the folder above it), and its "Open here" apps, its view and order, its saved
  terminal setups and "new windows open in" go with it, as after a rename in the app.
- Going into a folder and back, opening a tab, and stepping through files with the preview open cost the app less, and leave next to nothing behind.
- A tab behind another one costs next to nothing: the terminal in it is not painted all the time and its folder is not measured again and again.
  The moment it comes forward it shows what happened meanwhile.
- An install, a build or a checkout that writes thousands of files below an open project does not make the window stutter. A program that writes to a file beside the icons changes that file's
  picture and size, not all of them each time (half the processor), and the picture no longer goes away until there is a new one.
- Moving, renaming, trashing or undoing thousands of files does not freeze the app (after a move of 1,000 files it stood still for ten seconds), nor does scrolling through a folder of
  more than 20,000 files (from there on every step took seconds). In every tab, not only the last eight, a colour given to a file in Finder shows by itself.
- Lane: Core `LauncherFits`, `MeasuredFolders`, `Observing/`, `PanePress`, `GridScroll`, `TagCache`, `FollowMoves/`, `VanishedFolder`, `Terminal/TerminalActivity`; `Features/Launcher`, `Features/SplitView`, `Features/Search`
  (`ToolbarSearchField`), `Features/Volumes`, `Features/StatusBar`, `Features/Preview`, `Features/Terminal` (Core `Terminal/ScreenDrawing`),
  `Features/FolderSize`, `Features/FileOps` (`Arrivals`, `InlineRename`), `Shell/ShownWindow`.

---

## Onboarding — asked for on 16 December 2026

*The owner asked for "good onboarding steps" that "explain some features of this file explorer". Until now a new user landed in their
home folder with nothing said, the Help menu was empty, and measuring the home folder for the disk card made macOS ask about Desktop,
Documents, Downloads… one after the other before the user had done anything.*

**The idea.** Say little, show where things are, then let people do them. Five short steps the first time (ON1), then a small checklist in
the title bar that ticks itself when the user really does the thing (ON2). Nothing is ever shown twice unasked, everything can be skipped,
and the Help menu brings both back.

### ON1 · A welcome that shows you around and sets the app up
- The first time Super Explorer runs on a Mac, a **Welcome** window stands in front of the first browser window. Five steps, with
  Back, Continue (Return) and Skip; the dots say where you are:
  1. **Welcome to Super Explorer** — a picture of the app's open folder and three promises: what you know from Finder still works; more in one window; your
     files stay on this Mac.
  2. **Go straight to it** — the address bar (⌘L), search in this folder and below (⌘F), the command palette (⌘K).
  3. **See a file before you open it** — the preview pane (⇧⌘P), Quick Look (Space), the four views (⌘1 to ⌘4).
  4. **Do more at once** — up to four panes (⌃⌘1 to ⌃⌘4), the Drop Stack, the "Open here" bar (⌥1 to ⌥9).
  5. **Make it yours** — allow access to Desktop, Documents and Downloads in one go; "Show in Finder" here; folders
     from the Desktop and Finder here; open at login. The same switches as Settings, off until the user turns them on. **Start Exploring**.
- Steps 1 to 4 have a **picture band** at the top (light and dark, fading into the window; step 5 has none): on step 1 it is the app's open
  folder, on steps 2 to 4 it is the backdrop for the numbered drawing described next. A missing picture never leaves a hole.
- Steps 2 to 4 have one drawing each: a small drawing of the window in which the three things the step explains are numbered 1, 2, 3 and
  coloured, so the user sees **where** they are. It is drawn from system shapes and colours (light, dark, accent colour), never a screenshot.
- **macOS's questions about folders come when the user expects them.** While Welcome is open nothing walks the home folder. **Allow
  Access…** asks for the three folders one after the other and then says for each whether it was allowed; a refused one offers Open
  Privacy Settings.
- It shows **once**: not after Skip, not after a close, a quit or a crash half-way, and **never for someone who already uses the app**
  (an update shows nothing). Help ▸ **Welcome to Super Explorer** opens it at any time, also with no window open.
- The Welcome window is the key window from the start, so Return works at once.
- Keyboard and VoiceOver: Return continues, Esc / ⌘W closes, ← / → step; the step's title is announced; the drawing has a description and the
  band pictures are decoration.
- Lane: `Features/Welcome` (new), Core `Welcome*.swift`. Small additive seams: a `.help` menu placement, "hold the walks" in
  `Features/FolderSize`, `AppEnvironment` (`SE_FIRST_RUN`, e2e only). No Hap story.

### ON2 · Getting Started: a checklist that ticks itself
- After **Start Exploring** (not after Skip) a quiet capsule **Getting Started** sits at the right end of the title bar and opens its
  checklist once by itself, so the user knows where it is. A click opens and closes it. Six things to do, in the user's own folders:
  type a path (⌘L), search this folder (⌘F), look at a file with Quick Look (Space), open two folders side by side (⌃⌘2), collect a
  file in the Drop Stack, open the command palette (⌘K).
- **A line ticks when the user does the thing, however they do it** — shortcut, menu, button or mouse. "2 of 6" in the capsule follows.
  A thing done before the checklist started does not count by itself.
- **Show Me** beside a line closes the list and points at the real control with a small tip ("This is the address bar. Click its empty
  part, or press ⌘L, and type a path."). A hidden control is shown first, or the tip names the menu line.
- When all six are ticked the list says so, with a small picture, and the capsule goes away for good. **Hide Getting Started** does it at any time; Help ▸
  **Getting Started** brings it back, with what is already ticked. It is remembered over a relaunch and is the same in every window.
- Lane: `Features/Welcome`, Core `GettingStarted.swift`. Seam: a `titleBarItems` contribution (X19's).

### FI1 · Bring your Finder favorites with you
- Asked for on 30 December 2026. After an update, and for a new user right after Welcome, a dialog lists the folders of Finder's sidebar that are not in Super Explorer's yet, all
  ticked, with a picture. **Import 5 Folders** adds the ticked ones under what is already in Favorites; **Not Now** (Esc, ⌘W) changes nothing.
- It comes once. With nothing new in Finder it does not come at all. File ▸ **Import Favorites from Finder…** opens it at any time, and says so when there is nothing to import.
- Nothing is removed from or reordered in Favorites, Finder's own list is only read, and macOS asks no permission for it.
- Lane: `Features/FinderImport` (new), Core `FinderFavorites.swift`. Tests `FI1_FinderImportTests`, `FI1_FinderFavoritesTests`. Pictures `docs/screenshots/FI1-*.png`.

### TB2 · Tabs start after the sidebar
- With the sidebar shown, the first tab starts at the sidebar's right edge, lined up with where the content area begins, instead of
  right beside the window's close / minimise / zoom buttons. Dragging the sidebar's divider moves the start of the tabs with it.
- Hiding the sidebar (⌃⌘S) slides the tabs left with it, as far as the window's buttons and no further; showing it brings them back. In full screen the
  tabs start at the left edge as before.
- "+", dragging tabs, files dropped on a tab, the Update and Getting Started capsules and the empty part of the row (it still drags the
  window) work as before. In a narrow window the tabs shrink first; the capsules give way as before.
- Lane: `Features/Tabs`. Follows the split view (`NSSplitView.didResizeSubviewsNotification` + the sidebar view's frame), no polling.

### TB4 · A new tab opens on the Desktop, as the last tab
- "+" and ⌘T open the Desktop in a tab after all the others, and that tab shows — whichever tab you were in (it used to go right after the
  current tab, in the middle of the row, on the folder chosen for new windows).
- Settings ▸ General ▸ **New tabs open**: Desktop (default), Current folder, Home folder, Same as new windows. "New windows open" stays its own choice.
- "Open in New Tab" on a folder still opens beside the tab it came from.
- Lane: `Features/Settings/NewWindows.swift`, Core `Preferences.swift`. Tests `TB4_NewTabTests`. Pictures `docs/screenshots/TB4-*.png`.

### TM7 · A saved setup that is already open: the chip just switches to it
- Clicking a chip in the footer whose setup is **open in another tab** shows that tab at once — no question. If that tab is in another window,
  the window comes to the front with the setup's tab showing. Afterwards the setup's terminal has the keyboard.
- A setup open in several tabs goes to the one in the clicked window (the one shown most recently), else to the one in the window that was in
  front most recently. A chip whose setup is open **nowhere** still asks (Open in New Tab / Open Here / Cancel); a click on the chip of
  the tab you are in only gives its terminal the keyboard. The » menu's lines click like chips.
- **Open in New Tab** is now the first line of every chip's right-click menu (Open in New Tab · Rename… · Update with This Tab · Remove): the way to
  open a second copy of a setup that is open already.
- AC: same-window and other-window switches with no question and the terminal focused; the not-open chip still asks; the menu line opens a second copy.
- Lane: `Features/TerminalSetups` only (`TerminalSetupActions.choose` / `openTab(of:preferring:)` / `goTo`, the strip's menu). Tests
  `TM7_SetupChipSwitchTests`; `TM5_TerminalSetupsTests` follow the new behaviour. Pictures `docs/screenshots/TM7-chip-switches[-dark].png`.

### TM8 · A saved setup remembers its splits, and "Update Setup" saves a changed tab again
- A tab with a split terminal (shells in folders of their own, dividers moved) saved as a setup comes back from its chip — in a new tab, with
  Open Here, and after a quit and relaunch — with the same shells, the same divider positions and each shell in its folder. (Reproduced first in
  an e2e: the save, the chip and the relaunch already kept all of it; what was missing was a way to save a tab that is already a setup again.)
- While the tab IS a saved setup and its structure differs from what was saved (a new split, a closed shell, a moved divider, another
  layout, a pane turned into a terminal or back), the footer shows **Update Setup** where Save Setup sits (VoiceOver: "Update “name” with this tab"); one click saves the tab over the
  setup — everything as it is now, folders included, no sheet — and the button goes. Browsing to another folder, a `cd`, another view or sort
  never shows the button (a terminal follows its file pane, so it would always be there). View ▸ Terminal ▸ **Update Setup** (no shortcut) does the same. While nothing differs there is no
  button, and nothing is ever saved automatically. A tab just opened from its setup, or restored by the session, is exactly the setup.
- Core: `SetupArrangement` / `TerminalSetup.differs(from:)` compares the structure only (layout, shares to the thousandth, which panes are files or
  terminals, each terminal's split tree with its shares) and ignores folders, view, sort, hidden flag, ids, the focused shell, history and selection. CoreTests `TerminalSetupDifferenceTests`.
- Lane: `Features/TerminalSetups` (the strip's second leading button, `TerminalSetupActions.pendingUpdate` / `updateThisTab`), Core `Terminal/TerminalSetups.swift`.
  Tests `TM8_SetupSplitsTests`; pictures `docs/screenshots/TM8-setup-with-splits[-dark].png`, `TM8-update-setup-button.png`.


### NB1 · Super Drop: see the other computer on the map
- Click **Super Drop** in the sidebar (or Go ▸ Super Drop, **⇧⌘R**) and a tab opens with this computer in the middle of a map. Open Super Drop on another
  computer on the same network and it appears on the map within 2 s with its name, "Mac" / "Windows" and its short ID, and a small picture made from its
  ID. The ID is the same after the app or the computer restarts. Quit the app on the other computer and it leaves the map. Alone on the network the map
  says "Looking for computers…".
- A second ⇧⌘R / click shows the open map instead of opening another; the tab comes back after a relaunch and the app announces from launch once the
  map was opened once (before that it announces nothing and asks for no Local Network access).
- The rules both apps follow are the rule book `docs/superdrop/RULEBOOK.md` (Super Drop protocol 1) and the sample vectors in `docs/superdrop/samples/`,
  which the Mac (CoreTests) and the Windows app run as tests. A hello is NOT proof of identity (NB2's TLS proves the key).
- Lane: `Features/SuperDrop` (service, key store, Bonjour + directory transports, map view), Core `SuperDrop/`. Shared files touched (additive):
  `PaneViewMode.superDrop` and `listsFolder` / `isTerminal` split (Core terminal files, a few app call sites), `BrowserModel.showSuperDrop` / `filePane`,
  path bar crumb, window title, tab icon, `AppEnvironment` (4 variables), Info.plist (`NSBonjourServices`, `NSLocalNetworkUsageDescription`),
  `verify-dmg.sh`, `R2_AboutTests`, E2EKit's launch-ready check (accepts `superdrop.map`).
- Tests `NB1_SuperDropMapTests` (+ opt-in `NB1_SuperDropRealBonjourTests`), CoreTests `NB1_SuperDropTests`. Pictures
  `docs/screenshots/NB1-superdrop-map[-dark].png`, `NB1-superdrop-empty.png`.

### NB2 · Super Drop: send one file, and the other person accepts or declines
- Pick a computer on the Super Drop map and press **Send File…** (under its node; also its right-click menu and File ▸ Send File with Super Drop…). Choose one file.
  The node says "Waiting for OFFICE-PC…". On the other computer a question appears: "“ANNA-MBP” wants to send you a file", with who (the picture made from its ID,
  its name, Mac / Windows), the file's icon, name and size, and **Decline** / **Accept**. The question is a card in the transfers panel (the toolbar ring shows a
  question mark and never opens by itself; the Dock bounces once while the app is in the background) and, when the map is open, on the map itself.
- **Accept**: the file arrives in Downloads (never over a file already there: "name 2"), opens normally, is marked as downloaded from outside, and ⌘Z puts it in the
  Trash. **Decline**: the sender sees "Declined"; **not one byte of the file was sent**. **Nobody answers for two minutes**: the question goes away and the sender sees
  "No answer". A computer without room says so on its card and offers no Accept; the sender sees "Not enough space on OFFICE-PC". Either side can cancel from the
  transfers panel; the other shows "Cancelled" and nothing is left.
- The line is TLS 1.3 from the first byte; each side proves its ID with the key behind it. A computer on the map that answers with another key is refused:
  "This is not the computer you picked." Rules for both apps: `docs/superdrop/RULEBOOK.md` §8 connection, §9 messages, §10 receiving, samples `frames.json` and `certificate.json`.
- Lane: `Features/SuperDrop` (exchanges, question card, send), Core `SuperDrop/` (frames, messages, certificate, the two conversations as pure machines, the TLS and line
  wrappers). Shared files touched (additive): TR1 `Transfers/*` (a question seam, `beginNetwork`, `TransferKind.send/.receive`), `JournalOp.receive` (+ undo, Get Info follow),
  `AppEnvironment` (`SE_SUPERDROP_ANSWER_TIMEOUT_MS`, `SE_SUPERDROP_FREE_BYTES`), `ClipboardPlanTests`, `CLAUDE.md`.
- Tests `NB2_SuperDropSendTests` (e2e, real TLS over loopback between app copies), CoreTests `NB2_*`. Pictures `docs/screenshots/NB2-question-card[-dark].png`,
  `NB2-question-card-popover[-dark].png`, `NB2-sending.png`, `NB2-declined-dark.png`.

### NB3 · Super Drop: answer from a system notification, even with no window open (first half; NB3b is the login helper)
- Another computer sends you a file while you work in another app: a notification appears, "“Maya’s MacBook Pro” wants to send you a file", with the file's name and size and **Accept** / **Decline** buttons. Press one and the answer
  goes back without Super Explorer coming forward; **Accept** receives the file exactly as in the app (Downloads, checked, marked as downloaded, ⌘Z). It works with every window closed (the app stays running). A second notification says
  "Report.pdf arrived from “Maya’s MacBook Pro”" with **Show**, which opens Downloads with the file selected, when the app is in the background or has no window.
- **One question has one answer**: answer in the notification and the card in the app goes; answer in the app and the notification goes; the two-minute timeout or the sender cancelling takes both away. A late or double press does nothing.
- **If notifications are off, not allowed yet, or hidden by a Focus**, the question waits in the app as before and the **Dock icon shows a badge** with the number of open questions. Super Explorer never asks for the permission by surprise: while
  it is not decided the map shows one dismissible line, "Answer from anywhere: get a notification when someone sends you files." with **Allow Notifications**; when it is off, "Notifications are off for Super Explorer, so questions wait here." with **Open Notification Settings**.
- Not here (NB3b): receiving while Super Explorer is quit. The seam it needs is one place that presents a question (`SuperDropQuestionPresenter`) and one that resolves an answer (`SuperDropExchanges.answer`).
- Lane: `Features/SuperDrop`, Core `SuperDrop/SuperDropQuestion.swift`. Shared files touched (additive): `AppEnvironment` (`SE_SUPERDROP_NOTIFICATIONS`), `CLAUDE.md`. No rule book change (nothing on the line changed).
- Tests `NB3_SuperDropNotificationsTests` (e2e, two app copies, a recording stand-in for the system's notifications), CoreTests `NB3_SuperDropQuestionTests`. Pictures `docs/screenshots/NB3-map-allow-notifications[-dark].png`,
  `NB3-map-notifications-off.png`. The real banner cannot be pictured from inside the app (hand check).

### NB3b · Super Drop: receive files while Super Explorer is closed (Mac side)
- **Asked once.** On the Super Drop map, after the notifications line is answered, one dismissible line: "Receive files even when Super Explorer is closed. A small icon stays in the menu bar." with **Turn On** and ✕. The ✕ is
  remembered and the line never returns. Settings ▸ **Super Drop** has the same switch, "Receive when closed", with "Keeps a small icon in the menu bar." **Nothing runs in the background before the person says yes.**
- **Turned on**: a small helper app inside Super Explorer (`Contents/Library/LoginItems/Super Drop.app`) is registered as a login item and starts at once; a Super Drop symbol sits in the menu bar. If macOS wants the person's approval
  first, Settings shows a line and **Open Login Items Settings…**.
- **With Super Explorer quit**, the helper announces this computer with the same ID and name and listens. A file sent to it comes as the same notification as in the app, Accept / Decline; Accept receives exactly as in the app
  (Downloads, checked, marked as downloaded). "Report.pdf arrived" has **Show**, which opens Super Explorer on the file. With notifications off the question waits in the menu bar icon (a dot; its menu has Accept and Decline).
- **When Super Explorer opens again** the helper steps back at once: it stops announcing and taking new questions, an accepted transfer runs to its end, a question already asked stays answerable. The sender never sees two computers.
  Quitting hands back to the helper.
- **One switch stops it all**: off in Settings, or **Turn Off** in the helper's menu: sending and listening stop, the icon goes, the login item is unregistered. The menu also has Open Super Explorer and Super Drop Settings….
- Lane: `Sources/SuperDropHelper/` (new SwiftPM executable target), `Features/SuperDrop/SuperDropBackground*.swift`, Core `SuperDrop/SuperDropHandOver.swift` / `SuperDropLoginItem.swift` (the key store, transports, gate and notification kit moved from the app into Core for the helper).
  Shared files touched (additive): `Package.swift` (target), `Makefile` + `scripts/sign-app.sh` + `scripts/verify-dmg.sh` (the nested helper), `E2ESocketServer` (moved to Core), E2EKit `SuperDropHelperApp`, `CLAUDE.md`.
- Tests `NB3b_SuperDropReceiveWhenClosedTests` (e2e: the app, the helper and a sender as real processes over real TLS), CoreTests `NB3b_SuperDropHandOverTests`. Pictures `docs/screenshots/NB3b-map-receive-when-closed.png`,
  `NB3b-settings-super-drop[-dark].png`. Hand checks: the real "Background item added" banner and Login Items approval, the real notification and Local Network prompts for the helper's bundle id, the status item's picture, a Developer ID build's shared Keychain item, an X19 update with the helper running.

### NB4 · Super Drop: send many files and whole folders, with progress and Cancel (Mac side)
- **One transfer.** The map's **Send Files…** (also right-click on a node and File ▸ Send Files with Super Drop…) takes several files AND folders. They go as ONE transfer: the other computer sees one question, "“ANNA-MBP” wants to send you 1,030 items",
  with the top-level names (a folder as a folder), the total size and Accept / Decline; the notification and the login helper say the same.
- **Same structure.** A folder of 1,000 photos in nested folders arrives in Downloads with the same structure, every file checked by size and SHA-256. Each top-level item lands under its own name; a taken name becomes "Photos 2" / "notes 2.txt", nothing is ever
  overwritten, and nothing shows under a real name before the whole transfer is checked.
- **Progress** on both sides in the transfers list: "1.2 GB of 4.8 GB — 12 MB/s — about 2 min left" and the file being sent. **Cancel** from either side at any time (the row or the map): the other side says "Cancelled by NAME" and the receiver keeps nothing.
- **Second transfer**: a second send to the same computer waits ("Waiting for the transfer before it…") until the first ends; sends to different computers, and different senders to one computer, run side by side.
- **⌘Z** after a receive sends everything that arrived to the Trash in one step. The Mac stays awake while a transfer runs. Symbolic links and aliases are not sent ("2 links were not sent").
- Rule book: `docs/superdrop/RULEBOOK.md` §9.3–§9.10, samples `frames.json` and `paths.json`. The login helper receives folders too but does not journal (its receives are not undoable).
- Lane: `Features/SuperDrop`, Core `SuperDrop/` (walker, paths + list, tree writer, offer text, receive holder). Shared files touched (additive): `Transfers/TransferText.swift` (speed, titles, waiting line), `Features/Transfers/Transfer.swift`, `SuperDropNotifier`, `SuperDropIncomingGate`,
  the helper (`HelperReceiver`, `HelperController`, `HelperMenu`), NB2's e2e menu title, `CLAUDE.md`.
- Tests `NB4_SuperDropManyFilesTests` (e2e, real apps, real TLS over loopback), CoreTests `NB4_*` (paths samples, walker, tree writer, sessions over loopback, the 10,000-file measurement). Pictures `docs/screenshots/NB4-question-many-items[-dark].png`, `NB4-progress.png`.

### NB5 · Super Drop: every name and every size arrives safely on the other system (Mac side; names and sizes only, NB5b carries the Mac-only data)
- **A name that the other system cannot hold is changed there, and both people are told.** "Report: 3/4?.pdf" sent to a Windows computer arrives with a legal Windows name; the sender's row says "2 names were changed on OFFICE-PC" and the receiver's row says "2 names were changed to fit this computer", each with **Show**: a list of old → new (first 100, then "and N more").
  Windows is not built here: a Mac receiver can be made to apply Windows' rules in the end-to-end tests, and the rules are proved on vectors both apps run (`names.json`).
- **Mac to Mac is unchanged**: a name arrives byte for byte wherever this Mac can hold it (`:`, emoji, a decomposed `é`, a nested `.gitignore`); only a top-level name loses its leading dot. Nothing is replaced: a taken name becomes "Invoice 2.pdf"; two names that are one after cleaning or case folding no longer refuse the transfer, the second is numbered and counts as a changed name.
- **The size is checked before a byte is sent**: "Not enough space on OFFICE-PC for 4.8 GB"; a file bigger than the receiving disk can hold one file (FAT32, exFAT) is declined with "OFFICE-PC can’t store files over 4 GB", the limit asked of the volume, not guessed from its format; a path too long for the receiver is shortened by the name rules, never failed half way.
- Rule book §11 (one table of rules per receiving system), §9.3 / §9.4 / §9.10 / §10 updated, samples `names.json` (new, made by an independent Python script), `paths.json`, `frames.json`.
- Lane: Core `SuperDrop/SuperDropNameRules`, `SuperDropPaths`, `SuperDropMessages`, `SuperDropMachines`, `SuperDropReceiving`; `Features/SuperDrop/SuperDropNamesView`. Shared files touched (additive): `AppEnvironment` (`SE_SUPERDROP_MAX_FILE_BYTES`, `SE_SUPERDROP_RECEIVER_RULES`), `Transfers/Transfer.swift`, `Transfers/TransferListView.swift`, `CLAUDE.md`.
- Tests `NB5_SuperDropNamesTests` (e2e, two real apps over loopback, a Windows-rules receiver by the seam, a real FAT32 image), CoreTests `NB5_SuperDropNamesTests`. Pictures `NB5-names-changed[-dark].png`, `NB5-names-list[-dark].png`.

### NB5b · Super Drop: Mac apps, links, Finder tags and Mac-only data arrive as they are (Mac side)
- **Mac to Mac, nothing is lost.** An app arrives as an app: its icon, Kind "Application", its frameworks' `Versions/Current` links and executable bits intact, and `codesign --verify --deep --strict` passes on the copy (it opens after the system's first-launch question, because the receiver's own download mark is on it). A Finder alias arrives as an alias.
- **Finder tags (standard and a custom colour), the Finder comment, a folder's custom icon, hidden, locked, both dates and a `0755` script arrive as they left.** The receiver's list shows the tag dots, Get Info the comment and dates, the folder its icon, the script runs.
- **Links inside an item stay links** (`Current -> A`, `lib/libfoo.dylib -> libfoo.1.dylib`). A link that points outside its item, or by an absolute path, is left out and counted on both sides: "1 link was not sent." Sockets, devices and pipes too.
- **Nothing can hurt the receiver.** The sender's quarantine mark and system attributes are never applied; the receiver's own quarantine mark is on every file and folder; no setuid / setgid / sticky bit, no group- or other-writable mode, no ACL; no entry is written through a link; hostile Mac data (too big, too many, bad names, a link out of its item) refuses the whole transfer before a byte is written.
- **To Windows and back.** Windows keeps what it cannot apply in one NTFS stream `superdrop.mac`, applies none of it and sends it back as it came; a Mac app and a tagged file make the round trip and arrive as they left (`Icon\r` is `Icon_` on Windows and has its Mac name again). Windows is not built here: a Mac receiver under `SE_SUPERDROP_RECEIVER_RULES=windows` stands in (one attribute `app.superexplorer.superdrop.mac`).
- Rule book §12 (new) and §9.3 / §9.4 / §9.7–§9.10 / §10.5 updated, samples `macdata.json` (new), `frames.json`. Wire format: a structured per-entry object `m` on `list` entries, big attributes after the file's data in one stream (why: rule book §12.1).
- Lane: Core `SuperDrop/SuperDropMacData`, `SuperDropMacReader`, `SuperDropLinks`, `SuperDropWalker`, `SuperDropTreeWriter`, `SuperDropReceiverSession`, `SuperDropSenderSession`, `SuperDropMachines`, `SuperDropMessages`, `SuperDropPaths`. Shared files touched (additive): `AppEnvironment` (`SE_SUPERDROP_HOSTILE_SENDER`), `SuperDropExchanges` (walk call), `SuperDropMapViewController` (the sender's "links not sent" line `superdrop.links:<id>`), `SuperDropOfferText.links(count:)`, `NB2_SuperDropSessionTests` (the harness takes `rules:` / `hostile:` / `standIn:`), `CLAUDE.md`.
- Tests `NB5b_SuperDropMacDataTests` (e2e: app + framework, Mac data and links, Mac to Windows rules and back, a hostile sender; real apps over TLS) and CoreTests `NB5b_SuperDropMacDataTests` (codec, rules, links, writer, sessions, samples). Pictures `NB5b-tags-arrived[-dark].png`.

### NB6 · Super Drop: a broken connection continues where it stopped
- **The line breaks, nothing is lost.** Within ~15 s both rows and the map say "Paused — waiting for OFFICE-PC" (the receiver: "… waiting for ANNA-MBP"); the bar stays where it was, Cancel still works, nothing that arrived is removed (it stays in the receiver's hidden working folder, never under its real name before the whole transfer is checked). A paused transfer does not spin the toolbar ring and does not keep the Mac awake.
- **It comes back by itself** — same address, a new address (the sender finds the computer by its ID on the map), after sleep / wake or a network change, after either app quit and started again — with **no new question and no click**. Files already checked are not sent again; the file in progress continues from the last piece the receiver had safely on disk (written and `fsync`ed), and the SHA-256 of the whole file is rebuilt from the bytes on disk, so the final check is still one hash.
- **Only the same computer can continue**: a resume is accepted only on a TLS line whose peer ID equals the ID the transfer was agreed with, for a transfer the receiver still holds; anything else is answered "unknown transfer" and writes nothing.
- **A file that changed while paused starts over, the others do not** (size, modification date, file identity compared with what was listed). A file that became bigger is checked against free space and the volume's file-size limit again (NB5's words) and left out if it no longer fits; the rest continues.
- **24 hours.** After 24 h without contact both sides say "No contact with OFFICE-PC for 24 hours" and offer **Try again** (wait another 24 h) and **Remove** (the receiver deletes what it holds; the sender forgets it). Cancel on either side ends it for both (the other side learns at its next contact).
- **⌘Q is a pause** for a Super Drop transfer on both sides (TR1's 5 s hold still applies); the sender continues by itself after the next launch. A local copy or move still cancels on ⌘Q. The staging ledger keeps a valid paused Super Drop holder across launches (removed at launch only when it has no valid record or no contact for 30 days).
- Rule book §13 (new), samples `resume.json` (new) and `frames.json` (resume vectors), wire change: optional `"resume":1` in the hello, `resume` / `have` / `change` / `go` messages, `ping` every 5 s (15 s of silence = dead line).
- Lane: Core `SuperDrop/SuperDropResume` (record, receive book, change rule, outgoing record), `SuperDropMachines`, `SuperDropReceiverSession`, `SuperDropSenderSession`, `SuperDropLine` (keep-alive), `Features/SuperDrop/SuperDropExchanges`, `SuperDropMapViewController`. Shared files touched (additive): `FileOps/StagingLedger`, `Transfers/Transfer*`, `AppServices`, `AppEnvironment`, `Sources/SuperDropHelper/HelperReceiver` + `HelperController`, `NB2_SuperDropSessionTests` (harness: the receive book), `CLAUDE.md`.
- Helper: a transfer the helper itself was receiving resumes in the helper; a resume for a transfer it does not hold is answered `later` (the sender waits); the helper does not take over the app's holder.
- Tests `NB6_SuperDropResumeTests` (e2e, real apps over real TLS: cut line, receiver / sender restart with a new port, wake and network change, changed file, 24 h by the seam, Try again, impostor) and CoreTests `NB6_*` (record, ledger, machines, rules from the samples, two real sessions over loopback TLS, 1 GiB bench). Pictures `NB6-paused[-dark].png`, `NB6-paused-row.png`, `NB6-no-contact.png` (taken in the VM: flat, no glass).

### NB7 · Super Drop: trust a computer, or block it
- **The first time two computers meet, both people see the same six digits.** The question card says "Code 482 913 — check that OFFICE-PC shows the same" with **They match** beside Accept / Decline; the sender's status line says "Ask them to check code 482 913"; the notification body carries the code. Node menu ▸ **Trust…** pairs with no file: the other side gets a small card "ANNA-MBP wants to trust this Mac — code 482 913" with They match / Not now.
- **Both press They match and a green check appears** on the node, the card and the lists; it survives a relaunch. Trusted only when BOTH pressed; They don't match stores nothing and says "The codes don't match. Someone may be between you and OFFICE-PC. Nothing was trusted." Accepting or declining a file never depends on trust.
- **Same name, different computer** shows "Not the OFFICE-PC you trust" on the node, the question card and the notification, with no check; a trusted computer that renames keeps its check and shows its new name.
- **Block** (node menu, and on a stranger's question or pairing card): refused at once, no card, notification, badge, sound or code; the computer may still be seen on the map, drawn as blocked; Unblock in Settings.
- **Strangers are limited**: 3 questions per computer, 12 from all strangers, in 600 s; the 4th is refused at once and the sender reads "OFFICE-PC isn't taking more questions from you right now. Try again in 9 minutes." Trusted computers are never limited.
- **Settings ▸ Super Drop** lists Trusted computers (name, short ID, since, Stop Trusting) and Blocked computers (Unblock). Every action is also a Command.
- Rule book §14 (new), samples `pairing.json` (made by the independent `make_pairing.py`). Lane: Core `SuperDrop/SuperDropPairing`, `SuperDropPairingSession`, `SuperDropTrust`, `SuperDropTrustText`, the machines / sessions / messages; `Features/SuperDrop/SuperDropTrustCenter` and the cards, map and Settings; the NB3b helper reads the store and refuses the same way. Shared file touched (additive): `AppEnvironment` (`SE_SUPERDROP_PAIRING_MS`).
- Tests CoreTests `NB7_*` (50) and e2e `NB7_SuperDropTrustTests` (VM, real apps over real TLS). Pictures `NB7-code[-dark].png`, `NB7-trusted[-dark].png`, `NB7-settings.png`.

### NB8 · Super Drop: always the fastest road, and I can see which one
- **The map says the road.** Each computer's node reads "Mac · IASV…OCI3 · Cable" or "… · Wi-Fi" with an SF Symbol and a VoiceOver word; both roads up = Cable; a computer whose road cannot be told shows nothing. The transfer row's speed line names it ("12 MB/s over Cable"). The words come from the system (`NWBrowser.Result.interfaces`), never from an address.
- **The quickest road is used.** A computer reachable over several roads is tried cable first; a road that does not connect within 2 s is dropped without a word.
- **A cable plugged in mid-transfer speeds it up without stopping**: a new line opens on it and takes work; the row never says "Paused", nothing is asked or sent twice, the SHA-256 of every file holds. A road that disappears while another line is alive: the transfer goes on; with no line left it is NB6's pause.
- **One to four lines at once, decided by measuring**: the sender adds a line only when it makes the speed at least 10 % better, never more than four, never for one file left; a big file is not split.
- **Many small files are not much slower than one big file**: on loopback 10,000 files of 100 KiB take about 1.1-1.2x the time of one 1 GiB file (2.29x before); the other two cases are no slower. `make superdrop-bench` measures it and fails on a miss; it runs before every release.
- Rule book §15 (new), samples `roads.json` and `frames.json` (hello `lines`, `accept` / `go` with `tok`, `join`, `joined`). Lane: Core `SuperDrop/SuperDropRoad`, `SuperDropLineGovernor`, `SuperDropWorkList`, `SuperDropLaneRegistry`, the sender and receiver sessions; `Features/SuperDrop` map, exchanges and test seams. Shared files touched (additive): `AppEnvironment` (`SE_SUPERDROP_LINES`, `SE_SUPERDROP_ROADS`, `SE_SUPERDROP_ROAD_THROTTLE_MS`), `Transfer` (`road`, `lineCount`), `Makefile` (`superdrop-bench`), CLAUDE.md.
- Tests CoreTests `NB8_*` (rules, join, multi-line loopback TLS, bench) and e2e `NB8_SuperDropRoadTests` (VM, real apps over real TLS with the road seam). Pictures `NB8-road-cable[-dark].png`, `NB8-faster.png` (taken in the VM: flat, no glass).

### NB9 · Super Drop: decide who can see me
- **Three choices: Everyone here, Only computers I trust, Nobody** (Settings ▸ Super Drop and the menu of my own node). Only trusted shows no name on the network; computers I trust see me by name with the check, strangers do not see me at all and are refused like NB7's limit. Nobody announces nothing; sending still works, running transfers go on, a paused one waits and says so. The map says my state under my node.
- **A new network starts hidden and asks once**: "New network. Who can see this Mac here?" with the three choices; the answer is remembered per network; switching networks takes effect within seconds. Measured without Location permission, hashed, never shown or sent.
- **Choose where received files go** (Settings ▸ Super Drop ▸ Save received files to); a folder that is gone puts files in Downloads and says so once. The helper follows.
- **Accept without asking** per trusted computer (off by default): its files arrive with a notification and the usual row, no question; every other check still declines.
- Rule book §16, samples `visibility.json` (independent `make_visibility.py`). Tests CoreTests `NB9_*` (46) and e2e `SuperDropVisibilityTests` (VM). Pictures `NB9-settings[-dark].png`, `NB9-new-network.png`, `NB9-only-trusted.png` (VM: flat, no glass). Shared files touched (additive): `Transfer` (`Pause.hidden`), `AppEnvironment` (`SE_SUPERDROP_NETWORK_ID`), CLAUDE.md.

### NB10 · Super Drop: arrange the map like your own room
- **Drag a computer and it stays there** (angle + distance round me, normalised so a resize keeps it; never overlaps another computer or me; a computer nobody placed takes NB1's lowest free slot away from hand-placed ones). Right-click the empty map ▸ **Reset Arrangement** asks first. Placements are stored by ID (500, oldest unseen first), local only, apart from automatic places (NB13 builds on that).
- **A trusted computer that stops announcing stays in place, grey**, with "Last seen 2 hours ago" (refreshed each minute); Send Files… is dimmed with the reason, a paused transfer still shows, it is normal at once when it returns; strangers leave as before.
- **My name and colour**: Settings ▸ Super Drop ▸ Name (empty = the computer name; cleaned and cut as you type) and Colour (Automatic + the eight hue names), also from my node's menu; other computers see them within a second (hello key `c`, the helper too). NB9's trusted-only mode and NB7's trusted-name rule are unchanged.
- **Keyboard, VoiceOver and a list**: ⌥⇧ + arrow moves the picked computer a step, Return sends, Esc picks nobody; every node has a full label and custom actions (Send, Trust / Stop Trusting, Block, Move Left / Right / Closer / Farther); a Map | List switch (View ▸ Show Super Drop as List / as Map, remembered) shows the same computers and states in a sortable table with the same menu.
- Rule book §17 (+ §1.6, §2.1, §2.3, §4, §5), samples `placements.json` (independent `make_placements.py`). Tests CoreTests `NB10_*` (20), e2e `SuperDropArrangeTests` (VM, 5). Pictures `NB10-arranged[-dark]`, `NB10-last-seen`, `NB10-list[-dark]`, `NB10-name-colour` (VM: flat, no glass). Shared files touched (additive): `SuperDropQuestionCard.swift` (`SuperDropSend.choose` refuses a grey computer), `SuperDropExchanges.swift`, the helper, CLAUDE.md.

### NB11 · Super Drop: send from anywhere in the app
- **Right-click ▸ Send with Super Drop ▸ computer** (next to Share) and **File ▸ Send with Super Drop ▸**: the computers I can send to now, trusted first with a check, then others by name; a grey (NB10) computer is shown dimmed, a blocked (NB7) one never; at most 12, then **Other Computers…** (the map in choose mode) and **Open Super Drop**. Nobody on the map: one dimmed line "No computers nearby". Only for sendable files and folders.
- **Drag onto a computer**: under the sidebar's Super Drop row the computers are rows (trusted first, at most 8, then "More…"; hidden until Super Drop was used); a drop on a row, or on a node of the map, sends. The row or node lights while it would take the drop; a grey or blocked one refuses; empty map space does nothing. The drop is answered copy, never move: the originals stay, nothing is journaled.
- **Drop Stack**: the card has **Send with Super Drop ▸** with the same computers, and dragging the stack's fan onto a computer sends too. Sending is a copy: the stack keeps its items.
- **Send with Super Drop…** (File menu and the palette, no shortcut) opens the map in **choose mode**: "Choose a computer to send “Report.pdf”" with Cancel (Esc); a click or Return on a node sends and ends the mode.
- **History** (map ▸ History, palette: Show Super Drop History): the last 100 transfers, both directions, with the same words on both systems (Sent, Received, Declined, No answer, Cancelled, Failed + reason). **Show in Folder** opens a new tab on the folder with the items selected; items that are gone say Gone. The login helper writes its own history file; the app shows both merged by date. Clear History asks first. Paths and outcomes only, local, never sent.
- Rule book §18. No new wire message: every way ends in the existing send path, so trust, limits, roads and resume hold unchanged. Tests CoreTests `NB11_*` (16), e2e `SuperDropSendAnywhereTests` (VM, 12). Pictures `NB11-choose`, `NB11-history[-dark]` (VM: flat, no glass). No picture of the sidebar rows or of the open right-click menu: the flat in-process picture does not draw the SwiftUI source list and the VM cannot capture a menu window; both are asserted through state and are hand checks. Shared files touched (additive): `Contributions.swift` (`SidebarItem.fileDrop` / `isDropTarget`), `SidebarView.swift`, `DropStackCardView.swift`, `E2EDriver+Input.swift` (an exact menu title wins over the ellipsis-insensitive match), `DS1_DropStackTests.swift` (the menu block test allows the new line after Share), CLAUDE.md.

### NB12 · Super Drop: why can't I see the other computer?
- **"Don't see a computer?"** (a quiet link under the map; Go ▸ Why Can't I See a Computer?, the palette): a panel on the map with eight checks in a fixed order, each a tick, a cross or "can't tell", one sentence and at most one fix button: Super Drop running, macOS allows the local network (a refused permission is detected from what the system answers, never by asking), the firewall, this Mac is on a network, a VPN, who can see this Mac, other computers found (15 s of looking; a guest or office network that keeps computers apart is named, with **Connect by Address…**), and versions. Check Again. The settings the buttons open are fixed System Settings addresses; nothing of the owner's firewall, VPN or privacy is ever changed
- **Connect to Computer by Address…** (File menu, map right-click, the panel, the palette): type `192.168.1.23`, `office.local` or `[fe80::1]:45871`; a line is made as for any send, the certificate gives the computer's ID, and it joins the map as "Added by address". It is remembered by ID (at most 32) and tried quietly again at launch and when the network changes. A typed address never gets past a computer's decision: hidden, blocked or limited computers still turn it away. My own address is on my block ("Address: 192.168.1.20:45871", copyable)
- **A stable default port (45871)** is tried first, any port when it is taken, so an address usually needs no number
- **"Needs an update"**: a computer whose protocol numbers share none with this one's is named on the map with the reason ("OFFICE-PC has Super Explorer 0.9.0, which can't work with this one. It needs an update."), Send Files… is dimmed, and when it is this Mac that is behind the button reads Check for Updates. Nothing is sent or asked
- Rule book §19. No new wire message. Tests CoreTests `NB12_*` (26), e2e `SuperDropWhyNotTests` (VM, 5). Pictures `NB12-why-panel[-dark]`, `NB12-connect-by-address`, `NB12-needs-update` (VM: flat, no glass)

### NB13 · Super Drop: the map arranges itself (by distance, over Bluetooth)
- **Use Bluetooth to arrange the map** (Settings ▸ Super Drop, File ▸ Use Bluetooth for Super Drop, and a one-line offer on the map). **Off by default.** Only ticking it makes the app create a Bluetooth object, so only then does macOS ask for permission; a user who never ticks it gets no Bluetooth object, question, scan or advertisement. Refused, off or no adapter: one plain line with a button to System Settings ▸ Privacy ▸ Bluetooth, and Super Drop works as before.
- **The signal has no name and cannot be followed.** It is a token that changes every 15 minutes, made from a secret this computer keeps. Only computers that trust this Mac, and computers that may see it on the network (NB9's rule), can tell whose token it is; everyone else sees a new stranger every 15 minutes. "Nobody" sends no signal. Files never travel over Bluetooth.
- **Arrange by distance.** With at least three computers heard over Bluetooth (this Mac included) the map offers it once; View ▸ Arrange Super Drop by Distance turns it on and off (remembered). On: computers sit where they really are, nearer computers nearer, turned to the two computers the person put by hand; a node moves only when the change is clearly more than the noise, so the map never trembles. Off: NB10's places. A computer the person placed by hand never moves by itself.
- **On another network.** A trusted computer heard over Bluetooth but not on the network is drawn dotted with "On another network"; Send Files… is dimmed with the reason. A stranger that cannot be told is never drawn. VoiceOver says "about 3 metres away" when the distance is known.
- Rule book §20. Tests CoreTests `NB13_*` (19, from `samples/signal.json`, made by the independent `make_signal.py`), e2e `SuperDropArrangeByDistanceTests` (VM, 5, with a stand-in radio). Pictures `NB13-arranged-by-distance[-dark]`, `NB13-on-another-network`, `NB13-settings-bluetooth` (VM: flat, no glass). Hand checks: the real permission question, three real Macs in one room, Bluetooth off, battery and Wi-Fi with the map open an hour, a Windows PC, a real-office recording.

### NB14 · Super Drop: share my Wi-Fi with a computer next to me
- **Share Wi-Fi…** appears only on a **trusted** computer shown "On another network" (NB13's dotted node): the node's menu, a button on it, a VoiceOver action, File ▸ Share Wi-Fi with Computer… (`superdrop.share-wifi`) and the palette. Nowhere else.
- **The sheet comes first and sends nothing.** One sentence ("To fill in your Wi-Fi name, macOS asks for Location access.") before the only place the Location question can be raised, **Continue**; **Type the Name Myself** never asks. The network's security is read: a personal-login (enterprise) Wi-Fi says "This Wi-Fi uses a personal login, so it can't be shared." and asks for nothing; an open one shares only its name. The password is typed by the person, never read from the system, checked for shape. **Remember in the Keychain** is off, only offered with the Keychain in use, never a file. Always: "OFFICE-PC will keep this password until you change it. For visitors, share a guest Wi-Fi."
- **Both screens show the same six digits** (NB7's). The other person reads "Maya's MacBook Pro wants to share the Wi-Fi “Home”. Code 482 913." with **Join** / **Not Now** (a notification if the app is in the background, without the password). **The password leaves only when both pressed.** No from either side, a code that does not match, 2 minutes, or a broken channel: both read **"The password was not sent."** A failed join says why (wrong password, network not found, out of range). After joining, the computer is a normal node and files go over Wi-Fi.
- **Rule book §21** (the channel on NB13's radio: GATT, ECDH-signed handshake, AES-GCM frames, order of presses, limits, what Windows uses). Nothing about the password is written anywhere (no log, history, state or file); a share records nothing in the history. Tests CoreTests `NB14_*` (31, from `samples/share.json`, made by the independent `make_share.py`), e2e `SuperDropShareWifiTests` (VM, 11, with a stand-in Wi-Fi and the stand-in radio carrying the stream). Pictures `NB14-share-sheet[-dark]`, `NB14-code[-dark]`, `NB14-join`, `NB14-joined` (VM: flat, no glass). Hand checks: two spare Macs sharing a real WPA2 and WPA3 Wi-Fi, the real Location question, the real GATT link, a real enterprise network refusing, a hotel login page, Remember in the real Keychain of a Developer-ID build, what `associateToNetwork` asks on macOS 27, Windows.

### NB15 · Super Drop: the map is ready before I open it
- **One question, one switch.** No new switch: the NB3b login helper keeps Bluetooth watch while Super Explorer is closed exactly when "Receive files when Super Explorer is closed" AND NB13's Bluetooth switch are on. With Bluetooth on and the background switch off the map shows ONE dismissible offer ("Keep the map ready while Super Explorer is closed?", Turn On is NB3b's own path); Settings ▸ Super Drop says what the switch now does; both say "macOS may ask once more, for Super Drop." Until both are on nothing runs while the app is closed; turning either off stops the helper's radio within a second.
- **The helper keeps watch.** It advertises NB13's token by the same visibility rules (Nobody = nothing), listens 2 s in every 30 s (`SE_SUPERDROP_BT_DUTY_MS` shortens it in tests), resolves tokens of trusted computers only (strangers are counted, never kept), sends and hears nothing while the Mac sleeps, and only watches and receives (no pairing, no Wi-Fi share, no notifications about computers).
- **How it gets tokens without S.** The app writes `signal-window.json` (289 epochs = 3 days of 12-byte tokens, at most 64 computers) only while both switches are on; S and held keys never leave `signal.json`, which the helper never opens (a source-scan test fails if it does).
- **The map is ready.** The helper's own cache (`helper-cache.json`, trusted computers only, 64 entries / 64 KiB) is read by the app before its own discovery answers: seen within 60 s = drawn at once (`fromHelper`), older = grey "last seen"; "Send with Super Drop" lists them (proved with `SE_SUPERDROP_DISCOVERY_DELAY_MS`); a cached computer is never sent to before a live endpoint exists ("“ANNA-MBP” isn't answering right now.").
- **Hand-over** by NB3b's locks: the helper stops its radio, then releases; the app stops its radio before releasing at quit. **Packaging:** the helper's plist has the Bluetooth usage string, it is signed with the Bluetooth entitlement and has no Location key; `verify-dmg.sh` pins all of it.
- **Rule book §22** (and §20.3.1). Tests CoreTests `NB15_*` (19), e2e `SuperDropReadyInBackgroundTests` (4) and `SuperDropReadyMapTests` (5) in the VM. Pictures `NB15-ready-offer`, `NB15-settings`, `NB15-map-ready` (VM: flat). Known deviation: the plan said macOS asks once; for a separate login-item bundle it likely asks a second time. Hand checks: a real login helper on a Developer-ID build with real Bluetooth and the questions macOS asks, the real duty cycle on a laptop (battery, Wi-Fi, Bluetooth audio), sleep / wake on a real lid, two real Macs, Windows.

### NB16 · Super Drop: a computer out of reach, passed on from computer to computer
- **A far computer appears as "Reached through OFFICE-PC".** Computers that keep Bluetooth watch pass on a small "who is near" message (rotating tokens and distances, never a name, key or ID). A trusted computer that is not heard directly but is named in such a message is drawn with "Reached through <relay, or another computer>" and placed from the passed-on distances; strangers are only counted. It turns grey with "last seen" when its last path ends.
- **Send to it.** The network is used first; otherwise the question travels as a sealed envelope (sealed to the one recipient, signed by the sender, read by no computer in between) and the far computer shows the ordinary card after the same checks as any question (block, visibility, limits). On Accept it reaches the sender over a network and the files travel there as always (a one-time ticket stops a second question). With no network road both read: "There’s no network between this Mac and X, so nothing was sent." Files never travel over Bluetooth.
- **The computer in between sees nothing**: no card, notification, badge or sound, nothing stored but counts. Passing is limited (3 steps, 30 s, rates, duplicate and replay checks) and "Help pass signals on" (Settings ▸ Super Drop) is the person's: on by default only for someone who already agreed to the background helper and Bluetooth, dimmed with the reason without them, off stops it at once; NB9 Nobody passes and sends nothing. The login helper passes too while the app is closed, but cannot answer a question for its own Mac.
- Rule book §23 and §14.12 (an optional stored key on a trusted entry); samples `passon.json` made by the independent `make_passon.py`. Tests CoreTests `NB16_*` (58), e2e `SuperDropPassedOnTests` (VM, 8). Pictures `NB16-reached-through[-dark]`, `NB16-no-network`, `NB16-settings` (VM: flat). Hand checks: a real building with three or more Macs, real helpers, the real sleep of the middle Mac, a company network with two parts, battery, Windows, the helper's real GATT link.
