#!/usr/bin/env bash
# Release pipeline, after Timeit's: Developer ID signing with the hardened runtime, notarisation and stapling of the
# app and the disk image, then a Sparkle-signed archive for the appcast. Runs in CI with the secrets below.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
: "${RELEASE_TAG:?}" "${BUILD_NUMBER:?}" "${APPLE_TEAM_ID:?}" "${APPLE_API_KEY_PATH:?}"
: "${APPLE_API_KEY_ID:?}" "${APPLE_API_ISSUER_ID:?}" "${SPARKLE_PUBLIC_ED_KEY:?}"
: "${SPARKLE_PRIVATE_KEY_FILE:?}" "${SIGNING_KEYCHAIN:?}" "${BALLAST_FEED_URL:?}"
[[ "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]
VERSION=$(xcodebuild -project Ballast.xcodeproj -target Ballast -showBuildSettings 2>/dev/null | awk '/ MARKETING_VERSION =/ {print $3}')
if [[ "$RELEASE_TAG" == "v$VERSION" ]]; then
  CHANNEL=stable
elif [[ "$RELEASE_TAG" == "v$VERSION-beta."* && "${RELEASE_TAG##*-beta.}" =~ ^[1-9][0-9]*$ ]]; then
  CHANNEL=beta
elif [[ "$RELEASE_TAG" == "nightly-$(git rev-parse HEAD)" ]]; then
  CHANNEL=nightly
else
  echo 'Tag must match the app version, or identify this nightly commit.' >&2
  exit 1
fi
OUT="$ROOT/artifacts/distribution/$RELEASE_TAG"
[[ ! -e "$OUT" ]] || { echo 'Output directory already exists.' >&2; exit 1; }
mkdir -p "$OUT"
bash scripts/build.sh release > /dev/null
APP="$ROOT/artifacts/Ballast.app"
PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set CFBundleVersion $BUILD_NUMBER" "$PLIST"
/usr/libexec/PlistBuddy -c "Set BallastReleaseChannel $CHANNEL" "$PLIST"
/usr/libexec/PlistBuddy -c 'Set BallastUpdatesEnabled true' "$PLIST"
/usr/libexec/PlistBuddy -c "Add SUPublicEDKey string $SPARKLE_PUBLIC_ED_KEY" "$PLIST"
IDENTITY=$(security find-identity -v -p codesigning "$SIGNING_KEYCHAIN" | sed -nE "s/.*([A-F0-9]{40}).*Developer ID Application:.*\($APPLE_TEAM_ID\).*/\1/p")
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
NAME="Ballast-$RELEASE_TAG"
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
# The Sparkle signature of the update archive, for the appcast entry.
SIGN_UPDATE="$ROOT/build/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
"$SIGN_UPDATE" --ed-key-file "$SPARKLE_PRIVATE_KEY_FILE" "$OUT/$NAME.zip" > "$OUT/$NAME.zip.sparkle"
(cd "$OUT" && shasum -a 256 "$NAME.zip" "$NAME.dmg" "$NAME.dSYM.zip" > SHA256SUMS)
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  { echo "output=$OUT"; echo "channel=$CHANNEL"; } >> "$GITHUB_OUTPUT"
fi
printf '%s\n' "$OUT"
