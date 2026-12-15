# w_24 · Groups of folders

- **Phase:** Phase 4 · Power features
- **Size:** M
- **Ports Mac story:** G1
- **Depends on:** w_05, w_13
- **Status:** done (tested on Windows 10 22H2 only; folder picker and unplugged drives are hand checks)

## Goal
Show folders together as a group without moving anything on disk.

## Acceptance criteria
- [x] Select folders ▸ New group; they leave the list and a tile appears in a strip above it.
- [x] A group opens in a flyout: rename, colour, add or remove folders, show in sidebar, ungroup.
- [x] A folder is in one group only.
- [x] Groups follow renamed and moved folders and drop deleted ones.
- [x] The status bar says "7 items, 3 groups".

## Windows notes
- Port `Groups` (`GroupBook`) unchanged. Track folders by NTFS file ID; on drives without stable IDs fall back to the path.

## Done when
Core tests ported; e2e creates, renames, recolours and ungroups.
