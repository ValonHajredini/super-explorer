# w_20 · Folders you can't open say why, and folders that vanish are followed

- **Phase:** Phase 3 · Default and daily use
- **Size:** S
- **Ports Mac story:** R1
- **Depends on:** w_06
- **Status:** done (hand checks open: a real UAC elevation, a real empty card reader / disconnected network drive, a move to another drive while a pane is inside the folder; see windows/README.md)

## Goal
No blank panes and no dead ends.

## Acceptance criteria
- [x] Access denied: "You don't have permission to open "X"." with a button to retry as administrator where that helps.
- [x] A disconnected network drive or an empty card reader says so.
- [x] A folder deleted behind the app moves the pane to its nearest parent with a short notice.
- [x] A folder renamed behind the app is followed to its new name (by file ID).
- [x] A folder that is back within a moment (atomic save, git checkout) stays.

## Windows notes
- Port `FolderError`, `VanishedFolder`; map Win32 error codes to the same sentences.

## Done when
Core tests ported; e2e covers denied (ACL), vanished and renamed.
