# w_28 · Undo and redo every file operation, and follow moved folders

- **Phase:** Phase 4 · Power features
- **Size:** L
- **Ports Mac story:** U1
- **Depends on:** w_09, w_10
- **Status:** done (real Recycle Bin restore on another drive and a localized Windows are hand checks)

## Goal
Ctrl+Z takes back any copy, move, rename, new item or delete made in the app.

## Acceptance criteria
- [x] Edit ▸ Undo names the step ("Undo Move of 3 items").
- [x] Items are found by file ID, never by name; nothing is ever overwritten.
- [x] Undoing a copy removes it only if it has not changed since.
- [x] Undoing a delete restores from the Recycle Bin.
- [x] A step that can no longer be undone says why and leaves the history sane.
- [x] After a move or rename, panes, favourites, groups, the Drop Stack and launcher sets follow.

## Windows notes
- Port `Undo/` and `FollowMoves/`. Our own history, 50 levels, in memory.
- Recycle Bin restore through the shell's Recycle Bin folder.

## Done when
Core tests on real files pass; e2e undoes each kind of operation.
