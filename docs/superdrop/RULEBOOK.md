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

**Status of this version (NB1):** a computer finds and shows the others. Nothing is sent. §6 says what the hello is NOT.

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
4. **Port**: the port of the listener that is announced. NB1 announces it and refuses every connection that arrives; NB2 answers on it
   with TLS. A reader MUST NOT connect to it yet: this version of the protocol has no conversation on it.
5. **Interfaces.** An app announces and browses on the networks the computer is on. It MUST NOT use peer-to-peer / AWDL interfaces
   (on the Mac: `includePeerToPeer = false`).
6. **Leaving.** A computer that quits MUST withdraw its service (the system does it when the process ends; a clean quit sends the mDNS
   goodbye). A reader removes a computer from its map **when the service is removed** — not when a timer runs out. (Greying a computer that
   disappeared without a goodbye is a later story, NB10, and adds to this section.)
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

An app MUST write the keys in this order: `v`, `id`, `n`, `os`, `md` (md only when there is one). A reader MUST NOT depend on the order.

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
quitting the app. (Later stories add a switch and "visible to contacts only".)

---

*Sections 8 on are added by later stories: connecting (NB2), accepting and refusing (NB3…), keeping a computer on the map when it
vanishes without saying goodbye (NB10).*
