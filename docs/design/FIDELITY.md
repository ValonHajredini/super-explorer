# Design fidelity — the running app against the Claude Design artboards (Q1)

How this was measured: every `docs/design/*.dc.html` artboard was rendered at 1440×900 (the Preview
board once per file type, with its template filled in), the built app was driven into the same state
at the same window size (fixture folders named like the design's, same view, selection, split layout,
search, sheet, group, Drop Stack…), and each pair was compared two ways — side by side at 2× zoom, and
by diffing the position, size, weight and colour of every text run (the design's markup is the
reference: its numbers are in the `.dc.html` files).

Two things explain most of what was found:

* **The artboards are `content-box`.** A bar written as `height: 40px; border-bottom: 1px` is 41px
  tall in the design; the app (global `border-box`) made it 40. Same for the 3 bars under the title,
  tab widths (`min-width: 150px` + 2×14px padding = 178px), the search field, launcher rows…
* **The shell was copied from `Main.dc.html` once and then drifted** (sidebar 230px instead of the
  design's 210px, preview pane 300/480px instead of 280/440px, sheets anchored a few px too high).

"Left" means a deliberate difference with the reason next to it. Anything marked *content* is data in
the mock (file names, counts, dates, the artboard's own tag list) and not something the app can match.

## Main — Home with groups + launcher

| Deviation found | Result |
| --- | --- |
| Title bar / toolbar / launcher bar / status bar were 40 / 52 / 46 / 28px (design: 41 / 53 / 47 / 29 — height + 1px border) | Fixed (4 values) |
| Sidebar 230px wide (design 210px) | Fixed: 210px, always (see DropStack for why not 250px with the card open) |
| Preview pane 300px (design 280px) | Fixed |
| Tabs 170px (design 178px) | Fixed |
| Search field 300px / 520px when active (design 318px / 540px incl. padding + ring); it was also being squeezed to ~410px by the toolbar's flex sizing | Fixed (`width` instead of `flex-basis`) |
| Sidebar with the 7 Finder tags pushed the disk card off the bottom of the window | Fixed: sections scroll, the disk card stays pinned (as in the design) |
| Status bar "7 items" · "3 groups" as two items; design says "7 items, 3 groups" | Fixed |
| Launcher chips' `⌥1` weight 400 (design 500, inherited from the chip) | Fixed |
| Group tile label / count line-height 1.5px short | Fixed (16 / 13px) |
| Disk card name cut to "Macintos…" | Fixed: wraps like the design's card; at the sidebar's 190px minimum the free space drops below the name instead of breaking it mid-word |
| Locations row: "17.8 GB free" wrapped onto two lines once the sidebar was 210px | Fixed: the trailing text stays on one line, the name gives way (ellipsis) |
| Group strip hint reads "⌘-drag a folder onto another…" (design: "Drag a folder onto another…") | Left: the app's gesture really is ⌘-drag (a plain drag moves the folder); asserted by E7.12 / D3 |
| Tab strip starts at x=80 (design 76) | Left: the native traffic lights are 12px dots, the design draws 10px ones |
| Tags section lists all 7 Finder colours (design: user tags "Urgent", "Clients"); launcher chips show real app icons instead of the design's glyph tiles | Left: data / real icons |
| Status bar shows the selection's path crumbs (design: only on Preview and ColumnView) | Left: two of nine boards show them, kept everywhere |

## Search — scoped search

| Deviation found | Result |
| --- | --- |
| "Open here" launcher bar stayed above the scope bar (design: the scope bar takes its place) | Fixed: launcher bar hidden while the search options bar is up |
| Search field squeezed (see Main) — 540px in the design | Fixed |
| Result rows had no `data-entry-name`, so Finder tag dots never showed in search results | Fixed |
| Hex literals for the scope bar / chips / highlight | Fixed: `--segment-bg`, `--divider`, `--tint-*`, `--mark` tokens |
| Toolbar keeps Up and the view / split switches (the board drops them) | Left: still useful while searching |
| Default match is "Name" (board shows "Name + contents") | Left: product default |

## GroupOpen — opened group

| Deviation found | Result |
| --- | --- |
| Card 24px too high (`min(150px, 14vh)` ≈ 126px at 900px) | Fixed: starts at 150px + the board's 1px frame |
| First tile drawn highlighted (hover state of the mock) | Left: hover only |
| 7 colour swatches (board: 5) | Left: 7 colours are supported |

## LauncherSetup — launcher setup sheet

| Deviation found | Result |
| --- | --- |
| Sheet 20px too high (`min(92px, 8vh)`) | Fixed (`min(93px, 12vh)`) |
| "Show when" control shrink-wrapped; the design's chip fills the 200px column | Fixed |
| Rows 1px short each (44px incl. border; design 44px + 1px border), header 30px (design 31px) | Fixed |
| Radio / checkbox lost the browser's own margins (labels 7px left of the design) | Fixed |
| Tint / button colours defined as hex inside the sheet | Fixed: shared tokens |

## GridView — icon view

Owned by another agent in this pass (`features/grid-view/**`, `details-view/**` are off limits). The
shell around it (sidebar, bars, preview pane, status bar) shares every shell fix above. Left: tiles,
section headers, the "Sort" / "Groups first" chips and the icon-size slider.

## DropStack — collect files, move them together

| Deviation found | Result |
| --- | --- |
| Sidebar is 250px on this board (210px on the other eight), so "Move all to…" / "Copy all to…" fit side by side | Left, on review: the sidebar stays 210px. Widening it only while the stack holds items moved the whole window's content 40px sideways each time the stack filled or emptied (also right under a drop). The card fits 210px instead: the two buttons sit one above the other, long item names end in "…", "Keep the stack after moving" takes two lines |
| Item rows 36px apart (design 37px: 15px name line + 12px origin line) | Fixed (explicit line-heights) |
| "Keep the stack after moving" checkbox without its default margins | Fixed |
| "Moving 4 items from Drop Stack → Documents" is a dark pill in the status bar (the board floats it in the content next to "Folders and files" and says "Dragging Drop Stack: 4 items, 2.6 MB" in the status bar) | Left: the status-bar pill is the shipped D3 behaviour; no content-area pill exists |
| Drop target ring / count badge / "Drop to move here" strip | Checked — matches |

## SplitView — up to 4 panes

| Deviation found | Result |
| --- | --- |
| Pane header colours were `color-mix` approximations of `#F7F7F9` / `#E8F1FD` | Fixed: exact tokens (`--pane-header`, `--accent-tint`) |
| Panes use the full details view (4 columns, 28px rows); the board uses a compact 3-column list with 26px rows | Left: `details-view` is not mine in this pass |
| Preview pane stays open next to the panes (board has none) | Left: ⌘⇧P toggles it; user choice |
| Header badge, back button, crumbs, item/size meta, close button, 2px active ring, 8px gutters, hint line | Checked — matches |

## Preview — click a file (8 file types)

| Deviation found | Result |
| --- | --- |
| Wide pane 480px (design 440px) | Fixed |
| No "Open full size (Space)" icon at the right of the preview header | Fixed: `OpenFullSizeButton` in `PreviewHeader` (Quick Look hides its own copy) |
| Action bar order Open · Open with · Copy path · Add to Drop Stack (design: …Add to Drop Stack · Copy path) | Fixed |
| HTML: page laid out at 1280px and scaled to ~0.3 (design shows a readable ~1:1 mock) | Left: deliberate (faithful layout of real pages; unit-tested `pageLayout`) |
| PDF: Chromium's own viewer (dark toolbar, its own thumbnails, zoom, find, print) instead of the board's light page strip, "Page 1 of 2" and "Find in PDF" | Fixed (E4.8): pdf.js draws the pages in the app — thumbnail strip with the current page framed in blue, pages fitted to the width, "Page N of M" with ‹ ›, "Find in PDF" with highlights and "3 of 17". No zoom, print or page-number box (not in the board) |
| Video: native `<video controls>` instead of the board's custom dark player | Left: native controls give seek / volume / full-screen |
| Code: line-number gutter, no "Open in VS Code" / "Run in Terminal…" buttons | Left: gutter is a shipped feature; the buttons are not planned |
| ZIP shows a collapsible tree (board: flat, expanded) | Left: shipped behaviour |
| Image, Markdown, spreadsheet, ZIP and code frames, header text, bordered cards, mode switches, notes, bottom action bar | Checked — match |

## ColumnView — columns

| Deviation found | Result |
| --- | --- |
| Column width, row height, chevrons, selected / active-path colours, 176px columns | Checked — match |
| Preview column reuses the preview-pane renderer (dark code panel with line numbers + header with the expand icon) where the board draws a light code box under a doc-icon header | Left: one preview code path for pane, column and Quick Look |

## Elsewhere (no artboard of their own)

| Item | Result |
| --- | --- |
| Error toasts | Now `role="alert"` (assertive), rendered next to the polite `log` region, not inside it (an alert nested in a live region is announced twice); both sit in one `region` "Notifications" |
| Hex literals in lane CSS (`#fff`, dashed grey, button border, tint, drop background…) | Moved to tokens in `styles/tokens.css` (`--on-accent`, `--dashed`, `--border-button`, `--tint-*`, `--drop-bg`, `--accent-hover`, `--mark`, `--divider`, `--segment-bg`, `--danger-text`, `--pane-header`) |

## Assertions and screenshots touched

* `tests/e2e/E6.1-launcher-bar.spec.ts`: the launcher bar is now 47px (design 46px + 1px border); the
  assertion asserted the old 46px. No copy assertion changed: the `, 3 groups` join and the
  `role="alert"` toasts were checked against every spec that reads them.
* The ten specs that read toasts look them up as `getByRole('region', { name: 'Notifications' })`
  (was `'log'`): error toasts are no longer inside the log.
* Screenshots refreshed because their subject was restyled: `S0-walking-skeleton`, `E1.5-tabs`,
  `E4.1` … `E4.7` (preview pane / Quick Look), `E5.1`, `E5.23` (search), `E6.1`, `E6.23` (launcher),
  `E7.12-groups`, `-groups-grid`, `-groups-open`, `D3-drag-finish`, `D3-drag-finish-stack`,
  `E8.1-drop-stack`, `E9.1`, `E9.2` (split), `E10.1`, `E10.2` (disk card). Every other screenshot the
  e2e run rewrote was restored.
* Before / after for the three most improved boards: `docs/screenshots/Q1-Search.png`,
  `Q1-LauncherSetup.png`, `Q1-Preview.png` (design | app before | app after).
