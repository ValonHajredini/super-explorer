# w_25 · Drop Stack

- **Phase:** Phase 4 · Power features
- **Size:** M
- **Ports Mac story:** DS1
- **Depends on:** w_12, w_10
- **Status:** not started

## Goal
Collect files from many folders, then move or copy them together.

## Acceptance criteria
- [ ] A card at the top of the sidebar; drop files on it or use "Add to Drop Stack".
- [ ] Shows count, source folders and total size; a list with a remove button per item.
- [ ] "Move all to…" and "Copy all to…" with a folder picker; runs as a transfer.
- [ ] Drag the whole stack out to any folder or app.
- [ ] "Keep the stack after moving".
- [ ] Items follow moves, leave when deleted, and wait when their drive is unplugged.
- [ ] The card can be switched off.

## Windows notes
- Port `DropStack`, `DropStackTransfer` unchanged.

## Done when
Core tests ported; e2e collects from two folders and moves them.
