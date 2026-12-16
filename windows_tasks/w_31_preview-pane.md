# w_31 · The preview pane: file info, folders and images

- **Phase:** Phase 5 · Previews and extras
- **Size:** M
- **Ports Mac story:** P1
- **Depends on:** w_05
- **Status:** done on branch `windows/w_31` (preview pane, cards, images; renderer contract documented in windows/README.md)

## Goal
A pane at the right edge that shows the selected item.

## Acceptance criteria
- [ ] Alt+P shows and hides it; its width is dragged and remembered and never changes with the selection.
- [ ] One item: preview or large icon, name, type and size, created, modified, where; buttons Open, Open with, More….
- [ ] Several items: a count and total size. Nothing selected: the folder itself.
- [ ] Images fit the pane, zoom, rotate the view; huge images are decoded small.
- [ ] Arrowing fast through 1,000 photos decodes only what is needed.
- [ ] A window too narrow hides the pane and brings it back later.

## Windows notes
- The renderer contract from the Mac (`match` score, lifetime, off-thread loading, cancel) is ported first; every later preview task plugs into it.
- Port `PreviewPane`, `ImageZoom`. Decode with Windows Imaging Component.

## Done when
E2e covers the cards, zoom and fast arrowing.
