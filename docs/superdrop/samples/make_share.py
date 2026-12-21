#!/usr/bin/env python3
"""Writes share.json: the vectors of the Wi-Fi sharing section (rule book section 21), from an implementation that shares no code
(and no library) with the Swift one: P-256, ECDSA with a fixed nonce, ECDH, HKDF-SHA256 and AES-256-GCM are written out here in pure Python.
Run: python3 make_share.py > share.json
Both apps (Mac, Windows) must produce exactly these outputs: the two handshake bodies, the signatures, the shared secret, the transcript hash,
the two traffic keys, the sealed frames, the six-digit code, the password-shape and security cases, the binary Wi-Fi message and the words."""
import hashlib, hmac, json

# ---------------------------------------------------------------- P-256
P = 0xFFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF
A = P - 3
B = 0x5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B
N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
G = (0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296,
     0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5)


def inv(x, m):
    return pow(x, -1, m)


def add(p1, p2):
    if p1 is None:
        return p2
    if p2 is None:
        return p1
    (x1, y1), (x2, y2) = p1, p2
    if x1 == x2 and (y1 + y2) % P == 0:
        return None
    if p1 == p2:
        s = (3 * x1 * x1 + A) * inv(2 * y1, P) % P
    else:
        s = (y2 - y1) * inv(x2 - x1, P) % P
    x3 = (s * s - x1 - x2) % P
    return (x3, (s * (x1 - x3) - y1) % P)


def mul(k, point=G):
    result, addend = None, point
    while k:
        if k & 1:
            result = add(result, addend)
        addend = add(addend, addend)
        k >>= 1
    return result


def x963(point):
    return b"\x04" + point[0].to_bytes(32, "big") + point[1].to_bytes(32, "big")


def on_curve(point):
    x, y = point
    return (y * y - (x * x * x + A * x + B)) % P == 0


def ecdh(scalar, public):
    return mul(scalar, public)[0].to_bytes(32, "big")


def sign(scalar, message, k):
    """ECDSA over SHA-256(message) with a FIXED nonce k (a vector must be repeatable; the Swift side only VERIFIES it). Returns r || s, 64 bytes."""
    e = int.from_bytes(hashlib.sha256(message).digest(), "big")
    r = mul(k)[0] % N
    s = inv(k, N) * (e + r * scalar) % N
    assert r and s
    return r.to_bytes(32, "big") + s.to_bytes(32, "big")


def verify(public, message, sig):
    r, s = int.from_bytes(sig[:32], "big"), int.from_bytes(sig[32:], "big")
    if not (0 < r < N and 0 < s < N):
        return False
    e = int.from_bytes(hashlib.sha256(message).digest(), "big")
    w = inv(s, N)
    point = add(mul(e * w % N), mul(r * w % N, public))
    return point is not None and point[0] % N == r


# ---------------------------------------------------------------- HKDF (RFC 5869) and AES-256-GCM
def hkdf(ikm, salt, info, length):
    prk = hmac.new(salt, ikm, hashlib.sha256).digest()
    out, block, counter = b"", b"", 1
    while len(out) < length:
        block = hmac.new(prk, block + info + bytes([counter]), hashlib.sha256).digest()
        out += block
        counter += 1
    return out[:length]


SBOX = []


def build_sbox():
    # the AES S-box from its definition (inverse in GF(2^8), then the affine map)
    def gmul(a, b):
        r = 0
        while b:
            if b & 1:
                r ^= a
            a = ((a << 1) ^ 0x11B) if a & 0x80 else a << 1
            b >>= 1
        return r & 0xFF
    for x in range(256):
        inverse = 0 if x == 0 else next(y for y in range(1, 256) if gmul(x, y) == 1)
        s = inverse
        for shift in range(1, 5):
            s ^= ((inverse << shift) | (inverse >> (8 - shift))) & 0xFF
        SBOX.append(s ^ 0x63)


build_sbox()


def xtime(a):
    return ((a << 1) ^ 0x11B) & 0xFF if a & 0x80 else a << 1


def expand_key(key):
    words = [list(key[i:i + 4]) for i in range(0, len(key), 4)]
    nk = len(words)
    rounds = nk + 6
    rcon = 1
    for i in range(nk, 4 * (rounds + 1)):
        word = list(words[i - 1])
        if i % nk == 0:
            word = word[1:] + word[:1]
            word = [SBOX[b] for b in word]
            word[0] ^= rcon
            rcon = xtime(rcon)
        elif nk > 6 and i % nk == 4:
            word = [SBOX[b] for b in word]
        words.append([words[i - nk][j] ^ word[j] for j in range(4)])
    return [sum(words[4 * r:4 * r + 4], []) for r in range(rounds + 1)]


def aes_block(round_keys, block):
    state = [block[i] ^ round_keys[0][i] for i in range(16)]
    rounds = len(round_keys) - 1
    for r in range(1, rounds + 1):
        state = [SBOX[b] for b in state]
        state = [state[(i + 4 * (i % 4)) % 16] for i in range(16)]  # shift rows (column-major state)
        if r != rounds:
            mixed = []
            for c in range(4):
                col = state[4 * c:4 * c + 4]
                t = col[0] ^ col[1] ^ col[2] ^ col[3]
                mixed += [col[i] ^ t ^ xtime(col[i] ^ col[(i + 1) % 4]) for i in range(4)]
            state = mixed
        state = [state[i] ^ round_keys[r][i] for i in range(16)]
    return bytes(state)


def ghash_mul(x, y):
    z, v = 0, y
    for i in range(128):
        if (x >> (127 - i)) & 1:
            z ^= v
        v = (v >> 1) ^ (0xE1 << 120) if v & 1 else v >> 1
    return z


def ghash(h, aad, ct):
    def blocks(data):
        for i in range(0, len(data), 16):
            yield int.from_bytes(data[i:i + 16].ljust(16, b"\0"), "big")
    y = 0
    for block in blocks(aad):
        y = ghash_mul(y ^ block, h)
    for block in blocks(ct):
        y = ghash_mul(y ^ block, h)
    y = ghash_mul(y ^ ((len(aad) * 8) << 64 | len(ct) * 8), h)
    return y


def gcm_seal(key, nonce, plaintext, aad):
    rk = expand_key(key)
    h = int.from_bytes(aes_block(rk, bytes(16)), "big")
    counter = int.from_bytes(nonce + b"\0\0\0\2", "big")
    ct = b""
    for i in range(0, len(plaintext), 16):
        stream = aes_block(rk, counter.to_bytes(16, "big"))
        ct += bytes(a ^ b for a, b in zip(plaintext[i:i + 16], stream))
        counter = (counter & ~0xFFFFFFFF) | ((counter + 1) & 0xFFFFFFFF)
    tag_mask = aes_block(rk, nonce + b"\0\0\0\1")
    tag = (ghash(h, aad, ct) ^ int.from_bytes(tag_mask, "big")).to_bytes(16, "big")
    return ct, tag


# the AES-GCM self-test (NIST gcmEncryptExtIV256, test case 13 of the GCM spec): a wrong implementation stops here
_ct, _tag = gcm_seal(bytes(32), bytes(12), bytes(16), b"")
assert _ct.hex() == "cea7403d4d606b6e074ec5d3baf39d18" and _tag.hex() == "d0d1c8a799996bf0265b98b5d48ab919", "AES-GCM self-test"
# RFC 5869 test case 1
assert hkdf(bytes([0x0B] * 22), bytes(range(13)), bytes(range(0xF0, 0xFA)), 42).hex() == \
    "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865", "HKDF self-test"
assert on_curve(G) and mul(N) is None

# ---------------------------------------------------------------- the protocol (rule book section 21)
VERSION = 1
D_INIT = b"superdrop-share-v1 init"
D_RESP = b"superdrop-share-v1 resp"
D_TRANSCRIPT = b"superdrop-share-v1 transcript"
D_I2R = b"superdrop-share-v1 i2r"
D_R2I = b"superdrop-share-v1 r2i"
TYPE_INIT, TYPE_RESP, TYPE_SEALED = 1, 2, 3
DIR_I2R, DIR_R2I = 1, 2


def sha(*parts):
    h = hashlib.sha256()
    for p in parts:
        h.update(p)
    return h.digest()


def scalar_from(label):
    return int.from_bytes(sha(label.encode()), "big") % (N - 1) + 1


def frame(kind, body):
    return (len(body) + 1).to_bytes(4, "big") + bytes([kind]) + body


def nonce_for(counter):
    return bytes(4) + counter.to_bytes(8, "big")


def aad_for(direction, counter):
    return bytes([TYPE_SEALED, direction]) + counter.to_bytes(8, "big")


def seal(key, direction, counter, plaintext):
    ct, tag = gcm_seal(key, nonce_for(counter), plaintext, aad_for(direction, counter))
    return frame(TYPE_SEALED, ct + tag)


def id_of(public):
    return sha(x963(public))[:20]


B32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"


def id_text(raw):
    bits = "".join(format(b, "08b") for b in raw)
    compact = "".join(B32[int(bits[i:i + 5], 2)] for i in range(0, len(bits), 5))
    return "-".join(compact[i:i + 8] for i in range(0, 32, 8))


def handshake(name, label_i, label_r, wrong_expected=None):
    ident_i, ident_r = scalar_from("identity-" + label_i), scalar_from("identity-" + label_r)
    eph_i, eph_r = scalar_from("ephemeral-" + label_i + "-" + name), scalar_from("ephemeral-" + label_r + "-" + name)
    pub_i, pub_r = mul(ident_i), mul(ident_r)
    epk_i, epk_r = x963(mul(eph_i)), x963(mul(eph_r))
    id_i, id_r = id_of(pub_i), id_of(pub_r)
    sig_i_data = D_INIT + id_r + epk_i
    sig_i = sign(ident_i, sig_i_data, scalar_from("k-init-" + name))
    body_i = bytes([VERSION]) + epk_i + x963(pub_i) + sig_i
    sig_r_data = D_RESP + id_i + epk_i + epk_r
    sig_r = sign(ident_r, sig_r_data, scalar_from("k-resp-" + name))
    body_r = bytes([VERSION]) + epk_r + x963(pub_r) + sig_r
    assert verify(pub_i, sig_i_data, sig_i) and verify(pub_r, sig_r_data, sig_r)
    z = ecdh(eph_i, mul(eph_r))
    assert z == ecdh(eph_r, mul(eph_i))
    transcript = sha(D_TRANSCRIPT, body_i, body_r)
    key_i2r = hkdf(z, transcript, D_I2R, 32)
    key_r2i = hkdf(z, transcript, D_R2I, 32)
    return {
        "name": name,
        "initiator": {"identityScalar": "%064x" % ident_i, "ephemeralScalar": "%064x" % eph_i, "id": id_i.hex(), "idText": id_text(id_i),
                      "identityPublic": x963(pub_i).hex(), "ephemeralPublic": epk_i.hex()},
        "responder": {"identityScalar": "%064x" % ident_r, "ephemeralScalar": "%064x" % eph_r, "id": id_r.hex(), "idText": id_text(id_r),
                      "identityPublic": x963(pub_r).hex(), "ephemeralPublic": epk_r.hex()},
        "initSignedData": sig_i_data.hex(), "initSignature": sig_i.hex(), "initBody": body_i.hex(), "initFrame": frame(TYPE_INIT, body_i).hex(),
        "respSignedData": sig_r_data.hex(), "respSignature": sig_r.hex(), "respBody": body_r.hex(), "respFrame": frame(TYPE_RESP, body_r).hex(),
        "sharedSecret": z.hex(), "transcriptHash": transcript.hex(),
        "keyInitiatorToResponder": key_i2r.hex(), "keyResponderToInitiator": key_r2i.hex(),
    }, key_i2r, key_r2i, id_i, id_r


main, key_i2r, key_r2i, id_i, id_r = handshake("main", "sharer", "joiner")
other = handshake("second", "sharer", "joiner")[0]

# sealed frames: the first three of each direction, one of them over the 16-byte block size
plain_i2r = [b'{"t":"wifioffer","v":1,"ssid":"Home-Fixture","sec":"personal"}', b'{"t":"ping"}', b"x" * 40]
plain_r2i = [b'{"t":"wifiack"}', b'{"t":"wifijoined","ok":true}']
sealed = []
for counter, plaintext in enumerate(plain_i2r):
    sealed.append({"direction": "initiatorToResponder", "counter": counter, "plaintext": plaintext.hex(), "frame": seal(key_i2r, DIR_I2R, counter, plaintext).hex()})
for counter, plaintext in enumerate(plain_r2i):
    sealed.append({"direction": "responderToInitiator", "counter": counter, "plaintext": plaintext.hex(), "frame": seal(key_r2i, DIR_R2I, counter, plaintext).hex()})

# the code over this channel is NB7's code with the sharer as initiator (section 14.4)
CODE_DOMAIN = b"superdrop-pair-v1"
COMMIT_DOMAIN = b"superdrop-pair-commit-v1"
nonce_i, nonce_r = sha(b"share-nonce-i"), sha(b"share-nonce-r")
digest = sha(CODE_DOMAIN, id_i, id_r, nonce_i, nonce_r)
value = int.from_bytes(digest[:4], "big") % 1000000
pairing = {
    "initiatorIDHex": id_i.hex(), "responderIDHex": id_r.hex(),
    "nonceInitiator": nonce_i.hex(), "nonceResponder": nonce_r.hex(),
    "commitment": sha(COMMIT_DOMAIN, id_i, id_r, nonce_i).hex(),
    "code": value, "display": "%03d %03d" % (value // 1000, value % 1000),
}

# the binary Wi-Fi message: 0x01 || security(1) || flags(1) || ssidLen(1) || ssid || pwLen(2 BE) || pw
SEC = {"open": 0, "personal": 1}


def wifi_message(ssid, security, password, portal=False):
    s = ssid.encode()
    pw = password.encode()
    return bytes([1, SEC[security], 1 if portal else 0, len(s)]) + s + len(pw).to_bytes(2, "big") + pw


wifi = []
for ssid, security, password, portal in [
    ("Home-Fixture", "personal", "correct horse battery", False),
    ("Hotel Fixture", "personal", "12345678", True),
    ("Café Fixture ☕", "personal", "0123456789abcdef" * 4, False),
    ("Open-Fixture", "open", "", False),
]:
    message = wifi_message(ssid, security, password, portal)
    wifi.append({"ssid": ssid, "security": security, "password": password, "portal": portal, "message": message.hex(),
                 "frame": seal(key_i2r, DIR_I2R, 3, message).hex()})

# the password shape (21.5): personal = 8...63 bytes of UTF-8 with no control character, or exactly 64 hexadecimal digits
password_cases = [
    ("12345678", True), ("1234567", False), ("", False), ("a" * 63, True), ("z" * 64, False), ("a" * 64, True), ("0123456789abcdef" * 4, True),
    ("0123456789abcdeg" * 4, False), ("pass word with spaces", True), ("tab\tinside", False), ("new\nline", False),
    ("Ünïcödé-pässwörd", True), ("é" * 31 + "a", True), ("é" * 32, False), ("é" * 31 + "ab", False), ("é" * 32 + "a", False), ("A" * 64, True), ("0123456789ABCDEF" * 4, True),
]
ssid_cases = [("Home", True), ("", False), ("x" * 32, True), ("x" * 33, False), ("é" * 16, True), ("é" * 17, False), ("bad\0name", False), ("bad\nname", False)]

# the security of a network (21.4): CoreWLAN's CWSecurity numbers -> what is said (the numbers are Apple's, in CoreWLANTypes.h)
CW = {0: "open", 1: "unsupported", 2: "personal", 3: "personal", 4: "personal", 5: "personal", 6: "unsupported", 7: "enterprise", 8: "enterprise",
      9: "enterprise", 10: "enterprise", 11: "personal", 12: "enterprise", 13: "personal", 14: "open", 15: "open", 9223372036854775807: "unknown"}
security_cases = [{"cwSecurity": k, "kind": v} for k, v in CW.items()]

print(json.dumps({
    "about": "Vectors of rule book section 21 (Wi-Fi sharing), made by make_share.py with no shared code or library.",
    "domains": {"init": D_INIT.decode(), "resp": D_RESP.decode(), "transcript": D_TRANSCRIPT.decode(), "i2r": D_I2R.decode(), "r2i": D_R2I.decode()},
    "handshakes": [main, other], "sealed": sealed, "pairing": pairing, "wifiMessages": wifi,
    "passwordCases": [{"password": p, "ok": ok} for p, ok in password_cases],
    "ssidCases": [{"ssid": s, "ok": ok} for s, ok in ssid_cases],
    "securityCases": security_cases,
}, indent=2, ensure_ascii=False))
