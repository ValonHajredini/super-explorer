# w_08 · Icon view with real thumbnails

- **Phase:** Phase 2 · Core explorer
- **Size:** M
- **Ports Mac story:** V1
- **Depends on:** w_05
- **Status:** done; tested on Windows 10 22H2 only

## Goal
A grid of icons and thumbnails with a size slider, remembered per folder.

## Acceptance criteria
- [x] A shortcut and the toolbar's view switch show icons; the choice is remembered per folder.
- [x] Pictures, videos and PDFs show thumbnails; other files their icon.
- [x] Names wrap to two lines, cut in the middle; folders show "12 items", files their size.
- [x] An icon-size slider in the status bar (32–256).
- [x] Rubber-band selection, arrows in two dimensions, Shift ranges.
- [x] 5,000 pictures scroll smoothly; requests for tiles that scrolled away are cancelled.

## Windows notes
- Thumbnails from `IShellItemImageFactory` (Windows' own cache), off the UI thread, newest request first, at most 8 at once.
- Port `IconGrid`, `NameFitting`, `Thumbnails`, `LIFOGate`, `FolderViewMemory`.

## Done when
A scripted-scroll benchmark on 5,000 images passes; memory stays bounded.

## What was built (Windows 10 22H2)
- View > Icons (Ctrl+Shift+2) / Details (Ctrl+Shift+6) and two buttons at the right end of the toolbar; the view is remembered
  per folder (`settings\folder-views.json`, 2,000 folders).
- A stock `GridView`. Thumbnails from `IShellItemImageFactory` (at most 8 at once, newest first, cancelled when a tile is
  recycled, 192 MB of memory cache). Windows 10 may have no PDF thumbnail handler: a PDF then shows its first page, drawn by
  `Windows.Data.Pdf`. A file that is online-only is only read from Windows' cache, never downloaded.
- Measured, 5,000 PNGs of 640 x 400, Debug build, scripted scroll: first screen with thumbnails 0.95 s; at 4,000 px/s frame
  p50 30 ms, p95 47 ms, max 55 ms (the details list on the same PC: p50 31 ms); 40 jumps across the folder p95 76 ms, max 113 ms;
  select all 83 ms, select none 14 ms; thumbnail cache 15 MB, working set under 200 MB; 1,178 requests cancelled.
- With the file operations (w_09): F2 renames under the icon (the box is centred on the name), and cut items are faded.
- Not done: the Mac header ("4 folders, 5 files", the sort pull-down) and the file-type badges, which are not in the criteria
  above (sorting is View > Sort by). A folder's item count is read again when the folder's own date changes, not watched.
  Pictures are not asked for again when the window moves to a screen with another scale.
