#!/usr/bin/env python3
"""Writes signal.json (the vectors of rule book section 20: the rotating Bluetooth token, path loss, the running median, the Kalman filter,
weighted SMACOF, Procrustes, the move threshold, and whole synthetic rooms from RSSI series to a map) from an implementation that shares no
code with the Swift one. Pure Python 3, no libraries. Run: python3 make_signal.py
Both apps (Mac, Windows) must produce exactly these outputs, within the tolerances the file states."""
import hashlib, hmac, json, math, os, random, struct

HERE = os.path.dirname(os.path.abspath(__file__))

# ---- constants (section 20.9) ------------------------------------------------------------------------------------------------------------
EPOCH_SECONDS = 900
MAGIC = b"SDB1"
TOKEN_BYTES = 16          # the token
ADV_TOKEN_BYTES = 12      # the part of it a Bluetooth advertisement carries (after the 4 magic bytes: one 128-bit service UUID)
P1M = -59.0               # dBm received at 1 m
PATH_EXPONENT = 2.3
MIN_DISTANCE = 0.1
MAX_DISTANCE = 40.0
MIN_RSSI = -100
MAX_RSSI = -20
MEDIAN_WINDOW = 15
MEDIAN_MIN = 5
KALMAN_P0 = 4.0
KALMAN_Q = 0.02
KALMAN_R = 1.0
WEIGHT_FLOOR = 1.0        # w = 1 / max(delta, 1)^2
SMACOF_ITERATIONS = 100
GOLDEN_ANGLE = 2.399963229728653
MIN_PAIR_SAMPLES = MEDIAN_MIN
MOVE_THRESHOLD = 0.6      # metres
MOVE_RELATIVE = 0.2       # a point further from me than 3 m moves only past 20 % of its distance from me (RSSI noise grows with the distance)
RING_BASE = 0.5
RING_PER_METRE = 0.25
RING_MAX = 3.0


# ---- the token (section 20.2) -------------------------------------------------------------------------------------------------------------
def epoch_of(unix):
    return int(math.floor(unix / EPOCH_SECONDS))


def token(key, epoch):
    return hmac.new(key, b"sd-ble-1" + struct.pack(">Q", epoch), hashlib.sha256).digest()[:TOKEN_BYTES]


def adv(key, epoch):
    return MAGIC + token(key, epoch)[:ADV_TOKEN_BYTES]


def resolve(held, unix, heard):
    """held: {id: key bytes}; heard: the 16 bytes of a service UUID. The id whose key makes that advertisement in epoch -1, 0 or +1 (first in id order)."""
    if len(heard) != 16 or heard[:4] != MAGIC:
        return None
    e = epoch_of(unix)
    for ident in sorted(held):
        for k in (e - 1, e, e + 1):
            if adv(held[ident], k) == heard:
                return ident
    return None


# ---- path loss, median, Kalman (section 20.4, 20.5) ---------------------------------------------------------------------------------------
def path_loss(rssi):
    if rssi < MIN_RSSI or rssi > MAX_RSSI:
        return None
    d = 10 ** ((P1M - rssi) / (10 * PATH_EXPONENT))
    return min(MAX_DISTANCE, max(MIN_DISTANCE, d))


def median(values):
    s = sorted(values)
    n = len(s)
    return s[n // 2] if n % 2 else (s[n // 2 - 1] + s[n // 2]) / 2


class PairFilter:
    def __init__(self):
        self.window = []
        self.x = None
        self.p = None
        self.samples = 0

    def add(self, rssi):
        """Returns (distance sample or None, median or None, filtered or None)."""
        d = path_loss(rssi)
        if d is None:
            return None, None, None
        self.samples += 1
        self.window.append(d)
        if len(self.window) > MEDIAN_WINDOW:
            self.window.pop(0)
        if len(self.window) < MEDIAN_MIN:
            return d, None, None
        m = median(self.window)
        if self.x is None:
            self.x, self.p = m, KALMAN_P0
        else:
            self.p += KALMAN_Q
            k = self.p / (self.p + KALMAN_R)
            self.x += k * (m - self.x)
            self.p = (1 - k) * self.p
        return d, m, self.x


# ---- weighted SMACOF with me fixed at the origin (section 20.6) -------------------------------------------------------------------------
def invert(a):
    n = len(a)
    m = [row[:] + [1.0 if i == j else 0.0 for j in range(n)] for i, row in enumerate(a)]
    for c in range(n):
        p = max(range(c, n), key=lambda r: abs(m[r][c]))
        m[c], m[p] = m[p], m[c]
        piv = m[c][c]
        m[c] = [v / piv for v in m[c]]
        for r in range(n):
            if r != c and m[r][c] != 0.0:
                f = m[r][c]
                m[r] = [v - f * w for v, w in zip(m[r], m[c])]
    return [row[n:] for row in m]


def smacof(n, deltas):
    """n points, point 0 = me at the origin. deltas: {(i, j): metres} with i < j. Returns n points (x, y). Start: point k on the golden-angle spiral
    at the radius of its distance to me."""
    w = {}
    for (i, j), d in deltas.items():
        w[(i, j)] = w[(j, i)] = 1.0 / (max(d, WEIGHT_FLOOR) ** 2)
    dl = {}
    for (i, j), d in deltas.items():
        dl[(i, j)] = dl[(j, i)] = d
    pts = [(0.0, 0.0)]
    for k in range(1, n):
        r = max(dl.get((0, k), 1.0), 0.5)
        a = k * GOLDEN_ANGLE
        pts.append((r * math.cos(a), r * math.sin(a)))
    m = n - 1
    v = [[0.0] * m for _ in range(m)]
    for i in range(1, n):
        for j in range(n):
            if j == i:
                continue
            wij = w.get((i, j), 0.0)
            v[i - 1][i - 1] += wij
            if j >= 1:
                v[i - 1][j - 1] -= wij
    vinv = invert(v)
    for _ in range(SMACOF_ITERATIONS):
        bz = [[0.0, 0.0] for _ in range(n)]
        for i in range(1, n):
            sx = sy = 0.0
            for j in range(n):
                if j == i or (i, j) not in w:
                    continue
                dx, dy = pts[i][0] - pts[j][0], pts[i][1] - pts[j][1]
                dist = math.hypot(dx, dy)
                if dist <= 1e-9:
                    continue
                b = w[(i, j)] * dl[(i, j)] / dist
                # b_ij = -b ; b_ii = + sum b ; (B z)_i = b_ii z_i + sum_j b_ij z_j = sum_j b (z_i - z_j)
                sx += b * (pts[i][0] - pts[j][0])
                sy += b * (pts[i][1] - pts[j][1])
            bz[i] = [sx, sy]
        new = [(0.0, 0.0)]
        for i in range(1, n):
            x = sum(vinv[i - 1][j - 1] * bz[j][0] for j in range(1, n))
            y = sum(vinv[i - 1][j - 1] * bz[j][1] for j in range(1, n))
            new.append((x, y))
        pts = new
    return pts


# ---- Procrustes (section 20.7) -----------------------------------------------------------------------------------------------------------
def fit(src, tgt, fit_scale, allow_reflection):
    """The transform (reflect, theta, k) that takes the source points onto the target points best: p' = k * R(theta) * (x, +-y)."""
    ss = sum(x * x + y * y for x, y in src)
    if not src or ss <= 1e-12:
        return (False, 0.0, 1.0)
    tt = sum(x * x + y * y for x, y in tgt)

    def one(pts):
        a = sum(tx * sx + ty * sy for (sx, sy), (tx, ty) in zip(pts, tgt))
        b = sum(sx * ty - sy * tx for (sx, sy), (tx, ty) in zip(pts, tgt))
        theta = math.atan2(b, a)
        mm = math.hypot(a, b)
        k = mm / ss if fit_scale else 1.0
        return theta, k, tt - 2 * k * mm + k * k * ss

    t0, k0, r0 = one(src)
    if allow_reflection:
        t1, k1, r1 = one([(x, -y) for x, y in src])
        if r1 < r0 - 1e-9:
            return (True, t1, k1)
    return (False, t0, k0)


def apply(tr, p):
    reflect, theta, k = tr
    x, y = p[0], (-p[1] if reflect else p[1])
    c, s = math.cos(theta), math.sin(theta)
    return (k * (c * x - s * y), k * (s * x + c * y))


def unit(p):
    n = math.hypot(*p)
    return (p[0] / n, p[1] / n) if n > 1e-12 else None


def direction(angle_turns):
    return (math.sin(2 * math.pi * angle_turns), -math.cos(2 * math.pi * angle_turns))


# ---- the map (section 20.8) --------------------------------------------------------------------------------------------------------------
def place_of(p):
    """(x, y) metres, y down -> the place (angle in turns clockwise from the top, distance in rings)."""
    r = math.hypot(*p)
    a = math.atan2(p[0], -p[1]) / (2 * math.pi)
    a = a - math.floor(a)
    return (a, min(RING_MAX, max(RING_BASE, RING_BASE + r * RING_PER_METRE)))


def threshold(shown, new, limit=MOVE_THRESHOLD):
    out = {}
    for ident, p in new.items():
        s = shown.get(ident)
        reach = max(limit, MOVE_RELATIVE * math.hypot(s[0], s[1])) if s is not None else limit
        out[ident] = p if s is None or math.hypot(p[0] - s[0], p[1] - s[1]) > reach else s
    return out


# ---- synthetic rooms ---------------------------------------------------------------------------------------------------------------------
ROOMS = [
    # name, seed, true exponent, shadowing sigma (dB), walls: list of (axis, position, loss dB), computers (x, y) in metres; the first is "me"
    ("triangle-3", 11, 2.2, 3.0, [], [(0, 0), (4.0, 1.0), (1.5, 5.0)]),
    ("desks-4", 12, 2.4, 3.0, [], [(0, 0), (2.5, 0.5), (5.0, 0.0), (2.5, 4.0)]),
    ("office-5", 13, 2.2, 3.5, [], [(0, 0), (3.0, 2.0), (6.5, 0.5), (1.0, 5.0), (5.5, 5.5)]),
    ("office-6-wall", 14, 2.3, 3.5, [("x", 4.5, 2.0)], [(0, 0), (2.0, 3.0), (3.5, 6.0), (6.5, 1.0), (7.0, 4.0), (8.5, 6.5)]),
    ("open-7", 15, 2.1, 4.0, [], [(0, 0), (3.0, 1.0), (6.0, 0.0), (8.5, 2.0), (1.5, 4.0), (5.0, 4.5), (8.0, 6.0)]),
    ("concrete-wall-6", 17, 2.3, 3.5, [("x", 4.5, 6.0)], [(0, 0), (2.0, 3.0), (3.5, 6.0), (6.5, 1.0), (7.0, 4.0), (8.5, 6.5)]),
    ("two-rooms-8", 16, 2.3, 4.0, [("x", 5.0, 2.0)], [(0, 0), (2.5, 2.0), (1.0, 5.0), (4.0, 4.0), (6.5, 1.0), (7.5, 4.5), (9.5, 2.0), (8.0, 7.0)]),
]
SERIES_LENGTH = 120


def walls_between(a, b, walls):
    count = 0
    for axis, pos, _loss in walls:
        i = 0 if axis == "x" else 1
        if (a[i] - pos) * (b[i] - pos) < 0:
            count += 1
    return count


def wall_loss(a, b, walls):
    total = 0.0
    for axis, pos, loss in walls:
        i = 0 if axis == "x" else 1
        if (a[i] - pos) * (b[i] - pos) < 0:
            total += loss
    return total


def make_series(rng, a, b, n_true, sigma, walls):
    d = max(0.3, math.hypot(a[0] - b[0], a[1] - b[1]))
    mean = -59.0 - 10 * n_true * math.log10(d) - wall_loss(a, b, walls)
    out = []
    for _ in range(SERIES_LENGTH):
        if rng.random() < 0.10:
            continue  # a sample the radio did not hear
        value = mean + rng.gauss(0, sigma)
        if rng.random() < 0.03:
            value -= 15  # a deep fade
        out.append(int(round(max(-99, min(-30, value)))))
    return out


def run_filters(series):
    """series: {(listener, speaker): [rssi]} -> {(listener, speaker): (filtered, samples)}"""
    out = {}
    for key, values in series.items():
        f = PairFilter()
        last = None
        for v in values:
            _, _, x = f.add(v)
            if x is not None:
                last = x
        if last is not None and f.samples >= MIN_PAIR_SAMPLES:
            out[key] = (last, f.samples)
    return out


def combine(filtered):
    """Both directions of a pair weighted by their samples."""
    acc = {}
    for (a, b), (d, n) in filtered.items():
        key = (min(a, b), max(a, b))
        s = acc.setdefault(key, [0.0, 0])
        s[0] += d * n
        s[1] += n
    return {k: v[0] / v[1] for k, v in acc.items()}


def connected(n, pairs):
    """The points reachable from point 0 through known pairs, ascending."""
    seen, todo = {0}, [0]
    while todo:
        a = todo.pop()
        for (i, j) in pairs:
            for x, y in ((i, j), (j, i)):
                if x == a and y not in seen:
                    seen.add(y)
                    todo.append(y)
    return sorted(seen)


HEX = "0123456789abcdef"


def near_valid(msg, receiver_id):
    """Section 20.4 rule 3, as a reader: a near message is taken only if it is as said."""
    if not isinstance(msg, dict) or msg.get("t") != "near":
        return False
    if not isinstance(msg.get("e"), int) or isinstance(msg.get("e"), bool) or msg["e"] < 0:
        return False
    items = msg.get("l")
    if not isinstance(items, list) or len(items) > 64:
        return False
    seen = set()
    for it in items:
        if not isinstance(it, dict):
            return False
        ident, d, n = it.get("id"), it.get("d"), it.get("n")
        if not isinstance(ident, str) or len(ident) != 35 or ident in seen:
            return False
        seen.add(ident)
        if isinstance(d, bool) or not isinstance(d, (int, float)) or not (0.1 <= d <= 40.0):
            return False
        if isinstance(n, bool) or not isinstance(n, int) or not (1 <= n <= 65535):
            return False
    return True


def mean_error(layout, truth):
    errs = [math.hypot(layout[i][0] - truth[i][0], layout[i][1] - truth[i][1]) for i in range(1, len(truth))]
    return sum(errs) / len(errs)


def build_rooms():
    rooms = []
    for name, seed, n_true, sigma, walls, comps in ROOMS:
        walls = [tuple(w) for w in walls]
        rng = random.Random(seed)
        n = len(comps)
        series = {}
        for i in range(n):
            for j in range(n):
                if i != j:
                    series[(i, j)] = make_series(rng, comps[i], comps[j], n_true, sigma, walls)
        filtered = run_filters(series)
        deltas = combine(filtered)
        pts = smacof(n, deltas)
        truth = [(float(x), float(y)) for x, y in comps]
        tr = fit(pts[1:], truth[1:], False, True)
        aligned = [apply(tr, p) for p in pts]
        rooms.append({
            "name": name, "count": n, "truth": [list(p) for p in truth],
            "series": {"%d>%d" % k: v for k, v in series.items()},
            "filtered": {"%d>%d" % k: [v[0], v[1]] for k, v in filtered.items()},
            "deltas": [[i, j, d] for (i, j), d in sorted(deltas.items())],
            "layout": [list(p) for p in pts],
            "alignedToTruth": [list(p) for p in aligned],
            "meanError": mean_error(aligned, truth), "walls": [list(w) for w in walls], "withinTarget": name != "concrete-wall-6",
            "reflected": tr[0],
        })
    return rooms


def build_sequence(rooms):
    """The office-5 room, filtered after 30, 45, 60 ... 120 samples of each series: the engine is asked every time, and a node moves only past the threshold."""
    room = next(r for r in rooms if r["name"] == "office-5")
    n = room["count"]
    series = {tuple(int(x) for x in k.split(">")): v for k, v in room["series"].items()}
    shown = {}
    steps = []
    for cut in (30, 45, 60, 75, 90, 105, 120):
        cutseries = {k: v[: int(len(v) * cut / SERIES_LENGTH)] for k, v in series.items()}
        filtered = run_filters(cutseries)
        deltas = combine(filtered)
        pts = smacof(n, deltas)
        ids = list(range(1, n))
        if shown:
            tr = fit([pts[i] for i in ids if i in shown], [shown[i] for i in ids if i in shown], False, True)
        else:
            tr = (False, 0.0, 1.0)
        aligned = {i: apply(tr, pts[i]) for i in ids}
        shown = threshold(shown, aligned)
        steps.append({
            "cut": cut,
            "filtered": {"%d>%d" % k: [v[0], v[1]] for k, v in filtered.items()},
            "deltas": [[i, j, d] for (i, j), d in sorted(deltas.items())],
            "layout": [list(p) for p in pts],
            "aligned": {str(i): list(p) for i, p in aligned.items()},
            "shown": {str(i): list(p) for i, p in shown.items()},
        })
    return {"room": "office-5", "steps": steps}


def build():
    key_a = bytes(range(32))
    key_b = bytes([0xA5] * 32)
    key_c = hashlib.sha256(b"third").digest()
    unix = 1_800_000_000  # epoch 2_000_000 exactly
    vectors = {
        "constants": {
            "epochSeconds": EPOCH_SECONDS, "magic": MAGIC.hex(), "tokenBytes": TOKEN_BYTES, "advTokenBytes": ADV_TOKEN_BYTES, "p1m": P1M, "n": PATH_EXPONENT,
            "minDistance": MIN_DISTANCE, "maxDistance": MAX_DISTANCE, "minRssi": MIN_RSSI, "maxRssi": MAX_RSSI, "medianWindow": MEDIAN_WINDOW,
            "medianMin": MEDIAN_MIN, "kalmanP0": KALMAN_P0, "kalmanQ": KALMAN_Q, "kalmanR": KALMAN_R, "weightFloor": WEIGHT_FLOOR,
            "smacofIterations": SMACOF_ITERATIONS, "goldenAngle": GOLDEN_ANGLE, "minPairSamples": MIN_PAIR_SAMPLES, "moveThreshold": MOVE_THRESHOLD, "moveRelative": MOVE_RELATIVE,
            "ringBase": RING_BASE, "ringPerMetre": RING_PER_METRE, "ringMax": RING_MAX,
        },
        "tolerance": {"distance": 1e-6, "layout": 1e-4},
    }
    vectors["epochs"] = [{"unix": u, "epoch": epoch_of(u)} for u in (0, 899, 900, 1799, 1800, unix, unix + 899, unix + 900, unix - 1)]
    tokens = []
    for name, key, e in (("a-now", key_a, epoch_of(unix)), ("a-next", key_a, epoch_of(unix) + 1), ("b-now", key_b, epoch_of(unix)), ("c-zero", key_c, 0), ("a-big", key_a, 2 ** 40 + 7)):
        tokens.append({"name": name, "key": key.hex(), "epoch": e, "token": token(key, e).hex(), "adv": adv(key, e).hex()})
    vectors["tokens"] = tokens
    held = {"AAAAAAAA": key_a, "BBBBBBBB": key_b}
    stranger = hashlib.sha256(b"stranger").digest()
    matching = []

    def case(name, who, at, heard):
        matching.append({"name": name, "held": {k: v.hex() for k, v in held.items()}, "unix": at, "heard": heard.hex(), "resolves": resolve(held, at, heard)})

    case("now", "a", unix, adv(key_a, epoch_of(unix)))
    case("previous-epoch", "a", unix, adv(key_a, epoch_of(unix) - 1))
    case("next-epoch", "a", unix, adv(key_a, epoch_of(unix) + 1))
    case("two-epochs-back", "a", unix, adv(key_a, epoch_of(unix) - 2))
    case("two-epochs-ahead", "a", unix, adv(key_a, epoch_of(unix) + 2))
    case("second-key", "b", unix + 5, adv(key_b, epoch_of(unix + 5)))
    case("stranger", "x", unix, adv(stranger, epoch_of(unix)))
    case("wrong-magic", "a", unix, b"SDB2" + token(key_a, epoch_of(unix))[:12])
    case("short", "a", unix, adv(key_a, epoch_of(unix))[:15])
    case("epoch-edge-below", "a", epoch_of(unix) * EPOCH_SECONDS - 1, adv(key_a, epoch_of(unix) + 1))
    case("epoch-edge-above", "a", epoch_of(unix) * EPOCH_SECONDS + EPOCH_SECONDS, adv(key_a, epoch_of(unix) - 1))
    vectors["matching"] = matching
    vectors["pathloss"] = [{"rssi": r, "distance": path_loss(r)} for r in (-19, -20, -30, -45, -59, -60, -65, -70, -75, -80, -90, -99, -100, -101)]

    filters = []
    rng = random.Random(7)
    for name, base, count in (("steady", -67, 40), ("walk-away", None, 60), ("fade", -62, 40)):
        series = []
        for i in range(count):
            if name == "steady":
                series.append(int(round(base + rng.gauss(0, 3))))
            elif name == "walk-away":
                series.append(int(round(-55 - 0.4 * i + rng.gauss(0, 2))))
            else:
                series.append(-100 if i % 9 == 4 else int(round(base + rng.gauss(0, 2))))
        f = PairFilter()
        rows = []
        for v in series:
            d, m, x = f.add(v)
            rows.append([d, m, x])
        filters.append({"name": name, "rssi": series, "rows": rows, "samples": f.samples})
    vectors["filter"] = filters

    cases = []
    pts = [(1.0, 0.0), (0.0, 2.0), (-1.5, -1.0)]
    rot = lambda p, a: (math.cos(a) * p[0] - math.sin(a) * p[1], math.sin(a) * p[0] + math.cos(a) * p[1])
    t1 = [rot(p, 0.7) for p in pts]
    t2 = [rot((p[0], -p[1]), -1.9) for p in pts]
    t3 = [(2 * q[0], 2 * q[1]) for q in t1]
    t4 = [(q[0] + 0.05, q[1] - 0.03) for q in t1]
    for name, tgt, scale, refl in (("rotation", t1, False, True), ("mirror", t2, False, True), ("mirror-not-allowed", t2, False, False), ("scale", t3, True, True), ("scale-not-fitted", t3, False, True), ("noisy", t4, False, True)):
        tr = fit(pts, tgt, scale, refl)
        cases.append({"name": name, "source": [list(p) for p in pts], "target": [list(p) for p in tgt], "fitScale": scale, "allowReflection": refl,
                      "reflect": tr[0], "theta": tr[1], "scale": tr[2], "result": [list(apply(tr, p)) for p in pts]})
    cases.append({"name": "one-point", "source": [[3.0, 0.0]], "target": [[0.0, 3.0]], "fitScale": False, "allowReflection": True,
                  "reflect": False, "theta": fit([(3.0, 0.0)], [(0.0, 3.0)], False, True)[1], "scale": 1.0, "result": [list(apply(fit([(3.0, 0.0)], [(0.0, 3.0)], False, True), (3.0, 0.0)))]})
    vectors["procrustes"] = cases

    anchors = []
    layout = {"p": (4.0, 0.0), "q": (0.0, 3.0), "r": (-2.0, -2.0)}
    for name, placed in (
        ("two-anchors-turn", {"p": 0.25, "q": 0.5}),
        ("two-anchors-mirror", {"p": 0.25, "q": 0.0}),
        ("one-anchor", {"p": 0.75}),
    ):
        ids = sorted(placed)
        src = [unit(layout[i]) for i in ids]
        tgt = [direction(placed[i]) for i in ids]
        tr = fit(src, tgt, False, len(ids) >= 2)
        anchors.append({"name": name, "layout": {k: list(v) for k, v in layout.items()}, "placed": placed,
                        "reflect": tr[0], "theta": tr[1], "result": {k: list(apply(tr, v)) for k, v in layout.items()}})
    vectors["anchors"] = anchors

    th = []
    for name, shown, new in (
        ("still", {"a": (1.0, 1.0)}, {"a": (1.2, 1.1)}),
        ("moved", {"a": (1.0, 1.0)}, {"a": (1.7, 1.1)}),
        ("exactly", {"a": (0.0, 0.0)}, {"a": (0.6, 0.0)}),
        ("new-node", {}, {"a": (2.0, 2.0)}),
        ("mixed", {"a": (1.0, 1.0), "b": (3.0, 3.0)}, {"a": (1.1, 1.0), "b": (3.0, 4.0), "c": (0.0, 5.0)}),
    ):
        th.append({"name": name, "shown": {k: list(v) for k, v in shown.items()}, "new": {k: list(v) for k, v in new.items()},
                   "result": {k: list(v) for k, v in threshold(shown, new).items()}})
    vectors["threshold"] = th
    vectors["places"] = [{"x": x, "y": y, "angle": place_of((x, y))[0], "distance": place_of((x, y))[1]}
                         for x, y in ((0.0, -2.0), (2.0, 0.0), (0.0, 2.0), (-2.0, 0.0), (1.0, 1.0), (0.0, 0.0), (0.0, -20.0), (-3.0, -3.0), (0.2, 0.0))]
    comps = []
    for name, n, pairs in (("all", 4, [(0, 1), (1, 2), (2, 3)]), ("island", 5, [(0, 1), (2, 3), (3, 4)]), ("alone", 3, []), ("hub", 4, [(1, 2), (2, 3), (0, 3)])):
        comps.append({"name": name, "count": n, "pairs": [list(p) for p in pairs], "reachable": connected(n, pairs)})
    vectors["connected"] = comps
    ida, idb = "NGF6UY64-ISRUIZR7-6FBJV2QQ-QQW7E63L", "AAAAAAAA-BBBBBBBB-CCCCCCCC-DDDDDDDD"
    ok = {"t": "near", "e": 2000000, "l": [{"id": ida, "d": 3.2, "n": 41}, {"id": idb, "d": 12.0, "n": 7}]}
    bad = lambda **kw: {**ok, **kw}
    nears = []
    for name, msg in (
        ("ok", ok), ("empty", bad(l=[])), ("too-many", bad(l=[{"id": "%08X-%08X-%08X-%08X" % (i, i, i, i), "d": 1.0, "n": 1} for i in range(65)])),
        ("sixty-four", bad(l=[{"id": "%08X-%08X-%08X-%08X" % (i, i, i, i), "d": 1.0, "n": 1} for i in range(64)])),
        ("repeated", bad(l=[ok["l"][0], ok["l"][0]])), ("d-too-small", bad(l=[{"id": ida, "d": 0.05, "n": 3}])),
        ("d-too-big", bad(l=[{"id": ida, "d": 40.5, "n": 3}])), ("d-edge-low", bad(l=[{"id": ida, "d": 0.1, "n": 3}])),
        ("d-edge-high", bad(l=[{"id": ida, "d": 40.0, "n": 3}])), ("n-zero", bad(l=[{"id": ida, "d": 3.0, "n": 0}])),
        ("n-too-big", bad(l=[{"id": ida, "d": 3.0, "n": 65536}])), ("n-fraction", bad(l=[{"id": ida, "d": 3.0, "n": 2.5}])),
        ("bad-id", bad(l=[{"id": "nope", "d": 3.0, "n": 3}])), ("no-epoch", {"t": "near", "l": []}), ("epoch-text", bad(e="12")),
        ("list-not-list", bad(l="x")), ("entry-not-object", bad(l=[3])),
    ):
        nears.append({"name": name, "message": msg, "valid": near_valid(msg, None)})
    vectors["near"] = nears
    rooms = build_rooms()
    vectors["rooms"] = rooms
    vectors["sequence"] = build_sequence(rooms)
    vectors["report"] = [{"room": r["name"], "meanError": r["meanError"]} for r in rooms]
    return vectors


if __name__ == "__main__":
    data = build()
    with open(os.path.join(HERE, "signal.json"), "w") as f:
        json.dump(data, f, indent=1, sort_keys=True)
        f.write("\n")
    for r in data["report"]:
        print("%-16s mean error %.2f m" % (r["room"], r["meanError"]))
