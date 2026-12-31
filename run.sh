#!/bin/sh
# Builds Goenting.app into build/ and opens it. Pass --no-open to only build.
set -e
cd "$(dirname "$0")"
swift build -c release
app=build/Goenting.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -R Sources/Goenting/Fonts logo/AppIcon.icns "$app/Contents/Resources/"
cp "$(swift build -c release --show-bin-path)/Goenting" "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.lazlanrafar.goenting</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleName</key><string>Goenting</string>
<key>CFBundleExecutable</key><string>Goenting</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Goenting records your voiceover onto the timeline.</string>
<key>ATSApplicationFontsPath</key><string>Fonts</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
[ "$1" = "--no-open" ] || open "$app"
