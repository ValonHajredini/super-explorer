# w_19 · Settings

- **Phase:** Phase 3 · Default and daily use
- **Size:** S
- **Ports Mac story:** K2
- **Depends on:** w_07
- **Status:** built and proved with the stand-in for the startup entry; **the real "Run" key is a hand check** (below)

## Goal
A settings page for the choices the app has.

## Acceptance criteria
- [x] Ctrl+, opens Settings.
- [x] New windows and tabs open: current folder, home, or a chosen folder.
- [x] Default view; show hidden files; show file extensions.
- [x] Which sidebar sections show.
- [x] Start at sign-in.
- [x] A setting that cannot be read falls back to its default; defaults equal the behaviour before the setting existed.

## Windows notes
- Port `Preferences`, `SettingsStore` (one JSON file per namespace under `%APPDATA%\Super Explorer`).
- Start at sign-in via a startup task.

## Done when
Core tests ported; e2e changes each setting and sees its effect.

## Notes (as built)
Pure rules in `Core/Preferences.cs` (`AppPreferences`, `NewWindowRules`, `NameDisplay`, `IStartupRegistration`), tests `PreferencesTests`;
the app side and test seams are in `windows/README.md` ("Settings choices"). Radio buttons, not combo boxes, for the choices out of several
(they can be read and set through UI Automation). The sidebar page lists Cloud, This PC and Network; Favorites is always there.

**Hand check — Start at sign-in (never done on this machine, the real key was not written while building or testing):** on a normal run
(no `SE_E2E`), tick Settings ▸ General ▸ "Start Super Explorer when I sign in"; `reg query HKCU\Software\Microsoft\Windows\CurrentVersion\Run /v "Super Explorer"`
shows the quoted path of `SuperExplorer.exe`; Task Manager ▸ Startup apps lists it; sign out and in and the app opens; untick and the value is gone
(a value of the same name that is not ours is also removed only by this box, nothing else under `Run` is touched).
