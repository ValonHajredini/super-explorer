# w_14 · A status bar that tells you everything

- **Phase:** Phase 2 · Core explorer
- **Size:** S
- **Ports Mac story:** ST1
- **Depends on:** w_05, w_13
- **Status:** not started

## Goal
Item count, selection size, the selected item's path and free space, never overlapping.

## Acceptance criteria
- [ ] Left: "7 items", "1 selected (184 KB)".
- [ ] Centre: the selected item's path as clickable crumbs, shortened from the left.
- [ ] Right: "Data (D:) · 182 GB free".
- [ ] Narrow windows switch to short wording by measuring, not by guessing.
- [ ] Selecting 100,000 items never stalls the window.
- [ ] A command hides and shows the bar.

## Windows notes
- Port `StatusFit`, `StatusText`, `SelectionSize`, `Crumbs`, `CrumbFit`.

## Done when
Core tests ported; e2e resizes the window and reads the wording.
