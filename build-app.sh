#!/bin/sh
# Builds the release binary and wraps it as Vola.app (a normal macOS app you can drag to /Applications).
set -e
cd "$(dirname "$0")"
swift build -c release
# The version shown in About. The release workflow sets VERSION from the tag (v1.2.3) and BUILD from the run number.
VERSION="${VERSION:-1.2.0}"
BUILD="${BUILD:-3}"
# APP=build/dev/Vola.app ./build-app.sh builds a second copy, leaving a running build/Vola.app alone.
APP="${APP:-build/Vola.app}"
# Absolute from here on: actool hands the work to a helper process whose working directory is not this one (a relative
# path was once resolved inside another project), so nothing passed to it may be relative.
case "$APP" in /*) ;; *) APP="$PWD/$APP" ;; esac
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
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Vola</string>
<key>CFBundleDisplayName</key><string>Vola</string>
<key>CFBundleIdentifier</key><string>local.vola.app</string>
<key>CFBundleExecutable</key><string>Vola</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>CFBundleDevelopmentRegion</key><string>es</string>
<key>CFBundleLocalizations</key><array><string>es</string><string>ca</string><string>en</string></array>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSAccentColorName</key><string>AccentColor</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
# The SDK recorded here decides whether macOS draws the app with Liquid Glass (needs 26 or later).
xcrun vtool -show-build "$APP/Contents/MacOS/Vola" 2>/dev/null | grep -E "minos|sdk" || true
echo "Built $APP"
