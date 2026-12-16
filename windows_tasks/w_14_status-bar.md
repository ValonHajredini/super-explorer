# w_14 · A status bar that tells you everything

- **Phase:** Phase 2 · Core explorer
- **Size:** S
- **Ports Mac story:** ST1
- **Depends on:** w_05, w_13
- **Status:** done (tested on Windows 10 22H2 only)

## Goal
Item count, selection size, the selected item's path and free space, never overlapping.

## Acceptance criteria
- [x] Left: "7 items", "1 selected (184 KB)".
- [x] Centre: the selected item's path as clickable crumbs, shortened from the left.
- [x] Right: "Data (D:) · 182 GB free".
- [x] Narrow windows switch to short wording by measuring, not by guessing.
- [x] Selecting 100,000 items never stalls the window.
- [x] A command hides and shows the bar.

What the tests prove, and its limits: the drive wording is read off stand-in drives (`SE_VOLUMES_DIR`); a real drive's name
("Data (D:)") comes from the sidebar's list and is not read by a test. Selecting 100,000 items: the bar's own longest step on the
UI thread was 9 ms; the longest stall of the whole select-all, the list included, was 397 ms (budget 700 ms, as in w_05).
Selected folders read "(—)" until folder sizes exist (w_27). Ctrl+/ is the US-layout "/?" key; the real key press is not tested.

## Windows notes
- Port `StatusFit`, `StatusText`, `SelectionSize`, `Crumbs`, `CrumbFit`.

## Done when
Core tests ported; e2e resizes the window and reads the wording.
