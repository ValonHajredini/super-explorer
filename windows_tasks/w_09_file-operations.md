# w_09 · Copy, cut, paste, duplicate, rename, new folder, Recycle Bin

- **Phase:** Phase 2 · Core explorer
- **Size:** L
- **Ports Mac story:** F1
- **Depends on:** w_05, w_06
- **Status:** not started

## Goal
Every everyday file operation, interoperable with Explorer and never overwriting by surprise.

## Acceptance criteria
- [ ] Ctrl+C / Ctrl+X / Ctrl+V work both ways with Explorer; cut items are drawn faded until pasted.
- [ ] A name clash asks the Windows way (replace, skip, keep both); the app never overwrites silently.
- [ ] Ctrl+Shift+N new folder; new text file; the new item is selected and ready to rename.
- [ ] F2 renames in place with the name without extension selected; Tab renames the next item; changing the extension asks.
- [ ] Delete sends to the Recycle Bin, Shift+Delete asks and deletes for good.
- [ ] Failures are plain sentences ("can't paste a folder into itself").
- [ ] Every operation is recorded in a journal (for undo and follow-moves later).

## Windows notes
- Use `IFileOperation`: Explorer's engine, with its conflict, elevation and Recycle Bin behaviour.
- Clipboard: `CF_HDROP` plus "Preferred DropEffect" for cut.
- Port `FileNaming`, `ClipboardPlan`, `FileOpFailure`, the journal types.

## Done when
Core tests on real files pass; e2e uses a test Recycle Bin folder and a private clipboard.
