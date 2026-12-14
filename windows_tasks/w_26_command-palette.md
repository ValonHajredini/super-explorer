# w_26 · The command palette

- **Phase:** Phase 4 · Power features
- **Size:** S
- **Ports Mac story:** K1
- **Depends on:** w_07
- **Status:** not started

## Goal
Ctrl+Shift+P: every command, favourite, recent folder and open tab, fuzzy matched.

## Acceptance criteria
- [ ] Lists every command that can run now, with its shortcut.
- [ ] Lists favourites, recent folders and open tabs.
- [ ] Fuzzy matching with sensible ranking; Enter runs, Esc closes.
- [ ] A new command with a menu placement appears by itself.

## Windows notes
- Port `Palette/` (`FuzzyMatch`, `PaletteModel`) unchanged.

## Done when
Core tests ported; e2e runs a command and jumps to a folder.
