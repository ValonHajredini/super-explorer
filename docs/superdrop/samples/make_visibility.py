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

def is_ip(ip):
    parts = ip.split(".")
    return len(parts) == 4 and all(p.isdigit() and 0 < len(p) <= 3 and int(p) <= 255 for p in parts) and ip != "0.0.0.0"


def link(wired, router, mac, addresses):
    """Section 16.5: one network service -> {'fingerprint': hex | None, 'pending': bool}."""
    if router is not None:
        fp = fingerprint(router, mac) if mac is not None else None
        if fp:
            return {"fingerprint": fp, "pending": False}
        return {"fingerprint": None, "pending": bool(is_ip(router) and mac is None)}
    if not wired or not addresses or not all(is_ip(a) for a in addresses):
        return {"fingerprint": None, "pending": False}
    kind = "selfassigned" if all(a.startswith("169.254.") for a in addresses) else "local"
    return {"fingerprint": hashlib.sha256(("sd-net-1|link|wired|" + kind).encode()).digest()[:16].hex(), "pending": False}


links = []
for name, wired, router, mac, addresses in [
    ("wi-fi with a router", False, "192.168.86.1", "b0:e4:d5:20:66:d4", ["192.168.86.179"]),
    ("the same router over a cable", True, "192.168.86.1", "b0:e4:d5:20:66:d4", ["192.168.86.20"]),
    ("a router not resolved yet (just woke up)", False, "192.168.86.1", None, ["192.168.86.179"]),
    ("a router with an unusable hardware address", False, "192.168.86.1", "00:00:00:00:00:00", ["192.168.86.179"]),
    ("a cable between two Macs", True, None, None, ["169.254.46.12"]),
    ("the same cable at the next plug-in", True, None, None, ["169.254.201.5"]),
    ("a cable, addresses from a switch with no router", True, None, None, ["10.1.2.3"]),
    ("wi-fi with no router", False, None, None, ["169.254.9.9"]),
    ("a cable with no address", True, None, None, []),
    ("a cable with an address that is none", True, None, None, ["300.1.1.1"]),
    ("a router that is no address", False, "300.1.1.1", None, ["192.168.86.179"]),
]:
    links.append({"name": name, "wired": wired, "router": router, "router_mac": mac, "addresses": addresses, **link(wired, router, mac, addresses)})

RANK = {"nobody": 0, "trusted": 1, "everyone": 2}


def combine(nets, expired=False):
    """Section 16.5 items 2 and 5: nets = [{'answer': mode | None, 'pending': bool}] -> the mode and whether the person is asked."""
    if not nets:
        return {"mode": "nobody", "asks": False}
    mode, asks = "everyone", False
    for n in nets:
        if n["pending"] and not expired:
            m, ask = "nobody", False
        elif n["answer"] is None:
            m, ask = "nobody", True
        else:
            m, ask = n["answer"], False
        if RANK[m] < RANK[mode]:
            mode = m
        asks = asks or ask
    return {"mode": mode, "asks": asks}


def net(answer=None, pending=False):
    return {"answer": answer, "pending": pending}


networks = []
for name, nets, expired in [
    ("no network at all", [], False),
    ("one new network", [net()], False),
    ("one network, everyone", [net("everyone")], False),
    ("wi-fi everyone, cable never asked", [net("everyone"), net()], False),
    ("wi-fi everyone, cable trusted", [net("everyone"), net("trusted")], False),
    ("wi-fi nobody, cable everyone", [net("nobody"), net("everyone")], False),
    ("known network, router not resolved yet", [net(pending=True)], False),
    ("known network and a pending cable", [net("everyone"), net(pending=True)], False),
    ("still pending after 30 seconds", [net(pending=True)], True),
]:
    networks.append({"name": name, "networks": nets, "pending_expired": expired, **combine(nets, expired)})

doc = {
    "about": "Rule book section 16. 'hellos': the hello of each mode as TXT bytes (nobody has none) and how a reader reads it (a hiding computer has no name: the fallback 'Computer <first 8 of the ID>'). 'decode': TXT with a vis key -> the mode read. 'readers': what a reader draws. 'gate': whether a question is let in. 'auto_accept': whether it is accepted without asking. 'fingerprints': router address + hardware address -> network fingerprint (null = the network counts as new). 'links': one network service (wired?, router, router hardware address, own addresses) -> fingerprint or null, and whether it is pending (section 16.5). 'networks': the answers of every network the computer is on (null = never asked) -> the mode that rules and whether the person is asked.",
    "hellos": hellos, "decode": decode, "readers": readers, "gate": gate, "auto_accept": auto, "fingerprints": fps, "links": links, "networks": networks,
}
print(json.dumps(doc, indent=2, ensure_ascii=False))
