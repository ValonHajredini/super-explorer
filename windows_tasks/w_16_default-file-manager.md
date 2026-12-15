# w_16 · Make Super Explorer the default file manager

- **Phase:** Phase 3 · Default and daily use
- **Size:** M
- **Ports Mac story:** X7, X8 (replaced)
- **Depends on:** w_15
- **Status:** built and proved with the stand-in; **the real effect on Windows is NOT verified** (see "Hand check")

## Goal
One switch in Settings sends opened folders and Win+E to Super Explorer, and one switch puts Explorer back.

## Acceptance criteria
- [x] Settings ▸ General: "Open folders in Super Explorer", off by default.
- [ ] On: double-clicking a folder on the desktop, a folder shortcut and "Open folder" in most apps open here. *(entries written and launches proved on the stand-in; the real Windows effect is a hand check)*
- [ ] On: Win+E opens Super Explorer. *(the override is written and the launch is proved on the stand-in; whether Windows really sends Win+E there is a hand check)*
- [x] Off, and uninstall: every value is removed and Explorer works as before. Tested by uninstalling with the switch on.
- [x] The checkbox shows the real registry state, re-read when Settings opens.
- [x] Holding Alt while opening keeps the folder in Explorer.
- [x] Places with no real path (Control Panel, Recycle Bin, This PC) go back to Explorer.
- [x] The footnote says what stays Explorer's: desktop, taskbar, Open / Save windows, "Show in folder" in some apps.

## Windows notes
- Per-user only (`HKCU\Software\Classes`), no admin: default verb for `Directory` and `Drive`, and the Win+E override under `CLSID\{52205fd8-5dfb-447d-801a-d0b52f2e83e1}\shell\opennewwindow\command`.
- **Prove it first**: a throwaway test on Windows 10 22H2 and current Windows 11 before building the UI. The Win+E key is documented by third parties only.
- Tests never touch the real registry: a file stands in for it under `SE_E2E=1`.

## Done when
Rules unit-tested; e2e with the stand-in; a written hand check on both Windows versions.

## Notes (as built)

**What is proved, what is not.** The rules, the Settings page, the launch decisions and the removal are proved with a file that
stands in for the registry (`<user data>\e2e-registry.json`, only under `SE_E2E=1`). **Nothing was written to the real registry
while building or testing, and the real Windows behaviour (a desktop double-click, Win+E) was not tried on this machine.** The two
unticked criteria above are exactly those. "Off and uninstall" is proved as `SuperExplorer.exe --remove-folder-handler` (what an
uninstaller runs) on the stand-in; the installer that calls it is w_21. "Re-read when the app is activated" is the Settings window's
`Activated` event (tests say it with `settings.e2e-came-forward`).

- **Core** (`FolderHandler/`, `FolderHandlerTests`): `IRegistryStore` (read / write / delete of named values, delete of an empty key),
  `RegistryGuard` (only keys under the three roots below may be touched, whichever store), `FolderHandlerRules` (read, `Enable`,
  `Disable`), `FolderHandlerLaunch` (what a launch through our entries does). `HkcuRegistry` (Shell) is the real store, built only
  in a normal run (`FolderHandlerSetting.CreateRegistry`: with `SE_E2E=1` it is always `FileRegistryStore`).
- **What is written** (HKCU only, no admin; "ours" = our verb name, or a command line with `--folder-handler`):
  - `Software\Classes\Directory\shell` default = `SuperExplorer`; `...\shell\SuperExplorer` default = "Open in Super Explorer";
    `...\shell\SuperExplorer\command` default = `"<exe>" --folder-handler "%1"`. The same under `Software\Classes\Drive`.
  - Win+E: `Software\Classes\CLSID\{52205fd8-5dfb-447d-801a-d0b52f2e83e1}\shell\opennewwindow\command` default =
    `"<exe>" --folder-handler`, and an empty string value `DelegateExecute` there (the third-party recipe: the empty value makes
    Windows run the command line instead of Explorer's own COM handler).
- **Safety rules.** The state is read afresh every time, never remembered. A default verb (or a Win+E command) that is another
  program's is never overwritten: that place is skipped and named in the note under the box ("Folders open in Files; they were left
  alone."), the others are still done. Switching off removes only values that are ours (the default only while it still names our
  verb), then keys left empty; another program's verbs and values stay. After moving the exe, switch on again to refresh the path.
- **Alt and places without a path.** The launch is decided at process start (`FolderHandlerEntry`, before the single-instance step):
  Alt held (`GetAsyncKeyState` at start; `SE_ALT_DOWN=1` under e2e) or a target that is not a folder of a disk (`shell:...`, `::{GUID}`,
  other URLs, relative paths, `$Recycle.Bin`) is handed to `explorer.exe <target>` and the process ends without a window. No path at
  all (Win+E) opens the home folder as a tab. Under e2e Explorer is never started: the line `target<TAB>why` goes to
  `<user data>\e2e-explorer.log`. Alt is read some 50-200 ms after the click that started the process, so it must still be down then.
- **Settings.** `Features/Settings`: File > Settings... (Ctrl+,), a window with a page list (`settings.page:<id>`) and the sections of
  the chosen page. w_19 adds pages with `app.SettingsPages.Add(new SettingsPageContribution(id, order, title))` and controls with
  `app.SettingsSections.Add(new SettingsSectionContribution(id, order, pageId, ctx => element))`; `ctx.Shown` fires when the window
  opens or is activated (read outside changes again then). General (10) is this task's page, "Open folders in Super Explorer"
  (`settings.open-folders-here`, note `.note`, footnote `.footnote`) its first section. Test state `features.settings`
  (`open`, `windowHandle`, `pages`, `page`) and `features["default-file-manager"]` (`isOn`, per place `folders` / `drives` / `winE`,
  `other`, `checkbox`, `reads`, `writes`, `skipped`, `error`); E2EKit `UseWindowHandle` aims elements at the Settings window.
- Commands: `app.settings`, `default-file-manager.enable|disable` (no key; for the palette later).

## Hand check (Windows 10 22H2 and Windows 11): do this before trusting the switch

Use a Windows user you can spare, a normal (non-test) copy of the app, and no Explorer windows open.

1. **Look first.** In a command prompt:
   `reg query HKCU\Software\Classes\Directory\shell /s`, `reg query HKCU\Software\Classes\Drive\shell /s`,
   `reg query "HKCU\Software\Classes\CLSID\{52205fd8-5dfb-447d-801a-d0b52f2e83e1}" /s`. Write down anything already there (another file manager).
2. Settings (Ctrl+,) > General > tick "Open folders in Super Explorer". The same three `reg query` lines now show the values above.
3. Double-click a folder on the desktop; open a folder shortcut; choose "Open folder" in a browser's download list. Expected: a tab
   here, not an Explorer window. On Windows 11 also try a folder in the Start menu's recommended list.
4. Press **Win+E**. Expected: Super Explorer opens a tab on your home folder. If Explorer opens instead, the override did not take on
   that build: write the Windows build number (`winver`) in the Status line.
5. Hold **Alt** and double-click a desktop folder. Expected: Explorer's window.
6. Open **Control Panel**, **Recycle Bin**, **This PC** from the desktop, and `shell:Downloads` from Win+R. Expected: Explorer, and no
   loop (Explorer must not hand the place back to us; if it does, note which place).
7. The Open / Save dialog of any program, the taskbar's pinned Explorer icon, and "Show in folder" in a browser stay Explorer's.
8. Untick the box, or run `SuperExplorer.exe --remove-folder-handler`. The three `reg query` lines show only what you wrote down in step 1.
9. **Undo everything by hand** if needed (touches nothing of other programs; only run the lines whose key you saw in step 2):
   `reg delete HKCU\Software\Classes\Directory\shell\SuperExplorer /f`, `reg delete HKCU\Software\Classes\Drive\shell\SuperExplorer /f`,
   `reg delete HKCU\Software\Classes\Directory\shell /ve /f` and `reg delete HKCU\Software\Classes\Drive\shell /ve /f` (only if the
   default was `SuperExplorer`),
   `reg delete "HKCU\Software\Classes\CLSID\{52205fd8-5dfb-447d-801a-d0b52f2e83e1}\shell\opennewwindow" /f`.
   Sign out and in if Explorer still hands folders over.
10. Uninstall with the switch on (once w_21 has the installer): the entries must be gone and Explorer unchanged.
