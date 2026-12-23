#!/usr/bin/env python3
"""Writes versions.json (the vectors of rule book section 19.5-19.6: which two computers work together, who needs the update) and adds
`av_about`, `av_decode` and `av_encode` to txt.json (the hello's optional keys `av` and `vmin`), from an implementation that shares no
code with the Swift one. Run: python3 make_versions.py
Both apps (Mac, Windows) must produce exactly these outputs."""
import json, os

HERE = os.path.dirname(os.path.abspath(__file__))
ID_A = "NGF6UY64-ISRUIZR7-6FBJV2QQ-QQW7E63L"


# ---- the rule (section 19.5) -------------------------------------------------------------------------------------------------------------
def verdict(mine, peer):
    """mine, peer: the protocol numbers each computer speaks. Common number -> works (the highest common one); else the one whose highest
    number is lower needs the update (equal highest numbers cannot happen without a common number)."""
    common = sorted(set(mine) & set(peer))
    if common:
        return {"result": "works", "chosen": common[-1]}
    return {"result": "peer_newer" if max(peer) > max(mine) else "peer_older", "chosen": None}


def peer_range(v, vmin):
    """The TXT says `v` (the newest) and optionally `vmin` (the oldest). A vmin that is missing, not a number or above v is 1."""
    low = vmin if isinstance(vmin, int) and 1 <= vmin <= v else 1
    return list(range(low, v + 1))


# ---- the TXT keys (section 19.4) ---------------------------------------------------------------------------------------------------------
def good_av(text):
    if not (1 <= len(text) <= 16):
        return None
    if not all(c in "0123456789." for c in text):
        return None
    if not (text[0].isdigit() and text[-1].isdigit()) or ".." in text:
        return None
    return text


def good_vmin(text, v):
    if not (1 <= len(text) <= 5) or not all(c in "0123456789" for c in text):
        return 1
    n = int(text)
    return n if 1 <= n <= v else 1


def entry(k, val):
    raw = f"{k}={val}".encode()
    return bytes([len(raw)]) + raw


def txt(v=1, id_=ID_A, name="OFFICE-PC", os_="win", model=None, av=None, vmin=1, colour=None, vis="everyone"):
    out = entry("v", str(v)) + entry("id", id_)
    if vis == "everyone":
        out += entry("n", name)
    out += entry("os", os_)
    if model:
        out += entry("md", model)
    if av and vis == "everyone":
        out += entry("av", av)
    if vmin != 1:
        out += entry("vmin", str(vmin))
    if colour and vis == "everyone":
        out += entry("c", colour)
    if vis == "trusted":
        out += entry("vis", "trusted")
    return out


def append_keys(filename, extra):
    """Adds keys at the end of a sample file as text, so the file's own formatting is untouched (idempotent: an earlier run's keys at the end are replaced)."""
    path = os.path.join(HERE, filename)
    text = open(path).read()
    first = f'"{next(iter(extra))}"'
    if first in text:
        text = text[: text.rfind(",", 0, text.index(first))] + "\n}\n"
    body = json.dumps(extra, indent=2, ensure_ascii=True)[2:-2]
    cut = text.rstrip().rfind("}")
    head = text[:cut].rstrip()
    open(path, "w").write(head + ",\n" + body + "\n}\n")


def main():
    # versions.json
    lists = []
    for name, mine, peer in [
        ("the same", [1], [1]),
        ("a newer computer that still speaks 1", [1], [1, 2]),
        ("this computer is newer and speaks 1 too", [1, 2], [1]),
        ("both speak two", [1, 2], [2, 3]),
        ("the highest common one is chosen", [1, 2, 3], [2, 3, 4]),
        ("the other computer only speaks 2", [1], [2]),
        ("the other computer only speaks 1", [2], [1]),
        ("the other computer is far ahead", [1], [5, 6]),
        ("this computer is far ahead", [4, 5], [1]),
        ("a gap: the other is below this one's highest", [1, 3], [2]),
        ("a gap: the other is above this one's highest", [1, 3], [4]),
        ("lists in any order", [2, 1], [1, 2]),
        ("a number twice", [1, 1], [1]),
    ]:
        lists.append({"name": name, "mine": mine, "peer": peer, "expect": verdict(mine, peer)})
    ranges = []
    for name, mine, v, vmin in [
        ("v 1, no vmin", [1], 1, None),
        ("v 2, vmin 1", [1], 2, 1),
        ("v 2, vmin 2: this computer is behind", [1], 2, 2),
        ("v 3, vmin 2, this computer speaks 2", [2], 3, 2),
        ("v 3, vmin 2, this computer speaks 1 and 2", [1, 2], 3, 2),
        ("v 1, this computer speaks 2 only", [2], 1, None),
        ("vmin above v counts as 1", [1], 2, 5),
        ("vmin 0 counts as 1", [1], 2, 0),
        ("v 4, vmin 3, this computer speaks 1 and 5", [1, 5], 4, 3),
    ]:
        rng = peer_range(v, vmin)
        ranges.append({"name": name, "mine": mine, "v": v, "vmin": vmin, "expect": verdict(mine, rng)})
    words = {
        "about": "Rule book section 19.5-19.6. `lists`: the numbers two computers speak (the hello's v list on the line) -> works / peer_older (the other computer needs the update) / peer_newer (this computer needs the update). `ranges`: the same from a TXT record's v (newest) and vmin (oldest, absent = 1; a vmin that is not a number or is above v is 1): the other computer speaks every number from vmin to v.",
        "lists": lists,
        "ranges": ranges,
    }
    json.dump(words, open(os.path.join(HERE, "versions.json"), "w"), indent=2, ensure_ascii=True)
    open(os.path.join(HERE, "versions.json"), "a").write("\n")

    # txt.json additions
    long_ok = "1.2.3.4.5.6.7.89"  # 16
    long_bad = "1.2.3.4.5.6.7.8.9"  # 17
    assert len(long_ok) == 16 and len(long_bad) == 17

    def dec(name, raw, v=1, av=None, vmin=1, vis="everyone"):
        return {"name": name, "txt_hex": raw.hex(), "expect": {"result": "ok", "id": ID_A, "v": v, "av": av, "vmin": vmin}}

    base = lambda **k: txt(**k)
    d = []
    d.append(dec("an app version", base(av="0.9.19"), av=good_av("0.9.19")))
    d.append(dec("no app version", base()))
    d.append(dec("sixteen characters are fine", base(av=long_ok), av=long_ok))
    d.append(dec("seventeen characters are no version", base(av=long_bad)))
    for bad in ["0.9.x", "v1.2", ".1", "1.", "1..2", "1. 2", "", "1.2-beta", "\u0661.2"]:
        raw = base() + entry("av", bad)
        d.append(dec(f"bad app version {bad!r} is ignored", raw))
    d.append(dec("the first av wins", base() + entry("av", "0.9.19") + entry("av", "9.9.9"), av="0.9.19"))
    d.append(dec("a bad first av does not hide a good second one (the first still wins, and it is bad)", base() + entry("av", "x") + entry("av", "1.2.3")))
    d.append(dec("av next to vis=trusted is not read", base(vis="trusted") + entry("av", "0.9.19")))
    d.append(dec("vmin 2 with v 2", base(v=2, vmin=2), v=2, vmin=2))
    d.append(dec("vmin 1 is the same as none", base() + entry("vmin", "1")))
    d.append(dec("vmin 0 is 1", base(v=2) + entry("vmin", "0"), v=2))
    d.append(dec("vmin x is 1", base(v=2) + entry("vmin", "x"), v=2))
    d.append(dec("vmin above v is 1", base(v=2) + entry("vmin", "3"), v=2))
    d.append(dec("vmin is read next to vis=trusted", base(v=3, vmin=2, vis="trusted"), v=3, vmin=2))
    d.append(dec("av and vmin and a colour together", base(av="1.0.0", v=2, vmin=2, colour="teal"), v=2, av="1.0.0", vmin=2))
    e = []
    for name, kw in [
        ("av written after md and before c", dict(os_="mac", name="Anna Studio", model="MacBookPro", av="0.9.19", colour="teal")),
        ("av only", dict(av="1.0.0")),
        ("vmin 2", dict(v=2, vmin=2)),
        ("av and vmin", dict(v=3, vmin=2, av="2.0.1")),
        ("vmin 1 is left out", dict(vmin=1, av="0.9.19")),
        ("trusted only: vmin yes, av no", dict(v=2, vmin=2, av="0.9.19", colour="teal", vis="trusted")),
    ]:
        h = {"v": kw.get("v", 1), "id": ID_A, "n": kw.get("name", "OFFICE-PC"), "os": kw.get("os_", "win"), "md": kw.get("model"), "av": kw.get("av"), "vmin": kw.get("vmin", 1), "c": kw.get("colour"), "vis": kw.get("vis", "everyone")}
        e.append({"name": name, "hello": h, "txt_hex": txt(**kw).hex()})
    about = "Rule book section 19.4: the hello's optional keys av (the app's version: 1-16 ASCII characters, digits and dots, starting and ending with a digit, no two dots in a row; anything else is ignored, the first av wins) and vmin (the oldest protocol number the computer still speaks: written only when it is not 1, read only when it is 1 to v, else 1). Order: v, id, n, os, md, av, vmin, c, vis. A computer that shows itself to trusted computers only writes no av (a stranger gets nothing but the ID, the system and the numbers)."
    append_keys("txt.json", {"av_about": about, "av_decode": d, "av_encode": e})


main()
