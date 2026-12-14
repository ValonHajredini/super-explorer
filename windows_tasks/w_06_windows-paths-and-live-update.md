# w_06 · Windows paths and names done right, and the list follows the disk

- **Phase:** Phase 1 · Skeleton
- **Size:** M
- **Ports Mac story:** S0.1 (directory service), F1 (naming)
- **Depends on:** w_02
- **Status:** not started

## Goal
The rules the Mac never met, in one tested place, plus live folder watching.

## Acceptance criteria
- [ ] Paths over 260 characters list, open, copy and rename.
- [ ] Drive roots, `\\server\share`, mapped drives and removable drives all browse.
- [ ] Reserved names (`CON`, `NUL`, `COM1`…), the characters `\ / : * ? " < > |`, and trailing dots or spaces are refused with a plain sentence.
- [ ] Names compare without case; a rename that only changes case works.
- [ ] `.lnk` shortcuts, symbolic links and junctions show the arrow overlay; opening a folder shortcut enters the folder; a broken one says so.
- [ ] An external create, rename or delete shows within half a second.

## Windows notes
- `ReadDirectoryChangesW` per watched folder, ref-counted; re-list on buffer overflow.
- One listing per folder shared by every pane, stale-while-revalidate cache as on the Mac.
- All of this lives in `SuperExplorer.Core` / `.Shell` with unit tests on real files.

## Done when
Unit tests cover every rule above; an e2e changes a folder behind the app and sees it.
