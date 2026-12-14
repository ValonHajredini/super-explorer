# w_29 · Type a name to select it, in every view

- **Phase:** Phase 4 · Power features
- **Size:** S
- **Ports Mac story:** X14
- **Depends on:** w_05, w_08
- **Status:** not started

## Goal
Typing selects the matching name; with no exact start, the nearest name.

## Acceptance criteria
- [ ] Works with no click first, in details, icons, columns and gallery.
- [ ] Ignores case and accents; "hoem" and "homx" still find Home.
- [ ] A one-second pause starts a new word; a held key types once.
- [ ] Space inside a word is part of the name; Space alone is peek.
- [ ] 100,000 names stay instant.

## Windows notes
- Port `TypeSelect` and `NameFolding+TypeSelect` unchanged; switch the controls' built-in type-ahead off.

## Done when
Core tests ported; e2e in each view.
