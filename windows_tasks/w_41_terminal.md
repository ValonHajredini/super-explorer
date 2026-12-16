# w_41 · A terminal inside the window

- **Phase:** Phase 5 · Previews and extras
- **Size:** L
- **Ports Mac story:** TM1, TM2
- **Depends on:** w_22
- **Status:** done — PowerShell, cmd and WSL (Ubuntu 24.04) run in the real app; `W41_TerminalTests` checks all three

## Goal
A shell in a pane beside the files, started in the folder you are in.

## Acceptance criteria
- [x] Ctrl+` opens a terminal pane in the current folder; "Open terminal here" on any folder.
- [x] The user's default shell: PowerShell, cmd or a WSL distribution (a setting).
- [x] Files dropped or pasted on it type their quoted paths, no Enter.
- [x] The pane header follows the shell's current folder; the terminal can follow the file pane.
- [x] Closing a pane, tab, window or the app with a running job asks first.
- [x] Copy, paste, select all, clear work as in Windows Terminal.

## Windows notes
- ConPTY for the process; pick a terminal control and record why (it is a dependency). End the shell by its own process tree, never by name.
- Port `Terminal/` rules (`TerminalText`, `TerminalFollow`, placement).

## Done when
E2e runs commands in a fixture profile and checks the screen text.
