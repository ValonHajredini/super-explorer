# w_45 · Super Drop: Send a file; the other person accepts or declines

- **Mac story:** NB2
- **Rule book:** §8 to §10 · **samples:** certificate, frames
- **Status:** in progress

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Send files… on a computer; the other side gets a card with name, picture, file and size, Accept and Decline.
- [ ] No byte of a file leaves before Accept.
- [ ] The line is TLS 1.3 with both keys checked; the wrong computer gets nothing.
- [ ] The file arrives in Downloads, checked, marked as downloaded, never over another file.
- [ ] Declined, no answer, cancelled and not enough space each say so on the sender's side.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W45_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.
