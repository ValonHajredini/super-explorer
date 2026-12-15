#!/bin/bash
# Package a built Super Explorer.app into a disk image: the app, a link to /Applications, and a window that says "drag the app
# onto Applications" (a .DS_Store written by scripts/dmg-layout.swift). Only tools macOS and Xcode bring: hdiutil, ditto, xattr, swiftc.
#
#   scripts/make-dmg.sh <app> <out.dmg> [identity]
#
# `identity` (make dmg SIGN_ID=…) also signs the .dmg itself. Nothing is notarized and nothing is uploaded.
# DMG_LAYOUT=0 leaves the window to Finder's defaults (no .DS_Store, no background picture).
# Resources/dmg/background.tiff (X11: 540 × 360 pt, 1x + 2x) is the window's background: it goes to .background/ on the disk, and the
# .DS_Store is written once the image is mounted, so its bookmark names the picture on THAT volume.
set -euo pipefail

APP="${1:?usage: make-dmg.sh <app> <out.dmg> [identity]}"
OUT="${2:?usage: make-dmg.sh <app> <out.dmg> [identity]}"
IDENTITY="${3:-}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
APP_FILE="$(basename "$APP")"
VOLNAME="${APP_FILE%.app} $VERSION"

[ -d "$APP" ] || { echo "make-dmg: $APP is not a built app (run make release)" >&2; exit 1; }
# Only an installed-app build goes into a disk image (H4): any other one obeys the SE_* test variables (SE_E2E=1 starts the
# test driver), so it must not reach somebody else's Mac.
if [ "$(/usr/libexec/PlistBuddy -c 'Print :SEDistributionBuild' "$APP/Contents/Info.plist" 2>/dev/null)" != "true" ]; then
  echo "make-dmg: $APP is not a distribution build (it obeys the SE_* test variables), so it is not packaged. Run make dmg, or make release first." >&2
  exit 1
fi
mkdir -p "$(dirname "$OUT")"
WORK="$(mktemp -d "$(cd "$(dirname "$OUT")" && pwd)/.dmg-work.XXXXXX")"
MNT="$WORK/mnt"
ATTACHED=""
cleanup() {
  if [ -n "$ATTACHED" ]; then hdiutil detach "$MNT" -force >/dev/null 2>&1 || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

# 1. what goes on the disk
STAGE="$WORK/stage"
mkdir -p "$STAGE" "$MNT"
ditto "$APP" "$STAGE/$APP_FILE"          # keeps the signature, xattrs and symlinks of the bundle
ln -s /Applications "$STAGE/Applications"
cp "$APP/Contents/Resources/icon.icns" "$STAGE/.VolumeIcon.icns"
# fseventsd writes its log onto a volume when it unmounts (deleting it first does not help); this file tells it not to
mkdir "$STAGE/.fseventsd" && touch "$STAGE/.fseventsd/no_log"
BACKGROUND="$ROOT/Resources/dmg/background.tiff"
if [ "${DMG_LAYOUT:-1}" != "0" ]; then
  swiftc -O "$ROOT/scripts/dmg-layout.swift" -o "$WORK/dmg-layout" 2>&1 | { grep -v '^$' || true; }
  if [ -f "$BACKGROUND" ]; then
    mkdir "$STAGE/.background" && cp "$BACKGROUND" "$STAGE/.background/background.tiff"   # the .DS_Store follows in step 3
  else
    echo "make-dmg: $BACKGROUND is missing: the window gets no background picture" >&2
    "$WORK/dmg-layout" write "$STAGE/.DS_Store" "$APP_FILE" Applications
  fi
fi

# 2. a writable image big enough for it (+ 25 % and 8 MB of room), so the volume can get its icon flag
KB="$(du -sk "$STAGE" | awk '{print $1}')"
SIZE_MB="$(( (KB * 125 / 100) / 1024 + 8 ))"
hdiutil create -quiet -srcfolder "$STAGE" -volname "$VOLNAME" -fs HFS+ -format UDRW -size "${SIZE_MB}m" -ov "$WORK/rw.dmg"

# 3. mount it (not in Finder's sidebar, no window), tell Finder the volume has its own icon, unmount
hdiutil attach -quiet "$WORK/rw.dmg" -readwrite -nobrowse -noverify -noautoopen -mountpoint "$MNT"
ATTACHED=1
# com.apple.FinderInfo, 32 bytes: the custom-icon flag (0x0400) sits in bytes 8–9
if ! xattr -wx com.apple.FinderInfo "00 00 00 00 00 00 00 00 04 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00" "$MNT" 2>/dev/null; then
  echo "make-dmg: could not give the volume its icon (the disk image is fine without it)" >&2
fi
# the window with its background picture: the bookmark must name the picture on this very volume
if [ -d "$MNT/.background" ]; then
  "$WORK/dmg-layout" write "$MNT/.DS_Store" "$APP_FILE" Applications "$MNT/.background/background.tiff"
fi
# what the system added while it was mounted has no place in the download
rm -rf "$MNT/.Spotlight-V100" "$MNT/.Trashes" 2>/dev/null || true
sync
hdiutil detach -quiet "$MNT" || { sleep 2; hdiutil detach -quiet "$MNT" -force; }
ATTACHED=""

# 4. compress it into the read-only image people download — finished in the work folder, moved into place last (step 6)
FINAL="$WORK/final.dmg"
hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$FINAL"
if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" --timestamp "$FINAL"
fi
# 5. the .dmg file shows the app's icon in Finder (X12), not the generic disk-image document. Last: it lives in the file's extended
#    attributes, so neither the image's data nor its signature changes (a web download drops it; a Finder copy keeps it)
swiftc -O "$ROOT/scripts/file-icon.swift" -o "$WORK/file-icon" 2>&1 | { grep -v '^$' || true; }
"$WORK/file-icon" set "$APP/Contents/Resources/icon.icns" "$FINAL" || echo "make-dmg: the .dmg keeps the generic icon" >&2
# 6. into place in one step: Finder draws a file's icon when the file appears and does not draw it again for a change of extended
#    attributes alone (an icon set on the file in place kept showing the generic one in an open window)
rm -f "$OUT"
mv "$FINAL" "$OUT"
echo "built $OUT ($(du -h "$OUT" | awk '{print $1}'))"
