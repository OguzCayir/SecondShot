#!/bin/bash
# Builds SecondShot.app
#   ./build.sh           -> build/SecondShot.app
#   ./build.sh install   -> also copies it to /Applications
#   ./build.sh dmg       -> also makes build/SecondShot.dmg and its checksum
set -e
DMG=""
cd "$(dirname "$0")"
APP=build/SecondShot.app

echo "==> compiling"
swift build -c release
[ "$1" == "dmg" ] && swift build -c release --triple x86_64-apple-macosx14.0 --scratch-path .build/intel

# for the dmg both versions go in one file, so it runs on Intel Macs too
put() {
    if [ "$DMG" ]; then lipo -create ".build/release/$1" ".build/intel/release/$1" -output "$2"
    else cp ".build/release/$1" "$2"; fi
}
[ "$1" == "dmg" ] && DMG=1

echo "==> making app bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
put SecondShot "$APP/Contents/MacOS/SecondShot"
put ThumbHelper "$APP/Contents/Helpers/ThumbHelper"
put secondshot-cli "$APP/Contents/Helpers/secondshot-cli"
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
    cp "Resources/How to open.txt" build/dmg/
    hdiutil create -quiet -volname SecondShot -srcfolder build/dmg -fs HFS+ -format UDZO build/SecondShot.dmg
    (cd build && shasum -a 256 SecondShot.dmg | tee SecondShot.dmg.sha256)
fi
echo "done"
