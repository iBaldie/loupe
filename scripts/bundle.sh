#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
# Builds Loupe.app + .dmg (run on the Mac from the source root).
#   scripts/bundle.sh [output-dir]   (default: ../dist-release)
# Requires: Swift CLT, Homebrew mupdf at /opt/homebrew (build-time only), iconutil, codesign, hdiutil.
set -eo pipefail
cd "$(dirname "$0")/.."
SRC=$(pwd)
OUT=${1:-"$SRC/../dist-release"}
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
APP="$OUT/Loupe.app"
IDENT=${SIGN_IDENTITY:--}   # "-" = ad-hoc; set SIGN_IDENTITY="Developer ID Application: …" for distribution

echo "==> swift build (release)"
swift build -c release --product Loupe
swift build -c release --product ppvcli
BIN=$(swift build -c release --show-bin-path)

echo "==> icon"
# Pre-rendered by scripts/generate_icon.py (Pillow on the box); iconutil builds the .icns here.
rm -rf "$OUT/AppIcon.iconset"
cp -R Resources/AppIcon.iconset "$OUT/AppIcon.iconset"
iconutil -c icns "$OUT/AppIcon.iconset" -o "$OUT/AppIcon.icns"
# PDF document icon (scripts/generate_doc_icon.py), referenced by CFBundleDocumentTypes in Info.plist
rm -rf "$OUT/LoupePDF.iconset"
cp -R Resources/LoupePDF.iconset "$OUT/LoupePDF.iconset"
iconutil -c icns "$OUT/LoupePDF.iconset" -o "$OUT/LoupePDF.icns"
# Appearance-aware icon (Light / Dark / Clear / Tinted) from the Icon Composer bundle
# Resources/AppIcon.icon. Needs actool, which ships with full Xcode 26 (not the Command Line Tools).
# Output: $OUT/appearance-icon/Assets.car. If actool is unavailable the build carries on with AppIcon.icns only.
CAR=""
CARDIR="$OUT/appearance-icon"; rm -rf "$CARDIR"; mkdir -p "$CARDIR"
if [ "${SKIP_APPEARANCE_ICON:-0}" != "1" ] && [ -f Resources/AppIcon.icon/icon.json ] && xcrun --find actool >/dev/null 2>&1 && xcrun actool --version >/dev/null 2>&1; then
  if xcrun actool Resources/AppIcon.icon --compile "$CARDIR" \
      --output-format human-readable-text --warnings --errors \
      --output-partial-info-plist "$CARDIR/partial.plist" \
      --app-icon AppIcon --include-all-app-icons \
      --enable-on-demand-resources NO --development-region en \
      --target-device mac --minimum-deployment-target 26.0 --platform macosx > "$CARDIR/actool.log" 2>&1 \
     && [ -f "$CARDIR/Assets.car" ]; then
    CAR="$CARDIR/Assets.car"
    echo "   appearance icon compiled: $CAR"
    [ -f "$CARDIR/partial.plist" ] && { echo "   actool partial Info.plist:"; cat "$CARDIR/partial.plist"; }
  else
    echo "   WARNING: actool could not compile Resources/AppIcon.icon (see $CARDIR/actool.log); using AppIcon.icns only"
  fi
else
  echo "   actool not available (needs full Xcode 26) or skipped; using AppIcon.icns only"
fi

echo "==> assemble bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks" "$APP/Contents/Helpers"
cp "$BIN/Loupe" "$APP/Contents/MacOS/Loupe"
cp "$BIN/ppvcli" "$APP/Contents/Helpers/ppvcli"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$OUT/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# CFBundleIconName makes macOS use the appearance-aware icon in Assets.car; CFBundleIconFile (AppIcon.icns) stays as fallback.
if [ -n "$CAR" ]; then
  cp "$CAR" "$APP/Contents/Resources/Assets.car"
  /usr/libexec/PlistBuddy -c "Delete :CFBundleIconName" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$APP/Contents/Info.plist"
  echo "   Assets.car bundled, CFBundleIconName=AppIcon"
fi
cp "$OUT/LoupePDF.icns" "$APP/Contents/Resources/LoupePDF.icns"
cp README.md LICENSES.md Resources/Credits.rtf Resources/COPYRIGHT.txt "$APP/Contents/Resources/" 2>/dev/null || true
# Loupe's licence and the third-party notices (shown under Loupe > Licences)
cp LICENSE THIRD-PARTY-NOTICES.txt "$APP/Contents/Resources/"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> bundle dylibs"
FW="$APP/Contents/Frameworks"
resolve() { # $1 = install name, $2 = path of the referencing binary
  local n=$1 from=$2
  case "$n" in
    @rpath/*) for d in /opt/homebrew/lib "$(dirname "$from")"; do [ -e "$d/${n#@rpath/}" ] && { echo "$d/${n#@rpath/}"; return; }; done ;;
    @loader_path/*) echo "$(dirname "$from")/${n#@loader_path/}" ;;
    *) echo "$n" ;;
  esac
}
queue=("$APP/Contents/MacOS/Loupe" "$APP/Contents/Helpers/ppvcli")
ORIGS="$OUT/.origs"; : > "$ORIGS"
while [ ${#queue[@]} -gt 0 ]; do
  f=${queue[0]}; queue=("${queue[@]:1}")
  orig=$(awk -F"\t" -v k="$f" '$1==k{print $2}' "$ORIGS"); [ -n "$orig" ] || orig=$f
  for dep in $(otool -L "$f" | tail -n +2 | awk '{print $1}'); do
    case "$dep" in /usr/lib/*|/System/*) continue ;; esac
    src=$(resolve "$dep" "$orig")
    [ -e "$src" ] || { echo "missing dependency $dep (from $f)"; exit 1; }
    base=$(basename "$src")
    if [ ! -e "$FW/$base" ]; then
      cp -L "$src" "$FW/$base"; chmod u+w "$FW/$base"
      install_name_tool -id "@rpath/$base" "$FW/$base" 2>/dev/null
      printf "%s\t%s\n" "$FW/$base" "$(readlink -f "$src")" >> "$ORIGS"
      queue+=("$FW/$base")
    fi
    install_name_tool -change "$dep" "@rpath/$base" "$f" 2>/dev/null
  done
done
for b in "$APP/Contents/MacOS/Loupe" "$APP/Contents/Helpers/ppvcli"; do
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$b" 2>/dev/null || true
done
for l in "$FW"/*.dylib; do install_name_tool -add_rpath "@loader_path" "$l" 2>/dev/null || true; done
if otool -L "$APP/Contents/MacOS/Loupe" "$FW"/*.dylib "$APP/Contents/Helpers/ppvcli" | grep -q /opt/homebrew; then
  echo "ERROR: leftover /opt/homebrew references"; otool -L "$FW"/*.dylib | grep /opt/homebrew; exit 1
fi
echo "   $(ls "$FW" | wc -l | tr -d ' ') dylibs bundled"

echo "==> codesign ($IDENT) with hardened runtime, inside-out (no --deep)"
# dylibs first, then helpers, then the app, all with the same identity. Never sign with --deep,
# and do not modify the bundle after this. Ad-hoc + runtime needs
# com.apple.security.cs.disable-library-validation on the main executable (see Loupe.entitlements).
TS=$([ "$IDENT" = "-" ] && echo "--timestamp=none" || echo "--timestamp")
for l in "$FW"/*.dylib; do codesign --force --sign "$IDENT" $TS --options runtime "$l"; done
codesign --force --sign "$IDENT" $TS --options runtime --entitlements Resources/Loupe.entitlements "$APP/Contents/Helpers/ppvcli"
codesign --force --sign "$IDENT" $TS --options runtime --entitlements Resources/Loupe.entitlements "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "==> dmg"
STAGE="$OUT/dmg-stage"; rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp README.md "$STAGE/README.md" 2>/dev/null || true
cp Resources/COPYRIGHT.txt "$STAGE/COPYRIGHT.txt" 2>/dev/null || true
cp LICENSE "$STAGE/LICENSE.txt"
cp THIRD-PARTY-NOTICES.txt "$STAGE/THIRD-PARTY-NOTICES.txt"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
DMG="$OUT/Loupe-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Loupe" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
[ "$IDENT" = "-" ] || codesign --force --sign "$IDENT" --timestamp "$DMG"
rm -rf "$STAGE" "$OUT/AppIcon.iconset" "$ORIGS"
echo "==> done: $APP"
echo "          $DMG"
