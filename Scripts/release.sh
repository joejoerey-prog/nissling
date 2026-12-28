#!/bin/zsh
# Builds the public Nissling download from the committed code: an ad-hoc signed app with no
# Apple team, checked for personal strings, in dist/Nissling-<version>.dmg with a SHA-256 file.
# Uploads and publishes nothing.
set -euo pipefail
cd "${0:A:h}/.."

git diff --quiet HEAD || { echo "Commit or discard your changes first: the build must match a commit."; exit 1; }
COMMIT=$(git rev-parse --short HEAD)
BUILD=$(git rev-list --count HEAD)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "==> Clean copy of $COMMIT"
mkdir "$WORK/src"
git archive HEAD | tar -x -C "$WORK/src"

echo "==> Building Nissling (Release, ad-hoc, build $BUILD)"
xcodebuild -project "$WORK/src/Vexi.xcodeproj" -scheme Vexi -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$WORK/dd" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  CURRENT_PROJECT_VERSION="$BUILD" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO -quiet build
APP="$WORK/dd/Build/Products/Release/Nissling.app"
VERSION=$(defaults read "$APP/Contents/Info" CFBundleShortVersionString)

echo "==> Checking the signature"
codesign --verify --strict --deep "$APP"
SIGNATURE=$(codesign -dv "$APP" 2>&1)
print -r -- "$SIGNATURE" | grep -q "Signature=adhoc" || { echo "Not ad-hoc signed."; exit 1; }
print -r -- "$SIGNATURE" | grep -q "TeamIdentifier=not set" || { echo "An Apple team is in the signature."; exit 1; }
print -r -- "$SIGNATURE" | grep -q "flags=.*runtime" || { echo "The hardened runtime is off."; exit 1; }
ENTITLEMENTS=$(codesign -d --entitlements - "$APP" 2>/dev/null)
[[ -n "$ENTITLEMENTS" && "$ENTITLEMENTS" != *get-task-allow* ]] || { echo "Entitlements are missing or allow debugging."; exit 1; }

echo "==> Checking for personal strings"
# Allowed: the bundle ID (kept by decision), the public repository link, and the fake test home.
# Allowed strings are removed before the search. A home path needs a name and a slash, because
# machine code can split "/Users/fake" into broken pieces.
FOUND=$(find "$APP" -type f -print0 | xargs -0 perl -0777 -ne '
  s#com\.joerey\.vexi|joejoerey-prog/nissling|/Users/(?:fake|Shared)/##gi;
  print "$1\n" while /(.{0,30}(?:joerey|gmail\.com|\/Users\/[A-Za-z0-9._-]{2,}\/).{0,30})/gis' | sort -u)
if [[ -n "$FOUND" ]]; then
  echo "Personal strings found in the app:"; print -r -- "$FOUND"; exit 1
fi

echo "==> Making the disk image"
mkdir -p dist "$WORK/stage"
ditto "$APP" "$WORK/stage/Nissling.app"
ln -s /Applications "$WORK/stage/Applications"
DMG="Nissling-$VERSION.dmg"
hdiutil create -quiet -volname "Nissling $VERSION" -srcfolder "$WORK/stage" -ov -format UDZO "dist/$DMG"
(cd dist && shasum -a 256 "$DMG" > "$DMG.sha256")

echo "==> dist/$DMG (commit $COMMIT)"
cat "dist/$DMG.sha256"
echo "Next: test it on a clean Mac account with Open Anyway. Nothing was uploaded."
