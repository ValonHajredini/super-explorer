# w_27 · Folder sizes

- **Phase:** Phase 4 · Power features
- **Size:** M
- **Ports Mac story:** FS1
- **Depends on:** w_05, w_14
- **Status:** done (hand checks open: a real drive root, OneDrive placeholders, hard links on a real volume)

## Goal
Folder sizes measured in the background and kept current.

## Acceptance criteria
- [x] A setting shows folder sizes in the Size column: "Calculating…", then the size.
- [x] Sorting by Size uses real folder sizes; unmeasured folders sort last.
- [x] The status bar and the disk card show the selected folder's size.
- [x] At most three walks at once; walks for folders no longer on screen are cancelled.
- [x] Sizes refresh after changes on disk.
- [x] A drive root is measured only on request.

## Windows notes
- Port `FolderSizeScheduler`, `FolderSizeRules`, `FolderSizeRanking` unchanged; one walker over `FindFirstFileEx`, hard links counted once, junctions not followed.

## Done when
Core tests ported; e2e holds walks at a gate and counts them.
