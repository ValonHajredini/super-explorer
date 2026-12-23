# w_48 · Super Drop: Names and Mac data arrive safely

- **Mac story:** NB5, NB5b
- **Rule book:** §11, §12 · **samples:** names, macdata
- **Status:** in progress

Read `superdrop_brief.md` first.

## Acceptance criteria
- [ ] Names Windows cannot hold are changed by the rules and both sides can see which.
- [ ] A file the disk cannot hold is declined before any byte.
- [ ] Dates, hidden and read-only are applied; the rest of a Mac file's data survives Mac to Windows to Mac.

The full criteria are the Mac story's in `docs/plan/slices.md`; the ones above are the ones a person sees.

## Done when
The samples pass in Core tests, `W48_*` e2e proves the criteria between real copies of the app, and what was not verified is written here.
