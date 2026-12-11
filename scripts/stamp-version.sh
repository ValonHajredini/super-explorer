#!/bin/bash
# Stamp the version into a bundle's Info.plist.
#
#   scripts/stamp-version.sh <path/to/Info.plist> [--distribution]
#
# One source of truth: the VERSION file at the repo root (e.g. 0.1.0) becomes CFBundleShortVersionString, and the number of
# commits on HEAD becomes CFBundleVersion (the build number — it only ever goes up on a branch). `--distribution` also marks
# the bundle as one that was built to be installed (`SEDistributionBuild`): such an app ignores every SE_* environment
# variable, so a test seam can never switch on in an installed app (see CLAUDE.md "Release builds").
set -euo pipefail

PLIST="${1:?usage: stamp-version.sh <Info.plist> [--distribution]}"
DISTRIBUTION="${2:-}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PB=/usr/libexec/PlistBuddy

VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
case "$VERSION" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "stamp-version: VERSION must look like 1.2.3, found '$VERSION'" >&2; exit 1 ;;
esac

# the build number: commits on HEAD. A shallow clone would count wrong, so say so instead of stamping a lie.
if git -C "$ROOT" rev-parse --is-shallow-repository 2>/dev/null | grep -q true; then
  echo "stamp-version: this clone is shallow, so the commit count (the build number) would be wrong; run 'git fetch --unshallow'" >&2
  exit 1
fi
BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || true)"
BUILD="${BUILD:-1}"

"$PB" -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
"$PB" -c "Set :CFBundleVersion $BUILD" "$PLIST"

if [ "$DISTRIBUTION" = "--distribution" ]; then
  "$PB" -c "Delete :SEDistributionBuild" "$PLIST" >/dev/null 2>&1 || true
  "$PB" -c "Add :SEDistributionBuild bool true" "$PLIST"
elif [ -n "$DISTRIBUTION" ]; then
  echo "stamp-version: unknown option '$DISTRIBUTION'" >&2
  exit 1
fi

echo "stamped $VERSION ($BUILD)$([ -n "$DISTRIBUTION" ] && echo ' distribution build')"
