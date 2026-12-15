# w_29 · Type a name to select it, in every view

- **Phase:** Phase 4 · Power features
- **Size:** S
- **Ports Mac story:** X14
- **Depends on:** w_05, w_08
- **Status:** partly done: details list and icon view; columns and gallery attach the engine when w_36 / w_37 are built

## Goal
Typing selects the matching name; with no exact start, the nearest name.

## Acceptance criteria
- [x] Works with no click first, in details and icons. [ ] columns and gallery (not built yet: three-line hookup in windows/README.md).
- [x] Ignores case and accents; "hoem" and "homx" still find Home.
- [x] A one-second pause starts a new word; a held key types once.
- [x] Space inside (peek itself is w_35; `TypeSelector.TypeSelectInProgress(window)` is its question) a word is part of the name; Space alone is peek.
- [x] 100,000 names stay instant.

## Windows notes
- Port `TypeSelect` and `NameFolding+TypeSelect` unchanged; switch the controls' built-in type-ahead off.

## Done when
Core tests ported; e2e in each view.
