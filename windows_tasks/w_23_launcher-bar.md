# w_23 · "Open here" launcher bar

- **Phase:** Phase 4 · Power features
- **Size:** M
- **Ports Mac story:** LB1
- **Depends on:** w_05
- **Status:** done on `windows/w_23` (Core 706 tests, 7 e2e). Hand checks: a real app launch (Terminal, VS Code…), the real Open file picker, detection of Visual Studio / a Git client on another PC.

## Goal
A bar of apps above the list that open the current folder, set per folder and inherited by subfolders.

## Acceptance criteria
- [x] Buttons with real app icons; Alt+1…Alt+9 open the folder in the Nth app.
- [x] Defaults: Windows Terminal (or PowerShell) plus whichever of VS Code, Visual Studio, Git clients are installed.
- [x] A folder can have its own set; subfolders use the nearest set.
- [x] "Show when" rules: Visual Studio only where there is a `.sln` or project file.
- [x] Custom commands run in the folder; the folder path is never pasted into shell text.
- [x] A narrow pane collapses the bar into icons, then an overflow menu.

## Windows notes
- Port `LauncherRules`, `LauncherDraft`, `LauncherBarFit`, `LauncherGlob`.
- Custom commands: start the shell with the folder as its working directory.

## Done when
Core tests ported; e2e records launches instead of starting apps.
