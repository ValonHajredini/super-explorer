# w_19 · Settings

- **Phase:** Phase 3 · Default and daily use
- **Size:** S
- **Ports Mac story:** K2
- **Depends on:** w_07
- **Status:** not started

## Goal
A settings page for the choices the app has.

## Acceptance criteria
- [ ] Ctrl+, opens Settings.
- [ ] New windows and tabs open: current folder, home, or a chosen folder.
- [ ] Default view; show hidden files; show file extensions.
- [ ] Which sidebar sections show.
- [ ] Start at sign-in.
- [ ] A setting that cannot be read falls back to its default; defaults equal the behaviour before the setting existed.

## Windows notes
- Port `Preferences`, `SettingsStore` (one JSON file per namespace under `%APPDATA%\Super Explorer`).
- Start at sign-in via a startup task.

## Done when
Core tests ported; e2e changes each setting and sees its effect.
