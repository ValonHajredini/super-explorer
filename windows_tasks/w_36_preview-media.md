# w_36 · Preview video and audio

- **Phase:** Phase 5 · Previews and extras
- **Size:** S
- **Ports Mac story:** P6
- **Depends on:** w_31
- **Status:** done on windows/w_36 -- video poster + player, audio cover and tags, stop rules, probe gate, rows and sentences; see windows/README.md ("Video and audio in the preview pane (w_36)") for what was measured and what could not be verified

## Goal
Play media in the pane.

## Acceptance criteria
- [x] Video shows a poster frame and plays on request; audio shows cover art and tags.
- [x] Nothing autoplays; a new file starts paused.
- [x] Playback stops when the selection changes, the pane hides, the tab changes or the window minimises.
- [x] Rows: duration, dimensions, frame rate, codecs.
- [x] A file that cannot be played shows a sentence.

## Windows notes
- `MediaPlayerElement`. Port `PreviewMedia` rules.

## Done when
E2e with generated fixtures; players are muted in test mode.
