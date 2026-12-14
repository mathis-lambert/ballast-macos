#!/usr/bin/env bash
# Builds Ballast.app with xcodebuild into artifacts/. Debug by default; `release` for a universal Release build.
# Any further argument is passed to xcodebuild as a build setting, e.g. MARKETING_VERSION=1.2.3.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURATION=Debug
ARGS=()
if [[ "${1:-}" == release ]]; then
  CONFIGURATION=Release
  ARGS+=(ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO)
  shift
fi
ARGS+=("$@")
xcodebuild -project "$ROOT/Ballast.xcodeproj" -scheme Ballast -configuration "$CONFIGURATION" \
  -derivedDataPath "$ROOT/build" -destination 'generic/platform=macOS' ${ARGS[@]+"${ARGS[@]}"} \
  ${BALLAST_FEED_URL:+BALLAST_FEED_URL="$BALLAST_FEED_URL"} build >&2
mkdir -p "$ROOT/artifacts"
rm -rf "$ROOT/artifacts/Ballast.app"
ditto "$ROOT/build/Build/Products/$CONFIGURATION/Ballast.app" "$ROOT/artifacts/Ballast.app"
printf '%s\n' "$ROOT/artifacts/Ballast.app"
