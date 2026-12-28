#!/bin/bash
# Package the notarized app produced by Xcode. Does not upload or sign the DMG.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
cd "${1:?Supply the distribution directory containing notarized/Wacli Bar.app}"
app='notarized/Wacli Bar.app'
codesign --verify --deep --strict --all-architectures "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=4 "$app"
syspolicy_check distribution "$app"
version=$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")
swift "$here/Wallpaper.swift"
"${DMGBUILD:-dmgbuild}" -s "$here/settings.py" 'Wacli Bar' "$PWD/Wacli Bar $version.dmg"
hdiutil verify "Wacli Bar $version.dmg"
ditto -c -k --keepParent "$app" "Wacli Bar.zip"
