#!/usr/bin/env python3
"""Writes visibility.json: the vectors of rule book section 16 (who can see this computer), from an implementation that shares no
code with the Swift one. Run: python3 make_visibility.py > visibility.json
Both apps (Mac, Windows) must produce exactly these outputs."""
import hashlib, json

A = "NGF6UY64-ISRUIZR7-6FBJV2QQ-QQW7E63L"
B = "4RPV2CJL-SWP6EWXM-YDF5BE73-MAMHHYNJ"
C = "7K3QM2XA-AAAAAAAA-BBBBBBBB-CCCCCCCC"


def entry(key, value):
    raw = (key + "=" + value).encode()
    return bytes([len(raw)]) + raw


def txt(id_, name, os_, vis, model=None):
    out = entry("v", "1") + entry("id", id_)
    if vis == "everyone":
        out += entry("n", name)
    out += entry("os", os_)
    if model:
        out += entry("md", model)
    if vis == "trusted":
        out += entry("vis", "trusted")
    return out


def short(id_):
    return id_.replace("-", "")[:8]


hellos = []
for name, id_, os_, model in [("OFFICE-PC", A, "win", None), ("Anna's MacBook Pro", B, "mac", "MacBookPro")]:
    for mode in ("everyone", "trusted"):
        hellos.append({
            "name": f"{name}, {mode}",
            "hello": {"v": 1, "id": id_, "n": name, "os": os_, "md": model, "vis": mode},
            "txt_hex": txt(id_, name, os_, mode, model).hex(),
            "reads_as": {"id": id_, "n": name if mode == "everyone" else "Computer " + short(id_), "vis": mode},
        })
hellos.append({"name": "nobody announces nothing", "hello": {"v": 1, "id": A, "n": "OFFICE-PC", "os": "win", "md": None, "vis": "nobody"}, "txt_hex": None, "reads_as": None})

vis_values = [
    ("trusted", "trusted"), ("TRUSTED", "trusted"), ("Trusted", "trusted"), ("everyone", "everyone"), ("", "everyone"), ("trusted ", "everyone"),
    ("trusted,other", "everyone"), ("contacts", "everyone"),
]
decode = []
for value, expected in vis_values:
    raw = entry("v", "1") + entry("id", A) + entry("os", "win") + entry("vis", value)
    decode.append({"name": f"vis={value!r}", "txt_hex": raw.hex(), "vis": expected})
raw = entry("v", "1") + entry("id", A) + entry("os", "win")
decode.append({"name": "no vis key", "txt_hex": raw.hex(), "vis": "everyone"})
raw = entry("v", "1") + entry("id", A) + entry("os", "win") + entry("vis", "trusted") + entry("vis", "everyone")
decode.append({"name": "first vis wins", "txt_hex": raw.hex(), "vis": "trusted"})

# what a reader draws: trust list = [{id, name}], blocked = [ids]
readers = []
trust = [{"id": A, "name": "Office"}]
for label, hello_id, hello_vis, hello_name, blocked, expect in [
    ("everyone-visible stranger", B, "everyone", "Anna", [], {"shown": True, "name": "Anna"}),
    ("everyone-visible, trusted: the hello's own name", A, "everyone", "OFFICE-PC", [], {"shown": True, "name": "OFFICE-PC"}),
    ("hides, stranger: not drawn", B, "trusted", None, [], {"shown": False}),
    ("hides, trusted: the stored name", A, "trusted", None, [], {"shown": True, "name": "Office"}),
    ("hides, same name as a trusted one but another ID: not drawn", C, "trusted", "Office", [], {"shown": False}),
    ("hides, blocked: not drawn", B, "trusted", None, [B], {"shown": False}),
    ("blocked but everyone-visible: drawn (blocking is not hiding)", B, "everyone", "Anna", [B], {"shown": True, "name": "Anna"}),
]:
    readers.append({"name": label, "hello": {"id": hello_id, "vis": hello_vis, "n": hello_name}, "trusted": trust, "blocked": blocked, "expect": expect})

# who is let in: mode x peer state
gate = []
for mode in ("everyone", "trusted", "nobody"):
    for peer, allowed in (("trusted", {"everyone": True, "trusted": True, "nobody": False}), ("stranger", {"everyone": True, "trusted": False, "nobody": False}), ("blocked", {"everyone": True, "trusted": False, "nobody": False})):
        gate.append({"mode": mode, "peer": peer, "let_in": allowed[mode]})

auto = [
    {"name": "trusted, switch on", "trusted": True, "switch": True, "blocked": False, "proved_by_tls": True, "accept": True},
    {"name": "trusted, switch off", "trusted": True, "switch": False, "blocked": False, "proved_by_tls": True, "accept": False},
    {"name": "stranger", "trusted": False, "switch": True, "blocked": False, "proved_by_tls": True, "accept": False},
    {"name": "blocked", "trusted": True, "switch": True, "blocked": True, "proved_by_tls": True, "accept": False},
    {"name": "a name only, not proved", "trusted": True, "switch": True, "blocked": False, "proved_by_tls": False, "accept": False},
]


def fingerprint(ip, mac):
    parts = ip.split(".")
    if len(parts) != 4 or not all(p.isdigit() and 0 < len(p) <= 3 and int(p) <= 255 for p in parts) or ip == "0.0.0.0":
        return None
    m = mac.lower().split(":") if mac else []
    if len(m) != 6 or not all(1 <= len(x) <= 2 and all(c in "0123456789abcdef" for c in x) for x in m):
        return None
    m = [x.zfill(2) for x in m]
    if set(m) == {"00"} or set(m) == {"ff"}:
        return None
    text = "sd-net-1|" + ":".join(m) + "|" + ip
    return hashlib.sha256(text.encode()).digest()[:16].hex()


fps = []
for name, ip, mac in [
    ("a home router", "192.168.86.1", "b0:e4:d5:20:66:d4"),
    ("upper case", "192.168.86.1", "B0:E4:D5:20:66:D4"),
    ("one-digit parts", "10.0.0.1", "6:44:97:ef:48:58"),
    ("same router, another address", "192.168.1.1", "b0:e4:d5:20:66:d4"),
    ("same address, another router", "192.168.86.1", "b0:e4:d5:20:66:d5"),
    ("no hardware address", "192.168.1.1", None),
    ("hardware address all zeros", "10.0.0.1", "00:00:00:00:00:00"),
    ("hardware address all ones", "10.0.0.1", "ff:ff:ff:ff:ff:ff"),
    ("not an address", "300.1.1.1", "b0:e4:d5:20:66:d4"),
    ("three parts", "10.0.0", "b0:e4:d5:20:66:d4"),
    ("zero address", "0.0.0.0", "b0:e4:d5:20:66:d4"),
    ("five hardware parts", "10.0.0.1", "b0:e4:d5:20:66"),
]:
    fps.append({"name": name, "router": ip, "router_mac": mac, "fingerprint": fingerprint(ip, mac)})

doc = {
    "about": "Rule book section 16. 'hellos': the hello of each mode as TXT bytes (nobody has none) and how a reader reads it (a hiding computer has no name: the fallback 'Computer <first 8 of the ID>'). 'decode': TXT with a vis key -> the mode read. 'readers': what a reader draws. 'gate': whether a question is let in. 'auto_accept': whether it is accepted without asking. 'fingerprints': router address + hardware address -> network fingerprint (null = the network counts as new).",
    "hellos": hellos, "decode": decode, "readers": readers, "gate": gate, "auto_accept": auto, "fingerprints": fps,
}
print(json.dumps(doc, indent=2, ensure_ascii=False))
