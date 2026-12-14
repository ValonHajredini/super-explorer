# w_09 · Copy, cut, paste, duplicate, rename, new folder, Recycle Bin

- **Phase:** Phase 2 · Core explorer
- **Size:** L
- **Ports Mac story:** F1
- **Depends on:** w_05, w_06
- **Status:** built, verified on Windows 10 22H2 except two hand checks (real Explorer clipboard, real Recycle Bin)

## Goal
Every everyday file operation, interoperable with Explorer and never overwriting by surprise.

## Acceptance criteria
- [ ] Ctrl+C / Ctrl+X / Ctrl+V work both ways with Explorer; cut items are drawn faded until pasted.
  (Keys, fading and paste are tested with the app's private clipboard; the `CF_HDROP` block is read back by Windows' own
  `DragQueryFile`. Tests may not touch the real clipboard, so copy and cut against Explorer itself are a hand check.)
- [x] A name clash asks the Windows way (replace, skip, keep both); the app never overwrites silently.
  (Skip and Replace are pressed in Windows' dialog by the e2e, for a file and for a file inside a merged folder; keep both is
  that dialog's own choice and was not pressed.)
- [x] Ctrl+Shift+N new folder; new text file; the new item is selected and ready to rename.
- [x] F2 renames in place with the name without extension selected; Tab renames the next item; changing the extension asks.
- [ ] Delete sends to the Recycle Bin, Shift+Delete asks and deletes for good.
  (Shift+Delete is tested. Delete is tested with the stand-in folder only; the real Recycle Bin call is a hand check. A test
  proves it refuses, and keeps, an item Windows would delete for good instead.)
- [x] Failures are plain sentences ("can't paste a folder into itself").
- [x] Every operation is recorded in a journal (for undo and follow-moves later).

## Windows notes
- Use `IFileOperation`: Explorer's engine, with its conflict, elevation and Recycle Bin behaviour.
- Clipboard: `CF_HDROP` plus "Preferred DropEffect" for cut.
- Port `FileNaming`, `ClipboardPlan`, `FileOpFailure`, the journal types.

## Done when
Core tests on real files pass; e2e uses a test Recycle Bin folder and a private clipboard.

## Known limits
- A folder copy that is cancelled part-way, and files skipped inside a merged folder, are not listed item by item in the journal.
- Items without a real path (inside a zip folder, an e-mail attachment) on the clipboard cannot be pasted.
- Duplicate has no shortcut: Explorer's Ctrl+D deletes.
