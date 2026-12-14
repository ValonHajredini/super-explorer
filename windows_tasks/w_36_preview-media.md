# w_36 · Preview video and audio

- **Phase:** Phase 5 · Previews and extras
- **Size:** S
- **Ports Mac story:** P6
- **Depends on:** w_31
- **Status:** not started

## Goal
Play media in the pane.

## Acceptance criteria
- [ ] Video shows a poster frame and plays on request; audio shows cover art and tags.
- [ ] Nothing autoplays; a new file starts paused.
- [ ] Playback stops when the selection changes, the pane hides, the tab changes or the window minimises.
- [ ] Rows: duration, dimensions, frame rate, codecs.
- [ ] A file that cannot be played shows a sentence.

## Windows notes
- `MediaPlayerElement`. Port `PreviewMedia` rules.

## Done when
E2e with generated fixtures; players are muted in test mode.
