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
  codesign --force --deep --sign - --timestamp=none "$APP"
else
  if ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "$IDENTITY"; then
    echo "sign-app: SIGN_ID '$IDENTITY' is not a valid code-signing identity in the keychain" >&2
    exit 1
  fi
  echo "signing with: $IDENTITY"
  # hardened runtime + Apple's timestamp: what notarization (scripts/notarize.sh) asks for
  codesign --force --deep --options runtime --timestamp --sign "$IDENTITY" \
    --entitlements "$(dirname "$0")/../Resources/SuperExplorer.entitlements" "$APP"
fi
codesign --verify --deep --strict "$APP"
echo "signature verified: $APP"
