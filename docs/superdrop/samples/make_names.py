#!/usr/bin/env python3
"""Writes names.json: the vectors of the receiving name rules (rule book section 11), from an implementation of the
rules that shares no code with the Swift one. Run: python3 make_names.py > names.json
Both apps (Mac, Windows) must produce exactly these outputs."""
import json, sys, unicodedata

MAX_COMPONENT = 255
MAX_EXT = 17
RESERVE = 72
HEADROOM = 64
MIN_BUDGET = 100
MIN_COMPONENT = 8
MAX_PATH = {"mac": 1023, "windows": 259}
WIN_FORBIDDEN = set('<>:"/\\|?*')
WHITE = set([9, 10, 11, 12, 13, 0x20, 0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000] + list(range(0x2000, 0x200B)))
RESERVED = {"CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"}
for d in "0123456789¹²³":
    RESERVED.add("COM" + d)
    RESERVED.add("LPT" + d)


def ulen(system, ch):
    c = ord(ch)
    if system == "mac":
        return 1 if c < 0x80 else 2 if c < 0x800 else 3 if c < 0x10000 else 4
    return 2 if c > 0xFFFF else 1


def length(system, s):
    return sum(ulen(system, ch) for ch in s)


def removed(ch):
    c = ord(ch)
    return c < 0x20 or 0x7F <= c <= 0x9F or 0x202A <= c <= 0x202E or 0x2066 <= c <= 0x2069


def split(system, s):
    dot = s.rfind(".")
    if dot <= 0 or dot >= len(s) - 1:
        return s, ""
    ext = s[dot:]
    if length(system, ext) > MAX_EXT or any(ord(c) in WHITE for c in ext):
        return s, ""
    return s[:dot], ext


def prefix(system, s, limit):
    used, out = 0, ""
    for ch in s:
        n = ulen(system, ch)
        if used + n > limit:
            break
        out += ch
        used += n
    return out


def fit(system, s, limit):
    if length(system, s) <= limit:
        return s
    stem, ext = split(system, s)
    if length(system, ext) >= limit:
        stem, ext = s, ""
    return prefix(system, stem, limit - length(system, ext)) + ext


def reserved_fixed(s):
    """Step 7: a reserved device name gets an underscore after its stem."""
    cut = s.find(".")
    end = len(s) if cut < 0 else cut
    stem_end = end
    while stem_end > 0 and s[stem_end - 1] == " ":
        stem_end -= 1
    stem = "".join(chr(ord(c) - 32) if "a" <= c <= "z" else c for c in s[:stem_end])
    if stem in RESERVED:
        return s[:stem_end] + "_" + s[stem_end:]
    return s


def settled(s, limit, empty):
    """Windows, after a cut: trailing dots and spaces go again, and a cut can leave a reserved stem
    (NUL + 252 spaces + xx is cut to NUL + spaces, the spaces go, NUL is left): step 7 again, cut again, up to 3 rounds."""
    for _ in range(3):
        s = s.rstrip(". ")
        if s == "":
            return empty
        fixed = reserved_fixed(s)
        if fixed == s:
            return s
        s = fit("windows", fixed, limit)
    s = s.rstrip(". ")
    return s or empty


def component(system, raw, top):
    s = "".join(c for c in raw if not removed(c))
    if system == "windows":
        s = "".join("_" if c in WIN_FORBIDDEN else c for c in s).rstrip(". ")
        # rstrip(". ") strips any mix of dots and spaces, as the rule says
    elif top:
        s = s.lstrip(".")
    if s in ("", ".", ".."):
        s = "File"
    if system == "windows":
        s = reserved_fixed(s)
    s = fit(system, s, MAX_COMPONENT)
    if system == "windows":
        s = settled(s, MAX_COMPONENT, "File")
    return s, s != raw


def cut(system, name, limit):
    s = fit(system, name, max(limit, 1))
    if system == "windows":
        s = settled(s, max(limit, 1), "_")
    return s or "_"


def numbered(system, name, n, folder, limit=MAX_COMPONENT):
    if n <= 1:
        return name
    stem, ext = (name, "") if folder else split(system, name)
    suffix = " %d" % n
    room = max(limit - length(system, ext) - length(system, suffix), 1)
    return prefix(system, stem, room) + suffix + ext


def key(name):
    return unicodedata.normalize("NFD", unicodedata.normalize("NFC", name).casefold())


def map_list(system, entries, dest_len=0):
    """entries: [(rawpath, isFolder)] -> [(rawpath, written path, changed)]"""
    budget = max(MAX_PATH[system] - dest_len - 1 - RESERVE, MIN_BUDGET)
    taken, last, written, out = set(), {}, {}, []
    for raw, folder in entries:
        comps = raw.split("/")
        parent = written[("/".join(comps[:-1]))] .split("/") if len(comps) > 1 else []
        name, changed = component(system, comps[-1], not parent)
        used = sum(length(system, p) for p in parent) + len(parent)
        limit = max(min(MAX_COMPONENT, budget - used - (HEADROOM if folder else 0)), MIN_COMPONENT)
        if length(system, name) > limit:
            name, changed = cut(system, name, limit), True
        prefix_key = "/".join(key(p) for p in parent)
        k = lambda c: (prefix_key + "/" + key(c)) if prefix_key else key(c)
        base = k(name)
        if base in taken:
            n = max(last.get(base, 1), 1)
            while True:
                n += 1
                cand = numbered(system, name, n, folder, min(limit, MAX_COMPONENT))
                if k(cand) not in taken:
                    break
            last[base] = n
            taken.add(k(cand))
            name, changed = cand, True
        else:
            taken.add(base)
        path = "/".join(parent + [name])
        written[raw] = path
        out.append((raw, path, changed))
    return out


def vec(name, system, raw, top=True):
    out, changed = component(system, raw, top)
    return {"name": name, "system": system, "input": raw, "topLevel": top, "output": out, "changed": changed}


def main():
    comps = []
    both = ["mac", "windows"]
    for system in both:
        comps += [
            vec("plain name", system, "Report.pdf"),
            vec("the example: a slash cannot be in a name on the wire, a question mark and a colon can", system, "Report: 3?.pdf"),
            vec("a name with an emoji", system, "Holiday 🌴 2026.jpg"),
            vec("a name with a family emoji (joined scalars)", system, "👨‍👩‍👧.txt"),
            vec("a name with combining marks (decomposed)", system, "Cafe\u0301.txt"),
            vec("a name with composed accents", system, "Café.txt"),
            vec("NFD é is written as received", system, "e\u0301cole"),
            vec("a name of Arabic letters", system, "تقرير.pdf"),
            vec("a right-to-left mark is kept", system, "a\u200fb.txt"),
            vec("a left-to-right mark is kept", system, "a\u200eb.txt"),
            vec("a right-to-left override is removed", system, "photo\u202egpj.exe"),
            vec("a bidirectional isolate is removed", system, "a\u2066b\u2069c"),
            vec("an embedding is removed", system, "a\u202ab\u202cc"),
            vec("a zero width joiner is kept", system, "a\u200db"),
            vec("a tab is removed", system, "a\tb"),
            vec("a name of only controls becomes File", system, "\u0001\u0002"),
            vec("a name of a delete character and a C1 control", system, "a\u007fb\u0085c"),
            vec("an empty name becomes File", system, ""),
            vec("dot becomes File", system, ".", top=False),
            vec("dot dot becomes File", system, "..", top=False),
            vec("white space at the ends", system, "  a.txt  ", top=False),
            vec("a name that is only spaces", system, "   ", top=False),
            vec("a colon", system, "a:b", top=False),
            vec("a backslash", system, "a\\b", top=False),
            vec("every character Windows forbids", system, 'a<b>c:d"e/f\\g|h?i*j', top=False),
            vec("a trailing dot", system, "name.", top=False),
            vec("trailing dots and spaces", system, "name. . ", top=False),
            vec("a leading dot at the top", system, ".hidden.txt", top=True),
            vec("a leading dot nested keeps its dot", system, ".gitignore", top=False),
            vec("only dots at the top", system, "...", top=True),
            vec("only dots nested", system, "...", top=False),
            vec("a name that is a dot then spaces at the top", system, ". ", top=True),
        ]
        for stem in ["CON", "PRN", "AUX", "NUL", "COM1", "COM9", "LPT1", "LPT9", "COM0", "LPT0", "CONIN$", "CONOUT$", "COM¹", "COM²", "COM³", "LPT¹", "LPT²", "LPT³"]:
            comps.append(vec("reserved " + stem, system, stem, top=False))
        comps += [
            vec("reserved with an extension", system, "CON.txt", top=False),
            vec("reserved in lower case", system, "con", top=False),
            vec("reserved in mixed case with an extension", system, "Aux.tar.gz", top=False),
            vec("reserved with a trailing space before the dot", system, "nul .txt", top=False),
            vec("reserved with a trailing space only", system, "prn ", top=False),
            vec("reserved followed by a letter is not reserved", system, "CONSOLE.txt", top=False),
            vec("reserved with a digit past 9 is not reserved", system, "COM10", top=False),
            vec("reserved with a dot at the front is not reserved", system, ".con", top=False),
            vec("reserved as the second part is not reserved", system, "a.con", top=False),
            vec("a cut and a trim leave a reserved stem (NUL + 252 spaces + xx)", system, "NUL" + " " * 252 + "xx", top=False),
            vec("a cut leaves CON before spaces and an extension", system, "CON" + " " * 300 + ".pdf", top=False),
            vec("a cut leaves a reserved stem before dots", system, "aux" + "." * 260, top=False),
            vec("reserved with full width letters is not reserved", system, "ＣＯＮ", top=False),
            vec("COM with a plain superscript one", system, "com¹.txt", top=False),
            vec("a name of 255 ASCII characters", system, "a" * 255, top=False),
            vec("a name of 256 ASCII characters", system, "a" * 256, top=False),
            vec("a name of 300 bytes keeps its extension", system, "x" * 296 + ".pdf", top=False),
            vec("300 ASCII bytes with no extension", system, "y" * 300, top=False),
            vec("a name of 300 two-byte letters", system, "é" * 150, top=False),
            vec("a name of 100 three-byte letters (300 bytes)", system, "日" * 100, top=False),
            vec("a name of 200 emoji", system, "🌴" * 200, top=False),
            vec("a name of 200 emoji with an extension", system, "🌴" * 200 + ".png", top=False),
            vec("a long extension is not kept", system, "z" * 300 + "." + "e" * 20, top=False),
            vec("an extension with a space is not kept", system, "w" * 300 + ".a b", top=False),
            vec("the cut ends on a character, not in the middle of one", system, "a" + "日" * 90 + "b" * 40, top=False),
        ]
    obj = {
        "about": "Receiving name rules (rule book section 11). `components`: one component of a list as the sender wrote it, `system` = the receiving system, `topLevel` = the "
                 "component names an item of the transfer itself (no folder above it); `output` is what the receiver writes and `changed` whether it is not the input, "
                 "scalar by scalar. `numbers`: the name tried the n-th time. `lists`: whole lists (raw path, folder?) mapped on a system, with the length of the folder they "
                 "are written into (`destinationLength`, in the system's own units), listing each path as written and whether it changed (a number or a cut counts). "
                 "Written by make_names.py, an implementation that shares nothing with the Swift one.",
        "components": comps,
    }
    nums = []
    for system in both:
        for (name, n, folder) in [("Invoice.pdf", 2, False), ("Invoice.pdf", 10, False), ("archive.tar.gz", 2, False), ("Photos", 2, True), ("v1.2", 2, True),
                                  ("README", 2, False), (".gitignore", 2, False), ("a" * 255, 2, False), ("b" * 251 + ".pdf", 3, False), ("日" * 85, 2, False),
                                  ("🌴" * 127, 2, False), ("Report.", 2, False)]:
            nums.append({"system": system, "name": name, "n": n, "isFolder": folder, "output": numbered(system, name, n, folder)})
    obj["numbers"] = nums

    def lst(name, system, entries, dest=0):
        mapped = map_list(system, entries, dest)
        return {"name": name, "system": system, "destinationLength": dest, "entries": [{"p": r, "d": f} for r, f in entries],
                "written": [w for _, w, _ in mapped], "changed": [c for _, _, c in mapped]}
    F, D = False, True
    lists = []
    for system in both:
        lists += [
            lst("two names that differ only by case", system, [("A.txt", F), ("a.txt", F)]),
            lst("three names that are one", system, [("A.txt", F), ("a.txt", F), ("A.TXT", F)]),
            lst("composed and decomposed é", system, [("é", F), ("e\u0301", F)]),
            lst("sharp s and ss", system, [("ß.txt", F), ("ss.txt", F)]),
            lst("a ligature and its letters", system, [("ﬁle", F), ("file", F)]),
            lst("two folders that are one, and what is in them", system, [("D", D), ("d", D), ("D/x", F), ("d/x", F)]),
            lst("a file and a folder of one name", system, [("a", D), ("A", F)]),
            lst("nested case", system, [("d", D), ("d/A", F), ("d/a", F)]),
            lst("a taken number is skipped", system, [("a 2.txt", F), ("a.txt", F), ("A.txt", F)]),
            lst("two names that become one: a leading dot at the top", system, [(".x", F), ("x", F)]),
            lst("two names that become one: a bidirectional control", system, [("ab", F), ("a\u202eb", F)]),
            lst("two folders that become one", system, [(".d", D), ("d", D), ("d/x", F)]),
            lst("a hidden file inside a folder keeps its dot", system, [("proj", D), ("proj/.gitignore", F)]),
            lst("the example of the story", system, [("Report: 3?.pdf", F)]),
            lst("names that become one on Windows only", system, [("a:b", F), ("a_b", F), ("a?b", F)]),
            lst("reserved names that meet", system, [("CON", F), ("CON_", F), ("con", F)]),
            lst("a long name shortened to fit a long destination", system, [("d", D), ("d/" + "m" * 200, F)], dest=700 if system == "mac" else 150),
            lst("a long folder name shortened", system, [("f" * 250, D), ("f" * 250 + "/x.txt", F)], dest=600 if system == "mac" else 100),
            lst("a cut to the path budget leaves a reserved stem", system, [("NUL" + " " * 120 + "x", F)], dest=900 if system == "mac" else 100),
            lst("many levels under a long destination", system, [("a", D), ("a/b", D), ("a/b/c", D), ("a/b/c/" + "n" * 180 + ".dat", F)], dest=800 if system == "mac" else 120),
        ]
    obj["lists"] = lists
    json.dump(obj, sys.stdout, ensure_ascii=False, indent=1)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
