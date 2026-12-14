# w_16 · Make Super Explorer the default file manager

- **Phase:** Phase 3 · Default and daily use
- **Size:** M
- **Ports Mac story:** X7, X8 (replaced)
- **Depends on:** w_15
- **Status:** not started

## Goal
One switch in Settings sends opened folders and Win+E to Super Explorer, and one switch puts Explorer back.

## Acceptance criteria
- [ ] Settings ▸ General: "Open folders in Super Explorer", off by default.
- [ ] On: double-clicking a folder on the desktop, a folder shortcut and "Open folder" in most apps open here.
- [ ] On: Win+E opens Super Explorer.
- [ ] Off, and uninstall: every value is removed and Explorer works as before. Tested by uninstalling with the switch on.
- [ ] The checkbox shows the real registry state, re-read when Settings opens.
- [ ] Holding Alt while opening keeps the folder in Explorer.
- [ ] Places with no real path (Control Panel, Recycle Bin, This PC) go back to Explorer.
- [ ] The footnote says what stays Explorer's: desktop, taskbar, Open / Save windows, "Show in folder" in some apps.

## Windows notes
- Per-user only (`HKCU\Software\Classes`), no admin: default verb for `Directory` and `Drive`, and the Win+E override under `CLSID\{52205fd8-5dfb-447d-801a-d0b52f2e83e1}\shell\opennewwindow\command`.
- **Prove it first**: a throwaway test on Windows 10 22H2 and current Windows 11 before building the UI. The Win+E key is documented by third parties only.
- Tests never touch the real registry: a file stands in for it under `SE_E2E=1`.

## Done when
Rules unit-tested; e2e with the stand-in; a written hand check on both Windows versions.
