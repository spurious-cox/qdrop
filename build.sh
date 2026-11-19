#!/bin/zsh
# Build QDrop.app (Developer ID signed, hardened runtime) into dist/. --install also copies it to /Applications.
set -e
cd "${0:A:h}"
VER=$(sed -n 's/^let appVersion = "\(.*\)"/\1/p' main.swift)
rm -rf dist; mkdir -p dist/QDrop.app/Contents/{MacOS,Resources}
swiftc -O -swift-version 5 -target arm64-apple-macos13 main.swift -o dist/QDrop.app/Contents/MacOS/QDrop
ICONKEY=""
for f in icon/MenuIcon*.png(N); do cp "$f" dist/QDrop.app/Contents/Resources/; done
if [[ -f icon/AppIcon.icns ]]; then cp icon/AppIcon.icns dist/QDrop.app/Contents/Resources/AppIcon.icns; ICONKEY="<key>CFBundleIconFile</key><string>AppIcon</string>"; fi
cat > dist/QDrop.app/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>QDrop</string>
<key>CFBundleIdentifier</key><string>com.timmccoy.qdrop</string>
<key>CFBundleExecutable</key><string>QDrop</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VER</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
$ICONKEY
<key>NSAppleEventsUsageDescription</key><string>QDrop asks Finder which files are selected so it can AirDrop them.</string>
<key>NSHumanReadableCopyright</key><string>Copyright © 2026 Tim McCoy.</string>
</dict></plist>
PL
cat > dist/entitlements.plist <<EN
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.automation.apple-events</key><true/>
</dict></plist>
EN
SIGN_ID="4208ABA3EC12F24C1F09C7BB624EFF68B44259DB"
codesign --force --timestamp --options runtime --entitlements dist/entitlements.plist --sign "$SIGN_ID" dist/QDrop.app
echo "built QDrop $VER"
if [[ "$1" == "--install" ]]; then
    pkill -x QDrop 2>/dev/null || true
    rm -rf /Applications/QDrop.app
    ditto dist/QDrop.app /Applications/QDrop.app
    open /Applications/QDrop.app
    echo "installed /Applications/QDrop.app"
fi
