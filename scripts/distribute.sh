#!/usr/bin/env bash
# Release pipeline, after Timeit's: Developer ID signing with the hardened runtime, notarisation and stapling of the
# app and the disk image, then a Sparkle-signed update archive and its appcast entry. Runs in CI (release.yml) with
# the secrets listed in docs/RELEASING.md.
#
# The version comes from RELEASE_TAG, the build number from BUILD_NUMBER (the release workflow's run number, which
# only grows, whatever the channel). Sparkle compares build numbers.
#   vX.Y.Z            stable   X.Y.Z
#   vX.Y.Z-beta[.N]   beta     X.Y.Z-beta[.N]
#   nightly           nightly  <MARKETING_VERSION of the project>-nightly.<BUILD_NUMBER>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
: "${RELEASE_TAG:?}" "${BUILD_NUMBER:?}" "${APPLE_TEAM_ID:?}" "${APPLE_API_KEY_PATH:?}"
: "${APPLE_API_KEY_ID:?}" "${APPLE_API_ISSUER_ID:?}" "${SPARKLE_PUBLIC_ED_KEY:?}"
: "${SPARKLE_PRIVATE_KEY_FILE:?}" "${SIGNING_KEYCHAIN:?}" "${BALLAST_FEED_URL:?}"
[[ "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || { echo 'BUILD_NUMBER must be a positive integer.' >&2; exit 1; }
SEMVER='(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)'
if [[ "$RELEASE_TAG" =~ ^v${SEMVER}$ ]]; then
  CHANNEL=stable
  VERSION="${RELEASE_TAG#v}"
elif [[ "$RELEASE_TAG" =~ ^v${SEMVER}-beta(\.[1-9][0-9]*)?$ ]]; then
  CHANNEL=beta
  VERSION="${RELEASE_TAG#v}"
elif [[ "$RELEASE_TAG" == nightly ]]; then
  CHANNEL=nightly
  BASE=$(xcodebuild -project Ballast.xcodeproj -target Ballast -showBuildSettings 2>/dev/null |
    awk '/ MARKETING_VERSION =/ {print $3}')
  [[ "$BASE" =~ ^${SEMVER}$ ]] || { echo "Unexpected MARKETING_VERSION: $BASE" >&2; exit 1; }
  VERSION="$BASE-nightly.$BUILD_NUMBER"
else
  echo 'RELEASE_TAG must be vX.Y.Z, vX.Y.Z-beta[.N] or nightly.' >&2
  exit 1
fi
NAME="Ballast-$VERSION"
OUT="$ROOT/artifacts/distribution/$VERSION"
[[ ! -e "$OUT" ]] || { echo 'Output directory already exists.' >&2; exit 1; }
mkdir -p "$OUT"
bash scripts/build.sh release MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" > /dev/null
APP="$ROOT/artifacts/Ballast.app"
PLIST="$APP/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PLIST")" == "$VERSION" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$PLIST")" == "$BUILD_NUMBER" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print SUFeedURL' "$PLIST")" == "$BALLAST_FEED_URL" ]]
/usr/libexec/PlistBuddy -c "Set BallastReleaseChannel $CHANNEL" "$PLIST"
/usr/libexec/PlistBuddy -c 'Set BallastUpdatesEnabled true' "$PLIST"
/usr/libexec/PlistBuddy -c "Add SUPublicEDKey string $SPARKLE_PUBLIC_ED_KEY" "$PLIST"
IDENTITY=$(security find-identity -v -p codesigning "$SIGNING_KEYCHAIN" |
  sed -nE "s/.*([A-F0-9]{40}).*Developer ID Application:.*\($APPLE_TEAM_ID\).*/\1/p")
[[ "$IDENTITY" =~ ^[A-F0-9]{40}$ ]] || { echo 'Expected one Developer ID Application identity for the configured team.' >&2; exit 1; }
sign() { codesign --force --sign "$IDENTITY" --keychain "$SIGNING_KEYCHAIN" --options runtime --timestamp "$@"; }
FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
sign "$FRAMEWORK/Versions/B/Autoupdate"
sign "$FRAMEWORK/Versions/B/Updater.app"
sign "$FRAMEWORK/Versions/B/XPCServices/Downloader.xpc"
sign "$FRAMEWORK/Versions/B/XPCServices/Installer.xpc"
sign "$FRAMEWORK"
for bundle in "$APP/Contents/Resources/"*.bundle; do [[ -d "$bundle" ]] && sign "$bundle"; done
sign --entitlements Config/Ballast.entitlements "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
ARCHITECTURES=" $(lipo -archs "$APP/Contents/MacOS/Ballast") "
[[ "$ARCHITECTURES" == *" arm64 "* && "$ARCHITECTURES" == *" x86_64 "* ]]
ditto "$ROOT/build/Build/Products/Release/Ballast.app.dSYM" "$OUT/Ballast.app.dSYM"
notarize() {
  local file="$1" name="$2" status=0
  xcrun notarytool submit "$file" --key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY_ID" \
    --issuer "$APPLE_API_ISSUER_ID" --wait --timeout 30m --output-format json > "$OUT/$name-notary.json" || status=$?
  local request
  request=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id", ""))' "$OUT/$name-notary.json")
  if [[ -n "$request" ]]; then
    xcrun notarytool log "$request" --key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY_ID" \
      --issuer "$APPLE_API_ISSUER_ID" "$OUT/$name-notary-log.json"
  fi
  [[ "$status" == 0 ]]
  python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["status"] == "Accepted"' "$OUT/$name-notary.json"
}
ditto -c -k --keepParent "$APP" "$OUT/submission.zip"
notarize "$OUT/submission.zip" app
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
syspolicy_check distribution "$APP"
rm "$OUT/submission.zip"
ditto -c -k --keepParent "$APP" "$OUT/$NAME.zip"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Ballast.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname Ballast -srcfolder "$STAGE" -ov -format UDZO "$OUT/$NAME.dmg"
sign "$OUT/$NAME.dmg"
notarize "$OUT/$NAME.dmg" dmg
xcrun stapler staple "$OUT/$NAME.dmg"
xcrun stapler validate "$OUT/$NAME.dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$OUT/$NAME.dmg"
ditto -c -k --keepParent "$OUT/Ballast.app.dSYM" "$OUT/$NAME.dSYM.zip"
# The appcast entry of the update archive: release.yml rebuilds the whole feed from these files and signs it.
SIGN_UPDATE="$ROOT/build/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
SIGNATURE=$("$SIGN_UPDATE" --ed-key-file "$SPARKLE_PRIVATE_KEY_FILE" -p "$OUT/$NAME.zip")
python3 scripts/appcast.py entry --output "$OUT/$NAME.appcast.json" --channel "$CHANNEL" \
  --version "$BUILD_NUMBER" --short-version "$VERSION" \
  --minimum-system-version "$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$PLIST")" \
  --archive "$OUT/$NAME.zip" --ed-signature "$SIGNATURE" --commit "$(git rev-parse HEAD)"
(cd "$OUT" && shasum -a 256 "$NAME.zip" "$NAME.dmg" "$NAME.dSYM.zip" > SHA256SUMS)
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  { echo "output=$OUT"; echo "channel=$CHANNEL"; echo "version=$VERSION"; echo "name=$NAME"; } >> "$GITHUB_OUTPUT"
fi
printf '%s\n' "$OUT"
