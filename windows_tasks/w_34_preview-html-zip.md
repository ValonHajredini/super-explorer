# w_34 · Preview HTML safely and look inside ZIP archives

- **Phase:** Phase 5 · Previews and extras
- **Size:** L
- **Ports Mac story:** P4
- **Depends on:** w_31, w_30
- **Status:** done on windows/w_34 -- HTML preview with the walls re-derived and proven alone on WebView2, ZIP tree with Extract buttons; see windows/README.md ("HTML and ZIP in the preview pane (w_34)") for what was measured and what could not be verified

## Goal
Draw a local web page without letting it reach anything, and list an archive without extracting it.

## Acceptance criteria
- [ ] HTML: rendered with a Rendered / Source switch.
- [ ] The page cannot reach the network, read outside its own folder, take clicks or keys, make sound, or outlive the preview.
- [ ] Each wall is proven alone by a test that listens for a connection.
- [ ] ZIP: contents as a tree with sizes, read from the directory only; 10,000 entries cap.
- [ ] Extract here / Extract to… buttons run w_30's commands.

## Windows notes
- WebView2 with a virtual host or custom scheme, a strict Content-Security-Policy, request blocking, no host objects. Re-derive every wall on WebView2; do not assume the WebKit findings hold.
- Port `PreviewHTML/` rules and the ZIP tree.

## Done when
The hostile-page e2e suite passes with loopback listeners.
