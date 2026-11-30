#!/bin/bash
# Builds SecondShot.app
#   ./build.sh           -> build/SecondShot.app
#   ./build.sh install   -> also copies it to /Applications
#   ./build.sh dmg       -> also makes build/SecondShot.dmg and its checksum
set -e
cd "$(dirname "$0")"
APP=build/SecondShot.app

echo "==> compiling"
swift build -c release

echo "==> making app bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp .build/release/SecondShot "$APP/Contents/MacOS/SecondShot"
cp .build/release/ThumbHelper .build/release/secondshot-cli "$APP/Contents/Helpers/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# debug info has the paths of my Mac in it
strip -Sx "$APP/Contents/MacOS/SecondShot" "$APP/Contents/Helpers/"*

echo "==> signing (ad-hoc)"
codesign --force --options runtime --sign - "$APP/Contents/Helpers/ThumbHelper"
codesign --force --options runtime --sign - "$APP/Contents/Helpers/secondshot-cli"
codesign --force --options runtime --sign - "$APP"
codesign --verify --strict --deep "$APP" && echo "   signature ok"

if [ "$1" == "install" ]; then
    echo "==> installing to /Applications"
    rm -rf /Applications/SecondShot.app
    cp -R "$APP" /Applications/SecondShot.app
fi
if [ "$1" == "dmg" ]; then
    echo "==> making the dmg"
    rm -rf build/dmg build/SecondShot.dmg
    mkdir build/dmg
    cp -R "$APP" build/dmg/
    ln -s /Applications build/dmg/Applications
    hdiutil create -quiet -volname SecondShot -srcfolder build/dmg -format UDZO build/SecondShot.dmg
    (cd build && shasum -a 256 SecondShot.dmg | tee SecondShot.dmg.sha256)
fi
echo "done"
