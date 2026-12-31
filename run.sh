#!/bin/sh
# Builds Kala.app into build/ and opens it. Pass --no-open to only build.
set -e
cd "$(dirname "$0")"
swift build -c release
app=build/Kala.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -R Sources/Kala/Fonts Sources/Kala/Pictures logo/AppIcon.icns "$app/Contents/Resources/"
cp "$(swift build -c release --show-bin-path)/Kala" "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.lazlanrafar.kala</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleName</key><string>Kala</string>
<key>CFBundleExecutable</key><string>Kala</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Kala records your voiceover onto the timeline.</string>
<key>ATSApplicationFontsPath</key><string>Fonts</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
[ "$1" = "--no-open" ] && exit

# Once: the app was called Goenting until 2026-12-31. Its projects, settings and the paths inside them move along.
old="$HOME/Library/Application Support/Goenting" new="$HOME/Library/Application Support/Kala"
if [ -d "$old" ]; then
    if pgrep -xq Goenting; then echo "Quit Goenting first, then run this again."; exit 1; fi
    if [ -e "$new" ]; then echo "Both $old and $new exist. Nothing was moved."; exit 1; fi
    paths='s#(Application( |%20)Support\\?/)Goenting#\1Kala#g'
    defaults export com.lazlanrafar.goenting - | sed -E "$paths" | defaults import com.lazlanrafar.kala -
    grep -rl --include='*.json' Goenting "$old" | while IFS= read -r file; do
        # With its date, which Home shows and sorts by.
        sed -E "$paths" "$file" > "$file.new" && touch -r "$file" "$file.new" && mv "$file.new" "$file"
    done
    mv "$old" "$new"
fi
open "$app"
