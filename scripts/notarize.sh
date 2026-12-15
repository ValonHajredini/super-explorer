#!/bin/bash
# Have Apple notarize a Developer ID signed app or disk image, and staple the ticket to it.
#
#   scripts/notarize.sh <app | dmg>
#
# Needs an App Store Connect API key, named by the environment (nothing of it is kept in the repository):
#   NOTARY_KEY_ID, NOTARY_ISSUER, and NOTARY_KEY (default ~/.appstoreconnect/private_keys/AuthKey_<id>.p8)
# THIS UPLOADS the file to Apple.
set -euo pipefail

TARGET="${1:?usage: notarize.sh <app | dmg>}"
# Notarizing is what lets a copy open on other Macs: an app that obeys the SE_* test variables is never sent (H4, as make-dmg.sh).
if [ -d "$TARGET" ] && [ "$(/usr/libexec/PlistBuddy -c 'Print :SEDistributionBuild' "$TARGET/Contents/Info.plist" 2>/dev/null)" != "true" ]; then
  echo "notarize: $TARGET is not a distribution build (it obeys the SE_* test variables), so it is not sent. Run make release first." >&2
  exit 1
fi
: "${NOTARY_KEY_ID:?set NOTARY_KEY_ID}" "${NOTARY_ISSUER:?set NOTARY_ISSUER}"
KEY="${NOTARY_KEY:-$HOME/.appstoreconnect/private_keys/AuthKey_$NOTARY_KEY_ID.p8}"
[ -f "$KEY" ] || { echo "notarize: no key at $KEY" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
UPLOAD="$TARGET"
if [ -d "$TARGET" ]; then  # an app goes up as a zip
  UPLOAD="$WORK/app.zip"
  ditto -c -k --keepParent "$TARGET" "$UPLOAD"
fi

RESULT="$(xcrun notarytool submit "$UPLOAD" --key "$KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" --wait 2>&1)" || true
echo "$RESULT" | tail -4
if ! echo "$RESULT" | grep -q 'status: Accepted'; then
  ID="$(echo "$RESULT" | awk '/^ *id:/ {print $2; exit}')"
  [ -n "$ID" ] && xcrun notarytool log "$ID" --key "$KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" >&2
  echo "notarize: Apple did not accept $TARGET" >&2
  exit 1
fi
xcrun stapler staple "$TARGET"
# a stapled disk image was rewritten in place: give it back as a new file, so an open Finder window draws its custom icon again (X12/X13)
if [ -f "$TARGET" ]; then
  ditto "$TARGET" "$WORK/stapled" && mv -f "$WORK/stapled" "$TARGET"
fi
