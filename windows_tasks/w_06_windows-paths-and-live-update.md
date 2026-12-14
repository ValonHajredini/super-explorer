# w_06 · Windows paths and names done right, and the list follows the disk

- **Phase:** Phase 1 · Skeleton
- **Size:** M
- **Ports Mac story:** S0.1 (directory service), F1 (naming)
- **Depends on:** w_02
- **Status:** built (verified on Windows 10 22H2); one criterion is only partly met (unticked below): no mapped or removable drive to test

## Goal
The rules the Mac never met, in one tested place, plus live folder watching.

## Acceptance criteria
- [x] Paths over 260 characters list, open, copy and rename.
  *Folders list and are entered. A file is opened by handing the shell the item itself, so its registered app gets it, a Store
  app too: checked with Notepad and Photos, on local and `\\localhost` share paths, with and without shorter (8.3) names, and
  from the built app. Copy and rename are tested calls (`FileCalls`) on local and share paths; their UI is w_09, which must use
  them. One limit: a program or script (`.exe`, `.cmd`) past 260 characters is started by its short path, so on a volume without
  short names it shows a sentence. "Without short names" was made with folder names that have no shorter form, not with a volume
  that has them switched off.*
- [ ] Drive roots, `\\server\share`, mapped drives and removable drives all browse.
  *Drive roots and `\\server\share` work (the share tested through `\\localhost\C$`). Not tested: a mapped drive and a removable
  drive with a disk in it — the build PC has neither (checked again: two fixed drives and an empty CD drive).*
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
