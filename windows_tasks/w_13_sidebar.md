# w_13 · Sidebar: Quick access, drives, eject and disk space

- **Phase:** Phase 2 · Core explorer
- **Size:** M
- **Ports Mac story:** SB1
- **Depends on:** w_02
- **Status:** done; the hand checks below are open

## Goal
A sidebar of pinned folders and drives that stays correct.

## Acceptance criteria
- [x] Favorites: pin by drag, a command or right-click; reorder by drag; remove.
- [x] A pinned folder that is renamed or moved is still the same favourite; one that is gone is dimmed and offers Remove.
- [x] This PC: every drive with its letter and label; removable drives have an Eject button.
- [x] Network locations and cloud folders (OneDrive) appear.
- [x] A disk card: name, a usage bar, "182 GB free of 476 GB" for the active folder's drive.
- [x] Sections collapse and remember it.

## Windows notes
- Import the user's Quick access pins on first run; keep our own list after that.
- Track pins by NTFS file ID. Drive arrival / removal from device notifications. Eject via the shell's eject verb.
- Port `PinnedFolders`, `Volumes`.

## Done when
E2e uses a fixture drives folder; a real USB eject is a hand check.

## What the tests do not prove
- Ejecting a real drive (the tests use a fixture drives folder; the shell's eject verb was never run).
- A real drive arriving or leaving: the tests send the app the device-change message themselves.
- Reading the real Quick access pins: no test does it; the import is tested with a fixture file. Check once by hand.
- Pinning from the file list by dragging or right-click needs w_11 / w_12. Today: drag a folder from Explorer (tested with a
  drag from another process), File > Add to Sidebar, or the right-click menu of a drive, network or cloud row.

## Limits
- A USB hard disk that Windows reports as a fixed disk gets no Eject button.
- Network drives have no Disconnect.
