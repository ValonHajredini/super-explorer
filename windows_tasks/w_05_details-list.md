# w_05 · A details list you can sort, read and select fast

- **Phase:** Phase 1 · Skeleton
- **Size:** L
- **Ports Mac story:** L1
- **Depends on:** w_02
- **Status:** done (verified on Windows 10 22H2)

## Goal
Explorer's details view with the Mac list's speed and per-folder memory.

## Acceptance criteria
- [x] Click a header to sort, again to reverse; resize, reorder and hide columns from the header's right-click menu.
  (Resizing and reordering by dragging are there too; no real mouse has tried them.)
- [x] Each folder remembers its sort and columns; a new folder starts with the last used ones.
- [x] Click, Ctrl+click, Shift+click, Ctrl+A, arrows, Shift+arrows, and a selection rectangle from empty space.
  (Shift+click, Shift+arrows, Ctrl+A and a real mouse drag are `W05_RealInputTests`.)
- [x] A change on disk updates rows in place; selection and scroll stay.
  (Files made and deleted by another program, and Back, in `W05_RealInputTests`.)
- [x] A folder of 100,000 files shows its first rows at once and scrolls without stalls.
- [x] A cut-off name has a tooltip.

## Windows notes
- Virtualised list (`ItemsRepeater` or `ListView` with virtualisation); never one view per entry.
- Port `ListColumns`, `ListViewSettings`, `RowSelection`, `ListDiff`, `FastOrder`, `EntryPipeline`; sort and filter off the UI thread above 3,000 entries.
- Type text resolved once per extension, not per file.

## Done when
A 100,000-file e2e benchmark passes its stall budget; Core tests ported.

## Measured (debug build, Windows 10 22H2, 100,000 files)
- Rows painted 0.7 to 0.8 s after the folder is asked; longest UI stall while opening 134 to 184 ms.
- Steady scroll: frame p50 31 ms, p95 41 ms, max 48 ms (2,000 files give the same). Jumps across the folder: max 155 ms.
- Select all 78 ms; Home, End and a refresh with one new file under 50 ms; sort by type about 100 ms of stall.
