# w_39 · Gallery view

- **Phase:** Phase 5 · Previews and extras
- **Size:** M
- **Ports Mac story:** V3
- **Depends on:** w_08, w_31
- **Status:** not started

## Goal
A big preview of the current item with a strip of thumbnails under it.

## Acceptance criteria
- [ ] The item on show is centred in the strip; left / right step through.
- [ ] The big picture is decoded at the size drawn; the next and previous are prefetched.
- [ ] Stepping fast cancels loads for items already passed.
- [ ] Name and "type · size" under the preview; rename on the caption.
- [ ] 5,000 images scroll smoothly.

## Windows notes
- Port `Gallery` layout and focus rules.

## Done when
The scroll benchmark and the fast-stepping test pass.
