# Super Drop on Windows: the shared brief (read this first)

Super Drop is finished on the Mac (stories NB1 to NB16). This is the plan for the same feature on Windows, tasks w_44 to w_60.

**Sources, in this order of authority**
1. `docs/superdrop/RULEBOOK.md`: the contract on the wire. Where anything disagrees with it, the rule book is right. A Windows computer and a Mac must work together.
2. `docs/superdrop/samples/*.json`: vectors. Every one that concerns a task is an automated test, read from the repository's own file (never a copy). A test must fail when the file is missing or a section holds no vectors, and must run every vector of a section, not a selection.
3. `CLAUDE.md` in the repository root, the NB1 … NB16 sections: behaviour, words, ids, test state, and the mistakes already made. `docs/plan/slices.md` (NB stories) has the acceptance criteria.
4. `Sources/SuperExplorerCore/SuperDrop`, `Sources/SuperExplorer/Features/SuperDrop`, `Sources/SuperDropHelper`: read for the logic, never translate line by line. `docs/screenshots/NB*.png`: layout and words.
5. `windows/README.md`: how the Windows app is built. Follow its shape and its rules.

## Decisions (made, with the reason; do not reopen without evidence)

| Question | Decision |
|---|---|
| TLS | **BouncyCastle.Cryptography 2.7.0** (managed, MIT). The rule book needs TLS 1.3 only, with ALPN and client certificates. Measured on this Windows 10 (19045): `SslStream` cannot do TLS 1.3 ("do not possess a common algorithm"). BouncyCastle: TLS 1.3 only, both certificates seen, ALPN `superdrop/1`, 1.2 refused with `protocol_version`, 384 MB/s on loopback, and it talks to OpenSSL 3.5 in both directions. No TLS 1.2 fallback, ever. |
| Where code lives | `Core/SuperDrop`: pure rules, no sockets, no UI. `Shell/SuperDrop`: TLS line, sessions, discovery, disk, radio, Wi-Fi, probes; no UI framework, because the app and the helper both use it. `App/Features/SuperDrop`: the UI. |
| Discovery | `DnsServiceBrowse` / `DnsServiceRegister` (windns.h, Windows 10 1809+): the system's responder, no packaged identity needed. If measuring shows it cannot carry the TXT bytes exactly, say so with the evidence and use an own mDNS responder. |
| Identity key | A file `<user data>\superdrop\identity.json`, the private key protected with DPAPI (current user). One key must do ECDSA (TLS) and ECDH (§23), which one CNG key object will not. Hardware identity: `MachineGuid` + the system volume's serial (§3.3). |
| `os` | `win` in the TXT record, `windows` in the line's hello (§2.1, §9.2). |
| Receiving | Names by §11's Windows column; `Zone.Identifier` with `ZoneId=3` on every file; dates, hidden and read-only applied; everything else kept in the stream `superdrop.mac` (§12.9); a link arrives as an empty file with that stream. Never written through a reparse point. |
| Visibility | Follows Windows' network category unless the person chose: Public = Nobody, Private = Everyone here (§16.5). |
| The helper | The same `SuperExplorer.exe` started with `--superdrop-helper` (the pattern of `--menu-host` in `Program.cs`): a tray icon, no window. It starts at sign-in through a value of its own in the current user's Run key, only after the person turned it on. |
| Bluetooth signal | A `GattServiceProvider` advertising a service whose UUID is the 16 bytes of §20.2. `BluetoothLEAdvertisementPublisher` refuses service UUIDs. |
| Sending keys | The menu lines of §18. Windows words: "PC" for "Mac", "Show in Explorer" for "Show in Folder". |

## Safety rules (tests and development, no exceptions)

- Under `SE_E2E=1` nothing real is touched: no mDNS, no listener outside loopback (Windows Firewall would ask the user), no radio, no Wi-Fi change, no toast, no Run key, no firewall read that matters, no Downloads folder of the user. Stand-ins as on the Mac, same variable names (`SE_SUPERDROP_*`), each honoured only with `SE_E2E=1`.
- **Never join, leave or change a real Wi-Fi**, never write a real firewall rule, never register the real helper in the real Run key while developing.
- A real mDNS check is opt-in (`SE_REAL_MDNS=1`), with a throwaway identity and the name "Super Drop test", for seconds.
- Never send anything to a real computer found on the network.
- Private keys, signal keys, codes' nonces, tickets and Wi-Fi passwords never appear in a log, a test state or an exception's text.
- Never end a process by name; only one you started, by its id.
- A person who never opened Super Drop: no listener, no announcement, no key made, no question from Windows.
- E2E: run only the test classes of the task you are on. The other features' e2e tests run once, at the very end.
- A test that passes must be shown to bite: break the rule, see it fail, put it back. Say which ones you did.
- Do not claim what you did not see. Report what is unverified in those words.

## Contracts already in place

`SuperDropId` (`FromPublicKey`, `TryParse`, `Text`, `Compact`, `Short`, `InstanceName`) and `SuperDropEntry` / `SuperDropMacData` / `SuperDropPlannedEntry` in `Core/SuperDrop`. Extend them additively.

## Lanes

One lane = one branch `windows/sd_<lane>` in its own worktree, merged into `windows/superdrop`. Stay in your lane's files. Shared files get small additive edits, named in your report. Commit on your branch (`feat(superdrop): … [w_NN]`, with the attribution trailer you were given); do not push, do not touch `main` or another worktree, never `git stash`. Leave no process running and no uncommitted file.

| Lane | Holds | Tasks |
|---|---|---|
| people | Core: hello / TXT, identicon, slots, clone rule, peer book, arrangement, trust store and admission, visibility and networks, versions, typed addresses, menu list, history, question state, checklist | w_44, 46, 50, 52, 53, 54, 55 |
| wire | Core: frames and messages, names, paths and list, Mac data and links, pairing, resume, roads, sender / receiver machines | w_45, 47, 48, 49, 51 |
| platform | Shell: key store, certificate, TLS line, transports, walker, tree writer, probes | w_44, 45, 47, 48 |
| radio | Core: signal, ranging, layout, share channel, pass-on, signal window, helper cache, stand-in air. Shell: the real radio and Wi-Fi | w_57 to w_60 |
| sessions | Shell: sender and receiver sessions on the machines, resume, several lines | w_45, 47, 49, 51 |
| map | App: the feature, service, map, list, arranging, visibility, settings | w_44, 52, 53 |
| send | App: exchanges, question card, transfers, notifications, trust, send from anywhere, history, checklist | w_45, 46, 47, 50, 54, 55 |
| helper | the tray helper and hand-over | w_56, 59 |
| near | App: Bluetooth arranging, Wi-Fi sharing, passing on | w_57 to w_60 |

## Added after the judge's review (these are decisions)

1. **Capabilities are earned.** The hello builder takes `resume`, `pair`, `lines` (and the Bluetooth members) from the session layer; default none. A member is said only when its section works completely, pings included, from the hello on. A question left unanswered for 30 seconds with `resume:1` must stay open (test).
2. **The line.** One writer lock per whole frame. Data frames of at most 1 MiB. The 15 seconds of silence count any BYTES, not whole frames. Closing: close_notify, `Shutdown(Send)`, then read and discard until the end or 3 seconds, then close (else a reset eats the last message). No session tickets or resumption. "Connected" is true only after the other side's hello. Walk the folders before connecting; send the hello without waiting.
3. **Networks** come from the Network List Manager's connected networks; roads and addresses only from adapters with a gateway (plus a real cable without one), never the Hyper-V / WSL virtual switches of this PC. The person's choice is kept by §16.5's fingerprint; Windows' category only gives the default of a network not in the list.
4. **This PC's Wi-Fi is Public, so Super Drop starts hidden on it.** The map must say so ("Hidden: this network is set to Public in Windows") with the choice right there.
5. **The firewall.** The first real listen happens only after Super Drop was opened and makes Windows ask once. Before it, one sentence on the map says what to press ("Windows will ask once. Allow it, also for public networks if you use Super Drop there."). A declined question leaves a block rule for this .exe; the checklist must detect it.
6. **Connecting:** IPv4 first; an `fe80::` address needs its scope. The SRV host is this PC's own `<hostname>.local`. If windns does not report removals, browse again every 60 seconds and drop what does not return.
7. **Identity that cannot be opened:** the hardware identity stands in clear beside the DPAPI blob. Unreadable blob + other hardware = a clone: new key, old file kept aside. Unreadable on the same hardware = off, with the reason and a "Make a new identity" button.
8. **Streams:** on a volume without named streams the files still land and one sentence says so (the tags' check). The holder is hidden and left out of the app's own lists.
9. **Panes:** `PaneState.IsTerminal` is for shells; `ListsFolder` is false for a terminal and for the map (`PaneViewModes.SuperDrop`).
10. **Transfers:** network transfers are rows of their own kind in `TransferCenter`: outside the lanes, with a state that can stay (Declined, Paused, names changed), and not ended by closing the last window as a cancel (§13.3: a pause).
11. **E2E with several apps** takes all its slots or none.
12. **Order when time is short:** find, send, accept, folders, names; connect by address; trust; resume; receive folder, right-click, history; arranging and list; notifications; helper; several lines; Bluetooth stories last.
