# Super Explorer — native file explorer for macOS

Super Explorer is the native (Swift, SwiftUI + AppKit) successor of **Hap**, the Electron file explorer in
`/Users/valonhajredini/Documents/Projects/Home/FileExplorer` (GitLab `hap-file-explorer`, frozen). Hap is the
**specification**: every story in `docs/plan/slices.md` names the Hap story it ports — read that story in Hap's
`docs/plan/slices.md`, its code and its e2e spec for the behaviour, copy and edge cases, then build it the native
way (where macOS gives something for free — Quick Look, NSWorkspace, Finder tags, real drag images, PDFKit, AVKit,
window tabs — use it). **Port the logic and the UX, never the code**: never translate Hap's TypeScript line by line;
read it for behaviour, copy, edge cases and the decisions already taken, then design the Swift solution natively.

**Look and feel: native macOS with Liquid Glass (the owner's call).** Super Explorer looks like a current first-party
macOS app: the system's Liquid Glass toolbar and floating sidebar, `.glassEffect` / `GlassEffectContainer` /
`NSGlassEffectView` for custom floating surfaces, `.buttonStyle(.glass)`, system semantic colours and the user's accent
colour, SF Symbols, the system font and standard control sizes. The design in `docs/design/` (one `*.dc.html` per
artboard; `FEATURES.txt` maps features to artboards) gives **layout, content, hierarchy and copy**, not the visual
style: never a hand-picked colour where a system colour exists. Respect Reduce Transparency / Increase Contrast.

**Native first — it must blend in with macOS (the owner's top rule, above Hap and the artboards).** When in doubt, do
what Finder does on this macOS. Stock controls, never custom-drawn chrome: `NSToolbar` (unified, customisable),
source-list sidebar, `NSTableView` `.inset` list with the system selection highlight, `NSPathControl`, native window
tabs, `NSAlert`/sheets, `NSSharingServicePicker`, Quick Look, `NSWorkspace` icons. The standard Apple menu bar (App /
File / Edit / View / Go / Window / Help, system-managed Window and Help menus, Services) with **Finder's shortcuts
wherever Finder has one**; standard responder-chain actions (`copy:`, `paste:`, `undo:`…); state restoration and frame
autosave; full screen / Stage Manager / tiling; system font at standard sizes, sentence-case labels, strings through
`String(localized:)`; no custom animation beyond what the controls do; the user's accent/highlight colours, Reduce
Transparency, Increase Contrast and Reduce Motion honoured. A Hap feature macOS has no control for (launcher bar,
groups, Drop Stack) is built from stock controls so it looks like it shipped with the OS.

Every story is a **vertical slice**: a user can do something new in the running app when it is done.

## Stack

- **Swift 6** toolchain (Xcode 27), **Swift Package Manager** — no `.xcodeproj` (no pbxproj merge conflicts;
  new files are picked up by folder).
- **AppKit app lifecycle** (`NSApplicationDelegate`, windows are `NSWindowController`s) hosting **SwiftUI** views;
  **AppKit controls** where Finder-grade behaviour or performance needs them (NSTableView/NSOutlineView for the
  list, NSCollectionView for icons, NSBrowser-like columns, drag and drop, the menu bar).
- macOS 15+ deployment target. No third-party dependency without a strong reason (say why in the commit).

## Commands

The S0.1 story fills this table in; keep it current.

| What | Command |
|---|---|
| Build | `make build` |
| Unit tests | `make test` |
| App bundle | `make app` → `dist/Super Explorer.app` |
| Run | `make run` |
| E2E | `make e2e` (builds the app, runs `Tests/E2ETests`) |

## Parallel-work rules (STRICT — many agents work at once in git worktrees)

1. **Stay in your lane.** Create/modify files in your own feature folder(s). Anything else is a shared file:
   minimal, additive edits only, and list them in your report.
2. **Never reformat** files you did not author.
3. **No new dependency without need.**
4. **Do not push and do not merge into `main`.** Commit on your branch. Before reporting done, `git rebase main`,
   fix conflicts, re-run the gates.
5. Commit messages: `feat(<area>): <user-visible behaviour> [<story-id>]`.
6. **Never kill by pattern** (`pkill`, `killall`, `pgrep … | xargs kill`, even with `-u`/`-t` filters): on macOS a
   filtered pkill once terminated ~60 of the owner's app processes. Kill only a PID you started and recorded.
7. **Never use `git stash`.** It is one stack shared by every worktree of the repo. Set work aside with
   `git diff > /private/tmp/<story>.patch` + `git checkout -- <file>`, or a WIP commit you amend later.
8. **Disk is tight** (the Mac has ~40 GB free). Never copy `.build/` around; one `.build` per worktree only.

## Definition of done (every story)

- [ ] Every acceptance criterion in `docs/plan/slices.md` works in the running app.
- [ ] `make build`, `make test`, `make app` pass.
- [ ] An e2e test `Tests/E2ETests/<StoryId>*.swift` exercises the main AC through the running app and passes.
- [ ] The e2e saves a screenshot `docs/screenshots/<story-id>-<slug>.png` showing the feature (fixture folders
      only — never the developer's own folder names).
- [ ] UI matches the design artboard named in the story (layout, colours, spacing, copy), light and dark.
- [ ] Keyboard accessible; VoiceOver labels on icon-only buttons.
