# w_03 · Test driver and E2EKit: tests drive the real app

- **Phase:** Phase 1 · Skeleton
- **Size:** M
- **Ports Mac story:** Test driver, E2EKit
- **Depends on:** w_02
- **Status:** not started

## Goal
End-to-end tests launch the built app against fixture folders and drive it with real clicks and keys, as on the Mac.

## Acceptance criteria
- [ ] The driver starts only with `SE_E2E=1` and listens on a named pipe only the current user can open.
- [ ] Commands: `state`, `elements`, `click`, `key`, `type`, `drag`, `menu`, `command`, `screenshot`, `quit`.
- [ ] Every row is `entry:<absolute path>`, every control has a stable automation id.
- [ ] E2EKit: `Fixture.make`, `withApp`, `waitUntil` (polling, no sleeps), `screenshot` into `docs/screenshots/`.
- [ ] Test mode uses a fixture home, a fresh settings folder, a test Recycle Bin folder and a private clipboard; it never touches real folders.
- [ ] A release build ignores every `SE_*` variable.
- [ ] A limit on how many test apps run at once on the machine.

## Windows notes
- UI Automation needs no permission on Windows, so `elements` can read the real automation tree.
- Kill only a process id the test started; never by name.

## Done when
The w_02 e2e test runs through E2EKit and a deliberately broken feature makes it fail.
