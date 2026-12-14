# w_21 · Installer, signing, updates and About

- **Phase:** Phase 3 · Default and daily use
- **Size:** M
- **Ports Mac story:** R2
- **Depends on:** w_16
- **Status:** not started

## Goal
A download a person can install and remove cleanly.

## Acceptance criteria
- [ ] One command builds a signed installer (MSIX or a classic installer; decision recorded).
- [ ] Installs per user without admin; appears in Start and in "Apps".
- [ ] Uninstall removes the default-file-manager values and the right-click entry.
- [ ] About shows the version and build number.
- [ ] A release build ignores all `SE_*` variables.
- [ ] A verify script checks the package: signature, version, contents.
- [ ] winget manifest prepared (publishing is a separate, confirmed step).

## Windows notes
- A code-signing certificate is needed, or SmartScreen warns on every download. Buying one is the owner's decision.
- Nothing is uploaded by a build.

## Done when
Install, use, uninstall on a clean Windows 10 and Windows 11 machine or VM.
