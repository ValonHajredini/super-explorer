# w_12 · Drag and drop like Explorer

- **Phase:** Phase 2 · Core explorer
- **Size:** M
- **Ports Mac story:** D1
- **Depends on:** w_09, w_10
- **Status:** done on branch windows/w_12 (unit tests: 2 rule suites; e2e `W12_DragAndDropTests`, 10 tests). Hand checks: dropping in a real Explorer window / on the desktop, drops across two real drives, the cursor and drag picture as drawn, spring-loading with a real pointer, undo (w_28 is not built: the journal records every drop).

## Goal
Drag files out to Explorer, the desktop or other apps and back in, with Explorer's rules.

## Acceptance criteria
- [x] Drop on a folder row, the list background, a sidebar row, an address-bar crumb or a tab. (Real drags: list row, sidebar row, icon tile, another program's drag; crumb and the rules through the seam; the tab is w_07's `TabDrop`.)
- [x] Same drive moves, another drive copies; Ctrl copies, Shift moves, Alt makes a shortcut. (Another drive: unit tests only, no second drive in the tests.)
- [x] A folder cannot be dropped into itself or its own subfolder; the cursor says no. (The source is answered "None"; how the cursor looks is a hand check.)
- [x] Hovering over a folder springs it open. (Through the seam; a real pointer resting is a hand check.)
- [x] The drag image shows the icon and a count. (Drawn and measured; its look is a hand check.)
- [~] A drop is a transfer (progress, Cancel): done. Undo: the drop is journaled (`Move`, `Copy`, `NewFile`); the undo itself is w_28.

## Windows notes
- OLE drag and drop with shell data objects so Explorer and other apps accept it.
- Port `DropRules`; identity by volume serial + file ID, never path strings.

## Done when
Core rule tests pass; e2e proves drops through a seam and the drag source with a real mouse drag.
