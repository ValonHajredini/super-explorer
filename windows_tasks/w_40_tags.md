# w_40 · Colour tags

- **Phase:** Phase 5 · Previews and extras
- **Size:** L
- **Ports Mac story:** T1
- **Depends on:** w_13, w_11
- **Status:** done (details list and icon view; the column and gallery views, w_38 / w_39, ask `TagStore.Look` and add `TagDotsStrip` when they land)

## Goal
Tag files with colours and names and list everything with a tag. Windows has no such tags, so these are the app's own.

## Acceptance criteria
- [x] Right-click ▸ Tags and a Tags… editor add and remove tags on the selection.
- [x] Dots beside names in every view; a Tags column in details.
- [x] Sidebar ▸ Tags lists tags in use; a click shows "Files tagged X".
- [x] Tags survive rename, move and copy made in the app, and Ctrl+Z undoes a tag edit.
- [x] The app says plainly when a file is on a drive that cannot hold tags.

## Windows notes
- **Decision to record first:** store tags in an NTFS alternate data stream on the file (travels with moves on NTFS, lost on FAT / exFAT, ZIP and most uploads) plus an index database for "files tagged X". Explorer will not show them.
- Port `TagEditing`, coverage rules; storage is new.

## Done when
Storage unit tests on NTFS and exFAT fixtures; e2e tags, lists and undoes.
