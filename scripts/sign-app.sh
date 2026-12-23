#!/bin/bash
# Sign a built Super Explorer.app.
#
#   scripts/sign-app.sh <app> [identity]
#
# Without an identity the app is signed ad hoc (`-s -`): a valid, sealed signature that lets it run on the Mac that built it
# (Apple-silicon Macs refuse a half-signed bundle). With one (`make release SIGN_ID="Developer ID Application: …"`) it is signed with
# that identity instead. It never notarizes and never uploads anything: a copy that reaches another Mac by download is quarantined
# and needs the one-time "Open Anyway" there (README).
set -euo pipefail

APP="${1:?usage: sign-app.sh <app> [identity]}"
IDENTITY="${2:-}"
HELPER="$APP/Contents/Library/LoginItems/Super Drop.app"
[ -d "$HELPER" ] || { echo "sign-app: the login helper is missing at $HELPER (make app builds it)" >&2; exit 1; }

# the Developer ID identities this Mac has — printed so SIGN_ID can be picked, never used unless it is passed
FOUND="$(security find-identity -v -p codesigning 2>/dev/null | grep 'Developer ID Application' || true)"
if [ -n "$FOUND" ]; then
  echo "Developer ID identities in the keychain (pass one as SIGN_ID=\"…\" to sign with it):"
  echo "$FOUND" | sed 's/^ */  /'
else
  echo "no Developer ID identity in the keychain"
fi

if [ -z "$IDENTITY" ]; then
  echo "signing ad hoc (no SIGN_ID given)"
  # inside out (NB3b): the login helper first, then the app that seals it. No --deep: that would sign the helper again with the app's terms.
  codesign --force --sign - --timestamp=none "$HELPER"
  codesign --force --sign - --timestamp=none "$APP"
else
  if ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "$IDENTITY"; then
    echo "sign-app: SIGN_ID '$IDENTITY' is not a valid code-signing identity in the keychain" >&2
    exit 1
  fi
  echo "signing with: $IDENTITY"
  # hardened runtime + Apple's timestamp: what notarization (scripts/notarize.sh) asks for
  # inside out (NB3b): the login helper (Bluetooth entitlement only: it asks Finder nothing) first, then the app that seals it. The two share the
  # Team ID, which is what lets the helper read the app's Keychain item and what X19's update check demands of nested code.
  # NB15: the helper gets the Bluetooth entitlement (and nothing else: no Location, no Apple Events)
  codesign --force --options runtime --timestamp --sign "$IDENTITY" \
    --entitlements "$(dirname "$0")/../Resources/SuperDropHelper.entitlements" "$HELPER"
  codesign --force --options runtime --timestamp --sign "$IDENTITY" \
    --entitlements "$(dirname "$0")/../Resources/SuperExplorer.entitlements" "$APP"
fi
codesign --verify --deep --strict "$APP"
echo "signature verified: $APP"
