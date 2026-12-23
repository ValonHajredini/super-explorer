#!/usr/bin/env python3
"""Writes pairing.json: the vectors of the pairing section (rule book section 14), from an implementation that shares no code with the
Swift one. Run: python3 make_pairing.py > pairing.json
Both apps (Mac, Windows) must produce exactly these outputs: the commitment, the six digits and how they are written, the messages, and the
name-collision key of the same-name warning (the folding of section 11)."""
import hashlib, json, unicodedata

COMMIT_DOMAIN = b"superdrop-pair-commit-v1"
CODE_DOMAIN = b"superdrop-pair-v1"


def sha(*parts):
    h = hashlib.sha256()
    for p in parts:
        h.update(p)
    return h.digest()


def fake(label, n=20):
    """A made-up ID or nonce: the first n bytes of SHA-256(label). (A real ID is the first 20 bytes of SHA-256 of a public key.)"""
    return sha(label.encode())[:n]


def commitment(initiator, responder, nonce_i):
    return sha(COMMIT_DOMAIN, initiator, responder, nonce_i)


def code(initiator, responder, nonce_i, nonce_r):
    digest = sha(CODE_DOMAIN, initiator, responder, nonce_i, nonce_r)
    return int.from_bytes(digest[:4], "big") % 1000000


def display(value):
    text = "%06d" % value
    return text[:3] + " " + text[3:]


B32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"


def base32(data):
    bits = "".join(format(b, "08b") for b in data)
    return "".join(B32[int(bits[i:i + 5], 2)] for i in range(0, len(bits), 5))


def id_text(raw):
    compact = base32(raw)
    return "-".join(compact[i:i + 8] for i in range(0, 32, 8))


def vector(name, a, b, ni, nr):
    return {
        "name": name,
        "initiatorID": id_text(a), "responderID": id_text(b),
        "initiatorIDHex": a.hex(), "responderIDHex": b.hex(),
        "nonceInitiator": ni.hex(), "nonceResponder": nr.hex(),
        "commitment": commitment(a, b, ni).hex(),
        "digest": sha(CODE_DOMAIN, a, b, ni, nr).hex(),
        "code": code(a, b, ni, nr), "display": display(code(a, b, ni, nr)),
    }


def find(predicate, prefix):
    """The first nonces (from a counter) whose code satisfies predicate: leading zeros and the like must be written the same by every app."""
    a, b = fake("id-" + prefix + "-A"), fake("id-" + prefix + "-B")
    for counter in range(1000000):
        ni, nr = fake("ni-%s-%d" % (prefix, counter), 32), fake("nr-%s-%d" % (prefix, counter), 32)
        if predicate(code(a, b, ni, nr)):
            return vector(prefix, a, b, ni, nr)
    raise SystemExit("no vector found")


# ---- the same-name rule (14.9): section 11's folding on names cleaned by the name rules of section 5 (NFC, full case folding, NFD)

def collision_key(name):
    """NFC, then full case folding (Python's casefold), then NFD: the key under which two names are the same name."""
    return unicodedata.normalize("NFD", unicodedata.normalize("NFC", name).casefold())


NAME_PAIRS = [
    ("OFFICE-PC", "office-pc", True),
    ("OFFICE-PC", "Office-PC", True),
    ("Straße", "STRASSE", True),
    ("Café", "Cafe\u0301", True),
    ("ǅ", "ǆ", True),
    ("Anna", "Anna 2", False),
    ("OFFICE-PC", "OFFICE_PC", False),
    ("Ισσός", "ΙΣΣΌΣ", True),
]

ids = [fake("id-%d" % n) for n in range(4)]
vectors = [
    vector("plain", fake("id-A"), fake("id-B"), fake("nonce-i", 32), fake("nonce-r", 32)),
    vector("swapped roles", fake("id-B"), fake("id-A"), fake("nonce-i", 32), fake("nonce-r", 32)),
    vector("same nonces, other order", fake("id-A"), fake("id-B"), fake("nonce-r", 32), fake("nonce-i", 32)),
    find(lambda v: v < 10, "code under 10"),
    find(lambda v: 100000 <= v < 100010, "code starting with 100"),
    find(lambda v: v >= 999990, "code over 999990"),
]

ni = fake("opening-i", 32)
a, b = fake("id-A"), fake("id-B")
commit = commitment(a, b, ni)
openings = [
    {"name": "the right nonce opens it", "commitment": commit.hex(), "initiatorIDHex": a.hex(), "responderIDHex": b.hex(), "nonce": ni.hex(), "opens": True},
    {"name": "another nonce does not", "commitment": commit.hex(), "initiatorIDHex": a.hex(), "responderIDHex": b.hex(), "nonce": fake("other", 32).hex(), "opens": False},
    {"name": "the IDs in the other order do not", "commitment": commit.hex(), "initiatorIDHex": b.hex(), "responderIDHex": a.hex(), "nonce": ni.hex(), "opens": False},
]

messages = [
    {"name": "pair", "json": {"t": "pair", "commit": commit.hex()}, "valid": True},
    {"name": "pair, alone", "json": {"t": "pair", "commit": commit.hex(), "alone": True}, "valid": True},
    {"name": "pair, upper-case commit", "json": {"t": "pair", "commit": commit.hex().upper()}, "valid": False},
    {"name": "pair, short commit", "json": {"t": "pair", "commit": commit.hex()[:62]}, "valid": False},
    {"name": "pairnonce", "json": {"t": "pairnonce", "n": ni.hex()}, "valid": True},
    {"name": "pairnonce, 31 bytes", "json": {"t": "pairnonce", "n": ni.hex()[:62]}, "valid": False},
    {"name": "pairopen", "json": {"t": "pairopen", "n": ni.hex()}, "valid": True},
    {"name": "pairmatch yes", "json": {"t": "pairmatch", "ok": True}, "valid": True},
    {"name": "pairmatch no", "json": {"t": "pairmatch", "ok": False}, "valid": True},
    {"name": "pairmatch with a string", "json": {"t": "pairmatch", "ok": "true"}, "valid": False},
    {"name": "pairmatch without ok", "json": {"t": "pairmatch"}, "valid": False},
    {"name": "pairwant", "json": {"t": "pairwant"}, "valid": True},
    {"name": "decline busy with wait", "json": {"t": "decline", "id": "0123456789abcdef0123456789abcdef", "reason": "busy", "wait": 540}, "valid": True},
]

out = {
    "about": "Rule book section 14. IDs here are made up (the first 20 bytes of SHA-256 of a label); the maths is the same for real ones.",
    "commitDomain": COMMIT_DOMAIN.decode(), "codeDomain": CODE_DOMAIN.decode(),
    "codes": vectors, "openings": openings, "messages": messages,
    "names": [{"a": x, "b": y, "keyA": collision_key(x), "keyB": collision_key(y), "same": same} for x, y, same in NAME_PAIRS],
}
print(json.dumps(out, indent=2, ensure_ascii=False))
