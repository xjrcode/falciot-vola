#!/bin/sh
# Builds the release binary and wraps it as Vola.app (a normal macOS app you can drag to /Applications).
set -e
cd "$(dirname "$0")"
# No Keychain or netrc lookups: every package, Sparkle's binary included, is public (SwiftPM otherwise asks the
# Keychain for credentials before it downloads a binary artifact).
swift build -c release --disable-keychain --disable-netrc
# The version: shown in About, and the one updates compare (MECHANICS.md, "Updates"): change it to publish an update.
# BUILD, the build number (the release workflow's run number), is shown in About and is never offered as an update.
VERSION="${VERSION:-1.6.3}"
BUILD="${BUILD:-3}"
# APP=build/dev/Vola.app ./build-app.sh builds a second copy, leaving a running build/Vola.app alone.
APP="${APP:-build/Vola.app}"
# Absolute from here on: actool hands the work to a helper process whose working directory is not this one (a relative
# path was once resolved inside another project), so nothing passed to it may be relative.
case "$APP" in /*) ;; *) APP="$PWD/$APP" ;; esac
# Sparkle compares CFBundleVersion, which is VERSION: numbers only (1.2 or 1.2.3), never text.
echo "$VERSION" | grep -Eq '^[0-9]+(\.[0-9]+){1,2}$' || { echo "build-app.sh: VERSION must be like 1.2 or 1.2.3, not '$VERSION'" >&2; exit 1; }
echo "$BUILD" | grep -Eq '^[0-9]+$' || { echo "build-app.sh: BUILD must be a number, not '$BUILD'" >&2; exit 1; }

# Updates (Sparkle; MECHANICS.md, "Updates"). Resources/sparkle-public-key.txt holds the public key that checks them;
# while it holds the placeholder (or anything that is not a key) the copy is built with updates off. UPDATES_RELEASE=1
# (set by the release workflow when it can sign the appcast) refuses to build without a key, and refuses the test
# overrides below.
FEED_URL="https://github.com/xjrcode/falciot-vola/releases/latest/download/appcast.xml"
KEY_FILE="Resources/sparkle-public-key.txt"
BUNDLE_ID="xjrcode.vola"
UPDATE_TEST_PLIST=""
# For the end-to-end update test only: UPDATE_TEST=1 with UPDATE_FEED_URL, UPDATE_PUBLIC_KEY_FILE and UPDATE_BUNDLE_ID.
# Such a copy says so in its Info.plist (VolaUpdateTest), runs its updater with --profile and never relaunches itself.
if [ -n "${UPDATE_TEST:-}${UPDATE_FEED_URL:-}${UPDATE_PUBLIC_KEY_FILE:-}${UPDATE_BUNDLE_ID:-}" ]; then
  [ "${UPDATES_RELEASE:-}" != 1 ] || { echo "build-app.sh: a release build takes no UPDATE_TEST or UPDATE_* overrides" >&2; exit 1; }
  [ "${UPDATE_TEST:-}" = 1 ] || { echo "build-app.sh: UPDATE_FEED_URL, UPDATE_PUBLIC_KEY_FILE and UPDATE_BUNDLE_ID need UPDATE_TEST=1" >&2; exit 1; }
  FEED_URL="${UPDATE_FEED_URL:-$FEED_URL}"
  KEY_FILE="${UPDATE_PUBLIC_KEY_FILE:-$KEY_FILE}"
  BUNDLE_ID="${UPDATE_BUNDLE_ID:-$BUNDLE_ID}"
  UPDATE_TEST_PLIST="<key>VolaUpdateTest</key><true/>"
fi
UPDATE_KEY=$(head -n 1 "$KEY_FILE" 2>/dev/null | tr -d '[:space:]')
# A key is the base64 of 32 bytes.
if [ "$(printf '%s' "$UPDATE_KEY" | base64 -D 2>/dev/null | wc -c | tr -d ' ')" = 32 ]; then
  UPDATE_KEY_PLIST="<key>SUPublicEDKey</key><string>$UPDATE_KEY</string>"
elif [ "${UPDATES_RELEASE:-}" = 1 ]; then
  echo "build-app.sh: $KEY_FILE holds no public update key (still the placeholder?). A release that publishes an appcast" >&2
  echo "  must carry the public key of the SPARKLE_PRIVATE_KEY secret: see MECHANICS.md, \"Updates\", to make the pair." >&2
  exit 1
else
  echo "build-app.sh: no public update key in $KEY_FILE: this copy is built with updates off." >&2
  UPDATE_KEY_PLIST=""
fi

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Vola "$APP/Contents/MacOS/Vola"
# No debug map in the shipped binary: it names every object file by the absolute path of the build. The linker's
# signature goes first (strip would warn that it invalidates it); the bundle is signed again at the end.
codesign --remove-signature "$APP/Contents/MacOS/Vola"
xcrun strip -S "$APP/Contents/MacOS/Vola"
# The bundle's AppIcon.icns and Assets.car are written by actool below, from Resources/AppIcon.icon.
for l in Resources/*.lproj; do mkdir -p "$APP/Contents/Resources/$(basename "$l")"; cp "$l"/* "$APP/Contents/Resources/$(basename "$l")/"; done
# Accent colour for the native controls (checkboxes, selection, focus ring): an asset catalog with one colour.
# macOS applies it only while the system accent is "Multicolour"; Vola's own drawing uses the same colour directly.
ASSETS="$PWD/.build/accent/Assets.xcassets"
mkdir -p "$ASSETS/AccentColor.colorset"
echo '{"info":{"author":"xcode","version":1}}' > "$ASSETS/Contents.json"
cat > "$ASSETS/AccentColor.colorset/Contents.json" <<JSON
{"info":{"author":"xcode","version":1},"colors":[
 {"idiom":"universal","color":{"color-space":"srgb","components":{"red":"0x29","green":"0x6B","blue":"0x9E","alpha":"1.000"}}},
 {"idiom":"universal","appearances":[{"appearance":"luminosity","value":"dark"}],
  "color":{"color-space":"srgb","components":{"red":"0x31","green":"0x7F","blue":"0xA5","alpha":"1.000"}}}]}
JSON
# Resources/AppIcon.icon is the Icon Composer file, drawn by hand and the icon's only source: macOS 26 draws it with
# Liquid Glass and its dark and tinted variants. actool also writes the bundle's AppIcon.icns from it (CFBundleIconFile).
xcrun actool "$ASSETS" "$PWD/Resources/AppIcon.icon" --app-icon AppIcon --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 26.0 \
  --accent-color AccentColor --output-partial-info-plist "$PWD/.build/accent/partial.plist" > .build/accent/actool.log 2>&1 || {
  echo "build-app.sh: actool failed compiling the accent colour and the icon; see .build/accent/actool.log" >&2; exit 1; }
# CFBundleVersion is VERSION, not BUILD: Sparkle compares it with the appcast's sparkle:version, so a rebuild of the
# same version is never offered (MECHANICS.md, "Updates"). The build number is VolaBuildNumber.
# SUShowReleaseNotes is left out: Sparkle's update window then shows the release notes the appcast item carries
# (tools/release-notes.py; MECHANICS.md, "Updates"). Set to false, it would hide them whatever the appcast holds.
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Vola</string>
<key>CFBundleDisplayName</key><string>Vola</string>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleExecutable</key><string>Vola</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>VolaBuildNumber</key><string>$BUILD</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>CFBundleDevelopmentRegion</key><string>es</string>
<key>CFBundleLocalizations</key><array><string>es</string><string>ca</string><string>en</string></array>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSAccentColorName</key><string>AccentColor</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
<key>SUFeedURL</key><string>$FEED_URL</string>
$UPDATE_KEY_PLIST
<key>SUEnableSystemProfiling</key><false/>
<key>SUVerifyUpdateBeforeExtraction</key><true/>
$UPDATE_TEST_PLIST
</dict></plist>
PLIST
plutil -lint -s "$APP/Contents/Info.plist"

# Sparkle.framework, from the binary artifact SwiftPM resolved (Package.swift pins its version), copied with ditto so
# its symlinks stay symlinks. Its XPC services are only needed by sandboxed apps (Sparkle's documentation): left out.
SPARKLE=$(find .build/artifacts -type d -path '*/Sparkle.xcframework/macos-*/Sparkle.framework' -not -path '*/extract/*' -prune 2>/dev/null | head -n 1)
[ -n "$SPARKLE" ] || { echo "build-app.sh: Sparkle.framework not found under .build/artifacts (swift build resolves it)" >&2; exit 1; }
FW="$APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$APP/Contents/Frameworks"
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE" "$FW"
# Sparkle's licence asks for its notice in every copy: NOTICE carries it, in the app's Resources.
cp NOTICE "$APP/Contents/Resources/NOTICE"
FWV="$FW/Versions/$(readlink "$FW/Versions/Current")"
rm -rf "$FWV/XPCServices" "$FW/XPCServices"
# Signed from the inside out as Sparkle's documentation does it, ad hoc like the app (no Developer ID), then the app.
# SIGN_IDENTITY: the name of a "Developer ID Application" identity in the keychain. Without it the app is signed
# ad hoc, as a local build always was. With it, everything gets the hardened runtime and a secure timestamp, which
# is what notarization asks for.
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [ "$SIGN_IDENTITY" = "-" ]; then APP_SIGN_FLAGS=(); NESTED_FLAGS=(-o runtime)
else APP_SIGN_FLAGS=(-o runtime --timestamp); NESTED_FLAGS=(-o runtime --timestamp); fi
codesign --force --sign "$SIGN_IDENTITY" "${NESTED_FLAGS[@]}" "$FWV/Autoupdate"
codesign --force --sign "$SIGN_IDENTITY" "${NESTED_FLAGS[@]}" "$FWV/Updater.app"
codesign --force --sign "$SIGN_IDENTITY" "${NESTED_FLAGS[@]}" "$FW"
codesign --force --sign "$SIGN_IDENTITY" ${APP_SIGN_FLAGS[@]+"${APP_SIGN_FLAGS[@]}"} "$APP"
codesign --verify --deep --strict "$APP"

# NOTARY_PROFILE: a profile saved with `xcrun notarytool store-credentials <name>`. With it (and a Developer ID
# identity) the app is sent to Apple's notary service and the ticket is stapled to it, so it opens on any Mac with
# no warning even offline. This takes a few minutes and needs the network.
if [ -n "${NOTARY_PROFILE:-}" ]; then
  [ "$SIGN_IDENTITY" != "-" ] || { echo "NOTARY_PROFILE needs SIGN_IDENTITY (a Developer ID identity)." >&2; exit 1; }
  NOTARY_ZIP="$(mktemp -d)/Vola.zip"
  ditto -c -k --keepParent "$APP" "$NOTARY_ZIP"
  # NOTARY_KEYCHAIN: the keychain file that holds the profile, when it is not the login keychain (the workflow).
  xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$NOTARY_PROFILE" ${NOTARY_KEYCHAIN:+--keychain "$NOTARY_KEYCHAIN"} --wait
  xcrun stapler staple "$APP"
  spctl -a -vv "$APP"
fi
# The SDK recorded here decides whether macOS draws the app with Liquid Glass (needs 26 or later).
xcrun vtool -show-build "$APP/Contents/MacOS/Vola" 2>/dev/null | grep -E "minos|sdk" || true
echo "Built $APP"
