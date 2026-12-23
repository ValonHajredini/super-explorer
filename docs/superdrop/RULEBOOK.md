# Super Drop protocol 1 — the rule book

This is the contract between every Super Drop app (Super Explorer on the Mac, the Windows app). **The words MUST, MUST NOT, SHOULD and MAY
are used as in RFC 2119.** Where the Mac and Windows apps disagree with this file, the file is right and the app has a bug. Later stories
add sections at the end (§8 on); they never change the meaning of a section that is here.

Test vectors live in `docs/superdrop/samples/*.json`. **Both apps MUST run them as automated tests** and MUST pass every vector. A
vector is added in the same change as the rule it proves. The files are plain JSON, UTF-8, and every vector carries its own `name`.

| File | Proves |
|---|---|
| `samples/ids.json` | §3: public key → ID, ID text, instance name, parsing |
| `samples/identicon.json` | §4: ID → picture |
| `samples/txt.json` | §2: TXT bytes → hello (or the reason it is not one), hello → TXT bytes |
| `samples/slots.json` | §5: the places on the map |
| `samples/clone.json` | §3.3: when a copied key is replaced |
| `samples/frames.json` | §9: frame bytes ↔ message (offer, list, file, fileend…), and the frames and messages that close the connection |
| `samples/paths.json` | §9.10: a list path → the path written on a **Mac** receiver (numbered when two names are one), or the reason the whole transfer is refused |
| `samples/names.json` | §11: one component, or a whole list, + the receiving system (`mac` / `windows`) → the names written, and what counts as changed. Made by `samples/make_names.py`, an implementation that shares no code with the Mac app |
| `samples/certificate.json` | §8.2, §8.3: a certificate → the public key → the ID |
| `samples/pairing.json` | §14: the commitment, the six digits and their display for each vector, which openings open a commitment, which pairing messages are valid, which name pairs collide. Made by `samples/make_pairing.py`, an implementation that shares no code with the Mac app |
| `samples/resume.json` | §13: who may resume a transfer, which files start again after a pause, the progress after a `have`, and when no contact has lasted too long. The messages of §13 are in `samples/frames.json` |
| `samples/roads.json` | §15.1: which kind of road is the better one, and what the map shows for a computer found on several. The hello with `lines`, `tok` and `join` are in `samples/frames.json` |
| `samples/placements.json` | §17: a place (angle, distance) → the point it is drawn at; where a computer dropped on another or on me ends up (`settle`); which automatic slot is next with hand-placed computers around (`slots`); how out-of-range places are clamped. Made by `samples/make_placements.py`, an implementation that shares no code with the Mac app, which also adds the `c` cases (`colour_decode`, `colour_encode`) to `samples/txt.json` and the `chosen` cases to `samples/identicon.json` (§17.6) |
| `samples/versions.json` | §19.5–§19.6: the numbers two computers speak (the hello's `v` list, or a TXT record's `v` and `vmin`) → works / the other computer needs the update / this computer needs the update. Made by `samples/make_versions.py`, an implementation that shares no code with the Mac app, which also adds the `av` and `vmin` cases (`av_decode`, `av_encode`) to `samples/txt.json` (§19.4) |
| `samples/signal.json` | §20: the Bluetooth token (epochs, ±1 matching), path loss, the running median and Kalman filter, weighted SMACOF, Procrustes, the anchors, the move threshold, and six synthetic rooms from RSSI series to a layout. Made by `samples/make_signal.py`, an implementation that shares no code with the Mac app |
| `samples/share.json` | §21: the share channel (handshake, key schedule, sealed frames), the messages byte by byte, the password / SSID shape rules and the security classes. Made by `samples/make_share.py`, an implementation that shares no code with the Mac app |
| `samples/visibility.json` | §16: the three modes → the TXT a computer announces (or nothing), what a reader draws for a hello (by trust), whether a question is let in, when a question is accepted without asking, and the network fingerprint from captured inputs. Made by `samples/make_visibility.py`, an implementation that shares no code with the Mac app |
| `samples/passon.json` | §23: the envelope byte by byte with the key schedule, the signature, the same envelope after two passes, the "who is near" message and the relay's decisions. Made by `samples/make_passon.py`, an implementation that shares no code with the Mac app |

**Status of this version (NB16, all sixteen stories):** a computer finds and shows the others (§1–§5), and **several files and whole folders can be sent in one transfer
to the computer that was picked, if its person accepts** (§8–§10), with progress, Cancel, and a second transfer waiting in line. **Every name arrives
safely on the other system** (§11: the receiving system's own name rules, the sender is told which names were changed) and **a file the receiving disk cannot
hold is declined before any byte** (§9.3, §10.3). Since NB5b links and the Mac-only data of a file go with it (§12) and since NB6 **a broken connection continues where it stopped** (§13). Since NB8 **the sender uses the best road (cable before Wi-Fi), says which one on the map, and moves a transfer onto a better one without stopping, with one to four lines at once** (§15). Since NB7 **a person can trust a computer after comparing a six-digit code on both screens, block one, and strangers are limited in how often they ask** (§14). Since NB10 **the person can arrange the map by hand and it stays that way, a trusted computer that went away stays on the map greyed with "last seen", the person can choose the name and colour others see, and the map has a list form** (§17). Since NB9 **the person chooses who can see this computer (everyone, only computers they trust, nobody) per network, a new network starts hidden and asks once, received files go to a folder of the person's choice, and a trusted computer can be accepted without asking** (§16). Since NB11 **a person can send from anywhere in the app: a right-click, a drop on a computer, the Drop Stack, a menu line, with the same words on both systems, and a history of the last 100 transfers** (§18). Since NB12 **a person who cannot see another computer gets a checklist that says why, in a fixed order, with the one button that fixes it; can connect to a computer by typing its address (the port is a fixed one); and is told when the other computer is too old (or this one is) and needs an update** (§19). Since NB13 **a person can turn on Bluetooth for Super Drop: computers send a signal with no name that changes every 15 minutes, only computers that trust each other (or see each other on the network) can tell whose it is, and the map arranges itself by how far away the computers are** (§20). Since NB14 **a person can give the password of their Wi-Fi to a trusted computer next to them that is on another network: both people compare six digits first, nothing but a name travels before both pressed, and the password goes over an encrypted channel on the same radio** (§21). Since NB15 **the login helper keeps a short Bluetooth watch while the app is closed, and the map shows what it saw the moment the app opens** (§22). Since NB16 **a computer that is out of reach but trusted is drawn "Reached through" the computers in between, can be asked a question sealed to it and answered, passed on over short Bluetooth connections by computers that never see what it says, and the file travels over a network as always** (§23). §6 says what the hello is NOT.

---

## 1. Finding each other

1. A Super Drop app announces itself with **DNS-SD** (Bonjour on the Mac; the system's mDNS responder on Windows 10 and later)
   and looks for the others the same way. No server, no account, no internet.
2. **Service type `_sxnearby._tcp`**, **domain `local.`**.
3. **Instance name** (what the service is called): `SD-` followed by the ID's **compact form** (§3.2, 32 characters, upper case) —
   for example `SD-NGF6UY64ISRUIZR76FBJV2QQQQW7E63L`. It is stable (the same on every start) and never shows the computer's name.
   mDNS MAY make a name unique by appending ` (2)`, ` (3)`… when two services collide. A reader MUST accept that suffix and MUST ignore
   it. **The ID is read from the TXT record (§2), never trusted from the instance name alone**; the name is only a stable handle for
   "this service is gone".
4. **Port**: the port of the listener that is announced. It is a TCP listener that speaks TLS 1.3 (§8) and then the conversation of §9.
   (NB1 announced it and refused every connection; NB2 answers on it.) A reader connects to the host and port the DNS-SD answer gives
   (the SRV record), over IPv4 or IPv6, whichever the system offers first.
5. **Interfaces.** An app announces and browses on the networks the computer is on. It MUST NOT use peer-to-peer / AWDL interfaces
   (on the Mac: `includePeerToPeer = false`).
6. **Leaving.** A computer that quits MUST withdraw its service (the system does it when the process ends; a clean quit sends the mDNS
   goodbye). A reader removes a computer from its map **when the service is removed** — not when a timer runs out. **One exception (NB10,
   §17.3):** a computer the person **trusts** (§14) stays on the map, greyed, with the time it was last seen; every other computer leaves
   as before.
7. A reader MUST list every Super Drop service **other than its own**: a computer's own ID is never on its own map.

## 2. The hello (the TXT record)

The TXT record is DNS-SD's (RFC 6763 §6): a sequence of strings, each one length byte (0…255) followed by that many bytes of
`key=value`. A string without `=` is a key with no value.

### 2.1 Keys

| Key | Required | Value |
|---|---|---|
| `v` | yes | The protocol version: **1 to 5 ASCII digits** whose value is `1` … `65535` (`01` and `00001` are 1; `000001` is too long). A writer writes it without leading zeros. This file is version `1`. |
| `id` | yes | The computer's ID in its canonical text form (§3.2): four groups of eight characters, upper case, joined by `-`. |
| `n` | no | The computer's name, UTF-8, **at most 63 bytes**, cut on a character (Unicode scalar) boundary, never in the middle of a character. |
| `os` | no | `mac` or `win`, compared **ASCII case-insensitively** (`MAC` is `mac`). Anything else (including no key, or a value that is not UTF-8) is shown as a plain "Computer"; it is NOT a reason to reject the record. |
| `md` | no | A model hint, printable ASCII (0x20…0x7E), at most 31 bytes: `MacBook`, `Mac`, `Laptop`, `Desktop`. Used only to pick a laptop or a desktop picture. A reader trims **spaces (0x20) only** from both ends first, then keeps it if it is not empty, at most 31 bytes and every byte is 0x20…0x7E (a tab, a byte above 0x7E: no model). A writer writes the same trimmed text, or no `md` at all. |
| `av` | no | NB12 (§19.4). The app's version, for people and for "needs an update": **1 to 16 ASCII characters, digits and dots only, starting and ending with a digit, never two dots in a row** (`0.9.19`, `1.0`). A reader ignores anything else (too long, a letter, a space, empty) and goes on as if there were none; the hello stays valid. Never written with `vis=trusted`. |
| `vmin` | no | NB12 (§19.4). The **oldest protocol number** the computer still speaks, ASCII digits like `v`. Written **only when it is not 1**. A reader takes it when it is a whole number from 1 to `v`; anything else (0, a letter, a number above `v`) is 1. Also written (and read) with `vis=trusted`: it is a fact about the protocol, not about the person. |
| `c` | no | NB10 (§17.6). The colour the person chose for this computer: one of the eight hue names of §4 (`red`, `orange`, `yellow`, `green`, `teal`, `blue`, `purple`, `pink`), ASCII, compared case-insensitively. A reader ignores anything else and uses the colour of the ID. Never a hex value. Written only with the ordinary record (not with `vis=trusted`). |
| `vis` | no | NB9 (§16.2). The exact text `trusted` (ASCII, case-insensitive) says: this computer shows itself to computers its person trusts only, and the record has **no `n`**. Anything else, or no key, is the ordinary record. |

An app MUST write the keys in this order: `v`, `id`, `n`, `os`, `md` (md only when there is one), `av` (only when the app knows its version, and not with `vis=trusted`), `vmin` (only when it is not 1), `c` (only when the person chose a colour, and not with `vis=trusted`), `vis` (only `vis=trusted`, and then without `n`: §16.2). A reader MUST NOT depend on the order.

**Text is strict UTF-8** wherever a value is read as text (`id`, `n`, `os`, `md`): overlong forms, UTF-16 surrogates (`ED A0 80`…) and code points above U+10FFFF are **not** UTF-8, and a byte order mark (`EF BB BF`) is just the character U+FEFF — a reader MUST NOT strip it (so `id=<BOM>NGF6…` is `bad-id`, not an ID). Many platforms' "decode as UTF-8" calls swallow a BOM or repair bad bytes: use the strict one.

### 2.2 Writing

* The name is **cleaned** before it is cut: Unicode general category Cc (control characters) and the bidirectional overrides and
  isolates U+202A…U+202E and U+2066…U+2069 are **removed**, and white space (Unicode `White_Space`) is trimmed from both ends. Then it is
  cut to 63 bytes on a scalar boundary and trimmed again. A name that is empty after that is written as `Computer`.
* Mac: the name is the computer name of System Settings ▸ General ▸ Sharing (`SCDynamicStoreCopyComputerName`, else the host's localised
  name). Windows: the computer name (`GetComputerNameExW`, `ComputerNameDnsHostname`) — the user's own friendly name where there is one.
* The whole record MUST stay under **1300 bytes**; with the limits above it is under 200.

### 2.3 Reading

A reader turns TXT bytes into a hello, or into one of four **rejections**. It applies these steps in order:

1. The record is longer than 1300 bytes, or a string's length runs past the end of the record → `malformed`.
2. Keys are **compared in ASCII lower case** (`ID=` and `id=` are one key). If a key appears twice **the first one wins** (RFC 6763 §6.4),
   **whatever its value**: a first `v=x` is the version even when a later `v=1` is fine (→ `bad-version`), and a bare `id` with no `=`
   (an empty value) beats a later good one (→ `bad-id`). Empty strings and strings whose key is empty or has a byte outside 0x20…0x7E
   are skipped (so `v =9` is a key `v ` that nobody reads). The key ends at the first `=`; the value is everything after it.
3. No `v` or no `id` → `not-super-drop`. (Another service, or something that only looks like ours: it is ignored without a word.)
4. `v` is not 1 to 5 ASCII digits worth 1…65535 → `bad-version` (empty, a sign, a space, 65536, six digits). **A version above 1 is accepted** (a later app that still speaks the fields above):
   unknown keys are ignored. A reader MUST NOT reject a record only because its version is higher.
5. `id` is not the canonical text of §3.2 (wrong length, lower case, no dashes, a character outside the alphabet) → `bad-id`.
6. Otherwise it is a hello:
   * `n` missing, not valid UTF-8, or empty after cleaning → the name is `Computer ` + the short ID (§3.2), for example `Computer NGF6UY64`.
     Otherwise the name is cleaned (§2.2) and cut to 63 bytes like a writer would. (A name of 63 bytes or fewer is NOT cut: a
     reader trusts nothing about the writer, so it cleans and cuts what it reads.)
   * `os`: `mac` → Mac, `win` → Windows, anything else or none → "Computer". The value is kept (ASCII lower-cased) in case a later
     story gives another system a name; two computers of an unknown system are drawn the same.
   * `md`: as the key table says; otherwise none.
   * `av` and `vmin`: as the key table says (§19.4). The first `av` wins like any key, even when it is bad.
   * `c`: read as strict UTF-8, ASCII-lower-cased; one of the eight hue names → the chosen colour, anything else (an unknown word, a hex value, an empty value, spaces around it, not UTF-8) → none. The first `c` wins like any key.
   * **Unknown keys are ignored.**
7. **One computer, several services.** A computer is on the map **once per ID**: when two services announce the same ID (a clone that
   kept the key, an attacker, mDNS leftovers), the computer is on the map while at least one of them is there, and any of their hellos
   may be the one shown. The ID is the identity; the instance name (§1.3) is only a handle.
8. **A map has a limit.** Anybody on the network can announce thousands of services. A reader SHOULD keep at most **100 computers** on
   its map: computers beyond that are ignored (not drawn, not remembered) until a place is free, and a computer that is already on the map
   keeps its place. Super Explorer's limit is 100 (`SuperDropPeerBook.maxPeers`). A reader MUST NOT crash or stall however many records
   it is shown or however large each is.

The rejections are not shown to a person. They are counted for the test state.

## 3. The ID

### 3.1 The key pair

* Each computer makes **one P-256 (secp256r1) key pair** the first time Super Drop starts, and keeps it. The **private key never
  leaves the computer** and is never sent, logged, or put in a test's output.
* Mac: the key is kept in the user's Keychain (a generic password item, service `app.superexplorer.superdrop.identity`) together with
  the hardware identity of §3.3 — **when the app is signed with a developer Team ID** (the released app). A development build with no Team ID
  (ad-hoc signed; every rebuild is a different program to the Keychain, which would ask the user each time) keeps the same JSON in
  `~/Library/Application Support/Super Explorer/superdrop/identity.json` (file mode 0600 in a 0700 folder) instead. Windows: in the user's key store with the same pairing (DPAPI / CNG, not exportable where the platform allows it).

### 3.2 From the key to the ID

1. Take the **public key in X9.63 uncompressed form**: 65 bytes, `0x04 ‖ X ‖ Y`, X and Y 32 bytes each, big-endian.
   (Windows: a `BCRYPT_ECCPUBLIC_BLOB` for P-256 is `X ‖ Y` after its 8-byte header; put `0x04` in front.) A point that is not on the
   curve is not a key and gives no ID.
2. The ID's **20 bytes are the first 20 bytes of SHA-256 of those 65 bytes.**
3. **Compact form**: those 20 bytes in RFC 4648 **base32** (alphabet `A–Z 2–7`), upper case, **no padding** — 32 characters.
4. **ID text** (what `id=` carries and what a person sees): the compact form in **four groups of eight characters joined by `-`**:
   `NGF6UY64-ISRUIZR7-6FBJV2QQ-QQW7E63L`. Upper case only. A reader MUST reject lower case, other lengths, other separators.
5. **Short ID**: the first group, `NGF6UY64`. It is shown next to a computer's name so two computers with one name can be told apart.
   It is for a person to compare, not for a program to trust.

The ID is the same after the app or the computer restarts, because the key is. `samples/ids.json` has the public keys (and, for tests
only, private scalars) with the IDs they give, and the cases `parse` and `instanceName` must answer.

### 3.3 A copied key is not the same computer

A disk that is cloned, or a backup restored to another Mac, carries the key with it; two computers would then have one ID. So the
key is stored **together with the hardware identity of the computer it was made on** (Mac: `IOPlatformUUID`; Windows: the
`MachineGuid` of `HKLM\SOFTWARE\Microsoft\Cryptography` combined with the system volume's serial). At every start:

* no key stored → make one;
* a key and the same hardware identity → keep it;
* a key and **another** hardware identity → this is a clone: **make a new key** (the old one stays with its machine) and store the new one;
* the hardware identity cannot be read now, or none was stored with an old key → **keep** the key (losing an ID because of a read error
  would be worse than sharing one). "Cannot be read" and "none was stored" both include an **empty** string.

Hardware identities are compared **without regard to ASCII case** and otherwise byte for byte (Mac: the `IOPlatformUUID` text).

If the store holds something that cannot be read — the Keychain refused, a damaged file, or an entry whose key is not a valid P-256
private key — the app MUST NOT make a new key over it: it reports that Super Drop is off and why, and tries again at the next start.
`samples/clone.json` has the cases.

## 4. The picture of a computer

Every computer is drawn with a small picture made **from its ID alone**, so the same computer looks the same on every screen. Pictures
do not prove anything either (§6): they help a person see "that is the one I mean".

* 5 rows × 5 columns. Take the **first 15 bits of the ID bytes, most significant bit first** (byte 0 bit 7 is bit 0). Bit `row × 3 + column`
  (`column` 0…2) is the cell in that column of that row. **Column 3 copies column 1, column 4 copies column 0.** A cell is filled when its
  bit is 1. If no cell is filled the **centre cell** (row 2, column 2) is filled.
* **Colour** = the hue index `byte[2] mod 8` into the eight names **red, orange, yellow, green, teal, blue, purple, pink** (in this order).
  Each app uses **its system's colour of that name** (no hex value is part of the protocol, so light and dark appearance and the user's
  accent settings stay the system's business).
* `samples/identicon.json` lists the rows as strings of `#` and `.` and the hue name for each vector.
* **A chosen colour (NB10, §17.6)** replaces the hue only; **the pattern is always the ID's.** A computer that announces `c` is drawn with that hue name's system colour, any other computer with the ID's hue. `identicon.json`'s `chosen` lists, for an ID and a chosen name, the hue drawn and that the rows do not change.

## 5. The map

* This computer is **in the middle**. The others sit on rings around it. The map is the same idea on every platform; pixels are not
  specified.
* A computer's **place (slot)** is a whole number from 0. **Ring 0 has 8 places, ring 1 has 16, ring 2 has 24** (ring *r* has `8 × (r + 1)`);
  slots count up through ring 0, then ring 1, and so on.
* A computer that appears takes **the lowest place that is free** (and, with a full map, §2.3 step 8, none). It **keeps that place until the app is closed**: it does not move when
  others come or go. When a computer leaves, its place is free again and is the next one given out.
* A computer that re-announces (a new name, another system) keeps its place.
* *Recommended* angle of a slot (so that two computers are not drawn side by side): in turns clockwise from the top,
  `(place + (ring odd ? 0.5 : 0)) / count + 0.25`, modulo 1, where `place` is the **bit-reversal** of the slot's number inside its ring: take
  the numbers `k = 0, 1, 2 …` below the next power of two, reverse the bits of `k` over that width, skip the results that are `count` or more,
  and let the *n*-th result (counting from 0) be the `place` of the ring's *n*-th slot. Ring 0 (8 places) therefore goes
  right, left, below, above, lower right, upper left, lower left, upper right: the first computer is right of me, the second left of me.
  Rings after the first are turned half a step so places of two rings never lie on one line from the middle. Apps MAY draw differently;
  the place numbers are what the vectors in `samples/slots.json` fix, and `samples/slots.json`'s `angles` list the recommended angle of
  some slots.
* **A hand-placed computer (NB10, §17.1)** leaves the automatic places: its slot is free again for the next computer. A computer that has no hand
  placement takes the lowest free place **whose point is not within a node's size of a hand-placed computer** (§17.2), so a computer the person
  moved onto slot 0's spot does not get a neighbour on top of it. When the person resets the arrangement every computer goes back to a free
  automatic place. Hand placements are the person's, local, and never sent to anyone (§17.1).

## 6. What the hello is not (read this twice)

**A hello is not proof of who is speaking.** Anybody on the network can announce any ID, any name and any picture; the TXT record is
not signed. NB1 only **shows** what computers say about themselves. **The proof is the key** — NB2 makes every connection TLS and
checks that the key the other side shows really gives the ID it announced. Until then no app may treat an announced ID as a
trusted identity, remember a computer as "known", or send it anything.

The name is the computer's own words: apps show it as text only, never as a path, a command or markup, and never let it change what
the screen around it says (§2.2 removes what could).

## 7. Privacy

An app that announces says its name, its system and its ID to **everybody on the local network**; so it announces only when the person
has opened Super Drop at least once on that computer (after that it announces from launch). The person turns the announcement off by
quitting the app. Since NB9 the person decides who can see the computer, on each network, and a new network starts hidden (§16).

---

## 8. Connection (the private line)

### 8.1 Transport

1. The sender opens a **TCP** connection to the host and port it found for the computer the person picked (§1.4). It then runs
   **TLS 1.3** on it and nothing older: TLS 1.2 and below MUST be refused by both sides, with no fallback.
2. **ALPN**: both sides offer exactly one protocol, `superdrop/1`. A handshake that does not settle on it fails and the connection is closed.
3. The computer that accepts the connection is the **receiver**, the computer that opened it the **sender**. A computer may be both at
   once on different connections.

### 8.2 Certificates

Both sides present a certificate, and the receiver MUST ask the sender for one (mutual TLS). The certificate is **only a container for
the computer's identity key** (§3.1); nothing in it is trusted but that key.

A computer MAY make its certificate once and keep it, or make a new one at every start. The Mac app makes it at every start. The fields:

| Field | Value |
|---|---|
| Version | X.509 v3 |
| Serial | 1 to 20 bytes, positive (first byte non-zero and below 0x80); random |
| Signature algorithm | `ecdsa-with-SHA256` (1.2.840.10045.4.3.2), signed with the identity key itself (self-signed) |
| Issuer and Subject | the same name: one `CN` (2.5.4.3), UTF8String, the **ID string** of §3.2 (with the hyphens, upper case) |
| Validity | 2020-01-01 00:00:00 UTC to 9999-12-31 23:59:59 UTC |
| Public key | `id-ecPublicKey` (1.2.840.10045.2.1), curve `prime256v1` (1.2.840.10045.3.1.7), the 65-byte X9.63 point |
| Extensions | basicConstraints (CA: false), keyUsage digitalSignature (critical), extKeyUsage serverAuth and clientAuth |

A Windows app need not produce **the same bytes** (the serial and the signature change at every making anyway); it MUST produce a certificate
whose public key is the identity key and that the system's TLS stack accepts for both server and client use. **What a peer checks** is
only §8.3. A peer MUST NOT look at the dates, the subject, the issuer, the extensions or the chain: the certificate is self-signed on
purpose, and the TLS stack is told to accept any chain so that the one check below is the only one. (Trust in a computer the person
knows is §14, NB7: it adds to §8.3, never replaces it.) `samples/certificate.json` is a certificate made by another tool
and the ID that must come out of it.

### 8.3 Whose line is this (the one check)

After the handshake each side takes the **leaf certificate the other side showed**, reads its public key (SubjectPublicKeyInfo →
the 65-byte X9.63 point; a key that is not a P-256 point is a failure) and computes the ID from it with §3.2: SHA-256 of the 65 bytes,
the first 20 bytes. The result is **the ID of the computer on the other end**; nothing else says who it is.

- **The sender** MUST check that this ID **equals the ID of the computer the person picked on the map**. If not, it MUST close the
  connection **before sending anything** and tell the person "This is not the computer you picked." (The map announced that ID; any
  computer on the network could have announced it, and only the key proves it.)
- **The receiver** takes the sender's ID from the certificate: it is the only ID it trusts for that connection. An ID that appears in a
  message and differs from it MUST close the connection. A client that shows no certificate, or an unusable one, is refused.
- The check is **one function** in an app (the Mac app: `SuperDropPeerCheck.check`); no code path may reach a conversation without it.
- A sender's name and system come from the messages (§9.2) and are the sender's own words, shown as text only (§2.2, §6); its **ID and
  the picture drawn from it** (§4) come from the key.

## 9. Messages

### 9.1 Frames

Everything after the handshake is a sequence of **frames** in each direction:

```
 4 bytes   length of the rest of the frame (type + payload), big-endian, unsigned
 1 byte    type: 1 = control, 2 = data
 n bytes   payload
```

- **Control** (type 1): the payload is a **UTF-8 JSON object** with a string member `"t"` that names the message. At most **64 KiB** of
  payload. No byte-order mark, no trailing text.
- **Data** (type 2): the payload is an **8-byte big-endian offset** followed by the bytes of the current file (the one the last `file` message named, §9.3) that start at that offset (counted from 0 within that file). At most
  **8 MiB** of file bytes per frame (so the length is at most 1 + 8 + 8 MiB). The Mac app sends 8 MiB frames; a sender MAY send smaller ones.
- A frame that is longer than these limits, or has a type other than 1 or 2, or a control payload that is not a JSON object, or a message
  that lacks a required member, or whose member has the wrong type or value, or an unknown `t`: the reader **closes the connection and
  sends no answer** (no error message: an attacker learns nothing). Unknown **members** of a known message are ignored (§9.8).
- **Member order never matters.** A reader accepts the members of a message in any order. **A member name that appears twice** in any one
  JSON object of a control message — the message itself, and also every object inside it (an entry of `entries`, an item of `items`) — (compared after JSON escapes are read: `"\u0074"` is `t`), whatever its value, is a bad message: the reader closes the
  connection with no answer (readers disagree about "first wins" and "last wins", so neither is allowed to decide; NB1's TXT rule is "first wins" because RFC 6763 §6.4 says so for TXT records, and a record can be read by a browser that is not ours — a connection is only ever read by an app of ours, so the safer rule, refusing, is used here). The order in the
  samples is only what a writer SHOULD produce (the Mac app writes `t` first, then the members in the order of the table in §9.3);
  `encodes: true` in `samples/frames.json` means a writer that uses that order MUST produce those very bytes; decode tests compare the
  **decoded** message, never the bytes. The sample with its members in another order has `encodes: false` and MUST decode to the same message.
- JSON numbers that are sizes and offsets are integers (no fraction, no exponent) and at most 2^53 − 1.
- `samples/frames.json` has the bytes of every message of §9.3 as a frame, and the bad frames that must close the connection.

### 9.2 Hello and version

1. The **first frame in each direction** is `{"t":"hello","v":[1],"name":"…","os":"mac"}` — `v` the list of protocol versions the
   computer speaks (this book is version **1**), `name` the computer's own name (§2.2: cleaned and cut to the same length as the one
   in the announcement; text only), `os` `mac` or `win` (the tokens the Mac app sends and reads; a reader also accepts `windows`; anything else is shown as "computer"). Both sides send it at once, without
   waiting for the other.
2. Both sides take the **highest version in both lists**. None in common: the side that notices sends `{"t":"error","code":"version"}`
   and closes. This book adds nothing to a version already published; a change that an old reader cannot ignore gets a new version number.
3. A connection that has not finished the hello (and, on the receiver, the offer) within **10 seconds** of the handshake is closed.
4. *(NB12)* The hello MAY carry `"av"` (the app's version, a string as in §2.1) and `"vmin"` (the oldest protocol number still spoken, an integer; absent = 1). A reader ignores them when they are not as §2.1 says. They change nothing about step 2: **the lists in `v` decide**, and a side that finds no common number now also knows who needs the update (§19.5), says so to its own person and sends nothing else.
5. *(NB8)* The first message after the hello of a line that **joins** a running transfer is `join`, not `offer` (§15.3); the hello may carry `lines` (§15.2).

### 9.3 The conversation (one or many items)

*History: NB2 wrote this section for one file (`offer` carried the file's SHA-256). Version 1 had not been published, so NB4 replaced it
with the conversation below, in which one file is a list of one. Nothing else in §9 changed meaning.*

A transfer sends **one or more top-level items — files and folders —** in one conversation on one connection.

```
sender                                               receiver
  hello  ──────────────────────────────────────►
  ◄──────────────────────────────────────  hello
  offer (a summary)  ──────────────────────────►     the question appears at once
  list, list, … list (last)  ──────────────────►     every entry is checked as it arrives
  ◄─────────  accept  or  decline  or  nothing for 120 s    (accept only after the last list)
  for each file, in list order, no waiting between files:
    file i, data, data … , fileend i (SHA-256)  ►
  done  ───────────────────────────────────────►     (every file is already checked; the items are landed)
  ◄──────────────────────────────────────  saved    (or error)
```

| Message | Members (besides `t`) | Meaning |
|---|---|---|
| `offer` | `id` (32 lowercase hex digits, random); `count` (the number of **files** in the whole transfer); `folders` (the number of **folders**, at any depth); `size` (the sum of the sizes of all files, in bytes); `top` (the number of top-level items); `items` (the first **20** top-level items, in list order: objects `{"name":"Photos","folder":true}`; `folder` is `false` or absent for a file; `name` at most 1024 bytes); `links` (optional, default 0: how many links the sender left out, §9.9); `largest` (optional, default 0 = not said: the size in bytes of the biggest single file, so a receiver whose disk cannot hold it declines before it reads the list); `kind` (optional: a type identifier or file extension for the card's icon, only when `top` is 1 and it is a file; at most 255 bytes) | "I want to send you this." Only a summary, so the card can show at once. |
| `list` | `id`; `part` (0 for the first, then 1, 2… in order); `entries` (an array, §9.10: files, folders and, since NB5b, links, each possibly with its Mac data `m`, §12); `last` (optional, default `false`: `true` on the final part) | The whole list of what is sent, in parts. |
| `accept` | `id` | The person said yes **and the last `list` part has arrived**; the receiver is ready for files. |
| `decline` | `id`, `reason` (optional: `space` = not enough room, `size` = a file is bigger than the receiving disk can hold one file, `busy` = already asked or too many connections; absent = the person said no), `max` (optional, with `size` only: the most bytes one file can have there, 0 … 2^53 − 1) | Nothing was or will be sent. |
| `cancel` | `id`, `reason` (optional: `person` = a person pressed Cancel, `disk` = the disk (read or write) failed, `busy`; any other value is read as no reason) | Either side stops. Nothing of the transfer is kept (§10). |
| `file` | `id`, `i` (the **index of the file's entry** in the list: 0 for the first entry of the whole list) | "The bytes of file `i` follow." |
| `fileend` | `id`, `i`, `sha256` (64 lowercase hex digits of that file's bytes) | "File `i` is complete." |
| `done` | `id` | Every file has been sent. |
| `saved` | `id`, `names` (optional: present only when at least one name was changed, §11.8: `{"n":<how many names changed>,"list":[{"from":<path as sent>,"to":<path as written>}, …]}`, `list` = the first 100 in list order and never more than 56,000 bytes of JSON, `n` the true count) | The receiver has everything, every file checked, every top-level item in place — under the names of `names`. A reader that does not know `names` ignores it (§9.8); a `names` that is not that shape is read as no report. |
| `error` | `code`, `id` (optional), `index` (optional: the list index of the file it concerns) | `version`, `checksum`, `size`, `protocol`, `busy`, `space`, `disk`, `internal`. The connection is closed after it. (`size` in an `error` is a file whose size is not what the list said; the decline reason `size` is a file too big for the disk.) |

A data frame (§9.1) carries bytes of **the file named by the last `file` message**; its offset counts from 0 **within that file**.

Rules:

1. **No byte of any file is sent before `accept`.** A receiver that gets a `file` or a data frame before it accepted MUST close the
   connection. The sender looks at what it sends (walks the folders, counts, measures — "Preparing…") **before** it sends the offer, but
   **hashes nothing before the offer**: each file's SHA-256 is computed while the file is read to be sent, in one pass, and travels in `fileend`.
2. **The list comes right after the offer, before any answer.** The sender sends `offer`, then every `list` part, in one go, without
   waiting for the receiver. A `list` part is one control message (at most 64 KiB; the Mac app fills a part up to 60,000 bytes of JSON,
   never more than 2,000 entries) and parts are numbered 0, 1, 2… with no gap; the last one has `last: true`. A part with a wrong `part`
   number, a part after the last one, or a `list` before an `offer`, closes the connection.
3. **The receiver checks every entry as it arrives** (§9.10) and **closes the connection at the first bad one**, before it writes a byte.
   When the last part has arrived it checks that the list says what the offer said: the number of file entries is `count`, of folder
   entries `folders`, the sum of the sizes is `size`, the number of top-level entries is `top`, and the first `min(top, 20)` top-level
   entries are `items`, in order, name and folder flag. Any difference closes the connection.
4. **`accept` only after the last part.** The card may be shown from the offer on, and the person may press Accept at once; the
   receiver sends `accept` when the list is complete and good (it remembers the person's answer until then). `decline` MAY be sent at any time
   after the offer. A sender that gets `accept` before it sent its last part has nothing to do with it: it closes the connection.
5. **Files go in list order, with no round trip between files.** After `accept` the sender, for each file entry in list order,
   sends `file` (`i`), then its data frames (offsets 0, then ascending, each equal to the bytes of this file sent so far), then `fileend`.
   A file of 0 bytes has no data frame (`file`, `fileend` with the SHA-256 of nothing). A `file` whose `i` is not the next file entry of the
   list, a data frame outside a `file`…`fileend`, a data frame out of order or past the file's size, or a `fileend` for another file than the open one
   closes the connection. The sender MAY keep several frames in flight: it does not wait for an answer between files.
   A sender does not pack several files into one data frame (not needed). Measured on the Mac app over loopback, a debug build, every transfer accepted at once: 10,000 files of 2 KiB (20.5 MB) in 1.16 s, one file of the same size in 0.05 s — the cost per file is the open, the hash and one control frame, never a round trip.
6. **At `fileend`** the receiver checks that it has exactly the file's size and that the SHA-256 of the bytes is `sha256` (§10.2). A wrong size or
   hash: `{"t":"error","code":"checksum","id":…,"index":i}` (or `size`), and the receiver removes **everything** it wrote (§10).
   On `done` it checks that every file was received and that the total is `size`, lands the items (§10.2) and answers `saved`; only after
   every file is checked and every top-level item is in place. A `done` before the last file closes the connection.
7. A message with a wrong `id` (not the offer's) closes the connection.
8. **One question at a time per sender, until it is accepted.** A second *connection* whose peer ID (§8.3) already has a question open
   (an offer that the person has not answered) gets its `offer` answered `decline` with reason `busy`. **Once the first transfer is accepted
   its question is closed**, so a second transfer from the same sender is asked, accepted and received **side by side** with it
   (the Mac app's sender never starts two at once to one computer, rule 11, but another app may). A second `offer` **on the same connection** is
   a protocol violation: close without an answer. **At most 4 incoming connections are open at once**; the others are closed at once, without a message.
9. **Two minutes.** A receiver whose person has not answered 120 seconds after the offer withdraws the question, **closes the
   connection** and treats it as "no answer" (also when the list never completed). The sender, whose connection is closed while it
   waits for an answer, shows "No answer". (A sender stops waiting at the same moment, 130 s after its own offer, if the connection is
   somehow still open.)
10. `cancel` may come at any time from either side after the offer, **also while the list is still being sent**. The side that cancels or gets a
    `cancel` removes everything it holds of the transfer at once; the sender stops reading files. Each side says who cancelled: the one that got
    the `cancel` shows "Cancelled by NAME" (the other computer's name from its hello), the one that cancelled shows "Cancelled". A transfer that is **paused** (§13.3) can be cancelled too: that side forgets it and removes what it holds, the other side learns it at its next contact (§13.3).
11. **A sender keeps one transfer per computer going.** A second transfer to the same computer (same ID) **waits in line**: it opens its
    connection when the first has ended (any way), and shows "Waiting for the transfer before it…" until then. Transfers to different computers run side by side.
    One connection carries one transfer.
12. **A transfer that stands still is ended** (between two computers that speak §13 the clock is §13.2's 15 seconds and the end is a pause, §13.3). After the person's yes (also while the receiver is still waiting for the rest of the list) each side
    restarts a **60 second** clock whenever the other side shows life: the receiver on every frame it gets; the sender whenever the network took a piece it wrote, and again when it sent `done`
    (now it waits for `saved`). When the clock runs out the receiver sends `{"t":"error","code":"internal","id":…}`, the sender sends
    `{"t":"cancel","id":…}`; each then removes what it holds, closes the connection and shows the "NAME can’t be reached." sentence of §9.4.
    Without this a peer that goes silent after `accept` would hold one of the 4 places for ever.
13. After `saved`, `error`, `decline` or `cancel` the connection is closed by the side that sent or read it last.

### 9.4 What each side tells its person

Sender: "Preparing…" (walking the items), "Waiting for NAME…", "Waiting for the transfer before it…" (rule 11), "Declined", "No answer",
"Sending… 42%", "Sent", "Cancelled", "Cancelled by NAME", "Not enough space on NAME for 4.8 GB" (decline `space`; the size is the transfer's `size`), "NAME can’t store files over 4 GB" (decline `size`; the limit is `max`, or "NAME can’t store a file this big" without it), "N names were changed on NAME" with a way to see which (§11.8), "NAME can’t be reached.",
"This is not the computer you picked." (§8.3), "N links were not sent." (§9.9, §12.3: a link that stays inside its own item is sent; the others are counted), and for `error` or a broken line a plain sentence that
does not blame the person. Receiver: the question card "“NAME” wants to send you N items" — **N is the number of files plus the number of folders**
(`count + folders`; for one file the card says "a file") — listing the top-level names (a folder is shown as a folder, at most 20 and then "and M more"),
the total size, **Decline** and **Accept**; when the transfer does not fit (§10.3) the card says so and offers no Accept; when this computer already knows names will change (§11.8) the card says "N names will be changed" with the same way to see which. While it receives it shows the
transfers panel's row: done of total, the file being received, the speed ("12 MB/s") and the time left.

### 9.5 The offer asks, the person decides

An `offer` is only a request. An app never accepts by itself: there is no "auto accept" in this version. NB7's trusted computers (§14) change nothing here: a trusted computer
is still asked about every transfer; trust adds a check mark and a code to compare, and refusals for blocked computers and strangers who ask too often, never an automatic yes.

### 9.6 Sizes

A file of 0 bytes is allowed (no data frame). The sender MUST NOT offer a size over 2^53 − 1 (the sum included), a name longer than 1024
bytes, or a list that breaks §9.10's caps: it says "too many items" to its person and sends nothing.

### 9.7 Reserved names (so later stories do not need a new version)

A reader **ignores** every member it does not know, and a sender MUST NOT rely on a receiver acting on a member of this list; they
exist so that later stories add them without a new version:

- (NB5b used its reservation: links are `{"p":…,"l":"target"}` entries and what a file carries beyond its bytes is the entry's `m`, both in §12. NB5 itself added `largest`, `decline` `size` + `max` and `saved` `names`.)
- NB6 used its reservation (§13): `resume` (a hello member and a message), `have`, `file` `at`, and added `ping`, `change`, `go` and the error codes `unknown` and `later`. Still reserved for per-piece checks: `pieces` (SHA-256 of each piece), `pieceSize`.
- NB7 used none of its reservation for files: it added `pair` (a hello member and a message), `pairnonce`, `pairopen`, `pairmatch`, `pairwant` and `decline` `wait` (§14). Still reserved: `proof`, `contact`, `autoAccept` ("send without asking" is a later switch, NB9).
- NB13 added the hello members `sig`, `sk`, `be` and `bt` and the message `near` (§20.3–§20.4); they are read only by a computer that has Bluetooth arranging on and ignored by everybody else.

### 9.8 What a reader does with what it does not know

An unknown `t` closes the connection (§9.1). An unknown member is ignored. An unknown `kind` shows the generic file icon. An unknown
`reason` of `decline` or `cancel` is read as "no reason". An unknown `code` of `error` is shown as a failure. An unknown member of a list entry, and of its `m` (§12.2), is ignored.

### 9.9 Links and packages

**Symbolic links** that stay inside their own top-level item go as `l` entries (§12.3) and arrive as the same link; every other link — one that points out of
its item, an absolute one, a top-level one, one that loops or runs through a link that leaves — is **not followed and not sent**: the sender leaves it out,
counts it (`links` in the offer) and says "N links were not sent." on its card and row. **A Finder alias** is a file (its data fork is a bookmark and its
FinderInfo carries the alias flag): it is sent as a file with its Mac data (§12.2) and arrives as an alias. **A package** (an `.app`, a `.photoslibrary`…)
is an ordinary folder here: it goes as a folder of its files, with the links and the Mac data a package needs on the other side (§12). A file the sender
cannot read, or a folder it cannot open, is an error before the offer (the sender tells its person which one) — nothing is half-sent. Other special files
(sockets, devices, pipes) are left out and counted in `links`.

### 9.10 The list

Each entry of `entries` is an object: **`p`** the path of the entry relative to the transfer, components separated by `/`; **`s`** the size of a
file in bytes (a whole number, 0 … 2^53 − 1); **`d`** `true` for a folder (a folder has no `s`). A file has `s` and no `d` (or `d: false`). **`l`** (NB5b, §12.3) the target of a link, a string: a link has `l` and neither `s` nor `d`. **`m`** (NB5b, §12.2) an object, the entry's Mac data, optional on every kind of entry. An entry that
has both a size and `d: true`, neither a size, `d: true` nor `l`, a link with `s` or `d`, a `p` that is not a string, an `l` that is not a string or an `m` that is not an object the rules of §12.2 accept, closes the connection.

**The list is hostile text** (the lesson of every archive that ever wrote outside its folder). The receiver checks every entry **as it arrives**
and closes the connection at the first one that breaks a rule, **before it creates anything**:

1. **Order.** Every entry's parent folder (the path without its last component) appears **earlier in the list, as a folder entry**.
   A top-level entry (one component) has no parent. So an entry below a file, below a missing folder, or listed before its folder is refused.
2. **Components** (the pieces between `/`). The raw path is refused when it is empty, begins with `/`, ends with `/`, has an empty component (`a//b`),
   has a component that is `.` or `..`, or contains a NUL or any other control character (U+0000–U+001F, U+007F–U+009F). **Nothing else is refused**: the
   sender sends the names as they are on its disk, and **the receiver changes what its own system cannot hold** by the rules of §11 (Windows' `?` and `:`,
   reserved names, a name over 255, a path too long for the disk…) — a change is never a reason to refuse, it is reported (§11.8). A sender therefore never
   rewrites a name for a system it guesses; it MUST NOT send two top-level items of one name (it numbers the second, `notes 2.txt`, `Photos 2`, §11.7), and
   it sends a name of any length up to the 1024 bytes of the path.
3. **Caps.** At most **1,000,000** entries in the list; a path of at most **1024** UTF-8 bytes (raw) and **128** components; the paths of the whole list
   at most **64 MiB** together. A sizes sum over 2^53 − 1 is refused.
4. **Collisions.** Two entries whose **written** names are the same name on the receiving system (§11.7: Unicode-normalised and case-folded, so `A.txt` and
   `a.txt`, `é` composed and `é` decomposed, `ß` and `ss`) are **not refused any more**: the second gets the next free number (`a 2.txt`) and that counts as a changed
   name. The very same raw path twice in one list (byte for byte) is still refused: a list does not say one thing twice.
5. **Where it is written.** Only inside the transfer's hidden working folder (§10.1), every component created with the system calls that cannot be talked out of
   the folder (`mkdirat`, `openat` with `O_NOFOLLOW`, `O_EXCL`, and `O_RESOLVE_BENEATH` where the system has it), never by joining strings. A link is written by `symlinkat`
   with its target text as sent, only after §12.3 accepted it, and **no entry is ever written through a link**: an entry whose path runs through a link entry of the list
   closes the connection (§12.3), and the writer never follows one on disk either.
6. **Links and Mac data.** The checks of §12 (a link that breaks §12.3, Mac data that breaks §12.2 or §12.4) close the connection at the first entry that fails, before anything is created.

`samples/paths.json` holds the paths and the verdict each must get (`ok` entries carry the path a Mac writes and which entries changed; `refused` ones close the connection).
`samples/names.json` holds the rest (§11), for both systems.

## 10. Receiving

1. **Where.** What arrives goes to the person's **Downloads** folder (the Mac: the system's Downloads folder). The app writes it first under
   a **hidden temporary folder in that folder** that no listing shows and that an app that was killed removes at its next start
   (the Mac: F1's staging folder and ledger). The whole tree of the transfer is built inside it, each top-level item under its cleaned name.
   The Windows app does the same with its own convention. A temporary name never collides with a user's file, and **nothing of a cancelled,
   declined, failed or timed-out transfer remains** — a transfer is all or nothing here. The one exception is a transfer that is **paused** (§13.3): its working folder stays, with its record, until it is finished, cancelled, removed or its time is over (§13.5, §13.8).
2. **Check, then land.** Every file is checked when its `fileend` arrives (§9.3 rule 6): the **size** and the **SHA-256**. Only when `done`
   arrives and every file is whole and correct are the **top-level items** moved, one by one, to their real names, and each move **never overwrites**:
   if the name is taken the item is called `name 2.ext`, `name 3.ext`… (a folder: `Photos 2`, `Photos 3`) — the move is an exclusive rename, so two
   transfers that finish at the same moment do not meet. Then it answers `saved`. If a move fails half-way, the items already moved are
   put back into the hidden folder and removed: the person never sees half a transfer.
3. **Room and the biggest file.** Before it sends `accept` the receiver checks the free space of Downloads: **all the files** (`size`) plus a reserve of **64 MiB** must fit.
   If not, the card says "There isn’t enough space on this Mac for this.", Accept is not offered, and the sender is sent
   `decline` with reason `space` (the sender shows "Not enough space on NAME for 4.8 GB"). A computer that cannot tell its free space
   does not refuse. A disk that fills up meanwhile ends the transfer with `error` `disk` and removes everything.
   **The biggest single file** is checked too, and **as soon as the offer is read** (the offer's `largest`; a sender that does not say it is checked when the list is complete,
   from the list): the receiver asks the volume Downloads is on **for the most one file can hold** (the Mac: `volumeMaximumFileSizeKey` — 4 GiB − 1 on FAT32, so
   a memory stick; **asked of the volume, never guessed from the name of its format**; Windows: the file system's own answer or, where it gives none, the file
   system's documented limit) and, when a file is bigger, sends `decline` with reason `size` and `max` = that limit, before the card is shown and before any byte is read. The sender
   shows "NAME can’t store files over 4 GB". A computer whose volume gives no answer does not refuse.
4. **The names.** A name in the list is the sender's text and is **never a path**. The receiver writes every component by the rules of §11 for **its own system**,
   keeps the old → new pair of every name that changed, and reports them (§11.8). The same rules shorten a name or a path that is too long for the receiving system, so a
   transfer never fails half way on a name. Only the hostile things of §9.10 rule 2 refuse a transfer.
5. **Marked as downloaded from outside.** Each system marks what arrives the way it marks a download: the Mac sets the `com.apple.quarantine`
   attribute (`0081;<time>;Super Explorer;`, so Gatekeeper asks before a program opens) on **every file and every folder**; Windows writes the `Zone.Identifier`
   stream with `ZoneId=3` (the Mark of the Web) on every file. Of the sender nothing is kept except what §12 says is kept, **and the receiver
   applies it itself**: the sender's own `com.apple.quarantine` and every other denied attribute (§12.5) are never applied, the receiver's mark is on every file and folder, the permission
   bits are the sender's `rwx` for the owner and `r-x` for group and others at most (never a setuid, setgid or sticky bit, never group or other write, §12.7), a file with no Mac data of its own is `0644` and a folder `0755`,
   the dates are the sender's (when it sent them), and no access control list is ever applied. **The Windows app** keeps dates, read-only and hidden and nothing else (§12.9).
6. **The person can take it back.** On the Mac the receive is recorded in the app's journal as **one entry** holding every top-level item that landed
   (created items: ⌘Z sends them all to the Trash while they still are what arrived). The Windows app does what its system's undo allows.
7. **Progress.** Both sides show progress with the system's own transfer UI in their app (the Mac: the transfers panel): bytes done of the total, the
   file in progress, the speed and the time left. Cancelling there is §9.3 rule 10. The Mac stays awake while a transfer runs on either side.

## 11. Names: what a name becomes on the receiving system

The sender sends the names **as they are on its disk** (§9.10). **The receiver changes the ones its own system cannot hold, and nobody else:** a Mac holding a
Mac's name writes it byte for byte; Windows writes a Windows-legal name. The rules below are the whole of it; both apps MUST produce **exactly** the names of
`samples/names.json` (`components`: one component; `numbers`: the n-th try of a name; `lists`: whole lists, §11.7 and §11.5). The replacement is deterministic:
the same list on the same system gives the same names in any app.

### 11.1 Units, scalars

Everything is done on **Unicode scalar values** of the text as sent (UTF-8 on the wire); **no normalisation is ever applied to a name that is written**: `e` + U+0301
stays `e` + U+0301, `é` stays `é`. (A name is *compared* normalised, §11.7, and shown as it is.) Lengths are counted in the receiving system's own unit:
**UTF-8 bytes on a Mac, UTF-16 code units on Windows**; a scalar above U+FFFF is 4 bytes, 2 units. "Cut" always means: on a scalar boundary, never inside one.

### 11.2 One component — the table

A component is the text between two `/` of a path. `topLevel` is true when it is the name of an item of the transfer itself (a path of one component). Apply, in this order:

| Step | Mac | Windows |
|---|---|---|
| 1. Controls | remove U+0000–U+001F and U+007F–U+009F | the same |
| 2. Bidirectional controls | remove the overrides, embeddings and isolates U+202A–U+202E and U+2066–U+2069. **The marks U+200E (LRM), U+200F (RLM), U+061C (ALM) and the joiners U+200C / U+200D stay**: they are part of how Arabic, Hebrew and emoji text is spelled, and cannot make a name read differently from its letters | the same |
| 3. Characters the system forbids | none (`:` is allowed: Finder shows the file system's `/` as `:`, and a name with `:` is a name with `/` for the person; `\`, `?`, `*`… are ordinary) | each of `< > : " / \ | ? *` becomes `_` (one `_` per character) |
| 4. Trailing dots and spaces | kept (a Mac keeps what it is given, `"  a.txt  "` stays) | removed: every `.` and space at the end |
| 5. Leading dots | **`topLevel` only:** removed (a hidden top-level item would vanish from the person's Downloads, and a name that starts `.se-` could meet the working folder). A nested name keeps its dot: `.gitignore` inside a folder is what the sender meant | kept |
| 6. Nothing left | a result that is empty, `.` or `..` becomes `File` (after steps 1–5, so `...` at the top becomes `File`, a nested `...` stays) | the same |
| 7. Reserved device names | none | if the **stem** is reserved the name gets `_` right after the stem, before the rest: `CON` → `CON_`, `CON.txt` → `CON_.txt`, `Aux.tar.gz` → `Aux_.tar.gz`, `nul .txt` → `nul_ .txt`. The **stem** is the text up to the first `.`, with trailing spaces ignored; the comparison folds ASCII letters only (`con` = `CON`, the full-width `ＣＯＮ` is not reserved). Reserved: `CON PRN AUX NUL CONIN$ CONOUT$ COM0–COM9 LPT0–LPT9` and **`COM¹ COM² COM³ LPT¹ LPT² LPT³`** (the superscript digits count: Windows reserves them). `COM10`, `CONSOLE`, `.con` and `a.con` are not reserved |
| 8. Length | at most **255 UTF-8 bytes** | at most **255 UTF-16 units** |
| 9. Windows again | – | after step 8, remove trailing dots and spaces again; a name that is empty is `File`. **A cut and this trim can leave a reserved stem that the name did not have** (`NUL` + 252 spaces + `xx` is cut to `NUL` + spaces, and the spaces go): then step 7 is applied again to the result, the name is cut to 255 again and steps 9 and 7 are repeated, at most three rounds (`NUL…xx` becomes `NUL_`) |

**Cutting (step 8):** a name longer than the limit loses the end of its **stem**. A **short extension** is kept: the last `.` of the name, when it is not the first scalar, is not the
last, and what follows it with the dot is at most **17 units** long and has no white space (`.pdf`, `.tar`; not `.a b`, not a 20-letter ending). A name with no such extension
loses its end as it is. When the extension alone would not leave one unit, it is not kept. Examples: `x`×296 + `.pdf` → `x`×251 + `.pdf`; a name of 300 two-byte letters → 127 of them (254 bytes);
`日`×100 (300 bytes) is cut on a Mac and left alone on Windows (100 units). Applied **after** step 7, so a reserved stem is never cut off by it.

**`changed`** is true when the result is not the input **scalar for scalar**. A removed bidirectional control, a `_`, a number, a cut, a lost leading dot: all changed. Nothing else is.

`names.json` `components` has 144 vectors for both systems: every reserved name and its variants, emoji and a family emoji, combining marks (decomposed and composed), Arabic text, RLM/LRM kept
and overrides removed, a delete character, an empty name, spaces, every forbidden character, trailing dots, names of 255 / 256 / 300 bytes, 200 emoji, a long extension, a space in the extension.

### 11.3 Which names are never written

`.` and `..` raw are refused (§9.10), so no component ever *becomes* a path step: step 6 makes `File` of what is left of one. A name is never a path: `/` cannot be in a component of the list, so
nothing here can climb out of a folder.

### 11.4 How long a whole path may be

A whole path (the components joined by `/`, below the folder the transfer is written into — the person's Downloads, whose own path is `destinationLength` units long in the receiving
system's unit) must stay **≤ 1023 units on a Mac** (`PATH_MAX` 1024 with the NUL) **and ≤ 259 on Windows** (`MAX_PATH` 260), counting `destinationLength` and the `/` between all of it.
The receiver keeps **72 units** of that free for its working folder and for a number a taken name gets, and never gives a path less than **100 units**:

```
budget(destinationLength) = max( maxPath − destinationLength − 1 − 72 , 100 )        maxPath = 1023 (Mac) or 259 (Windows)
```

For each entry, after §11.2, with `used` = the length of the already written path of its parent plus 1 for every component of it (the `/` after each):

```
limit = max( min( 255 , budget − used − (64 if the entry is a folder else 0) ) , 8 )
```

A name longer than `limit` is **cut to `limit`** exactly as in §11.2 (stem gives way, short extension kept) and **counts as changed** (the 64 keeps room below a folder so that what is inside
it still fits). If the path **still** exceeds `maxPath − destinationLength − 1` after this (a list nested so deep that even 8 units a level is too much), the receiver refuses the **whole list**
at the moment it reads it (it closes the connection, §9.10), before anything is written: never half way. A transfer is therefore either refused when its list arrives or written whole.

### 11.5 Two names that become one

Names are **compared** by one key on both systems, so that two names that are one to a file system, or to the person, are told apart: **canonical composition (NFC), then full case folding, then
canonical decomposition (NFD)** of the written name (on the Mac `precomposedStringWithCanonicalMapping`, `folding(.caseInsensitive)`, `decomposedStringWithCanonicalMapping`; in Python `casefold()`).
So `A.txt` = `a.txt`; `é` = `e`+U+0301; `ß.txt` = `ss.txt`; `ﬁle` = `file`. Two entries are compared **in the folder they are in** (the key of a path is the keys of its components joined by `/`),
and an entry is compared with **every earlier entry** of the list, folders too (a file and a folder of one name are one name).

### 11.6 What is written as received

Whatever the table leaves is written exactly as sent: Unicode form (NFC or NFD), upper and lower case, spaces in the middle, emoji, `:` on a Mac. This is what makes a Mac → Mac transfer byte for byte.
A name that is *shown* (a card, a row) is shown as the sender sent it.

### 11.7 Numbers

When the written name of an entry has the same key (§11.5) as an earlier entry in the same folder, it gets the **next free number**, starting at 2: the first try is the name itself, then the
2nd, 3rd… and the first whose key is free is the name written. **A number is placed:**

- a file with a short extension (§11.2): before that extension; only the last one counts: `Invoice.pdf` → `Invoice 2.pdf`, `archive.tar.gz` → `archive.tar 2.gz`;
- a **folder**, a name with **no** extension, a name that **only starts** with a dot, a name with an ending that is not a short extension: after the whole name, `Photos` → `Photos 2`, `v1.2` (a folder) → `v1.2 2`,
  `README` → `README 2`, `.gitignore` → `.gitignore 2`, `Report.` → `Report. 2`.

The number is " N" (a space, then the decimal number). **When the numbered name would be longer than the limit (255, or `limit` of §11.4) the stem gives way**, never the number or the extension: the
stem is cut to `limit − extension − number` units (at least 1). A number is tried until a free one is found; a list of 250 names that are one is written `a`, `a 2` … `a 250`. A name that was numbered
**counts as changed** (§11.8), also when it was only the second of two names that were one *before* any rule changed them.

**Not reported:** when a **top-level** name is already taken by something in the person's Downloads (not in this transfer), the receiver lands it as `name 2.ext` (§10.2) as every paste does. That
is the file system's business, not a name the other computer's rules changed, so it is not in the report.

### 11.8 What is told: the count and the pairs

The receiver counts **how many entries were written under a name that is not the sender's**, scalar for scalar (§11.2 `changed`, a cut for the path length, a number): `n`. It keeps the first **100** pairs,
in list order, each `{"from": <the path the sender wrote>, "to": <the path as written>}` (whole paths, components joined by `/`, **the `to` of a nested entry is below its parent as that was written**; a folder that
was renamed has its own pair and everything inside it has `to` below the new name, but only entries whose own component changed have a pair).

- It tells **its own person** once it knows the whole list (the question card shows "N names will be changed to fit this computer" while it asks, and its row "N names were changed to fit this computer" while and after it receives: a person never reads the name of the computer they are sitting at).
- It tells **the sender** with the `saved` message's `names` member (§9.3): `{"n":N,"list":[…]}`; `n` is the true number, `list` is at most 100 pairs and at most 56,000 bytes of JSON (so the control frame
  of 64 KiB always fits). With no change, `names` is left out. The sender shows "N names were changed on NAME" (1: "1 name was changed on NAME") with **Show**, which lists `from → to`, the first 100 and "and M more".
- The list is shown in plain words, as text the person can read and VoiceOver can speak: "Report: 3?.pdf became Report_ 3_.pdf".

**The example.** `Report: 3?.pdf` sent to a Windows receiver is written `Report_ 3_.pdf` (step 3: `:` and `?` become `_`); `n` = 1; the sender shows "1 name was changed on OFFICE-PC". The same file sent to a Mac
is written `Report: 3?.pdf`, `n` = 0, and `saved` has no `names`. Two files `A.txt` and `a.txt` in one folder on either system are written `A.txt` and `a 2.txt`, `n` = 1.

### 11.9 Which rules apply to a Mac receiver (and nothing else does)

Steps 1, 2, 5 (top-level leading dots), 6, 8 of §11.2, the path budget of §11.4 with 1023, the key of §11.5 and the numbers of §11.7. Not applied on a Mac: step 3 (a `:` stays, as does `\`),
step 4 (spaces and dots at the end stay), step 7 (no reserved names), Windows' 259 limit. NB2's earlier `:` → `-` and the trim of white space are **gone**.

---

## 12. What a file carries beyond its bytes, and links (NB5b)

Until NB5b a transfer carried names, bytes and folders, and nothing else. A Mac app, a framework, a file with Finder tags or a comment, a folder with its own icon, a
script that must run — none of them were whole after the trip. This section says what travels besides the bytes, what never does, and what each system does with it.
Samples for every rule are in `samples/macdata.json` (links, lists, Mac data, names, modes, the Windows stream) and in `samples/frames.json` (the new entry shapes);
**both apps run them**. Nothing here changes a version: a reader that knows nothing of §12 ignores `l` and `m` (§9.8) and receives a link as an empty file and a file without
its Mac data — it must not, however, be sent one (§12.9 says what a sender does when it does not know the receiver).

### 12.1 The format, and why

Mac data rides **in the list, as a structured object `m` on the entry it belongs to** — not as an AppleDouble blob and not as a stream of its own:

* The receiver **decides entry by entry what it applies**, and it must check the whole list before it writes a byte (§9.10). A structured object can be checked with the
  same caps as paths; an AppleDouble blob would have to be parsed to be checked, and the parser of a hostile blob is the attack surface.
* It is **text a Windows app can carry unchanged** (§12.9): the object is JSON, so keeping it in an NTFS stream and sending it back is a copy, not a conversion.
* **Small things stay in the list, big things do not.** Every control frame stays at 64 KiB (§9.1); an attribute value over 2 KiB (a resource fork, a custom icon) rides
  as part of the file's byte stream (§12.4), never in the list.
* A sender that has nothing to say about an entry sends **no `m`**; a plain file costs the bytes it cost before (measured, §12.10).

Shapes of an entry (members in this order when written; a reader MUST NOT depend on the order):

| Entry | Members |
|---|---|
| file | `p`, `s`, optional `m` |
| folder | `p`, `d: true`, optional `m` |
| link | `p`, `l` (the target text), optional `m`; **no `s` and no `d`** |

### 12.2 The Mac data object `m`

Members (all optional; **an unknown member is ignored**):

| Member | Meaning |
|---|---|
| `c` | creation time, milliseconds since 1970 (a whole number) |
| `t` | modification time, milliseconds since 1970 |
| `o` | permission bits, a whole number 0 … 4095 (`0o7777`), sent **only when they differ from the entry's default** (files `0644`, folders `0755`) |
| `f` | flags: `1` = hidden, `2` = locked (the BSD `UF_HIDDEN` / `UF_IMMUTABLE`); every other bit is ignored |
| `a` | small attributes: an object `{"<name>":"<base64 value>"}`, names and values as in §12.5 |
| `x` | big attributes (files only): an array `[{"n":"<name>","s":<size>}]`, in the order their bytes follow the file's (§12.4) |
| `n` | the entry's true last name, when it holds a control character and `p` carries it with each such character replaced by `_` (§12.6) |

**Dates always go** (`c` and `t` are sent for every entry). Everything else is sent **only when it matters**: a file with the default mode, no flags and no attributes carries just
its two dates. A reader MUST refuse the whole transfer (`error` `protocol`, before a byte is written) when `m` is not an object, `c` / `t` / `o` / `f` is not a whole number,
`o` is outside 0 … 4095, a date is negative or over 2^53 − 1, `a` is not an object of base64 strings, `x` is not an array of `{n, s}`, an attribute name breaks §12.5, a name is twice
in `a` / `x` or in both, or any limit of §12.5 is broken.

### 12.3 Links

A **symbolic link** is a list entry with `l`, the target **as written on the sender's disk** (a string; at most 1,024 bytes; no control character; no empty component, so no `a//b`
and no trailing `/`; **never absolute**). A link is never a top-level item and never has `s`, `d` or bytes.

**The rule.** A link may go only when its target, resolved **lexically** (never by looking at a disk) against the link's own folder, **stays inside the top-level item it
belongs to**. The resolution:

1. Start at the link's own folder; split the target at `/`. `.` is skipped; `..` goes up one folder and **leaves the item** (the rule fails) when it would pass the item's root; any other
   component goes down. Components are compared by the receiver's collision key (§11.5: Unicode form and full case folding), as the receiving disk would.
2. When the path so far is one of the transfer's own links (a framework's `Versions/Current -> A`), it is replaced by that link's target, resolved from that link's own folder, and the walk goes on.
   **Only links of the transfer are followed, never a link on a disk.** The walk follows at most **16** other links on one way (`maxHops`) and at most 20,000 steps; more, or a loop
   (`a -> b`, `b -> a`, or a link to itself), makes the link unsafe.
3. Safe = the walk ended inside the item.

*Why this is the rule the brief wanted, widened by one thing:* a framework's `Foo.framework/Foo -> Versions/Current/Foo` and `Versions/Current -> A` is the shape every framework has, so a rule that refused
"running through another link" would refuse every framework. What keeps it safe is that **only validated links of the same transfer are ever followed, the hop count is capped, and the
writer follows nothing**.

**The sender** lists a link only when the rule says safe (it asks the same function the receiver does, over the links it is about to send); every other link — pointing out, absolute, top-level,
looping, through a link that leaves, unreadable, with a name another entry shares — is **not sent and is counted in the offer's `links`** (§9.9, "N links were not sent."). Sockets, devices and pipes are
counted there as well.

**The receiver** checks every link entry as it arrives and **closes the connection (`error` `protocol`) before a byte is written** when: the target breaks the form rule above; the link is
top-level; the link entry has `s`, `d` or a big attribute; **the rule says unsafe** (checked when the last part of the list has arrived, because a link may point at a link listed later); **a link's path
collides** (by §11.5's key) with another entry's path; or **any entry's path runs through a link entry** (a component of its parent path names a link). It writes a link with `symlinkat` inside the transfer's
working folder (§10.1), the target text exactly as sent, **after** every folder and file, and it never follows a link while writing (`O_NOFOLLOW`; an entry below a link was refused above). A link gets no
quarantine mark (the system does not allow one on a link) and the dates and attributes of its `m` that the system lets it set.

**Aliases** are not links: a Finder alias is a file (its data fork is a bookmark, its FinderInfo carries the alias flag) and travels as a file with its Mac data (§12.2).

### 12.4 Big attributes

An attribute whose value is over 2 KiB (a resource fork, a custom icon, a thumbnail) is listed in the file's `m.x` and **its bytes follow the file's own bytes in the same stream**:
the stream of the file is its data, then the first big attribute, then the second… in the order of `x`. The offsets of `data` frames continue across them; `fileend`'s SHA-256 covers **the whole stream**
(so Mac data is checked like the file); the stream's size is `s` + Σ `x[i].s`, `offer.size` and the list's total include it (progress and the free-space check of §10.3 count it), `offer.largest` stays the size of the
**data** of the biggest file. A file of 0 bytes with big attributes has data frames. The receiver learns where the data ends from `s`. A value over 64 MiB, or a read that fails, is **not sent** (the attribute is left out; nothing else changes).

### 12.5 What is applied, what never is, and the limits

**The deny list.** These are **never sent, and a receiver never applies them even when they arrive** (a hostile sender can say anything):

| Name | Why |
|---|---|
| `com.apple.quarantine` | The receiver's own mark is the only one (§10.5). The sender's would be the sender's claim about where the file came from. |
| `com.apple.provenance`, `com.apple.macl`, `com.apple.rootless`, anything under `com.apple.system.` | System bookkeeping: what the system itself decides about a file on that disk, never something to import (it can grant or deny access). |
| `com.apple.lastuseddate#PS`, `com.apple.metadata:kMDItemWhereFroms`, `com.apple.metadata:kMDItemDownloadedDate`, `com.apple.metadata:kMDItemResumableCopy`, `com.apple.application-instance`, `com.apple.metadata:kMDLabel_…` | Personal or machine-local (where and when the sender downloaded it, what it opened last, the sender's Spotlight index). |
| `com.apple.finder.copy.…`, `com.apple.fileprovider.…`, `com.apple.diskimages.…`, `com.apple.appstore.…` | Tied to a particular copy, cloud provider, disk image or store receipt. |
| access control lists | Never read, never sent, never applied. |

**The privacy decision.** A transfer sends a file's *own* properties and never the *sender's history*. The Where-From address (a browsing history: every site the sender downloaded from, often with the page and
the account in the URL), the download date, the last-opened date and the sender's Spotlight labels say what the **sender** did, not what the file is, so they are left out on **both** sides: the sender never reads
them, a receiver never applies them. What stays is what the person made the file with or said about it: Finder tags and their colours, the Finder comment, the label and custom-icon flags in `FinderInfo`, the
resource fork, the text encoding, a code signature's attributes, and the screenshot marks (`kMDItemIsScreenCapture`, …), which describe the file. Any other attribute (including one of an app of the user's own,
`user.…`) is sent, because it is the user's data on that file; a person who does not want an attribute to travel removes it first. This list is a rule of the protocol, so the Windows app applies the same names.

Names are compared without regard to case. **Everything else is sent** — in particular `com.apple.metadata:_kMDItemUserTags` (Finder tags with their colour digits, as the raw bytes),
`com.apple.FinderInfo`, `com.apple.metadata:kMDItemFinderComment`, `com.apple.ResourceFork`, custom icons — and **the receiver applies only the names it accepts** (a valid name that is not denied);
an attribute the volume refuses is **skipped, never a failure**. The receiver sets attributes on the open file / folder (`fsetxattr`), never by path.
`com.apple.FinderInfo` is applied as sent: the system itself refuses any length but 32 bytes, and what its bits can do is only change how Finder draws the item (the alias, bundle, invisible,
label and custom-icon flags) — nothing opens, runs or is reached through them (an alias flag on a folder, or a custom-icon flag with no `Icon\r`, shows a plain item); a receiver MAY clear bits it does not
want but does not have to.

**The limits** (measured on real Mac data — a typical file has 0 to 6 attributes under 300 bytes in all; a tagged, commented file with FinderInfo is ~400 bytes; a custom folder icon is ~100 KiB to 1 MiB; a Photos
library item has a few; the biggest honest value seen was a 14 MiB resource fork — and they are the receiver's check **before it writes a byte**; breaking one closes the connection):

| Limit | Value | Why |
|---|---|---|
| attributes in `a` + `x` per entry | 64 (big ones: 16) | An honest entry has under a dozen. |
| an attribute's name | 1 … 127 UTF-8 bytes, no control character (NUL included) | The system's own limit on an attribute name is 127 bytes. |
| one small value | 2,048 bytes | Anything bigger is a big attribute. |
| small values per entry (names + values) | 16 KiB | Keeps one list entry under 22 KiB of JSON, so a part never needs more than one 64 KiB frame. |
| small values per transfer | 64 MiB | A million entries with 64 bytes each. |
| one big value | 64 MiB | Above the biggest honest value seen by four. |
| big values per entry / per transfer | 128 MiB / 1 GiB | A folder of apps each carrying an icon fits. |
| the Mac name `n` | at most 255 bytes | The system's own limit on a name. |

A list that breaks any cap above is refused whole.

### 12.6 The true name (`Icon\r`)

A custom folder icon is the file `Icon` followed by a carriage return (`Icon\r`). §9.10 refuses control characters in a path, and a Windows disk cannot hold one. So, **for a component that is
not the top-level one**, a sender puts the name in `p` with **each control character replaced by `_`** (`Icon_`) and sends the true name in `m.n`. A top-level name keeps §9.10's rule (the sender removes control
characters from it, NB4).

A **Mac receiver** writes `n` instead of `p`'s last component only when `n` with its control characters replaced by `_` **is exactly that component**, `n` is a valid name (1 … 255 bytes, no `/`, no NUL, not `.` / `..`) and §11 did not change or number the name (then `n` is ignored and the entry is written as §11 says). A **Windows receiver** writes `Icon_` and keeps `n` in the stream
(§12.9). A sender that gets `Icon_` back with `m.n` sends `p` = `Icon_` and `m.n` again. A substituted component that collides with a sibling is numbered (§11.7) and loses its `n`.

### 12.7 What a Mac receiver does, in this order

1. Every file and folder is created in the transfer's working folder with the system calls of §9.10 rule 5, owner read-write (files) / read-write-execute (folders) so it can be filled.
2. **Attributes** from `a` and the big ones from the stream are set on the open file or folder (the accepted names only). **The receiver's own quarantine mark is on every file and folder** (§10.5).
3. **Dates**: files at the moment they are finished, folders **at the end, in reverse list order** (so writing a child does not change its parent's date).
4. **Permission bits**: the sent bits, **never more than `rwx` for the owner and `r-x` for group and others** — never a setuid, setgid or sticky bit, never a group or other write bit. With none sent: files `0644`,
   folders `0755`. **A floor**: the owner always keeps read-write (files) / read-write-execute (folders), whatever was sent, so the working folder can be cleaned up and the person can edit what arrived;
   "read only" is what `locked` is for. No access control list is ever applied.
5. **The flags**: *hidden* with the other flags of the item at the end of its own work; **locked (`UF_IMMUTABLE`) is applied last**, after every top-level item has been landed (§10.2), children first, so the
   working folder can be removed and nothing is locked while it is still being written. **What ⌘Z does on the Mac**: a received item that holds a locked file cannot be moved to the Trash by the system
   (the item is locked); the undo reports it in its usual words ("could not be moved to the Trash") and leaves the item where it is. The person unlocks it in Get Info first. Nothing else about undo changes.
6. A link is made after the folders and files (§12.3).

### 12.8 What the Windows stand-in does (the e2e test of the rules)

There is no Windows machine in the e2e VM, so the Mac app, started in the e2e with `SE_SUPERDROP_RECEIVER_RULES=windows` (NB5), receives **by the rules of a Windows receiver** and sends **what a Windows app would
send back** (§12.9). It applies only what Windows could (dates, `locked` as read-only, `hidden`), writes files `0644` and folders `0755`, writes a link as a small file, writes `Icon_` for `Icon\r`, and
keeps everything else of the entry's Mac data — as a JSON document of §12.9's shape — in **one extended attribute named `app.superexplorer.superdrop.mac`**. On sending it reads that attribute back as the entry's Mac data and sends
nothing else Mac-only. This is how the tests prove the round trip Mac → Windows → Mac returns what left.

### 12.9 What Windows does

* Applies **dates, hidden, and read-only (↔ locked)**; every `0644`/`0755` bit and every Mac-only attribute is not applied.
* Keeps **what it did not apply** — the permission bits `o`, the attributes (`a` and the big ones), the link target `l` and the entry's true name `n` — in an NTFS alternate data stream named **`superdrop.mac`**
  on the entry, **only when there is something to keep** (a plain file gets no stream). The stream is the JSON object `{"v":1,"c","t","o","f","a":{name:base64},"l","n"}` in UTF-8 with the members that apply
  (`a` holds big values too, base64).
* A **link arrives as a small file** (0 bytes) with the stream carrying `l`. Nothing in the stream is **ever applied on Windows** (no link is made, no attribute set).
* When Windows **sends** an item that carries the stream it sends that Mac data back **as it came**: `m` from the stream (with the current dates and the read-only / hidden state of the file), `l` (as a link entry) and `n`
  (the stream's `n` as the entry's true name, with `p` carrying `Icon_`). A file with no stream is sent with its dates and flags only. **Windows sends no Mac data of its own** (no attributes, no mode), so a
  Windows PC never makes a Mac file more than the Mac sent it.
* A sender that does not know what the other side is **sends the Mac data**; a receiver that does not know `m` ignores it (§9.8).

### 12.10 Cost

The attributes and links of a typical tree cost one `lstat` and one `listxattr` per entry on the sender and a few `fsetxattr`s per file that has any on the receiver. NB4's test of 10,000 files of 2 KiB (20.5 MB)
took **1.18 s** before NB5b and **1.33 – 1.44 s** on a loaded Mac with it (every file now carries its two dates); the same bytes as one file took 0.04 – 0.08 s. A file with no Mac data costs no `m` member beyond the dates.

### 12.11 What a receiver MUST refuse, in one place

Before a byte is written (`error` `protocol`): an `m` that breaks §12.2; an attribute name or a limit that breaks §12.5; a big attribute on a folder or a link; a link that breaks §12.3 (form, top-level, unsafe,
collides, something written through it); a transfer whose Mac data adds up beyond §12.5; a Mac name `n` that is invalid. During the transfer: a stream whose size is not `s` + Σ `x` (the usual size check), a hash that
does not match (§10.2).

## 13. A broken connection continues where it stopped (resume)

*Added by NB6. Nothing in §1–§12 changes meaning; §9.3 rule 12 and §10.1 gain the words this section needs.*

A transfer that is accepted can lose its line: a cable, a Wi-Fi change, a sleeping lid, an app that is quit. Until NB6 that ended the transfer and removed what had arrived.
From here on **a line that breaks pauses the transfer**; the sender goes looking for the same computer and, when it is back, the conversation **continues**: files that were
checked are not sent again, the file that was in progress continues from the last piece the receiver had safely on disk, and **the person is not asked again**.

### 13.1 Who may continue (the one rule that matters)

1. **Only the same computer can continue.** A `resume` (§13.4) is accepted only on a **new TLS line whose peer ID — the one check of §8.3, nothing else — is the ID the transfer was agreed with**, for a
   transfer id the receiver still holds. Anything else is answered `error` `unknown` (§13.4) and **writes nothing**: no byte, no file, no change of the receiver's record, no new contact time.
2. A resume **never asks the person again**, **never changes the agreed list** (except through §13.6, which changes the *size* of a file the receiver agreed to hold, after the receiver's own checks) and
   **never writes past an agreed size or outside the transfer's working folder** (§10.1).
3. **The sender reconnects, the receiver waits.** The receiver never calls the sender.

### 13.2 Saying that this app can (the hello) and keeping the line honest (ping)

1. A computer that speaks this section adds **`"resume":1`** to its `hello` (§9.2). A reader that does not know it ignores it (§9.8). **Everything in this section is used only when both hellos carry it.** A
   computer that is talking to a peer without it behaves as in NB4: a broken line ends the transfer and removes what had arrived.
2. **`ping`** — `{"t":"ping"}`, no other member — is sent by each side **every 5 seconds** from its hello on, whatever else is on the line, and is otherwise ignored. A side that receives **nothing at all
   for 15 seconds** (no frame of any kind: a ping, a data frame, any message) treats the line as **dead**: it closes it and the transfer is paused (§13.3). This replaces the 60 second clock of §9.3 rule 12 for
   an accepted transfer between two computers that speak this section (a peer that is silent is a dead line, not a failed transfer). A side MAY also switch TCP keep-alive on; the 15 seconds is the rule. **Long local work does not silence the line**: a side that re-reads a big partial file to rebuild a SHA-256 (§13.5 rule 3, which can take longer than 15 seconds for tens of gigabytes) keeps sending its ping and does not count its own busy time as the other side's silence — otherwise the other side would cut the line each time and the transfer would never continue.

*(NB8, §15.5)* With more than one line a line that breaks does not pause the transfer while another line lives; a pause is the end of the **last** line.

### 13.3 What a pause is

A transfer is **paused** when it had been accepted (the receiver has sent `accept`) and the line ends in any way **other than** `saved`, `decline`, `cancel` or `error`: the peer closed it, the network failed,
the 15 seconds of §13.2 ran out, the app was quit. Nothing else is a pause: a wrong hash, a full disk or a bad message still end the transfer and remove what arrived (§10).

* **A line that breaks before the sender has the answer is a pause too.** After it has sent the `offer` and the list, a sender whose line ends while it waits for the answer cannot know whether `accept` was said and lost on the way, or the question is still unanswered, was declined or timed out.
  So it **writes the transfer down when it sends the offer** (as for any paused transfer, §13.6, marked "not yet seen accepted"), shows "Paused — waiting for NAME" and asks to resume like any other break (§13.4). The receiver answers by §13.4 rule 1, with
  nothing new: a transfer it **accepted** is held, so `have` (the sender then sends no offer and the person is asked nothing twice); a question that was never answered, was declined or ran out **died with its line** (§9.3 rule 9) and nothing is held, so `error unknown` — and the answer is the same
  `unknown` as for any transfer it does not hold, so it says nothing about which of the three happened. A sender whose resume of such a transfer is answered `unknown` ends it as it ends a question nobody answered: **"No answer"** (it cannot tell "declined" from "never asked"; if it did read `decline` it ends as "Declined" as before).
  Any other answer is §13.4's (`saved` → done, `later` → stays paused). The 120 seconds a question may wait (§9.3 rule 9) still apply to a line that stays up: a sender whose line is still open when they pass ends as "No answer". Sample: `samples/resume.json` → `break_before_the_answer_is_seen`.
* **The receiver keeps** the working folder (§10.1) and everything in it, and writes its **record** (§13.5). **It removes nothing that arrived.** It shows "Paused — waiting for NAME" (NAME is the sender's name from its hello) with the bar where it stood.
* **The sender keeps** the list and, for every file it has not finished, what it needs to read it again (§13.6), and shows "Paused — waiting for NAME" with the bar where the receiver said it stopped. It does not stay awake for a paused transfer.
* **Cancel works at any time**, paused or not, on either side. A side that cancels a paused transfer **forgets it and removes what it holds** at once; the other side learns it at the next contact
  (its `resume` is answered `error` `unknown`, and it says "NAME no longer has this transfer") or by §13.8. Cancelling is also the way to remove a transfer that cannot continue.
* **Quitting an app is a pause**, never a cancel: the app writes its state first, then quits. The next launch continues by itself (the sender looks for the receiver; the receiver waits and announces as usual).

### 13.4 The conversation of a resume

```
sender                                                     receiver
  hello (resume:1) ──────────────────────────────►
  ◄────────────────────────────────── hello (resume:1)
  resume {id}  ──────────────────────────────────►    the peer ID is checked against the transfer (§13.1)
  ◄─ have {id, next, at}   or   error unknown | later   or   saved {id}
  [change {id, files:[{i,s}]}  ──►   ◄── go {id, skip:[…]}]    only when a file changed (§13.6)
  for each file from `next`, in list order:   file {id, i, at?} , data , fileend    (as §9.3 rule 5)
  done ──►                                              ◄── saved
```

| Message | Members (besides `t`) | Meaning |
|---|---|---|
| `ping` | none | Keep-alive (§13.2). Ignored. |
| `resume` | `id` | Sender, the **first** message after the hello of a new line, **instead of `offer`**: "continue transfer `id`." Any other message first, or a `resume` after an `offer`, closes the connection. |
| `have` | `id`; `next` (the **list index** of the first file entry that is not yet whole and checked: every file entry before it is whole, checked and kept; `entries.length` when there is none); `at` (how many of file `next`'s **own bytes** are safe on disk, 0 when none or when `next` is `entries.length`) | The receiver's answer to `resume`: exactly what its record says (§13.5). |
| `change` | `id`; `files` (an array of `{"i":<list index>,"s":<the file's size now>}` — **only files whose size is now different from the list**, in list order, at most 2,000) | Sender, at most once, right after `have`: see §13.6. |
| `go` | `id`; `skip` (optional: an array of `{"i":<list index>,"reason":"space"\|"size","max":<bytes, with size only>}`; absent when none) | Receiver's answer to `change`: the files it will not take at their new size. The others go on. |
| `file` | `id`, `i`, **`at`** (optional, default 0: only for the first file after `have`: the offset the data frames of this file begin at) | As §9.3, with a start. |
| `error` codes | `unknown` — the receiver has no such transfer for this computer (it never had it, it was cancelled or removed, or the ID is another computer's); `later` — "I may hold it but cannot answer now": the sender keeps the transfer paused and tries again | The connection is closed after either. |

Rules:

1. A receiver that holds the transfer **and** whose peer ID is the agreed one answers `have`. A transfer that is **finished and saved** is answered `saved {id}` (with `names`, §11.8, if it had any): the sender is done. A receiver that
   knows the id but is **not the program that holds the working folder** (the Mac's login helper while the app owns it) answers `later`. In every other case: `unknown`. **Both `unknown` replies carry no detail** — whether
   the id exists for another computer is never revealed.
2. `have.next`, `have.at` and every `at` are checked by both sides. The sender refuses a `have` whose `next` is not 0 … `entries.length`, whose `next` is not a file entry (or `entries.length`), or whose `at` is more than that file's size: it
   closes the line and keeps the transfer paused (a receiver that says so is broken, not a reason to resend everything). The receiver refuses a `file` whose `i` is not the next file entry it expects (§9.3 rule 5, counting from `have.next`, skipping `go.skip`), whose `at` is not 0 or — for the first file only — exactly
   its `have.at`, or a data frame whose offset is not the bytes of that file so far (starting at `at`): `error` `protocol`, and the transfer is **paused**, not removed (the line was not trusted, the data is).
3. **The receiver continues the file at `have.at`** and discards, before it writes, every byte of that file past it (§13.5). A `file` with `at` 0 starts the file again from byte 0 (§13.6).
4. After a `resume`, `done` and `saved` are as in §9.3 rules 5–6: the receiver's count of finished files, **minus the files of `go.skip`**, and the total of the bytes it holds, must match the list as changed by §13.6; the final check is **one SHA-256 over the whole file** (and its Mac data, §12), as always.
5. The sender's progress after a `have` is: the sizes of the files before `next`, plus `at`. A bar **never goes back** over a pause.

### 13.5 What "safe on disk" means (the receiver's record)

1. The receiver writes every file's bytes to the working folder as they arrive. **Safe** means: written **and `fsync`ed** (the Mac uses `fsync(2)`; `F_FULLFSYNC` is not needed — a power cut may lose the last seconds, never what the record says).
   A finished file is `fsync`ed before it is called finished.
2. The receiver keeps a small **record** next to the working folder's contents, in two files so a long list is not rewritten: `list.json` (written once, when the transfer is accepted: the offer and the list parts exactly as they were
   received, the peer ID, the destination folder, the name rules that were applied) and `resume.json` (the dynamic part): `id`, `next`, `at`, `bytes` (the sum of the bytes finished and the safe `at`), `filesDone`, `skipped` (list indices), `sizes` (list index → the size a
   `change` set), `contact` (when the peer was last heard from, in seconds since 1970), `state`. **`resume.json` is replaced atomically** (written beside, then renamed over), **after** the partial file was `fsync`ed.
   It is written **at the latest every 5 seconds while data arrives and at least every 32 MiB**, when a file is finished (at most once per second, so 10,000 small files do not make 10,000 writes), and **always, exactly**, when the line ends. A damaged or missing `resume.json` or `list.json` means the transfer cannot be
   continued (the working folder is removed at the next sweep; the sender's `resume` is answered `unknown`).
3. On `resume` the receiver reports exactly what the record says. **A crash may leave more bytes in the partial file than the record says; the receiver truncates the file to `at` before it writes.** It **rebuilds the SHA-256 of the part it keeps by reading those
   bytes back** (a hash's state cannot be saved) before it answers `have`; the sender, when told `at`, does the same with its own file before it sends the next byte.
4. **A working folder that belongs to a paused transfer survives launches** until the transfer is finished, cancelled, removed, or its time (§13.8) is over; the Mac's staging ledger (F1) keeps such a folder and sweeps everything else as before.
   A working folder with no valid `resume.json`, or older than **30 days since the last contact**, is removed at launch.

### 13.6 A file that changed while the line was down

1. Before it sends a file, after a resume, the sender looks at the file again. A file that is **not yet finished** (index ≥ `have.next`) counts as **changed** when its size, its modification date (to the nanosecond the system gives) or its file identity (the volume and the file's number) is
   not what they were when the list was made. **A changed file is sent again from byte 0** (its `file` has no `at`; the receiver removes what it holds of it). Every other file keeps its offset; files before `have.next` are never touched.
2. A changed file whose **size** is different is announced in one `change` message before any `file`: `files` lists `{i, s}` with the new size (the sender sends no `change` when no size differs). The receiver checks each one **as it checks an offer**:
   its volume's file-size limit (§10.3: `size`, with `max`) and, for the growth of all of them together, the free space plus the 64 MiB reserve (`space`). A file that fails is listed in `go.skip` with the reason. **A skipped file is not sent and is not written; the rest of the transfer continues**; the receiver
   leaves it out of its counts, the sender says "NAME can’t store files over 4 GB" / "not enough space on NAME" with that file's name in the transfer's note (the words of §9.4).
3. The list's other members (the `m` of §12 included) are not changed by a resume: a file whose Mac data (its attributes' sizes) differs from the list cannot continue; the sender cancels that transfer with `cancel` `disk`.
4. A file that is **gone** or cannot be read ends the transfer as in §9.3 (`cancel` `disk`); the receiver removes what arrived.

### 13.7 Finding each other again

The sender asks the discovery of §1 for the **ID** (never the address): the peer's new announcement is its new address. It tries to connect, with these rules:

1. **When:** at once when the peer **reappears on the map**, when the **network changes** (interfaces or addresses), when the computer **wakes**, and otherwise **after 5, 10, 20, 40, then every 60 seconds** since the line broke. A transfer is **never retried more often than once
   every 5 seconds**, the triggers included. A connection that is being made is not interrupted by a trigger.
2. **Only the ID counts.** A new address that announces another ID is not the peer. A TLS handshake that shows another ID ends that attempt (§8.3), not the transfer.
3. **What the receiver does meanwhile: nothing.** It announces as always and answers a `resume` when it comes (§13.4). Several new lines for one transfer: the newest valid `resume` wins and the receiver closes the older line (which it may still believe in).

### 13.8 The 24 hours

1. Each side counts the time since it **last heard from the other** (any frame of a line, a good `have`, a `saved`; an `error` `later` does **not** count). **After 24 hours with no contact** a paused transfer **stops waiting**: both sides say **"No contact with NAME for 24 hours"** and offer
   **Try again** (wait another 24 hours; the sender looks again at once) and **Remove** (the receiver deletes what it holds of the transfer and its record; the sender forgets it).
2. The two sides do not agree on the time: one side may be asked first. A `resume` that arrives after one side removed gets `unknown` (§13.4).
3. The limit may be set shorter only in a test.
4. **A computer that was quit or off during the pause counts that time too** (the time is wall-clock, seconds since 1970).

### 13.9 What a person sees

A paused transfer is a row, not a failure: **"Paused — waiting for NAME"** (the receiver's row: the sender's name), the bar where it stopped, **Cancel**; on the map the same words under the computer. After 24 hours: **"No contact with NAME for 24 hours"** with **Try again** and **Remove**.
A paused transfer does not make the Mac stay awake. When it continues, the row goes back to its progress line **without a new question card and without a click**.

### 13.10 Samples both apps run

* `samples/frames.json` — the new messages (`ping`, `resume`, `have`, `change`, `go`, `file` with `at`, the two new `error` codes, the hello with `resume`) and the bad ones (a `have` with a negative `at`, a `file` with a bad `at`, a `change` entry with no size…).
* `samples/resume.json` — the rules as tables: **who may resume** (§13.4 rule 1: transfer known or not, same ID or not, finished or not, which app holds it → the reply), **the changed-file rule** (§13.6: what the list said, what the file is now, whether it is the file in progress → continue at `at` / start again / start again with a new size),
  **a break before the answer is seen** (§13.3: what the receiver replies and what the sender ends as), **the sender's progress after a `have`**, and **when no contact has lasted too long** (§13.8).

---

## 14. Trusting a computer, blocking one, and not being flooded (NB7)

*Added by NB7. Nothing in §1–§13 changes meaning; §8.2's last sentence, §9.5 and §9.7 gain the words this section needs.*

§8.3 proves **which key** is on the other end of a line. It cannot say **whose** key that is: a name in a hello is a claim, and a computer on the same network
can call itself "OFFICE-PC". This section lets two people **check with their own eyes** that the two computers they are looking at are the two computers
they mean, and then remember it. It adds **a check to the person's judgement, never a replacement for §8.3**: the line, the ID and every rule of §9–§13
stay as they are, and **a trusted computer is still asked about every file** (§9.5: there is no automatic accept in this version; `autoAccept` stays reserved, §9.7).

### 14.1 What the person sees (the words an app must be able to say)

| Where | What |
|---|---|
| The receiver's question (card, popover, notification) from a computer that is **not** trusted | "Code 482 913 — check that OFFICE-PC shows the same", a **They match** and a **They don't match** button next to Accept / Decline, and **Block** |
| The sender's status line | "Ask them to check code 482 913" and its own **They match** / **They don't match** |
| A person who chose "Trust…" on a node (no file) | the other side gets a card "ANNA-MBP wants to trust this Mac — code 482 913" with **They match** and **Not now** (and **Block**) |
| A computer both sides pressed "They match" for | a green check (`checkmark.seal.fill`, the system's green) on its node, on its cards and in the lists, until the person says **Stop Trusting** |
| Pressed "They don't match" on either side | "The codes don't match. Someone may be between you and OFFICE-PC. Nothing was trusted." |
| A computer that is **not** a trusted one but has a trusted one's name (§14.9) | "Not the OFFICE-PC you trust" — on its node, its question card and its notification, and **no check** |
| A stranger that asked too often (§14.8) | on its own screen: "OFFICE-PC isn't taking more questions from you right now. Try again in 9 minutes." |

Accepting or declining files **never depends on** trust and never decides it. A code is shown only to a computer that may ask (§14.7): a blocked or limited computer is never shown one.

### 14.2 Saying that this app can (the hello)

A computer that speaks this section adds **`"pair":1`** to its `hello` (§9.2). Everything in §14.3–§14.6 is used only when **both** hellos carry it; a computer talking to a peer without
it asks no code, shows no code and stores nothing. A reader that does not know the member ignores it (§9.8).

### 14.3 The code: a commitment first, then both nonces

The pairing runs **on the already authenticated line** (§8), at the same time as the offer. The two sides have fixed roles for the line: the **initiator** is the side that opened the TLS connection
(the sender, or the side that chose "Trust…"), the **responder** is the side that accepted it. `ID_I` and `ID_R` are the **20 raw bytes** of §3 (not their text), initiator first. A **nonce** is **32
random bytes** drawn fresh for every attempt; a nonce is written in a message as **64 lower-case hexadecimal digits**.

```
initiator                                         responder
   │  pair      {commit = SHA-256("superdrop-pair-commit-v1" ‖ ID_I ‖ ID_R ‖ nonce_I)}  │
   │ ─────────────────────────────────────────────────────────────────────────────────► │
   │  pairnonce {n = nonce_R}                                                            │
   │ ◄───────────────────────────────────────────────────────────────────────────────── │
   │  pairopen  {n = nonce_I}      (both now compute and show the code)                  │
   │ ─────────────────────────────────────────────────────────────────────────────────► │
```

The text `"superdrop-pair-commit-v1"` and `"superdrop-pair-v1"` are the ASCII bytes with no terminator. The **commitment is sent before the other nonce is known**: the initiator can no longer
choose its nonce to steer the six digits, and the responder's nonce is sent before the initiator's is opened, so neither side can pick a code. The responder, on `pairopen`, recomputes the
commitment from the opened nonce; **if it differs the pairing fails and the line is closed** (§14.6).

The six digits are

```
digest = SHA-256("superdrop-pair-v1" ‖ ID_I ‖ ID_R ‖ nonce_I ‖ nonce_R)
code   = (the first four bytes of digest, as one big-endian unsigned 32-bit number) mod 1 000 000
```

shown as six digits **zero-padded** with one **space** between the groups of three: `482 913`, `000 005`, `100 002`. (An app may show a thin space or a larger gap; the characters it makes the person
read are these six digits.) Because the **IDs are inside** the hash, a person in the middle who terminates the line to each computer with its own keys makes the two sides compute **different**
codes (their IDs are different) and the people see it.
One guess in a million is the most an attacker who cannot choose the code gets per attempt, which is why §14.8 limits attempts.

### 14.4 Who starts

| Situation | What happens |
|---|---|
| A sender connects to a receiver it does **not** trust | the sender is the initiator and starts the pairing right after the offer (`pair`, §14.3) |
| The sender **already trusts** the receiver, the receiver does not trust the sender | the receiver says **`pairwant`** (`{"t":"pairwant"}`, no other member) right after its hello; the sender then starts the pairing and, because it trusts the receiver already, **confirms the code on its own** (it sends `pairmatch` `true` as soon as the code is known). Only the receiver's person has to press |
| The receiver already trusts the sender | the receiver confirms by itself the same way; only the sender's person presses |
| Both already trust each other | no pairing: nothing is shown (a trusted computer's question carries the check, §14.1) |
| "Trust…" with no file | the person's computer opens a line, sends its hello and **`pair` with `"alone":true`** (no offer follows; the line exists for the pairing only). The responder shows its request card (§14.1) |

The responder **does not answer a `pair` before it has decided to let the computer ask at all** (§14.7): a `pair` that arrives with the offer, before the verdict, is held until the verdict. A
`pair` for a computer that was refused is never answered. Both a `pair` and a `pairwant` on a line whose hello did not say `pair:1` end the line with `error protocol`. A **resumed** transfer (§13)
does not pair (its two sides were agreed already).

### 14.5 Both people press; the line carries it

When a person presses on a side, that side sends **`pairmatch`** `{"t":"pairmatch","ok":true}` (**They match**) or `{"t":"pairmatch","ok":false}` (**They don't match**) — the member `ok` is a JSON
**boolean** (a number or a string is a bad message). A side marks the other computer trusted **only when it has pressed yes itself AND a `pairmatch` with `ok: true` has arrived from the other side**;
whichever comes first waits for the other. A `pairmatch` with `ok: false`, from either side, ends the pairing with **nothing stored** on either computer and the "codes don't match" message on both.
A side answers once: a second `pairmatch` from the other side, or a press after the answer, changes nothing (a second `pairmatch` from the other side is a repeat: the pairing fails). A
`pairmatch` before the code is known is a violation, too.

**Trusted is stored on each side on its own**, from its own two facts. If A has trusted B but B has since removed A, A's next send gives B a fresh code; A's side confirms by itself (§14.4), so B's one press is
enough to be trusted by B. Trust is **local**: nothing on the wire says "I trust you" after the pairing is over.

### 14.6 When a pairing ends, and with what

The messages of §14.3 are only valid in this order: `pair` (responder, once) → `pairnonce` (initiator, once) → `pairopen` (responder, once) → `pairmatch` from each side (once). **Anything else is a violation**:
a message out of turn or from the wrong side, a repeat (a replayed nonce included), a nonce or commitment that is not exactly 64 lower-case hex digits, a `pairopen` that does not open the commitment, a
`pairmatch` whose `ok` is not a boolean. A violation ends the pairing **and closes the line** with `error` `protocol` (§9.3 rule 4); **nothing is stored and no code stays on screen**.

A pairing that has no result **two minutes after its first message** ends with nothing stored ("Trusting OFFICE-PC timed out. Nothing was trusted."). The line closing for any reason before a result
ends it, too, with nothing stored. A pairing may **outlive the file transfer** it started with (it is the person's comparison, not the transfer's): the line stays open until the pairing is over
or the two minutes are up, then it is closed by the side that sent or read last (§9.3 rule 13). A question that **nobody answered** is the exception: the receiver closes the line as §9.3 rule 9 says (the sender reads that as "No answer"), and a pairing on it ends with it. A person can end it at once with **Not now** or **Block**; the transfer is untouched by that.

### 14.7 Blocked computers

A person can **Block** a computer from its node menu, from a stranger's question card or pairing card, and **Unblock** it in Settings. The block is by **ID** (§3), never by name.
A computer that is blocked is refused **at the earliest point**, before any card, notification, badge, sound or code exists on the person's screen:

* on a **question**: the offer is answered `decline` with reason **`busy`** and the line is closed, as for a computer that asked twice (§9.3 rule 8). `blocked` is **not** a reason on the wire. A block must not tell the
  blocked computer that it was blocked: it only learns what it learns from a busy one ("OFFICE-PC is busy"), which keeps the person from being asked "why?" again and again and keeps an attacker from knowing the block worked.
  The refusal does **not** carry `wait` (a busy computer does not say when it is free; a limited one does, §14.8).
* on a **pairing with no file** (`pair` with `alone`): `error` with code `busy` and the line is closed.
* the computer may still **appear on the map**, drawn as blocked.

A computer is on **at most one** of the two lists (trusted, blocked). Blocking a trusted computer removes the trust; trusting a blocked one is only possible after unblocking it. A reader of a stored list that has
one ID on both treats it as **blocked** (the safer reading).

### 14.8 Strangers are limited, trusted computers are not

A computer that is **neither trusted nor blocked** (a stranger) may ask at most

* **3 questions per computer**, and
* **12 questions in all strangers together,**

in any **600 seconds** (a sliding window, counted from the time each one asked). **A pairing with no file counts as a question.** **A refused one is not counted** (a flood does not push
the window forward). The 4th question of one stranger, or the 13th stranger-question, is refused on arrival **at once** (no card, no notification, no badge, no sound, no code): `decline` with reason `busy`
**and `wait`**, the whole number of seconds until the oldest counted question leaves the window (at least 1, at most 86 400), then the line is closed. A sender that reads `busy` with `wait` says
"OFFICE-PC isn't taking more questions from you right now. Try again in 9 minutes." (minutes rounded up); a `wait` that is not an integer in `1…86400` is ignored. **A trusted computer is never limited.** The limit belongs
to the app that is **taking** the question; the numbers are `3`, `12` and `600` and are not configurable in this version.

### 14.9 The same name, another computer (the lookalike warning)

A name is cheap: the person who trusted "OFFICE-PC" must not be fooled by another computer that calls itself the same. **A computer that is not trusted, whose cleaned name (§11.1, `SuperDropName.clean`) has the
same collision key (§11.5: NFC, full case folding, NFD — the key that decides that two names are one on a receiving disk) as the name a trusted computer was stored under, is a lookalike.** Its node, its
question card and its notification say "Not the OFFICE-PC you trust" and **it gets no check**. It can still be trusted by its own pairing (it is then a second trusted computer with a name that looks the same;
the person has been told), and blocked.

A **trusted** computer that renames itself **keeps its check** (the ID counts, not the name) and is shown with its new name; the stored name is updated the next time it is seen **over an authenticated line** (the TLS-proved ID of a question or a pairing; the name in the announcement on the network is anybody's word and never changes a stored entry). The key and the stored name are
**never used to decide anything but the warning**.

### 14.10 What is kept

On each computer, **per trusted computer and per blocked computer**: its full ID (§3 text), the name it had when it was last seen (cleaned, for the lists and §14.9) and the date (seconds since 1970) it was added.
Nothing else is kept: no nonce, no code, and **no key beyond the ID except the one §14.12 describes** (a trusted computer's public key, only if it hashes to the ID; never for a blocked one). The two lists are one file the app writes; the login helper (NB3b) **only reads** it and applies the same blocked refusals and stranger limits, and shows
the check on a trusted sender's question. A name is stored cleaned (§5) and at most 80 characters; each list holds at most 2,000 computers.

**A damaged file fails safe and never silently.** What cannot be read is not guessed: a file that is not the two lists, or an entry that is not a computer, trusts nobody (a lost block is a computer that may ask again — a
stranger, with the limits of §14.8). The file is never thrown away unseen: the first time the app writes over a damaged file it keeps the damaged bytes as `superdrop-trust.damaged.json` beside it (once; the first
evidence stays), and while the file reads as damaged the app says so in Settings ▸ Super Drop ("a computer you blocked may be able to ask again"). The login helper never writes, so it never changes or copies the file.
A missing file is simply two empty lists and says nothing.

### 14.11 What a Windows app must do

Add `"pair":1` to its hello only when it implements §14.3–§14.6 completely; check `pairmatch` as §14.5; answer a blocked or limited computer as §14.7 and §14.8; compute the lookalike with §11.5's own folding. The proof is
`samples/pairing.json` (generated by `samples/make_pairing.py`, an implementation that shares no code with the Mac app): the commitment, the digest and the displayed code for each vector; which openings
open a commitment; which pairing messages are valid; which name pairs collide.

* `codes[]` — `initiatorID` / `responderID` (text and hex), `nonceInitiator`, `nonceResponder`, `commitment` (hex), `digest` (hex), `code` (the number) and `display` (`"482 913"`).
* `openings[]` — a commitment and a nonce: `opens` says whether the nonce opens it.
* `messages[]` — the JSON of `pair`, `pairnonce`, `pairopen`, `pairmatch`, `pairwant` and `decline` with `wait`, and whether a reader must take (`valid`) or refuse it.
* `names[]` — two names, their collision keys, and whether they are `same` (the lookalike rule).

### 14.12 The key of a trusted computer (NB16)

A trusted entry may also hold **the computer's public key** (65 bytes, X9.63 `04 ‖ X ‖ Y`, written as lower-case hex in `key`). It is what a sealed, passed-on question is addressed to (§23.4), and nothing else uses it.

* **Stored only if it hashes to the entry's ID** (§3). A key that does not hash to the ID is dropped when it is read and refused when it is offered; the entry is then as it was before NB16.
* **Where it comes from: only from a line that proved it.** The TLS handshake (§8) proves the other computer owns the key its certificate shows, and `SuperDropPeerCheck` turns that key into the ID. When a person trusts a computer (§14.5) the key of that line is stored with the entry; a key is also added to an **already trusted** ID by any later authenticated line from that ID (a question, a pairing, a typed connection, an opened passed-on message of §23). A hello, an announcement or a Bluetooth token proves nothing and never stores a key.
* **It goes with the entry.** Stop Trusting removes it with the entry. **Block removes it too**: the trusted entry goes and the blocked entry holds no key (a block is stronger than trust; nothing is ever sealed to a blocked computer, and Unblock leaves the computer a stranger again with no trust and no key; trusting it again stores the key of the line that makes the trust). A computer with no stored key (trusted before NB16 and not seen on a line since) is drawn as before but **cannot be asked through other computers**: the person reads "“NAME” can’t be reached right now." (§23.9).

## 15. The fastest road, and more than one line (NB8)

*Added by NB8. Nothing in §1–§14 changes meaning; §9.2, §9.3 and §13 gain the words this section needs. Everything here is used only when both hellos carry `lines` (§15.2); against a computer without it the transfer is NB6 as before: one line.*

### 15.1 Roads: which way to a computer is the best, and what the person is told

A **road** is one network interface a computer was found on. Its **kind** is the system's own word for the interface, never a guess from an address:

| Kind | The system says | The person reads |
|---|---|---|
| `cable` | wired Ethernet (also a USB or Thunderbolt Ethernet adapter: the system calls them all wired Ethernet) | **Cable** (SF Symbol `cable.connector`) |
| `wifi` | Wi-Fi | **Wi-Fi** (`wifi`) |
| `other` | anything else (loopback, a bridge such as Thunderbolt Bridge, a VPN, cellular) | nothing |

1. **The order is cable, Wi-Fi, other.** The sender tries the roads in that order and prefers the first that works. A kind that is not wired Ethernet or Wi-Fi is used when it is all there is and is **never named**: the map says nothing rather than something wrong. (Decision for Thunderbolt Bridge: the system types a bridge as `other`, so it is not told; it could not be measured on the machine of NB8, which has Wi-Fi only — a hand check. A Windows app maps wired Ethernet to `cable`, Wi-Fi to `wifi` and the rest to `other`.)
2. **What the map shows for a computer** is the best kind among the roads it was seen on: with Cable and Wi-Fi both up the map says **Cable**; with Wi-Fi alone **Wi-Fi**; with nothing that can be told, nothing. It is a word beside the computer's name in plain system text (a Mac: "Mac · IASV…OCI3 · Cable"), with the symbol, and the same text is what a screen reader says. It is a **display of the connection, not a proof** (a hello is not an identity, §6): the line is checked by §8.3 as always.
3. **The row that shows a transfer names the road its lines run on**: "12 MB/s over Cable". With lines on several roads it names the best one. When the road is not known the speed stands alone.
4. **Trying the roads.** A sender that has a road for a computer connects over each interface it was seen on, holding the connection to that interface (`requiredInterface`), cable first. The first line that completes its hello is the transfer's line; a road that has not connected within **2 seconds** is dropped without a word and never makes the transfer fail. A road that appears later (a cable plugged in) is tried the same way (§15.3).

### 15.2 Saying that this app takes more lines (the hello) and the token

1. A computer that takes more than one line for one transfer adds **`"lines":N`** (2…4: how many it takes at once) to its `hello`. A reader that does not know it ignores it (§9.8); a missing member, `1`, or anything that is not a whole number from 1 to 4 means **one line**. The number of lines a transfer may use is the smaller of the two hellos' numbers, and the **hard cap is 4**.
2. Extra lines need the resume machinery (§13): `lines` is read only from a hello that also carries `resume:1`.
3. **The line token.** The receiver, when both hellos carry `lines` greater than 1, adds **`"tok"`** — 32 random lower-case hex digits, new for every transfer — to its `accept` (and to its `go`, §13.4, for a continued transfer). The token travels inside the TLS line and is known to the two computers only. It is **not** a secret from the person and is never shown or logged.

### 15.3 An extra line: `join`

1. The sender opens a new TLS line (the same §8.3 check, the same hello, with `lines`), and, **instead of an `offer` or a `resume`, its first message after the hello is `join`**: `{"t":"join","id":"<transfer id>","tok":"<token>"}`. `tok` is 32 lower-case hex digits; anything else is a malformed message (§9.8).
2. The receiver accepts a `join` **only** when all of these are true: the line's peer ID is the ID the transfer was agreed with; `id` is a transfer this receiver is receiving now (accepted, not finished, not paused); `tok` is the token it handed out for it (compared over its whole length in constant time, never stopping at the first difference); fewer than 4 lines (the first included) are in use. It then answers **`joined`** — `{"t":"joined","id":"<transfer id>"}` — and the line belongs to the transfer.
3. **Everything else gets the one answer an unknown transfer gets** (`error` `unknown`, §13.4) and the line is closed. Nothing is written, no record changes, no contact time moves. A wrong token, a wrong computer, a fifth line, a finished or paused transfer and a transfer that never existed cannot be told apart from outside.
4. **A join is not a question and not a transfer.** It is never shown to the person, never counted by the limits of §14.8 (they count transfers, never lines), and the trust, pairing and block rules of §14 are applied once, to the transfer, on its first line. A blocked or limited computer cannot join because it cannot have an accepted transfer.
5. The extra line keeps its own ping and its 15 seconds of silence (§13.2). Frames of every kind of §9.1 travel on every line; there is no line that is "only for" something. **Data for any file may arrive on any line** (§15.5).

### 15.4 How many lines: decided by measuring

The number of lines is not a setting and not a guess about the network. The sender begins with **one line** and uses these numbers (the Mac app's, the contract is the rule and not the clock):

1. **Add a line** when all of these hold: at least 0.5 s have passed since the transfer began; there are **files nobody has begun** (more lines would have something to carry); the bytes still to send would take at least **1 s** at the speed just measured; fewer than the cap are in use.
2. **Keep it or take it away.** One second after a line was added, compare the speed of all lines with the speed just before it. **At least 10 % faster: keep it** (and try the next, under the same conditions). **Otherwise take that line away** (it finishes what it carries; nothing is lost, §15.5) and **add no line again** for the rest of the transfer, unless the road changes (§15.6).
3. **Never more than 4 lines**, never more than the receiver said, never a line for a transfer with one file left to begin.
4. **A big file is not split into ranges.** A line carries whole files from a shared list. Measured on loopback (Mac, TLS 1.3, debug build): one line carries 1 GiB at about 690–790 MB/s, which is above gigabit (118 MB/s) and wireless; with one big file the extra lines had nothing to carry and the rule opened none. What gains from a second line is a **tree of many files**: the receiver writes and hashes each file on its own, so two lines let two writers run (10,000 files of 100 KiB took 2.29× the time of a 1 GiB file before NB8 with one line and one write per frame; with batched writes and the one extra line the rule opens it takes about 1.2×). A link faster than one TLS stream (10 GbE) may gain from ranges of one file on several lines; that is not built and is a later story if measured.

### 15.5 Lines come and go: the work list

1. **The work list.** The sender keeps the files of the agreed list, in list order, that no line has begun. A line that has nothing to send takes the next file from the list **whole** (`file`, data frames, `fileend`, as §9.3 rule on files), so **every file goes out exactly once** and a folder is always created before what it holds (the receiver writes a file's folders itself, §10.1).
2. **A file may arrive on any line, in any order.** The receiver keeps one record of the transfer (§13.5) whatever the number of lines: the file it has fully checked, the file it has open on each line. Frames of one file never arrive on two lines at once.
3. **A line that ends** (a road goes away, a cable is pulled, a line is taken away by §15.4, a line cut) — **while another line is alive** — does not pause the transfer. The file that line was sending goes back to the work list **and starts again from its beginning** on another line; the receiver discards what that line had written of it. Nothing is asked again, the row never says "Paused".
4. **A file given again that the receiver already has whole** (a lost line may have lost only the news that it was finished) is **ignored**: its data on the new line is read and dropped, and the file is not written twice.
5. **With no line left**, the transfer is **paused** as §13.3 says, and continues as §13.4 with however many lines come back. The record's `next` is the lowest file that is not whole and checked.
6. **Cancel on any line ends the transfer on every line** (§9.3 rule on cancel); `done` is sent once, on one line, when the work list is empty and every line has finished what it carries; `saved` ends the transfer on every line.
7. **Progress** is the sum of all lines. The speed is the sum.

### 15.6 A better road appears (a cable is plugged in)

1. When a better road (§15.1 rule 1) to the computer appears while the transfer runs — a browse result with a new interface, or the system's path monitor — the sender opens **one line on it** (§15.3) at once, without waiting for §15.4, and measures as there. The row does not say "Paused", nothing is asked again, nothing is sent twice.
2. When a road **disappears** while a line on another road is alive, the lines on the gone road are closed at once and their files go back to the list (§15.5 rule 3), so the transfer is not slowed by waiting 15 seconds for a silence. With no other line it is §13's pause.
3. The line count rule starts measuring again after a change of road: a number that was right for the old road says nothing about the new one.

### 15.7 Many small files (the cost of one file)

Speed for many small files is the cost of **one file**, so a sender and a receiver SHOULD keep it small, and MUST NOT change any rule of §9 or §13 to do so:

1. The sender SHOULD read ahead (a bounded amount: 4 MiB per line) and send a small file's `file`, its data and its `fileend` **in one write**, with several small files in one write (about 512 KiB or 64 files); the frames are the same bytes as if sent one by one (§9.1).
2. The receiver SHOULD NOT write its record (§13.5) after every small file: the rule there ("at least every 5 seconds, every 32 MiB, on each finished file at most once a second") already allows this, and the e2e and benchmark runs depend on it.
3. **The budget** (loopback, this Mac, `make superdrop-bench`): 10,000 files of 100 KiB take at most **1.5×** the time of one file of the same size (1 GiB); the first case and 10,000 files of 2 KiB are no slower than before NB8 (the Mac's gate: 1 GiB at most 1.9 s, 2 KiB at most 1.7 s, set from the same Mac's numbers before NB8: 1.5 s and 1.4 s). A release that misses a budget is not released.

### 15.8 What a Windows app must do

Say `lines:N` only when it implements §15.3 and §15.5 completely. Map the system's wired Ethernet to `cable`, Wi-Fi to `wifi`, everything else to `other` and show the words of §15.1. Answer every `join` it cannot match as an unknown transfer (§15.3 rule 3). The proof is `samples/frames.json` (the hello with `lines`, `accept` and `go` with `tok`, `join`, `joined` and the malformed ones) and `samples/roads.json` (kinds and what the map shows).

## 16. Who can see this computer, on which network, and where files go (NB9)

### 16.1 The three choices

A person chooses one of three for **each network** the computer is on:

| Choice | The map says (own node) | What is announced | Who may ask |
|---|---|---|---|
| **Everyone here** | "Visible to everyone" | The hello of §2 as before | Everybody (§14's limits for strangers) |
| **Only computers I trust** | "Only computers you trust" | The hello **without `n`**, with `vis=trusted` (§16.2) | Only computers the person trusts (§14) |
| **Nobody** | "Hidden" | **Nothing at all**: no record, no listener name | Nobody (§16.4) |

A change takes effect **within a second**: the app announces the new record (or withdraws the old one) at once. Sending from this computer works in every mode; transfers already running go on.
A computer **always browses**, in every mode, so the person can still send.

### 16.2 The hello of "Only computers I trust"

The record is §2's with **no `n` key** and the key `vis=trusted`, in the order `v`, `id`, `os`, `md`, `vis`. A reader that knows nothing of `vis` shows the fallback name `Computer <short ID>` (§2.3) - it is a valid hello. The key is read **only** when its value is exactly `trusted` (ASCII, case-insensitive); everything else is the ordinary record (so a later version's other word shows the computer as an ordinary one, with the fallback name).
"Nobody" has no record: the computer is not on the map of any other computer and no listener is announced. The ID is the same in every mode (§3).
**No `c` either (NB10, §17.6):** a computer that shows itself only to trusted computers does not send the colour it chose, and a reader ignores a `c` it finds next to `vis=trusted` (the picture then takes the colour of the ID). The pattern is the ID's in every case.

### 16.3 What a reader draws

For a hello **with** `vis=trusted`: if the reader's person **trusts that ID** (§14) the computer is drawn **under the name the reader stored when it was trusted** (the hello has none) with the check of §14; **otherwise it is not drawn at all** - not as "Computer 7K3QM2XA", not in a list. A blocked ID is not trusted. A hello without it is drawn exactly as before. The ID is what counts: a computer with a trusted computer's *name* and another ID is a stranger.
The reader never shows that a computer exists that it does not draw.

### 16.4 Who may ask

When the mode is **Only computers I trust** a question (§9.3 `offer`), a pairing request (§14.5) or a resumption (§13.4) from an ID that is **not trusted** is refused, and when it is **Nobody** every new one is refused, **with the same wire answer as §14.8's limit** ("ask again later", `wait` = the limit's window). Nothing is shown to the person (no card, no notification, no badge), nothing is counted against the §14.8 limit, and nobody learns the mode from the answer. A blocked computer is refused in "Everyone here" as §14.7 says.
**A pairing the person starts themselves** (§14.4) is not an incoming request: it works in every mode (the other computer, if it hides, will refuse it with the same answer, and the person is told it is not available now).
A transfer that was already **accepted** keeps going when the mode changes. A **paused** transfer (§13) whose other computer is no longer let in by the mode is **not resumed** (the receiver answers `later`, §13.4) until the mode lets it in again, and its row says "Waiting - this Mac is hidden" instead of "Paused - waiting for NAME".

### 16.5 Networks

The computer keeps a short list of the networks it has been on (at most **32**, the one used longest ago goes first when it is full), each with the choice the person made there. A **fingerprint** tells them apart:

Each **network service** the computer is on (a Wi-Fi connection, a cable, an adapter) is one *link*. A link is exactly one of: **told** (it has a fingerprint), **pending** (not told *yet*), or **unknown** (it cannot be told).

1. **With a router.** The fingerprint is the first 16 bytes of SHA-256 over the text `sd-net-1|<router hardware address>|<router IPv4 address>`, as 32 lower-case hex digits. The hardware address is six pairs of lower-case hex digits separated by `:` (one-digit parts padded with `0`); the address is dotted decimal. It is made from what the system itself knows about the router; it needs **no permission** (never Location), nothing is sent to anyone, and it is never shown, logged or put in any record. The same router over Wi-Fi and over a cable is the same network. The router's address alone is never used (`192.168.1.1` is every home).
2. **Pending.** A router with a valid address whose **hardware address is not resolved yet** (right after waking up, right after a lease was renewed) is *pending*: for the time being the computer **announces nothing, asks nothing, and does not count it as a change of network**; it looks again every 2 seconds. A link that is still pending after **30 seconds** is *unknown*. A wake-up or a lease on the same network therefore never asks the question again and never shows a new network.
3. **A cable with no router.** A **wired** link (a built-in port, a USB or Thunderbolt adapter, the Thunderbolt Bridge: the system's hardware type "Ethernet", never Wi-Fi) that has **no router** and only valid IPv4 addresses is one single, stable network: the fingerprint is the same text hashed as `sd-net-1|link|wired|selfassigned` when every address is self-assigned (`169.254.0.0/16`, what two Macs on a cable give each other), `sd-net-1|link|wired|local` otherwise. A new number at the next plug-in, another adapter or another port is still *the cable*, so the person is asked once. **Deliberate trade-off:** a cable into a switch of strangers with no DHCP inherits the answer given for "a cable with no router".
4. **Unknown.** A **Wi-Fi** link with no router (its DHCP never answered, a captive hotspot), a link with an address that is no address or no address at all, and a router with an address that is not an address are *unknown*: they count **every time as a new network**, the answer is kept only until the networks change (never written down), and **the router's address or an unusable hardware address (all zeros, all ones, not six pairs) never makes a fingerprint**. VPNs, tunnels and the virtual bridges of virtual machines are not links.
5. **Several networks at once** (Wi-Fi and a cable). Every link is looked at **on its own** against the list, and **the most restrictive mode wins** (Nobody before Only computers I trust before Everyone here); the person is asked while **any** link is unanswered, and the answer is given to **all** the links the computer is on (it would change nothing on screen otherwise). A computer with **no network at all** announces nothing and asks nothing. A pending link counts as Nobody (and asks nothing) until it is told or 30 seconds are over.

A network that is **not in the list is new**. On a new network the computer starts as **Nobody** and the person is asked once ("New network. Who can see this computer here?" with the three choices); the answer is remembered for that network. When the computer moves to another network the mode of that network applies **within a few seconds**. A damaged list, or an entry that cannot be read, makes the network new again - it never makes the computer more visible. **There is no migration**: a computer that had Super Drop on before NB9 starts as Nobody on every network until the person chooses.
**Windows:** follow the network category the system gives each connection (Public: Nobody, Private: Everyone here), unless the person has chosen something else for that network; with several connections the most restrictive wins as in item 5. A network whose category cannot be read counts as Public.

### 16.6 Where received files go

The person may choose a folder; the default is Downloads. Everything that §10 says about Downloads - the free-space check, §10.3's size and §11.4's path budget, the hidden staging folder (on the same volume), the quarantine, the records of §13.5 - applies to **this folder**. If the folder is gone, is not a folder or cannot be written to, files go to **Downloads** instead and the person is **told once** (a line in the settings and on the map, until they dismiss it or choose another folder); a transfer never fails or loses a file for it. The folder is looked at again at the start of every transfer. A folder that was renamed or moved is found again by its bookmark.

### 16.7 Accept without asking

For each trusted computer the person may switch on "Accept without asking" (off by default; stopping to trust that computer turns it off). When a question arrives on a line whose **TLS-proven ID (§8.3) is a trusted ID with the switch on** - never a name, never a hello - it is accepted at once: no card. The person is told by a notification "Receiving 3 items from OFFICE-PC" (Show / Cancel) and the transfer shows as usual. Every other check still runs and still declines: free space (§10.3), the file size the disk can hold (§9.6), the list rules (§9.10), a block (§14.7), and §16.4.

### 16.8 What is kept

All of it stays on this computer, in files the app writes (the network list, the receive folder, the switch on the trust entry) and the login helper only reads. The helper follows the same rules: it works out the network itself, announces by the mode, refuses by §16.4, saves to the chosen folder and honours the switch.

### 16.9 Samples

`samples/visibility.json` holds, for both apps: the hello of each mode as TXT bytes and back; what a reader draws for a hello given who it trusts; whether a question is let in by mode and peer; when "accept without asking" applies; the fingerprint of captured inputs, the link of captured services (a cable, a Wi-Fi with no router, a router not resolved yet) and the mode of several links at once.

---

## 17. Arranging the map, computers that are away, my own name and colour (NB10)

Everything in §17.1–17.5 is **how this computer shows others to its person**. It is never sent, never read from the network and not part of the
protocol between computers: two apps may arrange differently and still be right. The numbers are fixed here so that both apps run the same
vectors (`samples/placements.json`) and so that NB13 can promise things about them.

### 17.1 A place by hand

A person may drag a computer to a place of their own. A **hand placement** is `{angle, distance}`:

* `angle` in **turns clockwise from the top**, `0 ≤ angle < 1`; `distance` in **rings**, `1` = the first ring, clamped to `0.5 … 3`. Four decimals are kept.
* **Why this model.** It is normalised: it does not depend on the window's size (a window that shrinks draws the same ring at a smaller radius, the
  place stays the same place), nor on how many rings are drawn, nor on the screen's pixels. Pixels would move the computer when the window is resized;
  a slot number would be the automatic place all over again.
* With this computer at the origin (x to the right, y **down**), a place is the point
  `(sin(2π·angle)·rx, −cos(2π·angle)·ry)` with `rx = 160·shrink + 140·(distance − 1)` and `ry = 140·shrink + 130·(distance − 1)` points.
  `shrink` is 1 unless the window is too small for the rings (the Mac app uses 0.88 at the least); the vectors give both.
* A hand placement is stored **by ID**, apart from any automatic place, so "a computer I placed by hand never moves by itself" can be promised
  later: an app MUST keep the two apart (a placed computer has `placement`, an automatic one has `slot`, never both drawn from the same field).
* **Kept**: in a settings file of its own (the Mac: `settings/superdrop-arrangement.json`), for at most **500** IDs; when it is full the ID **unseen the longest** goes first. A damaged file, an entry that cannot be read or a number that is not a number is simply no placement; it MUST NOT crash, and one bad entry MUST NOT take the good ones with it. Never sent anywhere, never part of any record.
* **Reset Arrangement** (right-click on the empty map, after a question) removes every hand placement. Last-seen dates stay.

### 17.2 Nodes never overlap

A node is a block of **150 × 114 points** (the picture and its name and system line); this computer's block (its picture, its words and the line that says who can see it, with a little room) is **150 × 177** and centred 40.5 points below
the middle. Two computers' blocks **collide** when they overlap by more than a tolerance of 20 points on both axes (so near neighbours may touch); a computer's block and this computer's own block collide on any overlap (its words are never drawn over).

* **A drop** that collides with this computer or another computer is moved to the **nearest free place**: candidates are the drop's point plus `(dx, dy)` on a 10-point grid out to 700 points, nearest first, ties **smaller dy then smaller dx**; each candidate is turned back into `{angle, distance}` (the same ellipse as above, found by bisection) and rejected if its distance is outside `0.5 … 3` or it collides. Nothing is ever left under this computer or outside the ring area. A drop that collides with nothing stays where it was dropped (clamped).
* **The keyboard** moves a computer by 40 points left, right, up or down, or one step closer / farther along the ray from the middle; the same rule settles where it ends up.
* **Automatic places** (§5) skip a slot whose point collides with a hand-placed computer. The rule is applied each time a computer takes a place, with the hand placements as they are then; a computer already on the map keeps its place until the person resets.
* The vectors `settle` and `slots` fix all of this.

### 17.3 A trusted computer that is away

When the service of a **trusted** computer (§14) is removed, or its hello no longer reaches this computer (it quit, slept, the cable was pulled), it **stays on the map in the place it had**, drawn **away**:

* label in the secondary label colour, the picture without its colour (desaturated), and the line **"Last seen 2 hours ago"** (the system's relative date formatter, in the person's language, refreshed at least every minute while the map is on screen);
* **Send Files… is disabled**, with a plain reason ("ANNA-MBP is not on this network. Last seen 2 hours ago." or the words of the app); a **paused transfer** (§13) with it still shows its row;
* when its service is announced again it is **normal at once**, in the same place, and the date is forgotten;
* a computer that is **not trusted** leaves the map when its service goes, as §1.6 says; a trusted computer that is **un-trusted while away** leaves the map;
* a **blocked** computer (§14.7) is not kept on the map.

The last-seen date and the system and model of the computer are stored with the placements (§17.1, same file, same bound) every time the computer is seen; the name of a trusted computer comes from the trust record (§14.10), never from a hello. **The date is never sent.** A date in the future (a clock that moved back) reads as "just now".

### 17.4 Keyboard and screen readers

The arrows already walk the computers (§5's order is the reading order). An app MUST also give: a way to **move** the selected computer by keyboard (the Mac app: ⌥⇧ + arrows, the menu lines of Super Drop name it), **Return** = Send Files…, a key for the context menu, **Esc** = deselect. Every computer is **one** element for a screen reader with a full label, for example "OFFICE-PC, Mac, trusted, over Cable" or "ANNA-MBP, last seen 2 hours ago", and the actions as the screen reader's own custom actions: Send Files…, Trust… / Stop Trusting, Block / Unblock, Move Left / Right / Closer / Farther. This computer's element says who can see it (§16).

### 17.5 The list

The map has a second form, a **list** of the same computers: picture, name (with the check or the lookalike warning of §14), system, short ID, the road (§15), "Last seen …" for the grey ones and a running or paused transfer. It can be sorted by name, has the same context menu, and **Return** = Send Files…. It is **the same model as the map**, never a second list of computers; a computer that appears or goes shows in both at once. The person's choice (map or list) is remembered on this computer.

### 17.6 My own name and colour

A person may choose the **name** others see and the **colour** of the picture:

* The name is cleaned and cut by §2.2 **as it is typed**; the field says when the 63-byte limit is reached. An **empty** name means the computer name (§2.2), as before. Everything that shows this computer's name uses the chosen one: the hello, the line's hello (§9.2), the login helper (§8 of NB3b), notifications. With `vis=trusted` (§16) the name is still not sent.
* The colour is one of the **eight hue names** of §4 or **Automatic** (the ID's hue). It is written as `c` (§2.1) after `md`, only when chosen, **never as a hex value**, and not with `vis=trusted`. **The pattern of the picture is always the ID's** (§4).
* A reader ignores a `c` it does not know (§2.3), and any `c` in a record with `vis=trusted` (§16.2), and uses the ID's hue. **A reader's stored name for a trusted computer (§14.10) still changes only from an authenticated line (§8.3)**, never from a hello: so a new name of a trusted computer shows at the next authenticated contact, while a stranger's new name shows at once. A new colour is only a hello key and shows at once for everyone who draws the hello.
* A change takes effect within **a second**: the computer announces again and the next line's hello carries the new name.
* Kept in a settings file of its own on this computer (the Mac: `settings/superdrop-me.json`); a damaged file is no choice.

### 17.7 Samples

`samples/placements.json` holds the point of a place, what `settle` makes of a drop next to other computers (with two window sizes), the clamping of places and which automatic slot comes next with hand-placed computers around. `samples/txt.json` (`colour_decode`, `colour_encode`) and `samples/identicon.json` (`chosen`) hold the colour key. The words of "Last seen" come from the system's formatter and are not a protocol matter.

---

## 18. Sending from anywhere in the app (NB11)

Nothing in this section is on the wire: **every way in ends in the one send of §9** (the same offer, list, limits, trust rules, roads, lines and resume). It fixes the **words** and the **small rules** both apps show, so a person who uses a Mac and a Windows PC finds the same sentences. A line below is written in English; an app puts it through its own localisation, and keeps the parts in `“ ”` and the numbers as the system writes them.

### 18.1 The computers a menu offers

Every place that lists computers to send to (a right-click menu, the File menu, the Drop Stack's button, a sidebar's computers) uses **one list**, built from the map's model (§5, §17.5), in this order:

1. a computer that **announces now** and is **trusted** (§14), by name (case- and accent-insensitive, then by ID), each with a **check**;
2. a computer that announces now and is **not trusted**, by name, no check;
3. a **grey** computer (§17.3: trusted, not announcing) is **shown and disabled**, with "Last seen …" as its tooltip or second line. A menu that has no room for a second line shows it disabled and unchanged;
4. a **blocked** computer (§14.7) is **never listed**.

At most **12** computers are shown in a menu (a sidebar: **8**, then "More…"); the rest are reached with the line **Other Computers…**, which opens the map in choose mode (§18.3). The list is read **when the menu opens**, never kept. A computer's line is its name only (the lookalike warning of §14.4 is added as the same words the map uses). With nobody on the map: **one disabled line "No computers nearby"** (and no "Other Computers…"). The last lines, after a divider: **Open Super Drop**. **A person who has never opened Super Drop** (it is not running and was never used) gets **only Open Super Drop**: nobody has looked, so no line says that nobody is nearby, and building a menu, the palette or a sidebar never starts the service, announces, browses or asks for a permission — only choosing Open Super Drop does. Sidebar rows and the Drop Stack's button do not exist until Super Drop has been used.

The menu's own words:

| Place | Words |
|---|---|
| Submenu title, and the File menu line | **Send with Super Drop** |
| The command that opens choose mode (menu line, palette) | **Send with Super Drop…** |
| After the computers | **Other Computers…**, then a divider, then **Open Super Drop** |
| Nobody there | **No computers nearby** (disabled) |
| A grey computer's tooltip | **Last seen** + the system's relative date |

The submenu is offered **only when the selection holds something that can be sent**: at least one file, folder or package that exists; a link that points nowhere, a file the person cannot read and a selection that is only the "folder you are in" background are not. (An app that sends the folder it shows when nothing is selected MAY; the Mac app does not.) A selection of more than **10,000** items is still sent (the walk of §9.3 has its own limits); the menu does not check them.

### 18.2 Drops

Dropping files or folders **on a computer** (a sidebar row, a node on the map) sends them to it, as if the person had picked them in Send Files…. The drop is always a **copy**: the sender's files are never moved, renamed, trashed or journaled as moved, and the app answers the drag with **copy** (never "move"), so the source app is not told that anything left. The drop target:

* is **lit** while a drag that holds sendable items is over it, and only then;
* **refuses** (no highlight, the "not allowed" cursor) for a **grey** computer, a **blocked** one, this computer itself and a drag with nothing sendable;
* does nothing for a drop on empty space of the map;
* takes folders, packages, many items and a drag from another application in the same way.

What is sent when the drag is of the app's own **Drop Stack** (Super Explorer) is the stack's available items; the stack **keeps** them.

### 18.3 Choose mode

"Send with Super Drop…" (and **Other Computers…**) opens the map and a strip above it:

> **Choose a computer to send** *what* — **Cancel**

where *what* is the name of the one thing in quotes (“Report.pdf”), or "3 items" (the number of top-level items). **A click on a computer, or Return on the selected one, sends and leaves choose mode; Cancel and Esc leave it and send nothing.** A grey or blocked computer cannot be chosen, and one that went grey or away between the menu and the click is **refused with words, never silently**: "“NAME” can’t be reached right now" (it is not announcing: "Super Drop sends only to a computer that is on the map and announcing itself. Try again when it is back."), "“NAME” is blocked" (unblock it in the settings) or "There is nothing to send"; nothing is sent and choose mode stays so another computer can be picked. Choose mode ends by itself when the map is left.

### 18.4 History

An app keeps the **last 100 transfers**, both directions, on this computer only (never sent, never read by another computer; paths and words, **never file contents**). One line:

| Part | Words |
|---|---|
| When | the system's relative date and time |
| Direction and computer | **To** *name* / **From** *name* (the name as it was when the transfer ended) |
| What | the label of §9.4: one thing → its name (“Report.pdf”); several → "Photos and 2 more", then " · " and the size ("1.2 GB") |
| Outcome | **Sent** · **Received** · **Declined** · **No answer** · **Cancelled** · **Failed**, and for Failed " — " and the reason in the words the transfer's row used |

Outcomes map from the conversation: `saved`/`sent` → Sent or Received; the other side said no → Declined (a sender) / Declined (a receiver that declined, or a question that timed out is **No answer**); a Cancel by either side → Cancelled; every `error`, a refusal for space or size, a lost line that did not resume → Failed.

* **Show in Folder** (Windows: **Show in Explorer**) opens the folder the items are in with them selected: a received item in the folder it landed in, a sent item in the folder it was sent from. An item that **is no longer there** is shown as such: the line says **Gone**, and the button is disabled when none of its items is. The app never recreates or searches for them.
* Two programs that receive (the app and its login helper, NB3b) each write **their own** history file; the person sees both **merged by date**, never a second list. A damaged file is an empty history, never a failure; an entry with a date that is not a real one (not a number, or outside the years 2000 to 2200) is dropped.
* **Clear History** asks first; it empties the app's own file and records the moment, so everything the helper wrote **before** that moment is hidden too (a program never writes the other's file); later transfers show again. It asks first ("Clear the Super Drop history?" — "This removes the list on this computer. Files that were sent or received are not touched." — **Clear History** / **Cancel**).

### 18.5 Samples

There is no sample file: nothing here is bytes. The order of §18.1 and the history merge are tested by each app with its own vectors in the shape given above.

## 19. Why can't I see the other computer? (NB12)

Four things, on both systems: a **checklist** that finds the reason, a **stable port** and an **address** that can be typed, a way to **connect by address**, and the
words for **"too old"**. None of it adds a message to the wire: a connection made by a typed address is an ordinary §8 / §9 line, and the checks only read facts about
the computer the app runs on. **Nothing here starts Super Drop for a person who never opened it** (§1.1, NB11): the checks run only while the person looks at the map.

### 19.1 The checks, in this order

A panel on the map ("Don't see a computer?", under the map, and the command **Why Can't I See a Computer?**) runs these checks **in this order** and shows each one
as **✓** (fine), **✕** (a problem) or **?** ("can't tell"), with one sentence and at most **one** button. A check that cannot be read is "can't tell", **never an error**.
It runs again when the network changes, when the app comes forward and on **Check Again**. Every sentence is localised; these are the English words, and both systems
use them (a word that is about the system, like "Mac" / "PC", is the system's own).

| # | Check | Fine | Problem (✕) | Button |
|---|---|---|---|---|
| 1 | Super Drop is running | "Super Drop is running on this Mac." | "Super Drop isn't running on this Mac." + the reason in a sentence of its own, when there is one | — |
| 2 | Local Network access (Mac only) | "This Mac may use your local network." | "macOS doesn't allow Super Explorer to find computers on your network." | **Open Privacy Settings** |
| 3 | The firewall | "The firewall isn't blocking Super Explorer." | "The firewall blocks connections to Super Explorer." (Windows: "Windows Firewall blocks Super Drop on this network.") | **Open Firewall Settings** |
| 4 | A network at all | "This Mac is on a network." | "This Mac isn't on a network." | — |
| 5 | A VPN taking the traffic | "No VPN is taking this Mac's traffic." | "A VPN is on and may keep this Mac from seeing computers on your network. Turn it off, or allow local network access in the VPN app." | — |
| 6 | Who can see this computer (§16) | "Other computers can see this Mac." | Nobody: "This Mac is hidden on this network." · only trusted: "This Mac only shows itself to computers you trust on this network." | **Change Who Can See This Mac** |
| 7 | Computers are found | "Another computer has been found on this network." | see 19.1.1 | **Connect by Address…** |
| 8 | The other computers' versions | "Every computer found works with this one." | one line per computer, see 19.6 | **Check for Updates** (only when this computer needs it) |

"Mac" is "PC" on Windows. "can't tell" sentences: "Can't tell whether this Mac may use your local network.", "Can't tell what the firewall does.", "Can't tell whether this Mac is on a network.",
"Can't tell whether a VPN is on." Windows adds, after 3, one more check of its own: "This network is set to Public, which keeps other computers from seeing this PC." with
**Open Network Settings** (the network category of §16.5); it is not on the Mac.

#### 19.1.1 Check 7

It is judged when what looking needs is not a problem: **1 (running), 2 (Local Network) and 4 (a network)** — a service that is not running, a system that refuses the app the local network, or no network cannot find anything, so asking "is anyone there?" would only repeat them. **3 (the firewall), 5 (a VPN) and 6 (who can see this Mac) are independent facts** and never hold it back: each is judged on its own, and each may be the very reason nothing is found (the checklist shows them all, each on its own row). Then:

* a computer has been seen in this run → fine;
* none, and the app has looked for **less than 15 seconds** → "can't tell": "Still looking for other computers…";
* none after **15 seconds** → ✕ "No other computer has answered on this network. Guest networks and some office networks keep computers apart — try another network, or connect by address.";
* a computer **is on the map** but **every connection to it failed** (the line did not come up, for a reason other than §19.6, a refusal or a busy answer) → ✕ "“NAME” is on the map, but this Mac can't connect to it. Guest networks and some office networks keep computers apart — try another network, or connect by address." (with two or more: "2 computers are on the map, but this Mac can't connect to them. …").
* while 1, 2 or 4 is a problem the check says "can't tell" and **names the check that holds it back** (every row of the list names its check; none says "above"): "Not checked yet. Fix “Local Network access” first." The names of the checks are: Super Drop is running · Local Network access · The firewall · A network · A VPN · Who can see this Mac · Computers on this network · Versions.

### 19.2 How each fact is read (Mac)

None of these reads asks for an administrator's password, changes anything, or shows a question to the person.

1. **Running.** The service has started and its listener is up (`advertising`); if the key store or the listener failed, the reason the app already has.
2. **Local Network.** From the state of the app's own browser and listener, never from a probe that would raise the system's question: DNS-SD reports **`kDNSServiceErr_PolicyDenied` (−65570)** and the
   path goes `.waiting`. A listener or browser that works is "allowed"; one that has not tried yet is "can't tell". The button opens **Privacy & Security ▸ Local Network**
   by a fixed `x-apple.systempreferences:` URL, never one built from data.
3. **Firewall.** `/usr/libexec/ApplicationFirewall/socketfilterfw` with `--getglobalstate`, `--getblockall`, `--getstealthmode` and `--getappblocked <this app's executable>`, **without administrator rights** (checked on
   macOS 27.2.1: all four answer an ordinary user: "Firewall is disabled. (State = 0)", "Firewall has block all state set to disabled.", "Firewall stealth mode is off",
   "Incoming connection to <path> is permitted."). **Blocked** = the firewall is on and either *block all* is on or the app's line ends in "is blocked."; *stealth mode alone is fine*
   (it only keeps the computer from answering pings); a failed or unreadable answer is "can't tell". The tool runs as a process with an argument list (never a shell), off the main thread, ends after a
   few seconds and its answer is kept for **30 seconds**. The button opens **Network ▸ Firewall** by a fixed URL.
4. **Network.** The system's path monitor (`NWPathMonitor`): "satisfied" with an interface that is not loopback = a network.
5. **VPN.** A VPN takes the traffic when the **default route that is not tied to an interface** (`netstat -rn -f inet`: the line `default … UGSc…` without the `I` flag) leaves by a `utun`, `ipsec`, `ppp`, `tun` or `tap`
   interface, or `scutil --nc list` has a line that says `(Connected)`. **Never by the existence of an interface**: macOS always has `utun0`…`utun5` of its own. A read that fails is "can't tell".
6. **Visibility.** §16: the mode of this network.
7. **Found / failing.** The map's own list and the connection attempts the app made.

### 19.3 The default port

A computer that **shows itself** (§16: everyone, or trusted only) SHOULD listen on one **fixed, unassigned port from the registered range**: **45871** (TCP). It tries it first and, when it is taken, listens on any port the system gives; only then is the port "not the
default". **A computer that is Nobody on the network it is on announces nothing, so it has no use for the fixed port and listens on any port the system gives** (decision of NB12's review): a stranger who scans a café for 45871 then finds nothing at all on a hidden computer, and
nothing that already works needs the fixed port from it — a transfer that is resumed, a trusted computer that reconnects and a join line all use the port the announcement (§1) or the hello gave. Only a person typing an address needs 45871, and a hidden computer is not reachable by typing anyway (§19.4).
When the mode changes to one that shows the computer, it moves to 45871 again at the next announcement. The announcement (§1) always carries the real port; a reader that connects uses what it found, so nothing depends on the default except **typing an address** (§19.4): an address without a port means 45871.

45871 is in the registered range 1024–49151 and has no entry in this Mac's snapshot of the IANA service names (`/etc/services`). The live registry was NOT consulted (no network lookup was made); verify it before
a public release (`https://www.iana.org/assignments/service-names-port-numbers/`). A change of the default is a change of this section and of both apps in the same release.

### 19.4 The address, and typing it

* **My address.** The block of this computer on the map shows **"Address: 192.168.1.23"**: the IPv4 address of every network service another computer can reach (an `en…` interface: Wi-Fi, cable, an adapter; **never loopback `127.x`, never a link-local `169.254.x.x`, never a
  tunnel or bridge**; ordered by interface name, each once, joined with ", "), and **the port only when it is not 45871** ("192.168.1.23:52001"). The text can be selected and copied. Nothing is shown when the computer has no such address. (Only the test build, which runs several computers
  on one Mac, shows `127.0.0.1`.)
* **What can be typed.** One text: an IPv4 address (`192.168.1.23`), an IPv6 address in brackets (`[fe80::1%en0]`, with or without a zone, and with `:port` after the bracket), or a host name (`anna-mbp.local`, ASCII letters,
  digits, `-` and `.`), with an optional `:port` (1–65535; `0`, `65536` and words are refused). White space around it is ignored; a scheme (`http://`), a path, a user name, a space inside, an empty text and a
  name longer than 253 bytes are refused ("That isn't an address."). An IPv6 address MUST be in brackets: a bare one (two or more `:` and no brackets) is refused, because a trailing group could be a port.
* **What happens.** The app opens an ordinary §8 line to that address and port, reads the other computer's certificate (§8.3: the key gives the ID), and reads its hello. The computer is put on the map **only after**
  both are good: the same ID is not a second computer, and an ID that is already on the map from discovery stays what it is (the typed address is only remembered for it). It is shown with **"Added by address"** under it,
  its road told as §15.1 tells it; Send Files…, trust, block and every menu line work as for any computer.
* **It never gets around anything.** A typed connection is a connection of a stranger like any other: **§16 (visibility), §14 (blocked, the limits on strangers) decide first.** A computer that is hidden from the
  caller, or that blocks it, or is tired of its questions, answers the normal §14 answer (`error` `busy`, with `wait`) **at the hello, before anything is learned about it**, and the caller says "NAME didn't take the connection" without adding it
  to the map; the refusal is counted like any other. (Nobody sees a computer's name or ID through a typed address that they could not see by browsing.)
* **Words for what can go wrong** (each with the address): "Nothing answered at 192.168.1.23." · "192.168.1.23 answered, but it isn't Super Drop." · "The secure connection to 192.168.1.23 failed." (the TLS handshake) · "The computer at 192.168.1.23 didn't take the connection." (the §14 answer) ·
  "The computer at 192.168.1.23 uses a version of Super Drop that this one can't talk to." + §19.6.
* **What is remembered.** The app remembers the computers added by address: the ID, the name, the system and model it had, the address typed (host and port), when it last answered and its app version (the `av` it said), **at most 32**, the one not heard
  longest goes first. It is kept on this computer only and never sent anywhere. It tries them quietly again when the app starts and when the network changes, **under rules** — a retry shows this computer's certificate to whatever answers at that address, so it is a kind of announcement:
  **(a)** it obeys the mode of the network this computer is on (§16): **Nobody here = no retry at all**, trusted only = only a computer that is trusted (the retry then says no name either: it is a plain line, and what it learns of the other is used only for the map);
  **(b)** only on a network where the computer answered: the entry keeps the fingerprints (§16.3) of the networks it was added or answered on (at most 8, never shown or sent), and a retry on another network — a café with the address of an office computer — is not made; an entry with none (from before this rule) is not retried by itself, only by a person typing the address again;
  **(c)** the line expects the remembered ID: an answer whose certificate gives another ID closes at once, adds nothing to the map, changes nothing in the list and sends nothing beyond the handshake (the person who typed the address the first time still gets "the secure connection failed");
  **(d)** it starts nothing: a user who never used Super Drop has no service and no remembered computers (NB11). One that does not answer stays on the map **grey** (§17.3) while it is
  remembered, and one that is also found by browsing needs no address. A person can forget one (its menu: **Forget Address**). A damaged file is no computers.
* **Default port on the wire.** Because of §19.3 a person usually types only the address.

### 19.5 Which two computers work together

Each computer speaks a list of protocol numbers (today: `[1]`). The hello of the line carries the list (`v`, §9.2); the TXT record carries the newest (`v`) and the oldest (`vmin`, §2.1; absent = 1), and the computer is taken to speak every
number from `vmin` to `v`. Two computers **work together** when their lists have a number in common; they use the highest common one. Otherwise **the one whose highest number is lower needs the update**:

* the other computer's highest number is **above** this one's → **this computer needs the update** ("newer"),
* otherwise the other computer's is **below** (or, with a gap, not above) → **the other computer needs the update** ("older").

`samples/versions.json` has the vectors (`lists` for the line's hello, `ranges` for a TXT record). A reader that sees a TXT `v` above everything it speaks does **not** reject the record (§2.3 step 4): the computer is on the map,
marked "newer", with Send Files… dimmed. The oldest version that still works together is **protocol 1**: a later version that stops speaking 1 MUST write `vmin` honestly (its lowest number), or an old computer will believe it works.

### 19.6 What the person is told

* **A computer that cannot work with this one.** Under it on the map: **"Needs an update"** (the other one is older) or **"Newer version"** (this one is older; short enough to fit under a node). **Send Files…** is dimmed, with the reason under the node and in its tooltip:
  * the other needs the update, version known: "ANNA-MBP has Super Explorer 0.9.12, which can't work with this one. It needs an update." (`av` or the hello's `av`);
  * the other needs the update, version unknown: "ANNA-MBP has an older version of Super Explorer, which can't work with this one. It needs an update.";
  * this one needs the update: "This Mac needs an update to work with ANNA-MBP." with the button **Check for Updates** (the app's own updater; Windows: the app's own).
  Nothing is sent, nothing is asked, and no question is shown to the other person.
* **The other side of a failed hello.** A computer that receives a hello it has no number in common with sends `error` `version` as §9.2 says, closes, and marks the sender on its own map the same way, with the same words from its side. It does not show a question or a notification.
* **In the checklist (check 8)** each such computer is one line with the same sentence; the **Check for Updates** button appears when this computer is the one that needs it.
* **No guessing.** A computer with no `av` and a hello that cannot be read is not called "too old": it is only "can't connect" (check 7).

### 19.7 Samples

`samples/versions.json` (§19.5, made by `samples/make_versions.py`) and the `av_decode` / `av_encode` cases in `samples/txt.json` (§2.1, §19.4: a good `av`, none, sixteen and seventeen characters, a bad one, the first `av` wins, `vmin`, with `vis=trusted`). The words of 19.1 and 19.6 and the address text of 19.4 are
not bytes; each app tests them with its own vectors in the shape given above.

---

## 20. Arranging the map by distance, with Bluetooth (NB13)

*Added by NB13. Nothing in §1–§19 changes meaning. Everything here is used only when the person turned **Use Bluetooth to arrange the map** on (§20.1); a computer that did not never creates a Bluetooth object, never advertises, never scans and ignores every member this section adds. Files never travel over Bluetooth: it finds and measures, nothing else.*

### 20.1 The switch

1. **Off by default.** The switch is the person's, per computer (Mac: Settings ▸ Super Drop ▸ **Use Bluetooth to arrange the map**, plus one offer line on the map). **Only turning it on** may create the system's Bluetooth objects, so only then may the system ask for permission. A computer whose Super Drop was never used, or whose person never turned the switch on, has **no Bluetooth object, no scan and no advertisement**.
2. **Why the system is told** (the Mac's usage string, plain words): "Super Explorer uses Bluetooth, only if you turn it on for Super Drop, to measure roughly how far the other computers are, so it can put them on the map near where they really are. The signal has no name and no ID, and it changes every 15 minutes. Files never go over Bluetooth."
3. **Refused, off, no adapter.** One line says so ("Bluetooth is off", "Super Explorer may not use Bluetooth" with a button to the system's Bluetooth privacy settings, "This computer has no Bluetooth"); NB1–NB12 work as before.
4. **When it runs.** *Listening* runs while the map is on screen, in a window that is on screen, and not otherwise — except for the login helper's short bursts while the app is closed (§22). *Advertising* runs while the app runs, the switch is on, the system allows it, and the visibility (§16) of the network the computer is on is **not Nobody**. Under **Nobody** nothing is advertised; a computer may still listen.

### 20.2 The signal

1. **One advertisement carries one value**: a single **128-bit service UUID** whose 16 bytes are `53 44 42 31` (ASCII `SDB1`, the *magic*) followed by the first **12 bytes of the token** (§20.3). Nothing else: no local name, no manufacturer data, no ID, no colour, no stable byte. *Measured limits (macOS SDK headers): an app that advertises may give only a local name and service UUIDs, there is no manufacturer or service data, the foreground budget is 28 bytes, a second 128-bit UUID would go to the "overflow" area that only a scanner asking for that UUID sees, and in the background the local name is dropped. So the token is shortened to 12 bytes to fit one UUID with the magic. Windows may carry the same 16 bytes as a service UUID in its advertisement (BluetoothLEAdvertisement.ServiceUuids) and MUST: manufacturer data is not used, so that both systems send the same bytes.*
2. **A listener** scans with no service filter (it must also see advertisements that repeat) and keeps every advertisement that has a 128-bit service UUID starting with the magic. It records the RSSI (dBm, an integer) of each such advertisement with the time. A computer's own advertisement is ignored.
3. **Nothing is ever logged**: not the token, not the key (§20.3), not the RSSI series.
4. **What a passer-by learns** from `SDB1` + 12 bytes and a strength: that *some* Super Drop computer with Bluetooth arranging turned on is within range (the magic is constant, so the app is recognisable — a cost of one 128-bit UUID with nothing else in the advertisement), roughly how near, and for how long during one 15-minute epoch. They do **not** learn a name, an ID or the system; they cannot tell which computer it is without S (the 12 bytes are the HMAC of a 256-bit secret); and the next epoch's bytes have nothing in common with this one's, so they cannot link two epochs of one computer, nor a computer's advertisement with its announcement on the network. The Bluetooth address is the system's own rotating private address, not ours. The signal does tell an observer that a Super Drop computer was there at a time; that is the price of the feature, and why it is off until the person turns it on. A trusted computer **can** follow this one across epochs; that is its purpose, and §20.3.6 ends it.
5. **Not probed.** Whether macOS 27's `CBPeripheralManager` really advertises a 128-bit service UUID that changes every 15 minutes (it may delay a restart, truncate to the overflow area or refuse while the app is in the background) was **never run** on a real Mac for this version; the rule book follows the SDK headers. Run it by hand (a second Mac or a phone with a scanner app) before anybody relies on it; the arranging step needs only that a listener hears the UUID and its strength.

### 20.3 The token and who can resolve it

1. **The signal key S**: 32 random bytes, made the first time the switch (§20.1) is on and the computer advertises (never before; a computer that never turned it on has no S), never shown, never logged, never sent except as §20.3.5 says. **Where the Mac keeps it, and why that is a plain file:** `<user data>/superdrop/signal.json`, created mode 0600 in a folder of mode 0700 and replaced atomically — **not** in the Keychain item of the identity key. S is not an identity: it proves nothing, it only lets a computer that already trusts this one tell which advertisement is this one's, and it is replaced by a new S whenever trust is withdrawn (§20.3.6). What decides the place is the login helper (§20.1, NB3b): it must be provable that it never reads S, and a Keychain item shared by app and helper (as the identity key's is) would give it the key. Anyone who can read the owner's files can already read what the app's settings hold; S gives them nothing more than the ability to recognise this computer's advertisements while it is trusted-and-held, which Bluetooth in the same room already allows. A Windows app keeps S in a file only the user can read (or in DPAPI), never in a place the background helper shares.

   **§20.3.1 (NB15): what the login helper may read.** The login helper never opens `signal.json`. It reads `signal-window.json` (§22.3), which holds only *derived tokens* for a bounded horizon (289 epochs, 3 days), written by the app; S and the keys held for other computers never leave the app's file. **What a leak of the window file allows:** following the computers in it by their advertisements for at most 3 days, and only while the leaked copy is used within its horizon; nothing else (no ID, no name, no key, no way to make a new token, no line to any computer). Trust withdrawn (§20.3.6) removes the row within one second and the window is rewritten with the new S's tokens.
2. **Epoch**: `epoch = floor(unix seconds / 900)`. A token is valid for its epoch; a computer advertises its **current** epoch's token and changes it at the epoch's edge.
3. **Token**: `token(S, epoch) = first 16 bytes of HMAC-SHA256(key = S, message = "sd-ble-1" ‖ epoch)`, the epoch as 8 bytes, big-endian. What is **advertised** is `adv(S, epoch) = "SDB1" ‖ token[0..12]` (16 bytes, §20.2). The full 16 bytes are never on the air.
4. **Resolving (a)** — a computer that **trusts** the other (§14) holds that computer's S (§20.3.5) and says a heard advertisement is that computer when `adv(S, e) = heard` for any `e` in {epoch − 1, epoch, epoch + 1} (the clock may be a little wrong); the first ID in ascending text order that matches wins. **Resolving (b)** — a computer that may **see** the other on the network (§16) learns its current tokens from a line (§20.4): a heard advertisement equal to a token it holds, **exactly**, is that computer. Everyone else sees an advertisement it cannot resolve: a *stranger*, new every 15 minutes, never drawn, never forwarded, counted for the test state only.
5. **Handing S over.** S is given to a **trusted** computer only, **over an authenticated line (§8) between two computers that trust each other**: it travels in the hello as `"sk"` (64 lower-case hex digits) — only when the sender trusts the computer whose ID the TLS handshake proved, and a reader stores it **only** when it trusts the sender. A reader that does not know `sk`, or does not trust the sender, ignores it. A computer that receives a new `sk` from a trusted computer **replaces** the old one. Right after a pairing both sides trust each other (§14.6), so each opens a signal line (§20.4) to hand S over without waiting for the next transfer.
6. **Withdrawing.** When a person **stops trusting** or **blocks** a computer: the app (1) deletes the S it held for that computer, and (2) **makes a new S for itself** and hands it, as in 5, to every computer it still trusts (a signal line at once to each that is on the map, the others at their next line). The old S then resolves nothing of this computer's new advertisements, so a computer that was trusted once cannot keep following it. Until a trusted computer has the new S it simply does not resolve this one (a longer "not heard").
7. **Visibility.** Under **Nobody** nothing is advertised and no token is told to anybody. Under **Only computers I trust** the token is told only to trusted computers (5, and the `bt` of §20.4 only to a trusted reader). Under **Everyone** the token is told to every computer that may see this one on the network.

### 20.4 Signal lines: telling the token, and `near`

A **signal line** is an ordinary §8 line whose hello carries `"sig":1`. It exists only to tell the current tokens and to exchange `near`; it never carries an offer, never counts for §14.8's limits, never shows a question, a card or a notification, and is closed by the initiator after the answers arrived or after 5 seconds. A responder holds at most **4** at once and answers a peer at most once per **20 seconds** (the next gets `error` `busy`), and applies §16.4: a computer that may not see this one gets `error` `busy`.

1. **The hello of every line** MAY carry, in addition, `"be":<epoch>` and `"bt":["<24 hex>","<24 hex>"]`: the advertised token bytes (`token[0..12]`, 24 lower-case hex digits) of epoch `be` and of epoch `be`+1. A computer sends them **only** to a computer that may see it under §16 *and* only while its advertising is running (§20.1.4). A reader holds them for the computer whose ID the handshake proved and uses them for resolving (b) until the epoch `be`+1 has ended (it expires by the clock, not by arrival).
2. **A reader pulls**: with arranging on, a computer opens a signal line to every computer on its map (not to a grey one) **once per epoch** (jittered by up to 60 s), when it hears an advertisement that matches no token it holds and no key (at most once a minute, and once per 20 seconds to a computer that has told it no token yet), and **right after a pairing**. A computer that does not run NB13 answers `error` `unknown` / closes: nothing is held against it.
3. **`near`**: `{"t":"near","e":<epoch>,"l":[{"id":"<ID text, §3.2>","d":<metres, one decimal>,"n":<samples>}, …]}`, at most **64** entries, at most 8 KiB. It is sent **only between two computers that trust each other**, once by each side on a signal line. An entry says "from here I measured this computer at `d` metres, from `n` samples" (`d` 0.1…40.0, `n` 1…65535). **What it may name**: the receiver itself (its own ID: the sender resolved the receiver's advertisement), and every computer the sender resolved whose hello says **everyone** (so any reader on the network may see it too). It never names a stranger, a token, a computer announced as `vis=trusted` unless it is the receiver, or a computer the receiver may not see. A reader refuses a `near` that is not as said (a bad `id`, a `d` outside the range, a repeated `id`, more than 64 entries) as a malformed message (§9.8), and ignores a `near` from a computer it does not trust. It uses the entries only for the pairs "sender ↔ named computer".
4. **How often**: a signal line to each trusted computer on the map every **30 seconds** while arranging is on and the map is on screen, and right when `d` of an entry moved by more than 0.5 m since the last one sent. Everything is optional: a computer that never sends `near` still arranges the map from its own measurements.

### 20.5 From RSSI to a distance

For each (listener, speaker) pair, in order. All steps are pure; samples with an RSSI outside −100…−20 dBm are dropped before step 1.

1. **Path loss**: `d = 10^((P1m − RSSI)/(10·n))` with **P1m = −59 dBm** (the received strength at 1 m, one constant for both systems: neither system tells the other's transmit power on an advertisement it receives, so there is no per-computer calibration in this version) and **n = 2.3**; `d` is clamped to 0.1…40 m.
2. **Running median** of the last **15** distances of the pair (the mean of the middle two for an even count). Nothing is produced until **5** samples exist.
3. **1-D Kalman filter** over the medians: state `x`, variance `p`. First value: `x = median`, `p = 4`. Each next median `m`: `p += 0.02` (Q), `k = p / (p + 1.0)` (R = 1), `x += k·(m − x)`, `p = (1 − k)·p`.
4. A pair is **known** when it has produced a value and has at least 5 samples. A pair of one computer is two directions (each computer's own listening): a pair's distance is the mean of the two directions' filtered values **weighted by their sample counts**; a direction the computer received by `near` counts like one it measured itself.

### 20.6 The layout: weighted SMACOF

Over the computers that have at least one known pair and that are **connected to this computer through known pairs** (the others are not in the layout). Point 0 is this computer, **fixed at (0, 0)** (y grows down). Weights `w = 1 / max(δ, 1)²`. **Start**: point `k` (k ≥ 1, in ascending ID order) at radius `max(δ(0,k), 0.5)` (a pair with no known distance to me: radius 1) at angle `k · 2.399963229728653` rad, `(r cos a, r sin a)`. Then exactly **100** iterations of the SMACOF majorization step with the weights, the point 0 held fixed (so the weight matrix reduces to V without row and column 0, inverted once). Both apps compute in IEEE double; the samples give the tolerance (1e-4 m for the layout).

### 20.7 Procrustes: turning and mirroring

The layout is only known up to turning and mirroring, so each new layout is aligned before it is used. A fit `(reflect, θ, k)` maps `p ↦ k·R(θ)·(x, ±y)` and minimises the squared distance to targets; reflection is chosen when it gives the smaller error; **k is fitted only when asked and NB13 never asks (k = 1): metres are measured, a stretch is never applied**.

1. **To the previous layout**: fit (reflection allowed) the new layout of the computers both have to the layout shown before (two or more common computers; with one, rotation only). No previous layout: none.
2. **To the person's anchors** (§20.9): the unit vectors of the anchors in the layout are fitted to the unit vectors of the directions the person placed them in (angle `a` in turns clockwise from the top → `(sin 2πa, −cos 2πa)`). **Two or more anchors**: reflection allowed. **One**: rotation only. None: step 1 only.
3. The result is the **aligned layout**.

### 20.8 To the map, and no trembling

1. A computer's **automatic place** is `angle = atan2(x, −y) / 2π` (turns, 0…1, clockwise from the top) and `distance = clamp(0.5 + 0.25 · r, 0.5, 3)` rings, `r` the metres from me (§17.1). The near ones are closer.
2. **Threshold**: a computer shown at a place moves only when its new point is **more than max(0.6 m, 20 % of its distance from me)** from the point it is shown at (the noise of a signal grows with the distance, so a far computer needs a larger step to count as moved); a computer not shown before is placed at once; a computer in the layout that was not shown and was removed when it leaves. Otherwise it stays exactly. The shown positions are what the next layout is compared with. The map moves a node with the controls' own animation, none with Reduce Motion.
3. **A hand-placed computer never moves by itself** (§17.1): its own place is used, whatever the layout says; the layout still counts it as a point (and an anchor, §20.9).
4. **Computers the layout does not hold** keep NB1's slot (§5) as before. Nodes never overlap (§17.2): the automatic places go through `settle`.

### 20.9 Arrange by distance, anchors, other networks

1. **The offer**: with **three or more** computers that have Bluetooth (this computer counted; each seen by Bluetooth *and* resolved to a computer that is on the map) the map offers once, in one line, **Arrange by distance** (`superdrop.arrange-by-distance`). Also View ▸ **Arrange Super Drop by Distance** (checked), remembered. **On**: the automatic places come from §20.8. **Off**: §5's slots as before.
2. **Anchors**: the first **two** computers the person places by hand after arranging was turned on. Reset Arrangement (§17.1) clears them. With anchors, §20.7.2 turns and mirrors the layout so they point the way the person placed them.
3. **On another network**: an advertisement that resolves (a) to a trusted computer that is **not on this network's map** is drawn as a node with a **dotted outline** and the words **"On another network"**, Send Files… dimmed with that reason (nothing can be sent without a line). It has no place from distance: it is drawn at the layout's place when it has known pairs, else on the outer ring by NB1's rule. An advertisement that resolves to nobody is **never drawn**.
4. **VoiceOver / tooltip**: "about 3 metres away" (`round(d)` metres, at least 1: "about 1 metre away") when the distance to this computer is known; "On another network" when so.

### 20.10 What a Windows app must do

Send and read the signal as §20.2 says (the 16-byte service UUID), keep S and hand it over as §20.3.5 and §20.3.6, run the pair filters and the layout of §20.5–§20.8 on IEEE doubles, answer signal lines as §20.4 says, and pass `samples/signal.json`.

### 20.11 Samples

`samples/signal.json`, made by `samples/make_signal.py` (pure Python, no code shared with the Mac app): the constants; the epoch of a time; tokens and advertisements for keys and epochs; which stored key a heard advertisement resolves to (edges, ±1, strangers, a wrong magic, a short one); path loss; the whole filter step by step on three RSSI series; Procrustes (rotation, mirror, mirror refused, scale only when asked, noise, one point); anchors; the threshold; the metres → place conversion; six synthetic rooms (3 to 8 computers, walls as extra loss, log-normal shadowing, 10 % lost samples, deep fades) from RSSI series to the filtered distances, the layout, the layout aligned to the truth and the mean error; one room as a sequence of growing recordings with the threshold applied. A reader passes when it reproduces the values within the `tolerance` the file states.
Accuracy of the method, measured with this generator: **open rooms 0.3–0.8 m mean error, a room with one thin wall (2 dB) 1.1–1.2 m, one with a concrete wall (6 dB, `concrete-wall-6`, which the model does not know about) 3.8 m**: a wall makes a computer look further away, and nothing in the five steps corrects it. That room is in the file so that nobody believes the method is better than it is. **A recording of a real office** is a hand check: run two or more computers' Bluetooth listeners for ten minutes in a room whose positions were measured with a tape, write `(listener, speaker, seconds, RSSI)` lines, and feed them to the same pair filters.

## 21. Sharing a Wi-Fi with a computer next to this one (NB14)

A person can give the password of a Wi-Fi network to a **trusted** computer that is next to them but on **another network** (the dotted node of §20.9.3), so that computer can join it. Nothing here goes through §8's TLS line: the two computers are not on one network, so there is no line. The bytes travel over the radio of §20 and are protected by this section's own encryption. **Files never travel over Bluetooth**; only this one share does, and only after both people pressed.

### 21.1 The channel

1. **Only for** a computer that the sharer trusts (§14) **and** that is shown "On another network" (§20.9.3). Never for a stranger, a blocked computer, or a computer on this network (use files and a note there). A computer may take part in at most one share with the same computer at a time.
2. **The radio carries bytes only.** A *link* is a two-way ordered byte stream between two computers that heard each other's advertisement (§20.2). The sharer is the **initiator** and picks the computer by resolving the heard advertisement to the ID it trusts (§20.3.4); the other side is the **responder**. Everything that follows is on the link; the link itself is not trusted and may garble, drop or replay.
3. **What carries it (Mac):** GATT. The responder runs a peripheral with one service, UUID `5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D14`, and two characteristics: UUID `5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D15`, property **write (with response)**, written by the initiator, and UUID `5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D16`, property **notify**, notified by the responder. **Neither has an encryption property or permission and nothing needs system pairing**: the channel's own encryption is the protection, so a passer-by may connect and learns nothing beyond the advertisement. The initiator connects as a central, discovers them, subscribes to the second, and writes to the first. A piece is at most the radio's own limit for one write / notification (never more than the negotiated length; 20 bytes if nothing is known); **the frame reader reassembles by length (§21.2), so pieces have no meaning**. A link ends when the connection ends or either side closes it. **Why GATT and not L2CAP:** a CoreBluetooth L2CAP channel needs a PSM that the other side published (a characteristic read first) and Windows apps cannot open it at all; GATT exists on both systems. **L2CAP stays a documented later option** (a faster stream, no chunking): it can be added next to GATT once Windows can open such a channel, with the same bytes and the same handshake above it; nothing in §21.2 onward would change. A Windows app uses `GattServiceProvider` / `GattLocalCharacteristic` and `BluetoothLEDevice` with the same UUIDs. The Mac's real GATT class cannot be exercised without the Bluetooth question; it is a hand check on two spare Macs.
4. **A computer that does not run NB14, or cannot be reached**, never receives anything: the connect fails, the sharer reads "Couldn’t open a Bluetooth connection to OFFICE-PC." and nothing was sent (the password was never read from the sheet into the channel).

5. **The responder exists only while it shows itself.** Its GATT service is published only while the Bluetooth switch is on **and** §16's visibility lets this computer be seen (not "Nobody"); it is removed when either stops, and a link that was up ends. A link that comes while that is not so is closed unanswered.
6. **One share to receive at a time**, and a computer nobody proved yet holds that place only for **10 seconds**: a link whose handshake is not finished by then is closed, and nothing was shown, notified or kept for it. A second link while one is held is closed unanswered. A link whose handshake names a computer that is not trusted, is blocked or is not the one expected is closed at once, before anything else is answered. Writes from a computer that has not finished the handshake are counted against the 256 bytes of §21.2 and never kept, shown or turned into a notification. After the handshake at most two whole frames are buffered.

### 21.2 Frames

`length (4 bytes, big-endian, = 1 + body size) ‖ type (1) ‖ body`. Types: **1** handshake from the initiator, **2** handshake from the responder, **3** sealed. The body is at most **16 384** bytes; a longer length, a length of 0, an unknown type, or a sealed frame before the handshake is complete closes the channel at once. Until the handshake is done a responder keeps **at most 256 bytes** (one handshake frame is 200); more closes the channel. Nothing is on the link in the clear except these lengths and types and the two handshake bodies (public keys and signatures).

### 21.3 The handshake

Both sides use their **identity key** (§3: P-256) and an **ephemeral P-256 key** made for this channel only. `ID_I`, `ID_R` are the 20-byte IDs (§3.2) of the initiator and responder; `epk` is a 65-byte uncompressed point; a signature is the 64-byte raw `r ‖ s` form of ECDSA-P256-SHA256.

1. **Initiator → responder** (type 1): `ver (1, = 1) ‖ epk_I (65) ‖ idpub_I (65) ‖ sig_I (64)`, with `sig_I` over `"superdrop-share-v1 init" ‖ ID_R ‖ epk_I`. The initiator signs **the ID it expects**, so a signature made for another computer is useless here.
2. **Responder → initiator** (type 2): `ver ‖ epk_R ‖ idpub_R ‖ sig_R`, with `sig_R` over `"superdrop-share-v1 resp" ‖ ID_I ‖ epk_I ‖ epk_R`. The responder first checks that `idpub_I` hashes to the ID it expects (§3.2) and that `sig_I` verifies; **a wrong ID or a bad signature ends the channel at once, nothing is answered**. The initiator checks the same of `idpub_R` against the ID it picked (§3: **the ID it picked is the ID it expects; a key that hashes to another ID is `wrongComputer`** and the channel ends).
3. **Keys.** `shared = ECDH(eph_self, epk_peer).x (32)`; `th = SHA-256("superdrop-share-v1 transcript" ‖ body_1 ‖ body_2)`; `k_i2r = HKDF-SHA256(ikm = shared, salt = th, info = "superdrop-share-v1 i2r", 32)`, `k_r2i` likewise with `"superdrop-share-v1 r2i"`. A different transcript gives different keys, so a man in the middle who changed a byte of either handshake makes the first sealed frame fail.
4. **Sealed frames** (type 3): AES-256-GCM, key by direction, nonce = `00 00 00 00 ‖ counter (8, big-endian)`, **the counter is implicit** (each side counts the frames it sent and received; the first sealed frame of each direction is 0), AAD = `03 ‖ direction (1 = initiator to responder, 2 = responder to initiator) ‖ counter (8)`, tag 16 bytes at the end of the body. A frame that fails to open, or arrives out of order, twice, or after one that was lost, fails to open (its counter is not the one expected): **replay, reorder and truncation are refused and end the channel**. The key of a direction is never used past 2^32 frames (a share uses fewer than 20).

### 21.4 What a sealed frame holds

A plain text starting with `{` is a JSON message (UTF-8, at most 4 KiB); one starting with byte `01` is the **secret** (the only binary one, so that the password is never in a text a logger could print).

| `t` | Direction | Fields |
|---|---|---|
| `wifioffer` | sharer → joiner, first | `v` = 1, `ssid`, `sec` = `personal` or `open`, `portal` (bool, optional) |
| `pair` / `pairnonce` / `pairopen` / `pairmatch` | as §14.3 | exactly §14's messages, same fields; the sharer is the initiator |
| secret (`01`) | sharer → joiner, **only after both pressed** | `01 ‖ security (1: 0 open, 1 personal) ‖ flags (1: bit 0 = login page, the rest 0) ‖ ssid length (1) ‖ ssid ‖ password length (2, big-endian) ‖ password` (the password is 0 bytes for an open network) |
| `wifiack` | joiner → sharer | none: the secret arrived and is being used |
| `wifijoined` | joiner → sharer | `ok` (bool); when not ok `why`: `wrongPassword`, `notFound`, `outOfRange`, `refused`, `failed` |

**Limits.** SSID: 1 to 32 bytes of UTF-8, no control character. A personal network's password: **8 to 63 bytes of UTF-8 with no control character, or exactly 64 hexadecimal digits** (a raw key). A message that is none of these, or arrives in the wrong state (a secret before both pressed, an offer from the joiner, a second offer), ends the channel and is never acted on. The `portal` flag is **told to the joiner after the join**: "Finish the hotel's login page in your browser." The joiner does not open anything itself.

### 21.5 Security kinds and what each side says

The sharer's computer classifies the network it is on (Mac: `CWInterface.security()`, raw values 0 none, 1 WEP, 2 WPA personal, 3 WPA personal mixed, 4 WPA2 personal, 5 personal, 6 dynamic WEP, 7 WPA enterprise, 8 WPA enterprise mixed, 9 WPA2 enterprise, 10 enterprise, 11 WPA3 personal, 12 WPA3 enterprise, 13 WPA3 transition, 14 OWE, 15 OWE transition, anything else unknown). Then:

| Class | Raw values | What happens |
|---|---|---|
| **personal** | 1 to 6, 11, 13 | the person types the password; it may be shared |
| **open** | 0, 14, 15 | nothing but the name is shared; no password is asked |
| **enterprise** | 7 to 10, 12 | the sheet says **"This Wi-Fi uses a personal login, so it can't be shared."**, asks nothing, opens no channel, ends |
| **unknown** | the rest | the person chooses personal or open |

### 21.6 The order that keeps the password safe

1. The sharer fills the sheet (§21.7), presses **Share**. The channel is opened (§21.1), the handshake runs (§21.3), the offer goes first.
2. The **same six digits** appear on both screens: NB7's commitment / nonce / reveal (§14.3) and NB7's code (§14.4), computed over this channel with `ID_I` = the sharer and `ID_R` = the joiner. The sharer presses **They match**; the joiner reads "Maya's MacBook Pro wants to share the Wi-Fi “Home”. Code 482 913." and presses **Join** or **Not Now** (a notification with those two buttons when the app is in the background, NB3's way, **never containing the password**).
3. **The secret leaves the sharer only when both pressed** (NB7's pairing result "trusted"). Before that, the password is in the sharer's memory and nowhere else.
4. Anything else — either person says no, the codes do not match, 2 minutes pass, the channel breaks, the handshake fails, a message arrives out of order — ends the share and **both sides read "The password was not sent."**
5. The joiner answers `wifiack` as soon as the secret opens, joins, then sends `wifijoined`. The **sharer wipes its copy** when the acknowledgement arrives (or when the share ends, whichever comes first). If the join fails the joiner reads why ("The password is wrong.", "The network “Home” was not found.", "The network is out of range.") and the sharer reads "ANNA-MBP couldn't join “Home”: …". If the channel breaks **after** the secret was sent and no acknowledgement arrived, the sharer says "The password was sent, but ANNA-MBP did not confirm it." — the one case where the sender cannot say it was not sent.
6. A join happens **only** because the person pressed Join. The joiner keeps nothing of the password beyond what the system does when it joins; it is wiped as soon as the join call returns.

### 21.7 The sharer's sheet

1. One sentence before anything is read: **"To fill in your Wi-Fi name, macOS asks for Location access."** with **Continue** and **Type the Name Myself**. Only **Continue** may read the name (§21.8); if Location is refused or unavailable the person types it.
2. The password field is typed by the person: **the app never reads a saved Wi-Fi password** from the Keychain or from the system. It is a secure field; its shape is checked (§21.4) before **Share** is enabled, and the reason is written under it.
3. **"This Wi-Fi has a login page (a hotel or café)"** sets `portal`.
4. **"Remember in the Keychain"** is **off by default**, shown only when the app's store is the Keychain (a build signed with a Team ID); never a file. Nothing else keeps the password anywhere; a build without the Keychain never shows the option.
5. Always shown: **"ANNA-MBP will keep this password until you change it. For visitors, share a guest Wi-Fi."**

### 21.8 What the Mac needs (measured from the SDK headers, never by probing)

- **The joining computer's own Location reason.** Looking for a network by its name may need Location (hand check, below). So before it asks, the joining computer shows the same kind of one sentence as the sharer: **"To look for this Wi-Fi by its name, macOS asks for Location access."** with **Continue** and **Not Now**; only **Continue** asks macOS, and only when the answer was never given. If the join then fails while Location is off, the words say so plainly: "Location access is off for Super Explorer, so macOS may not let it look for Wi-Fi networks. You can turn it on in System Settings ▸ Privacy & Security ▸ Location Services, then ask to share again." The password stays in memory until the join is over either way.

- **Reading the name** — `CWWiFiClient.shared().interface()?.ssid()` returns `nil` without Location authorization; the app's `Info.plist` therefore holds `NSLocationWhenInUseUsageDescription` and `NSLocationUsageDescription`, and the question is raised **only** by the person's Continue. A refusal is a normal result (the person types the name). **The app requests the minimum**: one `CLLocationManager.requestWhenInUseAuthorization` and a read of the name; no location is ever read.
- **Joining** — `CWInterface.associateToNetwork(_:password:)` (blocking, so off the main thread) on a `CWNetwork` that `scanForNetworks(withName:)` returned. The header documents no entitlement and no administrator password for it; whether a by-name scan works on macOS 27 without Location and whether the join asks the person for anything is **not documented and is a hand check** (the app tells the person what happened if it does). The error codes the app maps: `kCWAssociationDeniedErr` (-3909) and `kCWChallengeFailureErr` (-3912) → wrong password; `kCWSupplicantTimeoutErr` (-3925) and `kCWTimeoutErr` (-3905) → out of range; a scan that finds nothing → not found; `kCWOperationNotPermittedErr` (-3930) → refused; the rest → failed.
- **Windows** reads the name with `WlanQueryInterface` (`wlan_intf_opcode_current_connection`; it asks for Location in some builds) and the security with the `WLAN_AVAILABLE_NETWORK` `dot11DefaultAuthAlgorithm` (RSNA/PSK = personal; RSNA = enterprise; open); joins with `WlanSetProfile` + `WlanConnect` using a `WLAN_profile` XML in the user's own profile list with `<keyType>passPhrase</keyType><protected>false</protected>`; remembers nothing but that profile (Windows keeps it, protected, in its own store). A Windows app's remember option is the **Credential Manager** (`CredWrite`, type generic), never a file. Windows is rule book only here.

### 21.9 What is never written

The password is never in a log, a history, a notification, a test state, a crash report, a settings file or the user-data folder. The test state says `passwordSent: true / false` and the SSID, never the password or its length. **The history (§18.4) records nothing for a share**: a file list is evidence of what moved; a password is not "a file" and a line saying a Wi-Fi was shared helps nobody except the next person at the keyboard. The secret type has no readable description and a log line that names it prints "redacted".

### 21.10 Samples

`samples/share.json`, made by `samples/make_share.py` (pure Python, no code shared with the Mac app: P-256, ECDSA with a fixed nonce, AES-256-GCM, HKDF-SHA256 are all written in the script): the domain strings; two complete handshakes (private keys, both frames, the transcript hash and both direction keys); sealed frames (counters 0, 1, 2 in both directions, tampered and shifted); the pairing code over this channel; the offer, acknowledgement, joined and secret messages byte by byte; 18 password cases, 8 SSID cases, 17 security cases. A reader passes when it reproduces every value. A Windows app must pass them too.

## 22. The map is ready before it is opened (NB15)

*Added by NB15. Nothing in §1–§21 changes meaning. It says what the login helper (NB3b) does for Bluetooth and the map while the app is closed. A computer that did not turn both switches of §22.1 on never creates a Bluetooth object in the helper, never advertises from it and never scans from it.*

### 22.1 One question, one switch

1. **No new switch.** The helper does the Bluetooth work while the app is closed exactly when **both** are on: *Receive files when Super Explorer is closed* (NB3b) and *Use Bluetooth to arrange the map* (§20.1). Either one off: nothing runs while the app is closed.
2. **One offer.** A person with Bluetooth on and the background switch off gets **one** dismissible line on the map: "Keep the map ready while Super Explorer is closed?" with "A small helper receives files and keeps Bluetooth watch." **Turn On** is NB3b's own path (register the login item; an approval line when the system asks). Answered or dismissed once, it never returns. While Bluetooth is on this line replaces NB3b's own line (the person is asked one question, not two).
3. **Turning either off stops the helper's radio at once** (under a second: NB3b's hand-over signal), and removes its cache (§22.4).

### 22.2 What the helper does with the radio

1. **It acts only while the app's lock is free** (§22.6) and the Mac is awake.
2. **It advertises** the token of §20.3 by the same rules as the app: visibility of the network (§16) decides — *Nobody*: no advertisement; *Only computers I trust*: only what §20.3.7 lets be sent then; *Everyone*: as the app. The token it advertises comes from the window (§22.3).
3. **It listens in bursts: 2 s in every 30 s** (`burst` = 2 s, `period` = 30 s; 6.7 % of the time, about one fifteenth of continuous scanning). Why: every visible computer advertises about once a second, so 2 s hears each of them; the cache is at most one period behind the room, inside the 60 s of §22.5; and the radio, which a laptop shares with Wi-Fi, is quiet for 28 s of every 30. A Windows helper may use any numbers that keep the radio use at or under that share.
4. **It resolves tokens of trusted computers only** (§20.3.4 (a) with the tokens of the window). Anything else is a stranger: counted for the test state, never kept by identity and never written to a file.
5. **No extra Bonjour browse per burst.** The helper's transport already browses continuously while it is active (NB3b); a second browse would wake the Wi-Fi radio for nothing.
6. **Sleep.** Nothing is sent or heard while the computer sleeps; the radio stops before sleep and the bursts start again after wake (the Mac: the workspace's will-sleep / did-wake notifications).
7. **It only watches and receives.** It does not pair, does not answer the share channel of §21 (a request gets no answer), has no layout, and posts no notification about computers coming or going.

### 22.3 How the helper gets the tokens (the signal window)

1. The app writes `<user data>/superdrop/signal-window.json` **only while both switches of §22.1 are on**, and deletes it as soon as either goes off or Super Drop stops for good. It is written at launch, before the app releases its lock at quit, and on every trust change, Stop Trusting, Block and rotation; a row of a computer that is no longer trusted is gone within 1 s. Atomic replace, mode 0600 in a folder of mode 0700.
2. Content: `{version: 1, written, from, own, computers}` — `from` the first epoch (the epoch before now), `own` and each trusted computer's row a hex string of **289 tokens of 12 bytes** (the advertised part of §20.3.3), at most **64** computers. No S, no held key, no name.
3. The helper reads **only** this file (a link, another owner's file, more than 1 MiB, damage, another version, a missing own row, an epoch outside the horizon: all *no Bluetooth* — it never invents a token and says so in its cache and test state). Once the horizon is used up the helper has no Bluetooth until the app writes a new window (the app refreshes it every 6 hours while it runs, at launch and at quit).

### 22.4 The helper's cache

1. The helper writes `<user data>/superdrop/helper-cache.json` (its own file: two processes never write one JSON file; the app only reads it). `{version: 1, written, noBluetooth?, entries[]}`, at most **64 entries and 64 KiB**, atomic replace, a damaged or foreign-version file is nothing.
2. An entry: the ID text, name, system, model, colour, the **source** (`network` or `bluetooth`), the last-seen time, the road kind, the last measured distance and the number of samples behind it, `trusted`. **Only trusted computers are kept**; a stranger's token or identity is never written. Written at most once a second.
3. The cache is deleted when the background switch or Bluetooth goes off.

### 22.5 The app reads it: the map is ready

1. At start (and when it takes over from the helper) the app reads the cache **before** its own discovery answers. A computer **seen within 60 s** is drawn at once as if the network had just said so; an older trusted one is drawn **grey with "last seen"** (§17.4); older and not trusted: not drawn. The app's own discovery then confirms, updates or greys each one. §20's layout starts from the cached distances.
2. **A cached computer is for drawing only.** Nothing is ever sent to it before a live endpoint exists and the line has passed §8's check. *Send Files…* waits up to 8 s for the live endpoint; if none comes the sender says "“NAME” isn't answering right now." and nothing is sent.
3. "Send with Super Drop" (§18) lists the cached computers because it reads the same peers.

### 22.6 Hand-over

App and helper never use the radio at the same time. The helper stops advertising and scanning, lets the radio object go and writes its cache — **then** releases its lock; the app waits up to 3 s for it (NB3b's `announcing.lock` / `helper.lock`, unchanged) before it advertises or scans. At quit the app stops its radio **before** it releases its lock. A helper whose bundle is not the one on disk any more quits as in NB3b.

### 22.7 What the system asks

The helper is its own program for the system. It needs the Bluetooth usage string in its Info.plist and, signed with a Developer ID, the Bluetooth entitlement, and has **no** Location key or entitlement (§21 is the app's). The system may therefore ask for Bluetooth a second time, for the helper; the offer and the Settings line say "macOS may ask once more, for Super Drop." before Turn On. The helper makes no Bluetooth object until both switches are on and the app is closed.

### 22.8 What a Windows app must do

Run the same duty cycle (§22.2.3), advertise only from a window the app wrote (§22.3), keep a cache by §22.4, and hand over by §22.6 (a tray helper). A Windows helper whose adapter cannot advertise listens only; it never advertises a made-up token.

### 22.9 Samples

No new sample file in NB15: the window and the cache are local files, not wire formats. The tokens inside the window are §20's (`samples/signal.json`).

## 23. Far computers: seen and asked through others (NB16)

NB13 shows computers this one hears. NB16 adds computers it does **not** hear: a computer that keeps a Bluetooth watch (the app while it is open, the login helper while it is closed, §22) tells its neighbours what it hears, and a far computer the person **trusts** is drawn with the line "Reached through …", can be asked a question, and answers it. **Nothing but small messages travels over Bluetooth, files never do** (§23.8: the transfer runs on the ordinary line of §8, over a network).

### 23.1 What the person sees

1. A far computer appears on the map **only when it is a computer this Mac trusts**, resolved from a passed-on token by §20's resolver (same epochs). Its subtitle reads **"Reached through OFFICE-PC"** (the relay's name when that computer is trusted or visible on the map, else **"Reached through another computer"**). Strangers are counted (`strangersFar`) and never drawn.
2. The place of a far computer comes from the distances passed on (§23.10); hand placements and anchors (§20.7) hold as before.
3. **Send Files…** works as for any computer: the network is used when there is one (§23.8); otherwise the question goes sealed through the computers in between.
4. **The computer in between is never disturbed**: no card, notification, badge, sound or window; it stores only counts and the duplicate-check set (§23.7).
5. When the last path goes the far computer turns **grey with "last seen"** (§17) once its entries have expired (60 s), unless another computer passes it on: then the line reads "Reached through <other>".
6. **Settings ▸ Super Drop ▸ "Help pass signals on"** (§23.11).

### 23.2 The envelope

An envelope is `header (37 bytes) ‖ sealed`. All integers are big-endian. A relay reads **only the header**.

| bytes | field | meaning |
|---|---|---|
| 1 | `version` | 1 |
| 1 | `type` | 1 question, 2 answer |
| 16 | `number` | random, new for every message |
| 1 | `hops` | transmissions that remain: 2 at the sender (so at most 3 transmissions, §23.3) |
| 4 | `expiry` | seconds since 1970: the sent time + 30 |
| 12 | `recipient` | the recipient's current token (§20.2.1, the 12 bytes after the magic) |
| 2 | `sealedLength` | length of `sealed` |

`sealed = epk (65, X9.63) ‖ ciphertext ‖ tag (16)`. The whole envelope is at most **2048 bytes**; `sealedLength` must be at least 81 and must fill the bytes exactly; a `hops` above 2, an unknown version or type, or a length that does not match is malformed and dropped, never partly read.

### 23.3 Limits (the numbers chosen)

* **≤ 3 steps** (transmissions, the sender's own included): `hops` starts at 2 and each pass lowers it by one; a relay that finds 0 does not pass it on. `hops` is **not** authenticated (relays change it); everything else in the header is.
* **30 s of life** counted from the sent time; a relay drops an envelope whose expiry is past or more than 35 s (life + 5 s clock skew) ahead of its own clock.
* **Duplicates:** a relay keeps the last **512** message numbers for **60 s** and drops a number it has seen, whether it was for it or not.
* **Rates** (a sliding minute): at most **6** envelopes passed on per recipient token, **30** in all, and **12** of this computer's own sends.
* **At most 3** short passing connections at a time (§23.6).
* The receiver keeps the last **256** opened numbers for **120 s** (more than life + skew) and refuses a second opening of one (**replay**).
* A one-time ticket (§23.8) lives **120 s**; at most **16** are kept.

### 23.4 Sealing (key schedule)

The sender seals to the recipient's identity key `R` (65 bytes, §14.12) with a **new ephemeral P-256 key** `e` for every message:

1. `Z = ECDH(e, R)` (the x coordinate, 32 bytes).
2. `salt = SHA-256("superdrop-passon-v1 salt" ‖ epk ‖ R)`.
3. `okm = HKDF-SHA256(ikm = Z, salt, info = "superdrop-passon-v1 key", L = 44)`; `key = okm[0..<32]`, `nonce = okm[32..<44]`. The ephemeral key is new for every message, so the pair is used once.
4. `AES-256-GCM(key, nonce, plaintext = inner, aad = version ‖ type ‖ number ‖ expiry ‖ recipient)` (the header without `hops` and the length). The result is `ciphertext ‖ tag`.

`inner = message ‖ signature (64)`; the signature is raw ECDSA P-256 (r ‖ s) by the sender's identity key over `"superdrop-passon-v1 sig" ‖ type ‖ number ‖ ID of the recipient (20 bytes) ‖ message`. The receiver opens with its identity key, checks the signature against the key **inside** the message, checks that this key hashes to the sender ID it names, and that `expiry = sent + 30`, `sent` is not more than 5 s ahead of its clock and the envelope is not past its expiry. Every failure to open is the same answer (`decryptFailed`): the receiver never tells a tampered envelope from one meant for another computer. A relay **never** tries to open an envelope: only the computer whose own token is the `recipient` does (the token is resolved against its own epochs, §20.2).

### 23.5 The question

`message = identityKey (65) ‖ sent (4) ‖ reply (12) ‖ port (2) ‖ n (1) ‖ n × (kind (1, 4 or 6) ‖ address (4 or 16)) ‖ files (4) ‖ totalBytes (8) ‖ textLen (1) ‖ text ‖ nameLen (1) ‖ name`.
`reply` is the token the sender advertises now (the answer is addressed to it); at most 4 addresses (the sender's own, as §12-style numbers: loopback never leaves a Mac), `text` ≤ 120 bytes (the summary line of §9.3), `name` ≤ 63 bytes (§2.2). Everything is cut and cleaned as for a direct offer (§5).

### 23.6 The answer, and the links that carry it

`message = identityKey (65) ‖ sent (4) ‖ question (16, the number it answers) ‖ verdict (1: 1 accept, 2 decline, 3 no road) ‖ ticket (16, all zero unless accept) ‖ port (2) ‖ n (1) ‖ addresses as in §23.5`. The sender accepts an answer only for a question it sent, from the computer it asked, before that question expired.

**Passing happens over short Bluetooth links.** A link carries exactly **one frame**, NB14's frame (`length (4, = 1 + body) ‖ type (1) ‖ body`) with its own type: **0x10 an envelope, 0x11 a "who is near" message** (§23.10; NB14 uses 1, 2 and 3). Why NB14's link seam and not a second one: the radio, the pairing-free connection and the 256-byte pre-handshake cap already exist there; a computer that listens for NB14 listens for this, and a **dispatcher reads the first frame's type** before anything else: 0x10 or 0x11 is this protocol, any other first byte goes to NB14 exactly as before with every byte read so far handed on, an unknown or oversized first frame closes the link, a link that says nothing for **10 s** (NB14's handshake time) is cut, **only one link that has not yet shown its first frame is held at a time** (a second one is turned away unanswered, exactly as §21.3 turns a second central away) — **but a holder that has been silent for half the cut-off (5 s) is evicted by the next arrival** (`SuperDropPassOnLink.Admission`): a real computer writes its first frame the moment it is connected, so a silent passer-by that reconnects every 10 s delays a real link by at most 5 s and can never hold the channel against two arrivals in a row (it counts as a silent link cut), and nothing after the one frame is read. A relay opens a link only to a computer it hears directly, **one at a time per envelope and a few at a time in all (3)**, and **only when the next computer has no direct network line that the relay knows of** (when it does, the envelope is handed over directly to the address the relay knows; otherwise to the nearest neighbour that is not the one it came from, or to nobody when there is none).

### 23.7 What a relay does

For each envelope heard, in this order: bytes valid (§23.2) → time (§23.3) → duplicate → is the `recipient` one of my own current tokens (then open it, §23.4, and treat it by §23.9) → is "Help pass signals on" on and this network not Nobody (§16) → hops left → anyone to pass it to → rate. Every refusal is counted in a bucket of its own; **a relay stores only the numbers it has seen** and counts; no content, no token, no address. A relay never answers, never asks and never shows anything.

**The login helper passes on too** (§22), by the same rules, with these differences: it passes only while "Help pass signals on" **and both of NB15's switches** are on, **stops at once** when any goes off and while the Mac sleeps; it holds no key and no S, resolves nothing but the tokens of its signal window, and **never opens an envelope that is not addressed to its own Mac**. **An envelope addressed to the Mac the helper runs on, while the app is closed, is not answered**: opening it needs the identity key, which the helper never holds. It is counted (`envelopesForThisMac`) and the sender reads the one-sentence "no answer" outcome of §23.8; the person sees the question the next time they open the app only if the sender sends again.

**A stranger flooding one recipient token (review).** A token is in the clear on the air, and nobody can check an envelope's seal but its recipient, so a stranger in radio range can make envelopes for a token it has heard, with fresh numbers, as fast as the radio carries them. What that costs, and what it cannot do: (1) at each relay in its range it can use up that token's **6-per-minute** pass budget (and, with many tokens, the relay's **30-per-minute** total), so a real question for that token is dropped by *that relay* for up to a minute at a time — the cost is a delay or a "no answer" for far asking, never a wrong answer; (2) it reaches no relay out of its radio range, and a token lives only for its signal window (NB15 §20, §22.3), so the flood ends with the window; (3) it never limits the recipient: a computer in range of the sender, or a relay that has not been flooded, still delivers, and the recipient's own opening of envelopes is not counted against any relay budget; (4) a forged envelope never opens (the seal and the signature are checked, §23.4), so it creates no card, no notification and no badge, and the admitter (§14, §16) still runs before anything is shown; (5) the stranger's source is never in the clear, so no computer can be blamed or blocked for it — the only remedy is rotating one's own secret (Stop Trusting and Block do that, §20.3.6). A computer that wants far asking to survive a flood has no other tool, by design: **far asking is best effort**, a direct line and the network stay the dependable way.

### 23.8 Sending: network first, the sealed question, the ticket

**The route** for Send Files… to a computer that is not found by the network (§1) or typed (§19): (1) it is on the map by the network or was typed → the ordinary line of §8, **nothing is passed on**; (2) it is a far computer this Mac trusts, **with a stored key** (§14.12), reached through someone, and "Help pass signals on" is on here → a sealed question (§23.2–§23.5); (3) otherwise → "“NAME” can’t be reached right now." and nothing is sent. A sender with no stored key for the computer says exactly that and writes "no key stored" as the reason in its test state.

**The far computer** opens the envelope and runs **the same admitter as a direct question**: a block, §16's mode, §14.8's limits, answered as in §14 (a blocked sender is never told; a limited one is refused without a card). Then the ordinary question card and notification (NB3) are shown. A blocked computer's old token is dead anyway: blocking turns the receiver's own signal key over (§22), so it can no longer be resolved at all.

**On Accept** the far computer tries to reach the sender over a network with the addresses from §23.5 and the port; if a road exists it makes a **one-time ticket** (16 random bytes bound to the sender ID and the digest `SHA-256("superdrop-ticket-1" ‖ items (4) ‖ totalBytes (8))`), answers `accept` with the ticket and its own addresses and port (sealed, back through the same relays), and the **sender connects over the ordinary TLS line (§8) and presents the ticket as the offer's `tkt` field** (32 lower-case hex characters). The receiver spends the ticket (once, same sender, same digest, within 120 s) and **does not ask the question again**; any other `tkt` is ignored and the ordinary card is shown. **If no road exists** it answers `noRoad` and both people read one sentence:

* the sender: "There’s no network between this Mac and Studio iMac, so nothing was sent."
* the far computer: "There’s no network between this Mac and ANNA-MBP, so nothing was sent."

(The apostrophe is U+2019; "Mac" is "PC" on Windows. Nothing is sent over Bluetooth in place of a network.) A decline travels back sealed as `decline`; the sender's row reads Declined as for a direct question.

**Urgent envelopes are queued:** when the passing links are all in use, a question or an answer waits (at most 8) and is passed when one is free; "who is near" messages (§23.10) are never queued and are dropped when no link is free.

### 23.9 Who is a far computer

A computer is far when a "who is near" message (§23.10) names a token (an entry's `a` or `b`) that this computer resolves, with §20's resolver, to the **ID of a trusted computer** and that this computer does not hear itself. Everything else is a stranger: counted, never drawn, never asked. A resolved far computer has a path as long as an entry about it is younger than 60 s; when none is, it turns grey (§17).

### 23.10 "Who is near" and the layout

A computer with a watch sends, every **15 s** and to the neighbours it hears (never queued), `version (1) = 1 ‖ type (1) = 3 ‖ from (12) ‖ count (1) ‖ count × (a (12) ‖ b (12) ‖ decimetres (2) ‖ age (1))`, at most **24** entries (15 + 24 × 27 = 663 bytes), in frames of type 0x11. Entries: its own measurements (`a` = its token, `b` = the token it heard, the NB13 distance in decimetres, `age` 0) and entries it learned that have `age + 1 ≤ 2`, each passed on with `age + 1`; a pair already named keeps its lowest age; entries about the sender are not repeated. **No name, no key, no ID and no signal key ever travels.** A computer keeps the newest message of each sender (at most 64 senders) and drops one after 60 s.

**The layout** (§20.6): an entry's distance becomes an extra edge between the two points; its weight is the NB13 weight times **0.5^(steps − 1)** where `steps = age + 1`, so a distance heard directly counts fully, one through one computer half, through two a quarter. Points are the trusted computers this Mac hears or resolves; hand placements and anchors are honoured as in §20.7. A far computer with no edge to any computer on the map is not placed.

### 23.11 "Help pass signals on"

Settings ▸ Super Drop. **On by default only for a person who already turned on both of NB15's switches (the background helper and Bluetooth)**; the person's own choice wins from the first click and is kept (`help` in `superdrop-passon`). Off: this computer passes nothing for others and answers nothing it was not asked (it can still **send** its own questions through others, since that is a thing the person does). With no helper or no Bluetooth the row is dimmed with the reason. Turning it off stops passing at once, in the app and in the helper (the helper re-reads the same file with every look it takes, §22.2). **NB9 "Nobody" on the current network passes nothing and sends nothing.** Passing on creates **no trust**.

### 23.12 What a Windows app must do

Parse and relay by §23.2, §23.3 and §23.7 with the same numbers, seal and open by §23.4 (the vectors are in `samples/passon.json`), present the far computer by §23.9, send by §23.8 (network first, the ticket, the two sentences), and run the layout of §23.10. Nothing is relayed to a connection that is not a link of §23.6.

### 23.13 Samples

`samples/passon.json`, made by `samples/make_passon.py`, an implementation that shares no code with the Mac app (pure Python with only hashlib, hmac and json: P-256, HKDF, AES-GCM and ECDSA written out): the constants; five complete envelopes (the sender's key, the recipient's key, the ephemeral key, `Z`, salt, key and nonce, the inner message, the signature, the final bytes); the same envelope after two passes (only `hops` changes, nothing else); three "who is near" messages; and twelve relay cases (header bytes + clock + state → drop reason or pass or open). A reader must produce every byte and every decision.

