# w_05 · A details list you can sort, read and select fast

- **Phase:** Phase 1 · Skeleton
- **Size:** L
- **Ports Mac story:** L1
- **Depends on:** w_02
- **Status:** not started

## Goal
Explorer's details view with the Mac list's speed and per-folder memory.

## Acceptance criteria
- [ ] Click a header to sort, again to reverse; resize, reorder and hide columns from the header's right-click menu.
- [ ] Each folder remembers its sort and columns; a new folder starts with the last used ones.
- [ ] Click, Ctrl+click, Shift+click, Ctrl+A, arrows, Shift+arrows, and a selection rectangle from empty space.
- [ ] A change on disk updates rows in place; selection and scroll stay.
- [ ] A folder of 100,000 files shows its first rows at once and scrolls without stalls.
- [ ] A cut-off name has a tooltip.

## Windows notes
- Virtualised list (`ItemsRepeater` or `ListView` with virtualisation); never one view per entry.
- Port `ListColumns`, `ListViewSettings`, `RowSelection`, `ListDiff`, `FastOrder`, `EntryPipeline`; sort and filter off the UI thread above 3,000 entries.
- Type text resolved once per extension, not per file.

## Done when
A 100,000-file e2e benchmark passes its stall budget; Core tests ported.
