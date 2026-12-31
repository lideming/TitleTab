#!/bin/bash
# Build TitleTab.app into ./build
set -euo pipefail
cd "$(dirname "$0")"
APP=build/TitleTab.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macosx14.0 Sources/*.swift -o build/TitleTab-$arch
done
lipo -create build/TitleTab-arm64 build/TitleTab-x86_64 -output "$APP/Contents/MacOS/TitleTab"
strip -S -x "$APP/Contents/MacOS/TitleTab"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.titletab</string>
<key>CFBundleName</key><string>TitleTab</string>
<key>CFBundleExecutable</key><string>TitleTab</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.5.1</string>
<key>CFBundleVersion</key><string>9</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
EOF
# A fixed certificate keeps the macOS permission across rebuilds; ad-hoc signing does not.
# "TitleTab Release" signs the releases; "TitleTab Local Signing" is for your own builds.
ID=-
for name in "TitleTab Release" "TitleTab Local Signing"; do
  if security find-certificate -c "$name" >/dev/null 2>&1; then ID=$name; break; fi
done
[ "$ID" != - ] || echo "warning: no signing certificate, signing ad-hoc"
codesign --force --sign "$ID" "$APP"
echo "built $APP"
