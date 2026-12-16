# w_29 · Type a name to select it, in every view

- **Phase:** Phase 4 · Power features
- **Size:** S
- **Ports Mac story:** X14
- **Depends on:** w_05, w_08
- **Status:** done: details list, icon view, columns (w_38) and gallery (w_39) all attach `TypeSelector`

## Goal
Typing selects the matching name; with no exact start, the nearest name.

## Acceptance criteria
- [x] Works with no click first, in details and icons. [x] columns (w_38, per column) and gallery (w_39, the strip) attach the same engine.
- [x] Ignores case and accents; "hoem" and "homx" still find Home.
- [x] A one-second pause starts a new word; a held key types once.
- [x] Space inside (peek itself is w_35; `TypeSelector.TypeSelectInProgress(window)` is its question) a word is part of the name; Space alone is peek.
- [x] 100,000 names stay instant.

## Windows notes
- Port `TypeSelect` and `NameFolding+TypeSelect` unchanged; switch the controls' built-in type-ahead off.

## Done when
Core tests ported; e2e in each view.
