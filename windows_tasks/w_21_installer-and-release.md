# w_21 · Installer, signing, updates and About

- **Phase:** Phase 3 · Default and daily use
- **Size:** M
- **Ports Mac story:** R2
- **Depends on:** w_16
- **Status:** built and proved as far as it can be without installing: the package, the verify script, About and the winget files. **No installer (.exe) was built here — Inno Setup is not installed on this machine — and nothing was installed, signed or published.** Install / uninstall on clean Windows 10 and 11 is a hand check (below).

## Goal
A download a person can install and remove cleanly.

## Acceptance criteria
- [ ] One command builds a signed installer (MSIX or a classic installer; decision recorded). *(`installer\build-installer.ps1` builds the Release publish folder and a portable zip here; the setup.exe step runs when Inno Setup 6 is present and was NOT run; signing runs only with SIGN_PFX and was not run: no certificate)*
- [ ] Installs per user without admin; appears in Start and in "Apps". *(written in `SuperExplorer.iss`; hand check)*
- [ ] Uninstall removes the default-file-manager values and the right-click entry. *(the uninstaller runs `--remove-folder-handler`, proved on the stand-in in w_16, and deletes the verb key; the real uninstall is a hand check)*
- [x] About shows the version and build number. (Help ▸ About Super Explorer; e2e `W21_AboutTests`.)
- [x] A release build ignores all `SE_*` variables. (`AppEnvironment.Honoured`, `TestSeamTests`; the verify script checks the published assembly says `SETestSeams=false` and holds no `E2EDriver`.)
- [x] A verify script checks the package: signature, version, contents. (`installer\verify-package.ps1`; reads files only; unsigned is printed as UNSIGNED.)
- [x] winget manifest prepared (publishing is a separate, confirmed step). (`installer\winget`, placeholders for URL and hash, `Prepare-Winget.ps1` fills them; **not submitted, not uploaded**.)

## Windows notes
- A code-signing certificate is needed, or SmartScreen warns on every download. Buying one is the owner's decision.
- Nothing is uploaded by a build.

## Done when
Install, use, uninstall on a clean Windows 10 and Windows 11 machine or VM.

## Notes (as built)

**Decision: a classic per-user installer built with Inno Setup 6.** Why not MSIX: an MSIX needs a signing certificate whose subject
matches the package publisher before Windows installs it at all (a self-signed one means adding a certificate to a trust store,
which this work never does), runs the app in a package identity the default-file-manager registry entries (w_16) and the
`--folder-handler` launch were not designed for, and cannot write `HKCU\Software\Classes` outside its virtual registry. WiX (MSI)
needs the WiX toolset and, per user, the MSI "per-user" quirks. Inno Setup is free, one file, per-user without admin
(`PrivilegesRequired=lowest`), and writes plain HKCU keys. **It is not installed on this machine, and installing it is more than a
plain per-user download from a verified source, so that step was stopped**: `installer\build-installer.ps1` finds `ISCC.exe`
(PATH, `ISCC_PATH`, the usual folders) and builds `SuperExplorer-<version>-setup.exe` when it is there, else says so in a warning.
The script `installer\SuperExplorer.iss` was therefore **never compiled**: expect to fix a typo on its first run.

- **Files** (`windows\installer`): `SuperExplorer.iss`, `build-installer.ps1`, `verify-package.ps1`, `Prepare-Winget.ps1`, `winget\*.yaml`,
  `out\` (ignored by git). The version is the repo's `VERSION` file, the build number the commit count, as everywhere.
- **The installer**: `%LOCALAPPDATA%\Programs\Super Explorer`, a Start menu entry, an "Apps & features" entry with an uninstaller,
  an unticked task "Add 'Open in Super Explorer' to the right-click menu of folders" (`HKCU\Software\Classes\Directory\shell\SuperExplorer`,
  a plain extra verb, **not** the default verb; the same key and command line the Settings switch writes, so both treat it as ours),
  the uninstaller runs `SuperExplorer.exe --remove-folder-handler` first (folders, drives, Win+E values that are ours) and the verb key
  is deleted by `uninsdeletekey`. Nothing of ours stays; the user's own folder `%LOCALAPPDATA%\Super Explorer` (settings, session) is
  kept on purpose, as an app update must keep it.
- **Release has no test seams**: `dotnet publish -c Release -p:SETestSeams=false` (the E2E driver is not compiled in; `build.ps1 e2e`
  builds its own seam-carrying build) and `AppEnvironment.Honoured` drops every `SE_*` variable. Not repeated as a new rule.
- **Signing**: only when `SIGN_PFX` (+ `SIGN_PFX_PASSWORD`) is given, never stored, signs the exe, the app dll and the setup exe with
  `signtool` (SHA-256, timestamped). **Buying a code-signing certificate is the owner's decision; without one SmartScreen warns on every
  download** and the verify script prints `UNSIGNED` for each file (`-RequireSigned` makes that a failure).
- **About** (`Features/About`, Core `AboutInfo`): Help ▸ About Super Explorer (new Help menu), a small window with the name, "Version 0.9.1
  (371)", a tagline, the licence line ("Open source under the MIT licence. The name and the icon are not covered by it.") and a link to the
  repository's LICENSE. Test state `features.about`; ids `about.name|version|tagline|licence|licence-link|copyright`.
- **Updates**: no "Check for updates" is built — future work (it must ask the owner's server or winget; nothing phones home today).
  Updating is running the new installer over the old one (same `AppId`).
- **Proved here**: `build-installer.ps1` (publish + zip, run on this machine), `verify-package.ps1` (all checks pass; unsigned
  reported; it fails on a debug build, checked), unit tests (`AboutInfoTests`), e2e `W21_AboutTests`, screenshot `w_21-about.png`.

## Hand check (clean Windows 10 22H2 and Windows 11; a VM or a spare user)

1. Install Inno Setup 6 (check the download's SHA-256 against jrsoftware.org), run `windows\installer\build-installer.ps1`; fix the .iss if
   ISCC complains. Run `verify-package.ps1`: it must print "All checks passed" (and UNSIGNED unless you signed).
2. Run `SuperExplorer-<version>-setup.exe` as a **normal user** (no UAC prompt must appear), tick the right-click task. Expected: files under
   `%LOCALAPPDATA%\Programs\Super Explorer`, Start menu entry, an entry in Settings ▸ Apps ▸ Installed apps, SmartScreen "unknown publisher" if unsigned.
3. Before and after, `reg query HKCU\Software\Classes\Directory\shell /s`: only `SuperExplorer` (and its `command`) appears, the default
   (`(Default)`) of `shell` is NOT ours. Right-click a folder: "Open in Super Explorer" (Windows 11: under "Show more options").
4. Start the app, Help ▸ About shows the version. Settings ▸ tick "Open folders in Super Explorer".
5. Uninstall from Apps (with the Settings switch still on). Expected: the three `reg query` lines of the w_16 hand check show nothing of ours,
   the right-click entry is gone, the folder is gone, Explorer behaves as before. `%LOCALAPPDATA%\Super Explorer` stays.
6. Install over an older build (same AppId): it replaces the files, keeps settings. Silent: `setup.exe /VERYSILENT /SUPPRESSMSGBOXES`.
