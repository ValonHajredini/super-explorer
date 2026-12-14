# w_08 · Icon view with real thumbnails

- **Phase:** Phase 2 · Core explorer
- **Size:** M
- **Ports Mac story:** V1
- **Depends on:** w_05
- **Status:** not started

## Goal
A grid of icons and thumbnails with a size slider, remembered per folder.

## Acceptance criteria
- [ ] A shortcut and the toolbar's view switch show icons; the choice is remembered per folder.
- [ ] Pictures, videos and PDFs show thumbnails; other files their icon.
- [ ] Names wrap to two lines, cut in the middle; folders show "12 items", files their size.
- [ ] An icon-size slider in the status bar (32–256).
- [ ] Rubber-band selection, arrows in two dimensions, Shift ranges.
- [ ] 5,000 pictures scroll smoothly; requests for tiles that scrolled away are cancelled.

## Windows notes
- Thumbnails from `IShellItemImageFactory` (Windows' own cache), off the UI thread, newest request first, at most 8 at once.
- Port `IconGrid`, `NameFitting`, `Thumbnails`, `LIFOGate`, `FolderViewMemory`.

## Done when
A scripted-scroll benchmark on 5,000 images passes; memory stays bounded.
