"""Builds windows/SuperExplorer.App/Assets/SuperExplorer.ico from the Mac icon, Resources/icon.icns.

    python -I windows/scripts/make-icon.py      (needs Pillow)

Same artwork. The Mac icon keeps a transparent margin round its rounded square (824 of 1024), which looks small beside
Windows icons, so the margin is trimmed to 12 px of 1024 before scaling.
"""
import io
import struct
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
SIZES = [16, 20, 24, 32, 40, 48, 64, 128, 256]
CROP = (88, 88, 936, 936)  # the rounded square is 100..924


def largest_png(icns):
    """The 1024 px entry ('ic10') of an .icns file."""
    at = 8
    while at < len(icns):
        kind, length = icns[at:at + 4], struct.unpack(">I", icns[at + 4:at + 8])[0]
        if kind == b"ic10":
            return Image.open(io.BytesIO(icns[at + 8:at + length])).convert("RGBA")
        at += length
    raise SystemExit("no 1024 px image in the .icns")


def entry(image):
    """One image of the .ico: PNG at 256, a 32-bit bitmap below (every reader of .ico files takes that)."""
    size = image.width
    if size >= 256:
        out = io.BytesIO()
        image.save(out, "PNG", optimize=True)
        return out.getvalue()
    header = struct.pack("<IiiHHIIiiII", 40, size, size * 2, 1, 32, 0, 0, 0, 0, 0, 0)
    pixels = image.transpose(Image.Transpose.FLIP_TOP_BOTTOM).tobytes("raw", "BGRA")
    mask = bytes((size + 31) // 32 * 4 * size)  # empty: the alpha channel says what shows
    return header + pixels + mask


def main():
    art = largest_png((ROOT / "Resources" / "icon.icns").read_bytes()).crop(CROP)
    images = [entry(art.resize((s, s), Image.Resampling.BOX)) for s in SIZES]
    offset = 6 + 16 * len(SIZES)
    directory = struct.pack("<HHH", 0, 1, len(SIZES))
    for size, data in zip(SIZES, images):
        directory += struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(data), offset)
        offset += len(data)
    target = ROOT / "windows" / "SuperExplorer.App" / "Assets" / "SuperExplorer.ico"
    target.write_bytes(directory + b"".join(images))
    print(target, target.stat().st_size, "bytes")


if __name__ == "__main__":
    main()
