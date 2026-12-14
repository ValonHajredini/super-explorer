# w_12 · Drag and drop like Explorer

- **Phase:** Phase 2 · Core explorer
- **Size:** M
- **Ports Mac story:** D1
- **Depends on:** w_09, w_10
- **Status:** not started

## Goal
Drag files out to Explorer, the desktop or other apps and back in, with Explorer's rules.

## Acceptance criteria
- [ ] Drop on a folder row, the list background, a sidebar row, an address-bar crumb or a tab.
- [ ] Same drive moves, another drive copies; Ctrl copies, Shift moves, Alt makes a shortcut.
- [ ] A folder cannot be dropped into itself or its own subfolder; the cursor says no.
- [ ] Hovering over a folder springs it open.
- [ ] The drag image shows the icon and a count.
- [ ] A drop is a transfer (progress, Cancel) and can be undone.

## Windows notes
- OLE drag and drop with shell data objects so Explorer and other apps accept it.
- Port `DropRules`; identity by volume serial + file ID, never path strings.

## Done when
Core rule tests pass; e2e proves drops through a seam and the drag source with a real mouse drag.
