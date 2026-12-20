#!/usr/bin/env python3
"""Writes placements.json (the vectors of rule book section 17: places on the map, free spots, automatic places next to hand-placed ones,
last-seen words, the chosen colour in the hello) and adds `colour_decode` / `colour_encode` to txt.json and `chosen` to identicon.json,
from an implementation that shares no code with the Swift one. Run: python3 make_placements.py
Both apps (Mac, Windows) must produce exactly these outputs."""
import json, math, os

HERE = os.path.dirname(os.path.abspath(__file__))
ID_A = "NGF6UY64-ISRUIZR7-6FBJV2QQ-QQW7E63L"
ID_B = "4RPV2CJL-SWP6EWXM-YDF5BE73-MAMHHYNJ"
HUES = ["red", "orange", "yellow", "green", "teal", "blue", "purple", "pink"]

FIRST = (160.0, 140.0)
STEP = (140.0, 130.0)
NODE = (150.0, 114.0)
NODE_CENTRE_OFFSET = 19.0
ME = (150.0, 177.0)
ME_CENTRE = (0.0, 40.5)
TOL = 20.0
GRID = 10.0
REACH = 700.0
MIN_D, MAX_D = 0.5, 3.0


def radii(u, shrink):
    return (FIRST[0] * shrink + STEP[0] * (u - 1), FIRST[1] * shrink + STEP[1] * (u - 1))


def point(angle, dist, shrink=1.0):
    t = angle * 2 * math.pi
    rx, ry = radii(dist, shrink)
    return (math.sin(t) * rx, -math.cos(t) * ry)


def r4(v):
    return math.floor(v * 10000 + 0.5) / 10000


def place_at(x, y, shrink=1.0):
    if x == 0 and y == 0:
        return (0.0, 0.0)
    lo, hi = -2.0, 12.0
    for _ in range(60):
        mid = (lo + hi) / 2
        rx, ry = radii(mid, shrink)
        if rx <= 0 or ry <= 0:
            lo = mid
            continue
        f = (x / rx) ** 2 + (y / ry) ** 2 - 1
        if f > 0:
            lo = mid
        else:
            hi = mid
    u = (lo + hi) / 2
    rx, ry = radii(u, shrink)
    t = math.atan2(x / max(rx, 1e-9), -y / max(ry, 1e-9)) / (2 * math.pi)
    if t < 0:
        t += 1
    return (r4(math.fmod(t, 1.0)), r4(u))


def clamp(angle, dist):
    a = math.fmod(angle, 1.0)
    if a < 0:
        a += 1
    return (r4(a), r4(min(MAX_D, max(MIN_D, dist))))


def blocks_collide(a, b):
    return abs(a[0] - b[0]) < NODE[0] - TOL and abs(a[1] - b[1]) < NODE[1] - TOL


def collides(p, others):
    w = (NODE[0] + ME[0]) / 2  # no tolerance against this computer's own block: its words are never drawn over
    h = (NODE[1] + ME[1]) / 2
    if abs(p[0] - ME_CENTRE[0]) < w and abs(p[1] + NODE_CENTRE_OFFSET - ME_CENTRE[1]) < h:
        return True
    return any(blocks_collide(p, o) for o in others)


def settle(angle, dist, others, shrink=1.0):
    first = clamp(angle, dist)
    origin = point(first[0], first[1], shrink)
    if not collides(origin, others):
        return first
    n = int(REACH / GRID)
    offsets = [(dx, dy) for dy in range(-n, n + 1) for dx in range(-n, n + 1) if dx or dy]
    offsets.sort(key=lambda o: (o[0] * o[0] + o[1] * o[1], o[1], o[0]))
    for dx, dy in offsets:
        cand = (origin[0] + dx * GRID, origin[1] + dy * GRID)
        a, d = place_at(cand[0], cand[1], shrink)
        if d < MIN_D or d > MAX_D:
            continue
        a, d = clamp(a, d)
        if not collides(point(a, d, shrink), others):
            return (a, d)
    return first


# --- automatic slots (rule book section 5): bit-reversal angle inside a ring
def slot_ring(slot):
    ring = 0
    while slot >= 8 * (ring + 1):
        slot -= 8 * (ring + 1)
        ring += 1
    return ring, slot


def spread_place(index, count):
    width = 1
    while (1 << width) < count:
        width += 1
    found = 0
    for k in range(1 << width):
        rev = 0
        for bit in range(width):
            if k & (1 << bit):
                rev |= 1 << (width - 1 - bit)
        if rev >= count:
            continue
        if found == index:
            return rev
        found += 1
    return index % max(count, 1)


def slot_angle(slot):
    ring, index = slot_ring(slot)
    count = 8 * (ring + 1)
    step = 1.0 / count
    place = spread_place(index, count)
    turn = (place + (0.5 if ring % 2 == 1 else 0.0)) * step + 0.25
    return math.fmod(turn, 1.0)


def slot_point(slot, shrink=1.0):
    ring, _ = slot_ring(slot)
    return point(slot_angle(slot), ring + 1, shrink)


def next_free_slot(taken, placed):
    s = 0
    while True:
        if s not in taken and not any(blocks_collide(slot_point(s), p) for p in placed):
            return s
        s += 1


def pt(p):
    return [round(p[0], 3), round(p[1], 3)]


def append_keys(filename, extra):
    """Adds keys at the end of a sample file as text, so the file's own formatting is untouched (idempotent: an earlier run's keys at the end are replaced)."""
    path = os.path.join(HERE, filename)
    text = open(path).read()
    first = f'"{next(iter(extra))}"'
    if first in text:  # made before: cut what an earlier run appended (it is always the tail of the file) and write it again
        text = text[: text.rfind(",", 0, text.index(first))] + "\n}\n"
    body = json.dumps(extra, indent=2, ensure_ascii=True)[2:-2]  # the lines between the braces
    cut = text.rstrip().rfind("}")
    head = text[:cut].rstrip()
    open(path, "w").write(head + ",\n" + body + "\n}\n")


def main():
    doc = {
        "about": "Rule book section 17. A place is {angle, distance}: angle in turns clockwise from the top (0 <= angle < 1), distance in rings (1 = the first ring, "
        "0.5 to 3). With this computer at (0,0), x right and y DOWN, a place is the point (sin(2*pi*angle)*rx, -cos(2*pi*angle)*ry) with rx = 160*shrink + 140*(distance-1) "
        "and ry = 140*shrink + 130*(distance-1). `points` gives the point of a place to 3 decimals (compare with 0.01). `settle` gives where a computer dropped at `drop` "
        "ends up when the other computers are at the places in `others` (to 4 decimals, compare exactly). `slots` gives the lowest automatic slot not taken and not "
        "within a node's block of a hand-placed point. `last_seen` gives the words for a computer last seen `seconds` ago in English. "
        "A drop that lies on nothing stays where it is; the nearest free grid spot is searched in steps of 10 points, ties by smaller y then smaller x.",
        "points": [],
        "settle": [],
        "slots": [],
        "clamp": [],
    }
    for a, d, s in [(0, 1, 1), (0.25, 1, 1), (0.5, 2, 1), (0.75, 1.5, 1), (0.1234, 2.2, 0.9), (0.9, 3, 0.88), (0, 1, 0.88)]:
        doc["points"].append({"angle": a, "distance": d, "shrink": s, "point": pt(point(a, d, s))})

    def case(name, drop, others, shrink=1.0):
        pts = [point(a, d, shrink) for a, d in others]
        got = settle(drop[0], drop[1], pts, shrink)
        doc["settle"].append({"name": name, "drop": {"angle": drop[0], "distance": drop[1]}, "shrink": shrink,
                              "others": [{"angle": a, "distance": d} for a, d in others],
                              "settled": {"angle": got[0], "distance": got[1]}})

    case("a free place stays as dropped", (0.25, 1.5), [])
    case("a place in the room's middle is moved off this computer", (0.0, 0.5), [])
    case("a drop on another computer is nudged to the nearest free spot", (0.25, 1.0), [(0.25, 1.0)])
    case("a drop a little beside another computer is nudged", (0.27, 1.0), [(0.25, 1.0)])
    case("a drop beside two computers", (0.5, 1.0), [(0.5, 1.0), (0.45, 1.0)])
    case("the same with a smaller first ring", (0.25, 1.0), [(0.25, 1.0)], 0.88)
    case("a drop under this computer's words (and the line about who can see it) is moved clear of them", (0.5, 1.0), [])
    case("the same with a smaller first ring", (0.5, 1.0), [], 0.88)
    case("a place far outside is clamped to the last ring", (0.75, 9.0), [])
    case("a place far from every other computer stays", (0.75, 2.0), [(0.25, 1.0), (0.5, 1.0)])

    for a, d in [(1.25, 1.0), (-0.25, 1.0), (0.5, 0.1), (0.5, 7.0), (0.123456, 1.987654)]:
        c = clamp(a, d)
        doc["clamp"].append({"angle": a, "distance": d, "clamped": {"angle": c[0], "distance": c[1]}})

    def slots(name, taken, placed):
        pts = [point(a, d) for a, d in placed]
        doc["slots"].append({"name": name, "taken": sorted(taken), "placed": [{"angle": a, "distance": d} for a, d in placed],
                             "next": next_free_slot(taken, pts)})

    slots("nothing placed: the lowest free slot as before", {0, 1}, [])
    slots("a hand-placed computer on slot 0's place skips slot 0", set(), [(slot_angle(0), 1.0)])
    slots("a hand-placed computer far away changes nothing", set(), [(0.5, 3.0)])
    slots("taken slots and a hand-placed one", {0, 1, 2}, [(slot_angle(3), 1.0)])

    doc["last_seen"] = [
        {"seconds": 30, "text": "Last seen in 0 seconds"},
    ]
    del doc["last_seen"]
    doc["last_seen_about"] = "The words come from the system's relative date formatter in the person's language; only the structure is fixed: 'Last seen ' + the relative text. It is not a wire rule."

    json.dump(doc, open(os.path.join(HERE, "placements.json"), "w"), indent=2, ensure_ascii=True)
    open(os.path.join(HERE, "placements.json"), "a").write("\n")

    # --- the chosen colour (section 17.6)
    def entry(k, v):
        raw = f"{k}={v}".encode()
        return bytes([len(raw)]) + raw

    def txt(id_, name, os_, model, colour, vis):
        out = entry("v", "1") + entry("id", id_)
        if vis == "everyone":
            out += entry("n", name)
        out += entry("os", os_)
        if model:
            out += entry("md", model)
        if colour and vis == "everyone":
            out += entry("c", colour)
        if vis == "trusted":
            out += entry("vis", "trusted")
        return out

    t = json.load(open(os.path.join(HERE, "txt.json")))
    enc = []
    for name, colour, model, vis in [("Anna Studio", "teal", "MacBookPro", "everyone"), ("OFFICE-PC", "pink", None, "everyone"),
                                     ("OFFICE-PC", "teal", None, "trusted"), ("OFFICE-PC", None, None, "everyone")]:
        enc.append({"name": f"{name}, colour {colour}, {vis}", "hello": {"v": 1, "id": ID_A, "n": name, "os": "mac" if model else "win", "md": model, "c": colour, "vis": vis},
                    "txt_hex": txt(ID_A, name, "mac" if model else "win", model, colour, vis).hex()})
    dec = []
    base = lambda extra: (entry("v", "1") + entry("id", ID_A) + entry("n", "OFFICE-PC") + entry("os", "win") + extra)
    for name, extra, expect in [
        ("a colour", entry("c", "teal"), "teal"),
        ("upper case is read as lower case", entry("c", "TEAL"), "teal"),
        ("every hue", entry("c", "purple"), "purple"),
        ("an unknown colour is ignored", entry("c", "magenta"), None),
        ("a hex value is ignored", entry("c", "#ff0000"), None),
        ("an empty colour is ignored", entry("c", ""), None),
        ("a colour with spaces is ignored", entry("c", " teal"), None),
        ("a number is ignored", entry("c", "3"), None),
        ("the first of two colours counts", entry("c", "blue") + entry("c", "red"), "blue"),
        ("not UTF-8 is ignored", bytes([4]) + b"c=" + bytes([0xFF, 0xFE]), None),
        ("a colour next to vis=trusted is ignored", entry("c", "teal") + entry("vis", "trusted"), None),
        ("a colour with vis=everyone written out is read", entry("c", "teal") + entry("vis", "everyone"), "teal"),
        ("no colour", b"", None),
    ]:
        dec.append({"name": name, "txt_hex": base(extra).hex(), "expect": {"result": "ok", "id": ID_A, "n": "OFFICE-PC", "c": expect}})
    t["colour_about"] = ("Rule book section 17.6: the hello's optional key c is one of the eight hue names of section 4, written after md and before vis, and only with vis=everyone. "
                         "A reader takes it case-insensitively, ignores anything else (unknown, empty, with spaces, not UTF-8) and then uses the colour of the ID; the first c wins.")
    t["colour_decode"] = dec
    t["colour_encode"] = enc
    append_keys("txt.json", {k: t[k] for k in ("colour_about", "colour_decode", "colour_encode")})

    i = json.load(open(os.path.join(HERE, "identicon.json")))
    i["chosen_about"] = "Rule book section 17.6: a chosen colour (one of the hue names) replaces the hue of the ID; the pattern (rows) is always the ID's. hue_index = the index in the name list."
    i["chosen"] = []
    for id_ in (ID_A, ID_B):
        rows = next(v["rows"] for v in i["vectors"] if v["id"] == id_) if any(v["id"] == id_ for v in i["vectors"]) else None
        for colour in ("teal", "pink", "bogus"):
            idx = HUES.index(colour) if colour in HUES else None
            i["chosen"].append({"id": id_, "chosen": colour, "drawn_hue_name": colour if idx is not None else None, "drawn_hue_index": idx, "rows_equal_vector": rows is not None})
    append_keys("identicon.json", {k: i[k] for k in ("chosen_about", "chosen")})


main()
