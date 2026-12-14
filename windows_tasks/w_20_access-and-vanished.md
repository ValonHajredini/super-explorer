# w_20 · Folders you can't open say why, and folders that vanish are followed

- **Phase:** Phase 3 · Default and daily use
- **Size:** S
- **Ports Mac story:** R1
- **Depends on:** w_06
- **Status:** not started

## Goal
No blank panes and no dead ends.

## Acceptance criteria
- [ ] Access denied: "You don't have permission to open "X"." with a button to retry as administrator where that helps.
- [ ] A disconnected network drive or an empty card reader says so.
- [ ] A folder deleted behind the app moves the pane to its nearest parent with a short notice.
- [ ] A folder renamed behind the app is followed to its new name (by file ID).
- [ ] A folder that is back within a moment (atomic save, git checkout) stays.

## Windows notes
- Port `FolderError`, `VanishedFolder`; map Win32 error codes to the same sentences.

## Done when
Core tests ported; e2e covers denied (ACL), vanished and renamed.
