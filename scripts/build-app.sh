#!/bin/bash
# Builds dist/QuickFiles.app (Apple silicon and Intel) and dist/QuickFiles.dmg.
set -euo pipefail
cd "$(dirname "$0")/.."

flags=(-c release --arch arm64 --arch x86_64 --product QuickFiles)
swift build "${flags[@]}"
binary="$(swift build "${flags[@]}" --show-bin-path)/QuickFiles"

app=dist/QuickFiles.app
rm -rf dist
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/zh-Hans.lproj"
cp "$binary" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp Resources/AppIcon.icns "$app/Contents/Resources/"

# Without a Developer ID the app is signed ad hoc, so macOS asks for confirmation on first launch.
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"

staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
cp -R "$app" "$staging/"
ln -s /Applications "$staging/Applications"
hdiutil create -quiet -volname QuickFiles -srcfolder "$staging" -format UDZO -ov dist/QuickFiles.dmg
echo "dist/QuickFiles.dmg"
