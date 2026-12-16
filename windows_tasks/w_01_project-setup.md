# w_01 · Project setup: the solution builds and an empty window opens

- **Phase:** Phase 1 · Skeleton
- **Size:** S
- **Ports Mac story:** (none: Package.swift, Makefile)
- **Depends on:** none
- **Status:** built (verified on Windows 10 22H2); open: Windows 11 and Mica are unverified (no Windows 11 machine)

## Goal
A Windows solution that mirrors the Mac repo's shape, builds from the command line and opens an empty WinUI 3 window.

## Acceptance criteria
- [x] The .NET SDK and the Windows App SDK build tools are installed; the README of the Windows folder says which versions.
- [x] Decision recorded: same repo under `windows/` or a second repo; lowest supported Windows version (10 version 1809 or 11 only). (`windows/README.md`: this repo, Windows 10 1809+.)
- [x] Projects: `SuperExplorer.Core` (plain .NET library, no UI), `SuperExplorer.Shell` (Windows calls), `SuperExplorer.App` (WinUI 3), `SuperExplorer.E2EKit`, `Core.Tests`, `E2E.Tests`.
- [x] One command each for build, unit tests, run and e2e (the Mac's `make build / test / run / e2e`): `windows\build.ps1 build | test | run | e2e`.
- [ ] The app opens an empty window titled "Super Explorer" on Windows 10 22H2 and Windows 11, light and dark. (Windows 10 22H2: yes, checked by `W01_EmptyWindowTests`; light and dark arrive with `SE_APPEARANCE` in w_02. **Windows 11: not verified — no Windows 11 machine was available.**)
- [x] `VERSION` is stamped into the app the way the Mac build does it (`Directory.Build.props`; build number = commit count, from `build.ps1`).

## Windows notes
- C# + WinUI 3 (Windows App SDK). Mica backdrop on Windows 11, a plain or acrylic one on Windows 10.
- Use CsWin32 for Win32 / shell calls instead of hand-written P/Invoke.
- No third-party dependency without a reason written down.

## Done when
Build, unit-test and run commands pass on a clean checkout.
