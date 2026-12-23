#!/usr/bin/env python3
"""Writes passon.json: the vectors of the passed-on questions section (rule book section 23), from an implementation that shares no code
(and no library) with the Swift one: P-256, ECDSA with a fixed nonce, ECDH, HKDF-SHA256 and AES-256-GCM are written out here in pure Python
(the same routines, self-tested the same way, as make_share.py).
Run: python3 make_passon.py > passon.json
Both apps (Mac, Windows) must produce exactly these outputs: the sealed envelopes byte by byte (a question, an answer), the signatures, the key
schedule's key and nonce, the who-is-near messages and the relay's decisions."""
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


# ---------------------------------------------------------------- the protocol (rule book section 23)
VERSION = 1
TYPE_Q, TYPE_A = 1, 2
LIFETIME, SKEW, MAX_HOPS_FIELD = 30, 5, 2
D_SALT = b"superdrop-passon-v1 salt"
D_KEY = b"superdrop-passon-v1 key"
D_SIG = b"superdrop-passon-v1 sig"
MAX_ENVELOPE, HEADER = 2048, 37


def sha(*parts):
    h = hashlib.sha256()
    for p in parts:
        h.update(p)
    return h.digest()


def scalar_from(label):
    return int.from_bytes(sha(label.encode()), "big") % (N - 1) + 1


def id_of(public):
    return sha(x963(public))[:20]


B32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"


def id_text(raw):
    bits = "".join(format(b, "08b") for b in raw)
    compact = "".join(B32[int(bits[i:i + 5], 2)] for i in range(0, len(bits), 5))
    return "-".join(compact[i:i + 8] for i in range(0, 32, 8))


def u16(v): return v.to_bytes(2, "big")
def u32(v): return v.to_bytes(4, "big")
def u64(v): return v.to_bytes(8, "big")


def addresses(addrs):
    out = bytes([len(addrs)])
    for a in addrs:
        out += bytes([4 if len(a) == 4 else 6]) + a
    return out


def question_unsigned(public, sent, reply, port, addrs, files, total, text, name):
    t, n = text.encode(), name.encode()
    assert len(reply) == 12 and len(t) <= 120 and len(n) <= 63 and len(addrs) <= 4
    return x963(public) + u32(sent) + reply + u16(port) + addresses(addrs) + u32(files) + u64(total) + bytes([len(t)]) + t + bytes([len(n)]) + n


def answer_unsigned(public, sent, qnum, verdict, ticket, port, addrs):
    assert len(qnum) == 16 and len(ticket) == 16
    return x963(public) + u32(sent) + qnum + bytes([verdict]) + ticket + u16(port) + addresses(addrs)


def header(kind, number, hops, expiry, to, sealed_len):
    assert len(number) == 16 and len(to) == 12
    return bytes([VERSION, kind]) + number + bytes([hops]) + u32(expiry) + to + u16(sealed_len)


def aad_of(kind, number, expiry, to):
    # everything the relays leave alone: not the hops, which each relay lowers
    return bytes([VERSION, kind]) + number + u32(expiry) + to


def key_schedule(shared_x, epk, recipient_pub):
    salt = sha(D_SALT, epk, recipient_pub)
    okm = hkdf(shared_x, salt, D_KEY, 44)
    return okm[:32], okm[32:44], salt


def envelope(name, kind, sender_label, recipient_label, eph_label, number, hops, sent, to_token, unsigned, k_label):
    sid, rid = scalar_from("identity-" + sender_label), scalar_from("identity-" + recipient_label)
    spub, rpub = mul(sid), mul(rid)
    eph = scalar_from("ephemeral-" + eph_label)
    epk = x963(mul(eph))
    expiry = sent + LIFETIME
    signed = D_SIG + bytes([kind]) + number + id_of(rpub) + unsigned
    sig = sign(sid, signed, scalar_from("k-" + k_label))
    assert verify(spub, signed, sig)
    shared = ecdh(eph, rpub)
    assert shared == ecdh(rid, mul(eph))
    key, nonce, salt = key_schedule(shared, epk, x963(rpub))
    inner = unsigned + sig
    aad = aad_of(kind, number, expiry, to_token)
    ct, tag = gcm_seal(key, nonce, inner, aad)
    sealed = epk + ct + tag
    env = header(kind, number, hops, expiry, to_token, len(sealed)) + sealed
    assert len(env) <= MAX_ENVELOPE
    return {
        "name": name, "type": kind,
        "senderIdentityScalar": sid.to_bytes(32, "big").hex(), "senderPublic": x963(spub).hex(), "senderID": id_text(id_of(spub)),
        "recipientIdentityScalar": rid.to_bytes(32, "big").hex(), "recipientPublic": x963(rpub).hex(), "recipientID": id_text(id_of(rpub)),
        "ephemeralScalar": eph.to_bytes(32, "big").hex(), "ephemeralPublic": epk.hex(),
        "number": number.hex(), "hops": hops, "sent": sent, "expiry": expiry, "to": to_token.hex(),
        "unsigned": unsigned.hex(), "signedBytes": signed.hex(), "signature": sig.hex(),
        "sharedX": shared.hex(), "salt": salt.hex(), "key": key.hex(), "nonce": nonce.hex(), "aad": aad.hex(),
        "ciphertext": ct.hex(), "tag": tag.hex(), "sealedLength": len(sealed), "envelope": env.hex(), "envelopeLength": len(env),
    }


TOKEN_C = bytes.fromhex("c0c1c2c3c4c5c6c7c8c9cacb")
TOKEN_A = bytes.fromhex("a0a1a2a3a4a5a6a7a8a9aaab")
NUM1 = bytes(range(0x10, 0x20))
NUM2 = bytes(range(0x30, 0x40))
SENT = 1_800_000_000

pub_a = mul(scalar_from("identity-office-a"))
pub_c = mul(scalar_from("identity-studio-c"))
q_unsigned = question_unsigned(pub_a, SENT, TOKEN_A, 45871, [bytes([192, 168, 1, 20]), bytes.fromhex("fe800000000000000000000000000001")], 3, 4_815_162_342, "Report.pdf and 2 more", "ANNA-MBP")
a_unsigned = answer_unsigned(pub_c, SENT + 4, NUM1, 1, bytes(range(0x50, 0x60)), 45871, [bytes([192, 168, 7, 9])])
decline_unsigned = answer_unsigned(pub_c, SENT + 4, NUM1, 2, bytes(16), 0, [])
road_unsigned = answer_unsigned(pub_c, SENT + 4, NUM1, 3, bytes(16), 0, [])

# a question with the longest text and name, to pin the bounds; and the biggest inner message that still fits
long_unsigned = question_unsigned(pub_a, SENT, TOKEN_A, 1, [bytes(4), bytes(4), bytes(16), bytes(16)], 0xFFFFFFFF, 0xFFFFFFFFFFFFFFFF, "t" * 120, "n" * 63)

envelopes = [
    envelope("question", TYPE_Q, "office-a", "studio-c", "q1", NUM1, 2, SENT, TOKEN_C, q_unsigned, "q1"),
    envelope("answer-accept", TYPE_A, "studio-c", "office-a", "a1", NUM2, 2, SENT + 4, TOKEN_A, a_unsigned, "a1"),
    envelope("answer-decline", TYPE_A, "studio-c", "office-a", "a2", NUM2, 2, SENT + 4, TOKEN_A, decline_unsigned, "a2"),
    envelope("answer-no-road", TYPE_A, "studio-c", "office-a", "a3", NUM2, 2, SENT + 4, TOKEN_A, road_unsigned, "a3"),
    envelope("question-longest", TYPE_Q, "office-a", "studio-c", "q2", NUM1, 2, SENT, TOKEN_C, long_unsigned, "q2"),
]
# the same envelope as a relay holds it after two passes: only the hops differ, and the seal still opens (the hops are not authenticated)
passed = dict(envelopes[0])
passed_bytes = bytearray(bytes.fromhex(envelopes[0]["envelope"]))
passed_bytes[2 + 16] = 0
passed_env = {"name": "question-after-two-passes", "envelope": bytes(passed_bytes).hex(), "hops": 0}

# who is near (rule book 23.9): version, type 3, from (12), count, entries of a(12) b(12) decimetres(2) age(1)
def near_message(frm, entries):
    out = bytes([1, 3]) + frm + bytes([len(entries)])
    for a, b, dm, age in entries:
        out += a + b + u16(dm) + bytes([age])
    return out


TOKEN_B = bytes.fromhex("b0b1b2b3b4b5b6b7b8b9babb")
TOKEN_D = bytes.fromhex("d0d1d2d3d4d5d6d7d8d9dadb")
near = [
    {"name": "own-measurements", "message": near_message(TOKEN_B, [(TOKEN_B, TOKEN_A, 42, 0), (TOKEN_B, TOKEN_C, 87, 0)]).hex()},
    {"name": "with-a-forwarded-entry", "message": near_message(TOKEN_A, [(TOKEN_A, TOKEN_B, 42, 0), (TOKEN_B, TOKEN_C, 87, 1)]).hex()},
    {"name": "empty", "message": near_message(TOKEN_D, []).hex()},
]

# the relay's decisions (rule book 23.7). now = SENT + 10. Order of checks: bytes, expiry, duplicate, for me, switch, nobody, hops, rate.
NOW = SENT + 10
def relay_decide(env_hex, now, seen, mine, passes, nobody):
    raw = bytes.fromhex(env_hex)
    if len(raw) < HEADER + 81 or len(raw) > MAX_ENVELOPE:
        return "malformed"
    if raw[0] != 1 or raw[1] not in (1, 2) or raw[2 + 16] > MAX_HOPS_FIELD or int.from_bytes(raw[35:37], "big") != len(raw) - HEADER:
        return "malformed"
    number, hops, expiry, to = raw[2:18], raw[18], int.from_bytes(raw[19:23], "big"), raw[23:35]
    if now > expiry or expiry - now > LIFETIME + SKEW:
        return "expired"
    if number.hex() in seen:
        return "duplicate"
    if to.hex() in mine:
        return "open"
    if not passes:
        return "switchedOff"
    if nobody:
        return "nobody"
    if hops == 0:
        return "noHopsLeft"
    return "pass"

env0 = envelopes[0]["envelope"]
relay_cases = []
for name, env_hex, now, seen, mine, passes, nobody in [
    ("for-me", env0, NOW, [], [TOKEN_C.hex()], True, False),
    ("pass-on", env0, NOW, [], [TOKEN_A.hex()], True, False),
    ("duplicate", env0, NOW, [NUM1.hex()], [TOKEN_A.hex()], True, False),
    ("duplicate-even-for-me", env0, NOW, [NUM1.hex()], [TOKEN_C.hex()], True, False),
    ("expired", env0, SENT + LIFETIME + 1, [], [TOKEN_A.hex()], True, False),
    ("expiry-too-far-ahead", env0, SENT - 10, [], [TOKEN_A.hex()], True, False),
    ("switched-off", env0, NOW, [], [TOKEN_A.hex()], False, False),
    ("nobody-here", env0, NOW, [], [TOKEN_A.hex()], True, True),
    ("no-hops-left", passed_env["envelope"], NOW, [], [TOKEN_A.hex()], True, False),
    ("no-hops-left-but-for-me", passed_env["envelope"], NOW, [], [TOKEN_C.hex()], True, False),
    ("truncated", env0[:-2], NOW, [], [TOKEN_A.hex()], True, False),
    ("one-byte", "01", NOW, [], [TOKEN_A.hex()], True, False),
]:
    relay_cases.append({"name": name, "envelope": env_hex, "now": now, "seen": seen, "mine": mine, "passes": passes, "nobody": nobody,
                        "expected": relay_decide(env_hex, now, seen, mine, passes, nobody)})

print(json.dumps({
    "about": "Vectors of rule book section 23 (questions passed on from computer to computer), made by make_passon.py with no shared code or library.",
    "constants": {"version": VERSION, "maxEnvelope": MAX_ENVELOPE, "header": HEADER, "sealOverhead": 81, "maxInner": MAX_ENVELOPE - HEADER - 81,
                  "initialHops": MAX_HOPS_FIELD, "lifetime": LIFETIME, "skew": SKEW,
                  "domains": {"salt": D_SALT.decode(), "key": D_KEY.decode(), "sig": D_SIG.decode()}},
    "envelopes": envelopes, "afterTwoPasses": passed_env, "whoIsNear": near, "relayCases": relay_cases,
}, indent=2, ensure_ascii=False))
