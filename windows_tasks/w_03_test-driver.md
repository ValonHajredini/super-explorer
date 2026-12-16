# w_03 · Test driver and E2EKit: tests drive the real app

- **Phase:** Phase 1 · Skeleton
- **Size:** M
- **Ports Mac story:** Test driver, E2EKit
- **Depends on:** w_02
- **Status:** done (verified on Windows 10 22H2; how it works: [windows/README.md](../windows/README.md), "Testing the app")

## Goal
End-to-end tests launch the built app against fixture folders and drive it with real clicks and keys, as on the Mac.

## Acceptance criteria
- [x] The driver starts only with `SE_E2E=1` and listens on a named pipe only the current user can open.
- [x] Commands: `state`, `elements`, `click`, `key`, `type`, `drag`, `menu`, `command`, `screenshot`, `quit`. (`state`, `menu`, `command`,
  `quit` are answered inside the app; the others are E2EKit's, from outside: UI Automation, `SendInput`, `PrintWindow`.)
- [x] Every row is `entry:<absolute path>`, every control has a stable automation id. (Containers that UI Automation does not show as
  controls, such as the status bar's grid, have none.)
- [x] E2EKit: `Fixture.make`, `withApp`, `waitUntil` (polling, no sleeps), `screenshot` into `docs/screenshots/`.
- [x] Test mode uses a fixture home, a fresh settings folder, a test Recycle Bin folder and a private clipboard; it never touches real folders.
  (The Recycle Bin folder and the clipboard are the seams `AppServices.TestRecycleBin` / `Clipboard`; nothing deletes or copies yet, so
  w_09 must go through them.)
- [x] A release build ignores every `SE_*` variable. (Checked by a unit test of the rule and by inspecting the Release assembly; a release
  build is never launched by a test, because it would show the real folders.)
- [x] A limit on how many test apps run at once on the machine.

## Windows notes
- UI Automation needs no permission on Windows, so `elements` can read the real automation tree.
- Kill only a process id the test started; never by name.

## Done when
The w_02 e2e test runs through E2EKit and a deliberately broken feature makes it fail.
