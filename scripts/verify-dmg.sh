#!/bin/bash
# Check a built disk image the way a person installing it would meet it — without installing anything.
#
#   scripts/verify-dmg.sh [dist/Super Explorer-<version>.dmg]      (make verify-dmg)
#
# It attaches the image read-only at a temporary mount point (not in Finder's sidebar, no window), checks what is on it, then detaches
# and deletes the mount point. It never copies the app anywhere and never opens it.
#   * the image's own checksum (hdiutil verify)
#   * the disk has the app, a link to /Applications and the window layout (.DS_Store, re-read by scripts/dmg-layout.swift), and the
#     background picture's bookmark finds the picture on the disk as it is mounted here (X11)
#   * the .dmg file itself shows the app's icon in Finder (X12)
#   * codesign --verify --deep --strict on the app inside the image
#   * the Info.plist: the version from VERSION, a numeric build, the category, the minimum macOS, the copyright, the folder document
#     type (Viewer, rank Alternate), the folder privacy usage descriptions, and SEDistributionBuild (the installed app ignores
#     every SE_* variable)
#   * the binary is arm64, linked against SDK 26 or newer (older SDKs run in compatibility mode: no Liquid Glass)
# Exit status 0 = every check passed.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DMG="${1:-$ROOT/dist/Super Explorer-$VERSION.dmg}"
PB=/usr/libexec/PlistBuddy

FAILED=0
pass() { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; FAILED=$((FAILED + 1)); }
check() { # check "<what>" <command…>
  local what="$1"; shift
  if "$@" >/dev/null 2>&1; then pass "$what"; else fail "$what"; fi
}

[ -f "$DMG" ] || { echo "verify-dmg: no such file: $DMG (run make dmg)" >&2; exit 1; }
echo "verifying $DMG"

MNT="$(mktemp -d "/private/tmp/${SE_VERIFY_PREFIX:-se-verify-dmg}.XXXXXX")"
TOOLS="$(mktemp -d "/private/tmp/${SE_VERIFY_PREFIX:-se-verify-dmg}-tools.XXXXXX")"
ATTACHED=""
cleanup() {
  if [ -n "$ATTACHED" ]; then
    hdiutil detach -quiet "$MNT" >/dev/null 2>&1 || { sleep 2; hdiutil detach -quiet "$MNT" -force >/dev/null 2>&1 || true; }
  fi
  rmdir "$MNT" 2>/dev/null || true
  rm -rf "$TOOLS"
}
trap cleanup EXIT

check "the disk image's checksum is valid (hdiutil verify)" hdiutil verify -quiet "$DMG"
if swiftc -O "$ROOT/scripts/file-icon.swift" -o "$TOOLS/file-icon" >/dev/null 2>&1; then
  check "the .dmg file shows the app's icon in Finder (custom icon)" "$TOOLS/file-icon" check "$DMG"
fi

if ! hdiutil attach -quiet "$DMG" -readonly -nobrowse -noverify -noautoopen -mountpoint "$MNT" >/dev/null 2>&1; then
  fail "the disk image attaches"
  exit 1
fi
ATTACHED=1
pass "the disk image attaches (read-only, at $MNT)"

APP="$MNT/Super Explorer.app"
PLIST="$APP/Contents/Info.plist"

# ---- what is on the disk
check "Super Explorer.app is on the disk" test -d "$APP"
check "Applications is a link to /Applications" test "$(readlink "$MNT/Applications" 2>/dev/null)" = "/Applications"
if [ -f "$MNT/.DS_Store" ]; then
  if swiftc -O "$ROOT/scripts/dmg-layout.swift" -o "$TOOLS/dmg-layout" >/dev/null 2>&1 && "$TOOLS/dmg-layout" check "$MNT/.DS_Store" >"$TOOLS/layout.txt" 2>&1; then
    pass "the window layout reads back ($(grep -c . "$TOOLS/layout.txt") records: $(grep -o 'WindowBounds=.*' "$TOOLS/layout.txt"))"
    # X11: the background picture, and Finder's way to it (a disk built from a checkout that has the picture must carry it)
    if [ -f "$ROOT/Resources/dmg/background.tiff" ]; then
      check "the disk carries the background picture (.background/background.tiff)" test -f "$MNT/.background/background.tiff"
    fi
    if [ -f "$MNT/.background/background.tiff" ]; then
      check "the window shows a picture (backgroundType 2)" grep -q "backgroundType=2" "$TOOLS/layout.txt"
      check "the background bookmark finds the picture on this disk, wherever it is mounted" grep -qF "background=$(cd "$MNT" && pwd -P)/.background/background.tiff" "$TOOLS/layout.txt"
    fi
  else
    fail "the window layout (.DS_Store) does not read back"
  fi
else
  echo "  note  no .DS_Store: Finder opens the disk with its default window (DMG_LAYOUT=0?)"
fi

[ -d "$APP" ] || { fail "nothing more to check without the app"; exit 1; }

# ---- the signature
check "codesign --verify --deep --strict passes" codesign --verify --deep --strict "$APP"
SIGNATURE="$(codesign -dv "$APP" 2>&1 | grep -E '^(Signature|Authority|Identifier)' | tr '\n' ' ')"
echo "        $SIGNATURE"

# ---- Info.plist
plist() { "$PB" -c "Print :$1" "$PLIST" 2>/dev/null; }
SHORT="$(plist CFBundleShortVersionString)"
BUILD="$(plist CFBundleVersion)"
[ "$SHORT" = "$VERSION" ] && pass "CFBundleShortVersionString is $SHORT (the VERSION file)" || fail "CFBundleShortVersionString is '$SHORT', VERSION says $VERSION"
case "$BUILD" in
  ''|*[!0-9]*) fail "CFBundleVersion is '$BUILD', not a number" ;;
  *) pass "CFBundleVersion is $BUILD (the commit count the app was built from)" ;;
esac
case "$DMG" in
  *"-$VERSION.dmg") pass "the file name carries the version" ;;
  *) fail "the file name does not end in -$VERSION.dmg" ;;
esac
[ "$(plist LSApplicationCategoryType)" = "public.app-category.productivity" ] && pass "category: productivity" || fail "LSApplicationCategoryType is not public.app-category.productivity"
[ "$(plist LSMinimumSystemVersion)" = "15.0" ] && pass "minimum macOS: 15.0" || fail "LSMinimumSystemVersion is not 15.0"
[ -n "$(plist NSHumanReadableCopyright)" ] && pass "copyright: $(plist NSHumanReadableCopyright)" || fail "NSHumanReadableCopyright is empty"
[ "$(plist SEDistributionBuild)" = "true" ] && pass "SEDistributionBuild is true (every SE_* variable is ignored)" || fail "SEDistributionBuild is not true: this is not a distribution build"
case "$(plist SEUpdateFeedURL)" in
  https://api.github.com/repos/*/releases/latest) pass "the updater's release feed: $(plist SEUpdateFeedURL)" ;;
  *) fail "SEUpdateFeedURL is missing or not an https GitHub releases/latest address" ;;
esac
[ "$(plist CFBundleDocumentTypes:0:CFBundleTypeRole)" = "Viewer" ] && [ "$(plist CFBundleDocumentTypes:0:LSHandlerRank)" = "Alternate" ] \
  && [ "$(plist CFBundleDocumentTypes:0:LSItemContentTypes:0)" = "public.folder" ] \
  && pass "opens folders: Viewer, rank Alternate (never the default app)" || fail "the folder document type is missing or not Viewer / Alternate"
MISSING=""
for key in NSDesktopFolderUsageDescription NSDocumentsFolderUsageDescription NSDownloadsFolderUsageDescription \
  NSRemovableVolumesUsageDescription NSNetworkVolumesUsageDescription NSFileProviderDomainUsageDescription \
  NSLocalNetworkUsageDescription NSBluetoothAlwaysUsageDescription NSLocationWhenInUseUsageDescription NSLocationUsageDescription; do
  [ -n "$(plist "$key")" ] || MISSING="$MISSING $key"
done
[ -z "$MISSING" ] && pass "every folder privacy prompt explains itself (usage descriptions)" || fail "usage descriptions missing:$MISSING"
[ "$(plist NSBonjourServices:0)" = "_sxnearby._tcp" ] && pass "Super Drop's Bonjour service is declared (Local Network, NB1)" || fail "NSBonjourServices does not list _sxnearby._tcp"
check "the icon is in the bundle" test -f "$APP/Contents/Resources/icon.icns"

# ---- NB3b: the login helper inside the app (Super Drop, "Receive when closed")
HELPER="$APP/Contents/Library/LoginItems/Super Drop.app"
HPLIST="$HELPER/Contents/Info.plist"
hplist() { "$PB" -c "Print :$1" "$HPLIST" 2>/dev/null; }
check "the login helper is in the app (Contents/Library/LoginItems/Super Drop.app)" test -d "$HELPER"
if [ -d "$HELPER" ]; then
  check "the login helper's signature is valid (codesign --verify --deep --strict)" codesign --verify --deep --strict "$HELPER"
  [ "$(hplist CFBundleIdentifier)" = "app.superexplorer.SuperExplorer.superdrop-helper" ] && pass "helper identifier: $(hplist CFBundleIdentifier)" || fail "the helper's CFBundleIdentifier is wrong"
  [ -z "$(hplist NSLocationWhenInUseUsageDescription)" ] && [ -z "$(hplist NSLocationUsageDescription)" ] \
    && pass "the helper has no Location keys (NB14: only the app asks for Location, and only after Continue)" || fail "the helper's Info.plist carries a Location key"
  codesign -d --entitlements - "$HELPER" 2>&1 | grep -q "personal-information.location" \
    && fail "the helper is signed with the Location entitlement" || pass "the helper is signed without the Location entitlement"
  [ -n "$(hplist NSBluetoothAlwaysUsageDescription)" ] \
    && pass "the helper explains the Bluetooth question (NB15: it keeps Bluetooth watch while Super Explorer is closed)" || fail "the helper's NSBluetoothAlwaysUsageDescription is missing"
  if [ -n "$(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')" ]; then  # an ad-hoc build is signed with no entitlements at all
    codesign -d --entitlements - "$HELPER" 2>&1 | grep -q "device.bluetooth" \
      && pass "the helper is signed with the Bluetooth entitlement" || fail "the helper is not signed with the Bluetooth entitlement"
  fi
  [ "$(hplist LSUIElement)" = "true" ] && pass "the helper has no Dock icon (LSUIElement)" || fail "the helper's LSUIElement is not true"
  [ "$(hplist CFBundleShortVersionString)" = "$VERSION" ] && [ "$(hplist CFBundleVersion)" = "$BUILD" ] \
    && pass "the helper is the app's version ($VERSION, $BUILD)" || fail "the helper's version differs from the app's"
  [ "$(hplist SEDistributionBuild)" = "true" ] && pass "the helper ignores every SE_* variable too" || fail "the helper is not stamped SEDistributionBuild"
  [ -n "$(hplist NSLocalNetworkUsageDescription)" ] && [ "$(hplist NSBonjourServices:0)" = "_sxnearby._tcp" ] \
    && pass "the helper explains the Local Network question and declares Super Drop's service" || fail "the helper's Local Network keys are missing"
  [ -n "$(hplist NSDownloadsFolderUsageDescription)" ] && pass "the helper explains the Downloads question (it saves the files it receives there)" || fail "the helper's NSDownloadsFolderUsageDescription is missing"
  # the same team as the app: what lets it read the app's Keychain item and what the updater demands of nested code
  APP_TEAM="$(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
  HELPER_TEAM="$(codesign -dv "$HELPER" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
  [ "$APP_TEAM" = "$HELPER_TEAM" ] && pass "the helper is signed by the app's team (${APP_TEAM:-ad hoc})" || fail "the helper's team ($HELPER_TEAM) is not the app's ($APP_TEAM)"
  HBIN="$HELPER/Contents/MacOS/SuperDropHelper"
  [ "$(lipo -archs "$HBIN" 2>/dev/null)" = "arm64" ] && pass "helper architecture: arm64" || fail "the helper is not arm64"
  [ "$(otool -l "$HBIN" 2>/dev/null | awk '/LC_BUILD_VERSION/{f=1} f&&/minos/{print $2; exit}')" = "15.0" ] && pass "the helper runs on macOS 15 and newer" || fail "the helper's minos is not 15.0"
fi

# ---- the binary
BIN="$APP/Contents/MacOS/$(plist CFBundleExecutable)"
[ -x "$BIN" ] && pass "the executable is there" || fail "the executable is missing"
[ "$(lipo -archs "$BIN" 2>/dev/null)" = "arm64" ] && pass "architecture: arm64" || fail "architecture is '$(lipo -archs "$BIN" 2>/dev/null)', not arm64"
SDK="$(otool -l "$BIN" 2>/dev/null | awk '/LC_BUILD_VERSION/{f=1} f&&/sdk/{print $2; exit}')"
case "$SDK" in
  2[6-9].*|[3-9][0-9].*) pass "linked against SDK $SDK (Liquid Glass needs 26 or newer)" ;;
  *) fail "linked against SDK '$SDK': macOS would run it in compatibility mode, without Liquid Glass" ;;
esac
MINOS="$(otool -l "$BIN" 2>/dev/null | awk '/LC_BUILD_VERSION/{f=1} f&&/minos/{print $2; exit}')"
[ "$MINOS" = "15.0" ] && pass "runs on macOS $MINOS and newer (LC_BUILD_VERSION minos)" || fail "minos is '$MINOS', not 15.0: the app would not open on macOS 15"

if [ "$FAILED" -eq 0 ]; then echo "all checks passed"; else echo "$FAILED check(s) FAILED"; fi
exit "$([ "$FAILED" -eq 0 ] && echo 0 || echo 1)"
