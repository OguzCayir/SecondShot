#!/bin/bash
# Makes real exFAT and FAT32 cards with macOS (as disk images), copies files on them, deletes them,
# recovers them through the device like a real card, and compares checksums.
set -e
cd "$(dirname "$0")/.."
swift build -c release --product secondshot-cli >/dev/null
CLI=$PWD/.build/release/secondshot-cli
T=$(mktemp -d)
DEV=""
trap '[ -n "$DEV" ] && hdiutil detach -quiet -force $DEV; rm -rf "$T"' EXIT
mkdir "$T/in"

# some real files to lose
swift scripts/make-samples.swift "$T/in"
FAIL=0

attach() { DEV=$(hdiutil attach -nobrowse $2 -imagekey diskimage-class=CRawDiskImage "$1" | awk '/dev/{print $1; exit}'); }
check() { # name, folder
  find "$2" -type f ! -name report.csv -exec shasum -a 256 {} + | awk '{print $1}' | sort -u > "$T/got.txt"
  OK=$(comm -12 "$T/want.txt" "$T/got.txt" | wc -l | tr -d ' ')
  echo "$1: $OK of $N identical ($(find "$2" -type f ! -name report.csv | wc -l | tr -d ' ') files saved)"
  [ "$OK" == "$N" ] || FAIL=1
}

for FS in ExFAT "MS-DOS FAT32"; do
  for HOW in deleted formatted; do
    L="$FS $HOW"; IMG="$T/card.img"; rm -f "$IMG" "$T/c.dmg"
    hdiutil create -quiet -ov -size 600m -fs "$FS" -volname CARD -layout MBRSPUD "$T/c.dmg"
    hdiutil convert -quiet "$T/c.dmg" -format UDTO -o "$T/c"; mv "$T/c.cdr" "$IMG"
    attach "$IMG"; MP=$(mount | grep "^${DEV}s" | sed 's/.* on \(.*\) (.*/\1/')
    mkdir -p "$MP/DCIM/100TEST"; cp -X "$T/in/"* "$MP/DCIM/100TEST/"; sync
    if [ $HOW == deleted ]; then rm "$MP/DCIM/100TEST/"*; sync; hdiutil detach -quiet $DEV
    else diskutil quiet eraseVolume "$FS" CARD2 $(mount | grep "^${DEV}s" | cut -d' ' -f1); hdiutil detach -quiet $DEV; fi
    # formatting overwrites some of the files, so only expect the ones that are still there
    python3 -I - "$T" <<'PY' | sort > "$T/want.txt"
import sys, glob, hashlib
card = open(sys.argv[1] + "/card.img", "rb").read()
for f in glob.glob(sys.argv[1] + "/in/*"):
    b = open(f, "rb").read()
    if b in card: print(hashlib.sha256(b).hexdigest())
PY
    N=$(wc -l < "$T/want.txt" | tr -d ' ')
    BEFORE=$(shasum "$IMG" | cut -d' ' -f1)
    attach "$IMG" -nomount
    rm -rf "$T/out"; mkdir "$T/out"
    $CLI recover $(basename $DEV) --images --to "$T/out" > "$T/log.txt" 2>&1 || cat "$T/log.txt"
    hdiutil detach -quiet $DEV; DEV=""
    check "$L" "$T/out"
    [ "$BEFORE" == "$(shasum "$IMG" | cut -d' ' -f1)" ] || { echo "$L: THE CARD CHANGED"; FAIL=1; }
    if [ "$1" == "--photorec" ]; then
      rm -rf "$T/pr"*; ( cd "$T" && photorec /d "$T/pr" /cmd "$IMG" partition_none,search >/dev/null 2>&1 ) || true
      O=$FAIL; mkdir -p "$T/prall"; mv "$T"/pr.* "$T/prall/" 2>/dev/null; check "   photorec" "$T/prall"; FAIL=$O
    fi
  done
done
exit $FAIL
