#!/bin/bash
# Build and zip the app with its user guide into ./build
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
ZIP=build/TitleTab-$(plutil -extract CFBundleShortVersionString raw build/TitleTab.app/Contents/Info.plist).zip
rm -rf build/TitleTab "$ZIP"
mkdir build/TitleTab
ditto --norsrc --noextattr build/TitleTab.app build/TitleTab/TitleTab.app
cp 使用说明.txt build/TitleTab/
ditto -c -k --norsrc --noextattr --keepParent build/TitleTab "$ZIP"
echo "packed $ZIP"
