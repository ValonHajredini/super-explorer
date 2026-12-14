# w_28 · Undo and redo every file operation, and follow moved folders

- **Phase:** Phase 4 · Power features
- **Size:** L
- **Ports Mac story:** U1
- **Depends on:** w_09, w_10
- **Status:** not started

## Goal
Ctrl+Z takes back any copy, move, rename, new item or delete made in the app.

## Acceptance criteria
- [ ] Edit ▸ Undo names the step ("Undo Move of 3 items").
- [ ] Items are found by file ID, never by name; nothing is ever overwritten.
- [ ] Undoing a copy removes it only if it has not changed since.
- [ ] Undoing a delete restores from the Recycle Bin.
- [ ] A step that can no longer be undone says why and leaves the history sane.
- [ ] After a move or rename, panes, favourites, groups, the Drop Stack and launcher sets follow.

## Windows notes
- Port `Undo/` and `FollowMoves/`. Our own history, 50 levels, in memory.
- Recycle Bin restore through the shell's Recycle Bin folder.

## Done when
Core tests on real files pass; e2e undoes each kind of operation.
