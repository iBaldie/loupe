#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
# Builds the polished Loupe disk image: window size, icon positions, icon size, hidden toolbar and a
# background picture (drag-to-Applications). Run on the Mac.
#
#   scripts/make-dmg.sh <App.app> [style neutral (default) | 1-4 | 2a-2f | black | path-to-background-base] [out.dmg]
#
#   style 1 = frosted-pastel, 2 = dark-halftone, 3 = clean-minimal, 4 = print-marks (dmg/backgrounds/)
#
# Uses only tools that ship with macOS / the Command Line Tools: hdiutil, tiffutil, osascript (Finder),
# SetFile (optional, for the volume icon). Layout numbers come from dmg/layout.conf.
# The Finder step uses AppleScript. The first run may make macOS ask whether this Terminal/app may control
# Finder (System Settings > Privacy & Security > Automation); allow it once.
set -eo pipefail
cd "$(dirname "$0")/.."
SRC=$(pwd)
APP=${1:?usage: make-dmg.sh <App.app> <style 1-4> [out.dmg]}
# Style defaults to "neutral": an appearance-neutral background that reads in both Light and Dark
# Finder windows (Finder cannot switch a DMG background or .VolumeIcon.icns with appearance).
STYLE=${2:-neutral}
OUT=${3:-"$SRC/../dist-release/Loupe-$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist").dmg"}
[ -d "$APP" ] || { echo "no such app: $APP" >&2; exit 1; }
# bash 3.2 (macOS) does not reliably `source <(...)`; write a temp file instead.
CONF_ENV=$(mktemp)
grep -E '^[A-Z_]+=' dmg/layout.conf | sed 's/[[:space:]]*#.*//' > "$CONF_ENV"
# shellcheck disable=SC1090
source "$CONF_ENV"
rm -f "$CONF_ENV"
: "${WIN_X:?layout.conf} ${WIN_Y:?} ${WIN_W:?} ${WIN_H:?} ${TITLEBAR:?} ${PATHBAR:?} ${ICON_SIZE:?} ${TEXT_SIZE:?}"
: "${APP_X:?} ${APP_Y:?} ${APPS_X:?} ${APPS_Y:?} ${VOLUME_NAME:?}"

case "$STYLE" in
  1) BASE=dmg/backgrounds/bg-1-frosted-pastel ;;
  2) BASE=dmg/backgrounds/bg-2-dark-halftone ;;
  2a|a) BASE=dmg/backgrounds/bg-2a-light-caption ;;
  2b|b) BASE=dmg/backgrounds/bg-2b-light-chevron ;;
  2c|c) BASE=dmg/backgrounds/bg-2c-light-trail ;;
  2d|d) BASE=dmg/backgrounds/bg-2d-mix-grow ;;
  2e|e) BASE=dmg/backgrounds/bg-2e-mix-dots ;;
  2f|f) BASE=dmg/backgrounds/bg-2f-mix-curve ;;
  site|dark|2g) BASE=dmg/backgrounds/bg-site-dark ;;
  black|site-black) BASE=dmg/backgrounds/bg-site-black ;;
  neutral|auto) BASE=dmg/backgrounds/bg-neutral ;;
  3) BASE=dmg/backgrounds/bg-3-clean-minimal ;;
  4) BASE=dmg/backgrounds/bg-4-print-marks ;;
  *) BASE=${STYLE%.png} ;;
esac
for f in "$BASE.png" "$BASE@2x.png"; do [ -f "$f" ] || { echo "missing $f" >&2; exit 1; }; done

WORK=$(mktemp -d /tmp/loupe-dmg.XXXXXX)
STAGE="$WORK/stage"; RW="$WORK/rw.dmg"
trap 'hdiutil detach "/Volumes/$VOLUME_NAME" -force >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT

echo "==> stage"
mkdir -p "$STAGE/.background"
cp -R "$APP" "$STAGE/"
# Invisible name so Finder draws no folder label; the word "Applications" is baked into the background.
# Do not edit Loupe.app here: changing the signed bundle (or re-signing without entitlements)
# drops disable-library-validation and breaks launch under the hardened runtime.
ln -s /Applications "$STAGE/ "
# Multi-resolution background so Retina Macs get the @2x art.
tiffutil -cathidpicheck "$BASE.png" "$BASE@2x.png" -out "$STAGE/.background/background.tiff" >/dev/null
# README / copyright stay on the volume but out of the window.
cp README.md "$STAGE/.README.md" 2>/dev/null || true
cp Resources/COPYRIGHT.txt "$STAGE/.COPYRIGHT.txt" 2>/dev/null || true
ICNS="$APP/Contents/Resources/AppIcon.icns"
if [ -f "$ICNS" ]; then cp "$ICNS" "$STAGE/.VolumeIcon.icns"; fi
# Neutral style: mid-grey volume icon (dmg/VolumeIcon-neutral.iconset), which reads on light and dark
# desktops. .VolumeIcon.icns is a plain .icns, so it cannot follow the system appearance.
if [ "$BASE" = "dmg/backgrounds/bg-neutral" ] && [ -d dmg/VolumeIcon-neutral.iconset ]; then
  iconutil -c icns dmg/VolumeIcon-neutral.iconset -o "$STAGE/.VolumeIcon.icns"
fi

echo "==> writable image"
SIZE_MB=$(( $(du -sm "$STAGE" | awk '{print $1}') + 40 ))
hdiutil create -srcfolder "$STAGE" -volname "$VOLUME_NAME" -fs HFS+ -format UDRW -size "${SIZE_MB}m" -ov "$RW" >/dev/null
hdiutil detach "/Volumes/$VOLUME_NAME" >/dev/null 2>&1 || true
hdiutil attach "$RW" -noautoopen -readwrite >/dev/null
VOL="/Volumes/$VOLUME_NAME"
if [ -f "$VOL/.VolumeIcon.icns" ] && command -v SetFile >/dev/null; then SetFile -a C "$VOL" || true; fi

echo "==> hide support files"
# Even if Finder is set to show hidden files, keep clutter out of the install window:
# invisible flags plus positions far off-canvas.
rm -rf "$VOL/.fseventsd"
for f in .background .DS_Store .VolumeIcon.icns .README.md .COPYRIGHT.txt .fseventsd; do
  [ -e "$VOL/$f" ] || continue
  chflags hidden "$VOL/$f" 2>/dev/null || true
  if command -v SetFile >/dev/null; then SetFile -a V "$VOL/$f" 2>/dev/null || true; fi
done

echo "==> Finder layout"
X1=$WIN_X; Y1=$WIN_Y; X2=$(( WIN_X + WIN_W )); Y2=$(( WIN_Y + WIN_H + TITLEBAR + PATHBAR ))
osascript <<OSA
tell application "Finder"
  tell disk "$VOLUME_NAME"
    open
    set theWin to container window
    set current view of theWin to icon view
    set toolbar visible of theWin to false
    set statusbar visible of theWin to false
    try
      set pathbar visible of theWin to false
    end try
    try
      set sidebar width of theWin to 0
    end try
    set the bounds of theWin to {$X1, $Y1, $X2, $Y2}
    set opts to the icon view options of theWin
    set arrangement of opts to not arranged
    set icon size of opts to $ICON_SIZE
    set text size of opts to $TEXT_SIZE
    set label position of opts to bottom
    set shows item info of opts to false
    set background picture of opts to file ".background:background.tiff"
    set position of item "Loupe.app" of theWin to {$APP_X, $APP_Y}
    set position of item " " of theWin to {$APPS_X, $APPS_Y}
    -- Keep support files out of the visible window (dot-prefix is not enough if "show hidden files" is on).
    try
      set position of item ".background" to {10000, 10000}
    end try
    try
      set position of item ".README.md" to {10000, 10000}
    end try
    try
      set position of item ".COPYRIGHT.txt" to {10000, 10000}
    end try
    try
      set position of item ".VolumeIcon.icns" to {10000, 10000}
    end try
    try
      set position of item ".fseventsd" to {10000, 10000}
    end try
    update without registering applications
    delay 2
    close
    open
    delay 2
    close
  end tell
end tell
OSA
sync; sleep 2
for _ in 1 2 3 4 5; do [ -f "$VOL/.DS_Store" ] && break; sleep 1; done
rm -rf "$VOL/.fseventsd"
chmod -Rf go-w "$VOL" 2>/dev/null || true
# Re-apply hidden flags after Finder writes .DS_Store
for f in .background .DS_Store .VolumeIcon.icns .README.md .COPYRIGHT.txt; do
  [ -e "$VOL/$f" ] || continue
  chflags hidden "$VOL/$f" 2>/dev/null || true
  if command -v SetFile >/dev/null; then SetFile -a V "$VOL/$f" 2>/dev/null || true; fi
done
hdiutil detach "$VOL" >/dev/null

echo "==> compress"
mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$OUT" >/dev/null
echo "==> done: $OUT"
