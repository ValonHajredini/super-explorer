# w_27 · Folder sizes

- **Phase:** Phase 4 · Power features
- **Size:** M
- **Ports Mac story:** FS1
- **Depends on:** w_05, w_14
- **Status:** not started

## Goal
Folder sizes measured in the background and kept current.

## Acceptance criteria
- [ ] A setting shows folder sizes in the Size column: "Calculating…", then the size.
- [ ] Sorting by Size uses real folder sizes; unmeasured folders sort last.
- [ ] The status bar and the disk card show the selected folder's size.
- [ ] At most three walks at once; walks for folders no longer on screen are cancelled.
- [ ] Sizes refresh after changes on disk.
- [ ] A drive root is measured only on request.

## Windows notes
- Port `FolderSizeScheduler`, `FolderSizeRules`, `FolderSizeRanking` unchanged; one walker over `FindFirstFileEx`, hard links counted once, junctions not followed.

## Done when
Core tests ported; e2e holds walks at a gate and counts them.
