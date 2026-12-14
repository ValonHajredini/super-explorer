# w_13 · Sidebar: Quick access, drives, eject and disk space

- **Phase:** Phase 2 · Core explorer
- **Size:** M
- **Ports Mac story:** SB1
- **Depends on:** w_02
- **Status:** not started

## Goal
A sidebar of pinned folders and drives that stays correct.

## Acceptance criteria
- [ ] Favorites: pin by drag, a command or right-click; reorder by drag; remove.
- [ ] A pinned folder that is renamed or moved is still the same favourite; one that is gone is dimmed and offers Remove.
- [ ] This PC: every drive with its letter and label; removable drives have an Eject button.
- [ ] Network locations and cloud folders (OneDrive) appear.
- [ ] A disk card: name, a usage bar, "182 GB free of 476 GB" for the active folder's drive.
- [ ] Sections collapse and remember it.

## Windows notes
- Import the user's Quick access pins on first run; keep our own list after that.
- Track pins by NTFS file ID. Drive arrival / removal from device notifications. Eject via the shell's eject verb.
- Port `PinnedFolders`, `Volumes`.

## Done when
E2e uses a fixture drives folder; a real USB eject is a hand check.
