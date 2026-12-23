# Super Drop: hand checks on real Macs

Every Super Drop story (NB1–NB16) passes its automatic tests in a virtual Mac. A test there cannot do the following:
- see a real network, cable, Bluetooth radio, sleep or permission question;
- use a signed build's Keychain;
- show what a person really sees.

This script covers those, grouped into six sessions by the hardware each one needs. Tick each line as you go. Note anything that differs from
"Expect". About 2.5 hours in all; the sessions can be done on different days.

## Before you start

**Hardware**
- **Mac A, Mac B, Mac C:** spare Macs, never your main Mac. Installing the test build replaces `/Applications/Super Explorer.app`. Session 4 and
  Session 5 need three Macs; the others need two.
- **A second network:** a phone hotspot is enough.
- **An Ethernet cable** with adapters, if the Macs need them.
- **A USB stick.**
- **A tape measure.**
- **Bluetooth headphones**, for one check.

**The test build**
1. Build it on the development Mac as for a release, signed with the Developer ID: `make notarized-dmg SIGN_ID="Developer ID Application: …"` plus
   the notary settings you use for releases.
2. **Do not publish it.** No GitHub release, no website.
3. Copy `dist/Super Explorer-<version>.dmg` to Mac A, Mac B and Mac C, and install it by dragging it to Applications.
4. Use a signed, notarized build, not an ad-hoc one: the Keychain, the login helper, Bluetooth, Location and Gatekeeper only behave for real in a
   signed build.

**A test folder** on Mac A, for example `~/SuperDropTest`:
- a 10 GB file (`mkfile 10g big.bin`);
- a folder of 1,000 small files;
- files named `a:b.txt`, `résumé.txt`, `CON.txt` and `🎉.txt`;
- a file with a red Finder tag and a folder with a custom icon;
- a copy of a small third-party app.

**When something is wrong**
1. Note the time.
2. On that Mac, run
   `log show --last 15m --predicate 'subsystem == "app.superexplorer.SuperExplorer"' > ~/Desktop/superdrop-log.txt`.
3. Keep the file and note which line of this script you were on.

**Write down every question macOS asks:** which Mac, when, and the exact words. Several checks depend on how many times macOS asks.

---

## Session 1: first contact (Mac A and Mac B on the same Wi-Fi, about 35 min)

- [ ] **NB1** Open Super Drop on both Macs (Go ▸ Super Drop, ⇧⌘R).
  Expect: macOS asks about the Local Network once on each Mac. After you allow it, each Mac appears on the other's map within a few seconds,
  with the right name and picture.
- [ ] **NB2** On A, click B ▸ Send Files…, pick one file. On B, press Accept.
  Expect: the file is in B's Downloads, and Get Info shows it as downloaded. Repeat with Decline: A reads that it was declined.
- [ ] **NB3** Put B's app in the background (click another app) and send again.
  Expect: a notification with Accept and Decline. Accept from the banner leaves the app in the background, and the file arrives. With a Focus
  mode on, there is no banner, but the Dock icon shows a badge.
- [ ] **NB3** Quit B's last window (keep the app running) and send.
  Expect: the notification still comes, and Accept works.
- [ ] **NB7** On A, select B ▸ Trust….
  Expect: both screens show the same six digits. Both press "They match", and both show a check mark. Then press "They don't match" in a new
  pairing: nothing is trusted, and both read why.
- [ ] **NB7** On B, block A, then send from A.
  Expect: B shows nothing at all. A reads that B isn't taking questions right now. Unblock B in Settings ▸ Super Drop.
- [ ] **NB4** Send the 1,000-file folder and the 10 GB file together.
  Expect: one question for both, a progress line with speed and time left, and Cancel from either side ends it on both. Run it again to the
  end: everything arrives, and taken names become "name 2".
- [ ] **NB5 / NB5b** Send the oddly named files, the tagged file, the custom-icon folder and the app.
  Expect:
  * `a:b.txt` keeps its colon on the Mac;
  * the tag and the icon show in Finder on B;
  * double-clicking the received app makes Gatekeeper ask first;
  * the app then opens.
- [ ] **NB4** Look at the question card in dark mode (System Settings ▸ Appearance).
  Expect: the text is readable. The test pictures showed it dark on dark.
- [ ] **NB10** On A, drag B somewhere else on the map, then move it with ⌥⇧ and the arrow keys. Turn on VoiceOver (⌘F5) and move to B's node.
  Expect: B stays where you put it after a relaunch. VoiceOver reads its name, "Mac", the road and the trust state.
- [ ] **NB11** Use each of these ways to send:
  * In Super Explorer, right-click a file ▸ Send with Super Drop ▸ B.
  * Drag a file from **Finder** onto B's row in Super Explorer's sidebar.
  * Drag a file from Finder onto B's node on the map.
  * Open the File menu ▸ Send with Super Drop.
  Expect: every one asks B; the dragged files stay where they were in Finder (a copy, never a move); the right-click menu shows the computers
  right after Share.
- [ ] **NB12** On B, set "Who can see this Mac" to Nobody. On A, click "Don't see a computer?". Then type B's address (shown under B's own
  node) in Connect to Computer by Address….
  Expect: the checklist names the reason, and the typed address finds B only once B shows itself again.

## Session 2: roads, networks, breaks (Mac A and Mac B, about 30 min)

- [ ] **NB8** Connect the two Macs by Ethernet as well as Wi-Fi.
  Expect: B's node says "Cable". The 10 GB file takes about 90 s on gigabit; write down the time.
- [ ] **NB6** Pull the cable halfway through the 10 GB send.
  Expect: the transfer pauses, carries on (over Wi-Fi or once the cable is back) where it stopped, and the file arrives whole.
- [ ] **NB6** Close the sender's lid mid-transfer for 30 s, then open it.
  Expect: it carries on. Then switch the receiver to the hotspot and back mid-transfer.
  Expect: it carries on.
- [ ] **NB9** Join the phone hotspot on A.
  Expect: one line on the map, "New network. Who can see this Mac here?". Choose Only trusted computers. Back on the home Wi-Fi, A uses the home
  choice again without asking.
- [ ] **NB9** Connect A and B by cable only (Wi-Fi off, no router).
  Expect: asked once for that cable network, and not again next time. Sleep A for a minute and wake it: no new question.
- [ ] **NB9** In Settings ▸ Super Drop, choose the USB stick as the folder for received files. Eject the stick, then send.
  Expect: the file goes to Downloads, and one notice says why.
- [ ] **NB12** These change settings, so on the spare Mac B only:
  * System Settings ▸ Network ▸ Firewall ▸ Options ▸ Block all incoming connections. Expect: A's "Don't see a computer?" panel names the firewall,
    with the button to the right settings. Undo it.
  * Turn on a VPN on A. Expect: the VPN line names it.
  * Turn Local Network off for Super Explorer (Privacy & Security ▸ Local Network). Expect: the first line says so, with its button. Turn it on
    again.

## Session 3: receiving while the app is closed (Mac A and Mac B, about 20 min)

- [ ] **NB3b** On B, open Settings ▸ Super Drop and turn on "Receive when closed".
  Expect: macOS shows its "Background item added" banner, and Login Items lists Super Drop (approve it if asked).
- [ ] **NB3b** Quit Super Explorer on B (⌘Q). Send from A.
  Expect: a notification from "Super Drop". Accept works, and Show opens Super Explorer at the file. Write down what macOS asks the first time
  (notifications, Local Network, Downloads): each should be asked once, never again.
- [ ] **NB3b** On B, turn notifications off for Super Drop, then send again.
  Expect: a dot on the menu bar icon, and Accept and Decline in its menu.
- [ ] **NB3b** Restart B and don't open the app. Send from A.
  Expect: it still arrives. No Keychain question at any point.
- [ ] **NB3b** Turn the switch off in Settings.
  Expect: the menu bar icon goes and nothing is received while the app is closed.

## Session 4: Bluetooth (Mac A, Mac B and Mac C in one room, about 40 min)

- [ ] **NB13** On each Mac, turn on Settings ▸ Super Drop ▸ "Use Bluetooth to arrange the map".
  Expect: macOS asks about Bluetooth once. **Write down the words and whether it names "Super Explorer".**
- [ ] **NB13** Put A, B and C in a line, then one step off the line. Measure the distances, for example A–B 2 m, B–C 4 m, A–C 5 m. On A, choose
  View ▸ Arrange Super Drop by Distance.
  Expect: the map shows about that shape, with errors of around a metre. Leave the room still for 2 minutes: no node jumps. Drag one computer by
  hand: it never moves again by itself.
- [ ] **NB13** Put C on the phone hotspot, while A and C trust each other.
  Expect: on A, C becomes dotted, says "On another network", and Send is dimmed with the reason.
- [ ] **NB14** On A, choose Share Wi-Fi… on C.
  Expect:
  * Before macOS asks for Location, one sentence says why.
  * You type the password yourself.
  * The warning says C keeps it.
  * Both screens show the same code; press "They match" on A and Join on C.
  * C joins A's Wi-Fi and becomes a normal node, and a file then goes over Wi-Fi.
  * On C, note whether macOS asked for Location to find the network.
  * Run it again, pressing Not Now on C: both read "The password was not sent."
  * If you have a company Wi-Fi with a personal login, sharing it is refused.
  * "Remember in the Keychain" stores the password, and no other prompt appears.
- [ ] **NB15** On B, with Bluetooth and "Receive when closed" both on, answer the map's one offer "Keep the map ready…".
  Expect: **write down whether macOS asks about Bluetooth a second time**, for "Super Drop".
- [ ] **NB15** Quit B's app for 2 minutes, then open the map.
  Expect: A and C are there at once, before any search. Right-click a file: "Send with Super Drop" already lists them.
- [ ] **NB15** Sleep A.
  Expect: on B, A turns grey with "last seen" after a minute or so.
- [ ] **NB13 / NB15, battery** Open Activity Monitor ▸ Energy. Over 1 hour, compare three cases: the map open; the app closed with the helper
  watching; the helper off. Write down the battery % used in each.
- [ ] **NB15, radio** While the helper watches:
  * Is Wi-Fi speed (a 10 GB send) the same as with Bluetooth off?
  * Do Bluetooth headphones stutter?

## Session 5: a computer out of reach (three Macs, about 25 min)

- [ ] **NB16** Place A and C out of Bluetooth range of each other, for example on different floors or 25 m apart through walls, with B between
  them. A and C trust each other. B trusts neither. B has "Help pass signals on" on.
  Expect: on A, C appears with "Reached through B" (or "another computer"), placed roughly where it is.
- [ ] **NB16** Put C on the hotspot, so there is no shared network, and send from A to C.
  Expect: both read "There's no network between this Mac and C, so nothing was sent." Put C back on the home network and send again.
  Expect: C shows the normal question, and after Accept the file arrives over the network. **B shows and plays nothing at any point.**
- [ ] **NB16** Sleep B.
  Expect: C turns grey on A, unless another Mac also passes it on.
- [ ] **NB16** On B, turn off "Help pass signals on".
  Expect: C turns grey on A within about 30 s.

## Session 6: an update while everything runs (later, at the next release)

- [ ] **NB3b / NB15 / X19** With the helper on and watching, update through the green Update capsule.
  Expect:
  * the new app and helper start;
  * no Keychain question appears (if one does, turning the switch off and on again fixes it);
  * a sender notices no gap.

## Not possible yet

- **Windows:** the Windows app is not built. Every Windows line of the plan waits for it, built from `docs/superdrop/RULEBOOK.md`.
- **Thunderbolt Bridge** shows no road name today (NB8); only note what you see.
