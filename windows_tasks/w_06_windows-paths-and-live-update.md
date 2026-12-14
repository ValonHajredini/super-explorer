# w_06 · Windows paths and names done right, and the list follows the disk

- **Phase:** Phase 1 · Skeleton
- **Size:** M
- **Ports Mac story:** S0.1 (directory service), F1 (naming)
- **Depends on:** w_02
- **Status:** built (verified on Windows 10 22H2); two criteria are only partly met (unticked below)

## Goal
The rules the Mac never met, in one tested place, plus live folder watching.

## Acceptance criteria
- [ ] Paths over 260 characters list, open, copy and rename.
  *Folders list and are entered; a file opens through its type's registered program with its short (8.3) path. Not met: a type
  only the shell can open (a Store app) and a volume without short names show a sentence instead; copy and rename are tested
  calls (`FileCalls`) with no UI until w_09.*
- [ ] Drive roots, `\\server\share`, mapped drives and removable drives all browse.
  *Drive roots and `\\server\share` work (the share tested through `\\localhost\C$`). Not tested: a mapped drive and a removable
  drive with a disk in it — the build PC has neither (an empty CD drive says it isn't ready).*
- [x] Reserved names (`CON`, `NUL`, `COM1`…), the characters `\ / : * ? " < > |`, and trailing dots or spaces are refused with a plain sentence.
  *Rules and sentences (`FileNaming`), used by `FileCalls`; the rename / new-folder UI is w_09.*
- [x] Names compare without case; a rename that only changes case works. *(`FileCalls.Rename`; UI in w_09.)*
- [x] `.lnk` shortcuts, symbolic links and junctions show the arrow overlay; opening a folder shortcut enters the folder; a broken one says so.
  *Shortcuts and junctions are tested; creating a symbolic link needs administrator rights, so that case was only checked once by
  hand against Windows' own `C:\Users\All Users`.*
- [x] An external create, rename or delete shows within half a second.

## Windows notes
- `ReadDirectoryChangesW` per watched folder, ref-counted; re-list on buffer overflow.
- One listing per folder shared by every pane, stale-while-revalidate cache as on the Mac.
- All of this lives in `SuperExplorer.Core` / `.Shell` with unit tests on real files.

## Done when
Unit tests cover every rule above; an e2e changes a folder behind the app and sees it.
