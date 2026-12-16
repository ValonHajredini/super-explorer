# w_30 · Compress, extract, rename many, share

- **Phase:** Phase 4 · Power features
- **Size:** M
- **Ports Mac story:** I2, P4 (extract)
- **Depends on:** w_10, w_11
- **Status:** done (branch windows/w_30). Compress, Extract here / to…, Rename many and Share work; see windows/README.md "Compress, extract, rename many, share (w_30)". Not verified: the real Windows share window and a real folder-picker (e2e records / reads a file instead); archive symlinks need Developer Mode (otherwise skipped and said).

## Goal
The batch tools of the File menu.

## Acceptance criteria
- [ ] Compress the selection to `name.zip` / `Archive.zip`, never over an existing file; a transfer with Cancel.
- [ ] Extract here / Extract to… always makes one new folder; cancel leaves nothing behind.
- [ ] A hostile archive (paths that climb out, links that leave) is refused whole.
- [ ] F2 with several items opens a rename sheet: replace text, add text, numbered series, with a live preview and problem flags.
- [ ] Batch renames are all-or-nothing and one undo step.
- [ ] Share opens the Windows share window.

## Windows notes
- Port `Archives/` (reader, plan-then-write extractor) and `BatchRename`. The download mark (Zone.Identifier) is copied onto extracted files.

## Done when
Core tests ported, hostile fixtures included.
