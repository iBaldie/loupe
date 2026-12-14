#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
# Compile Loupe's appearance-aware icon and put it into an existing Loupe.app (run on the Mac).
#   scripts/compile-appearance-icon.sh [path/to/Loupe.app]      default: ../dist-release/Loupe.app
# Needs full Xcode 26 (actool). With only the Command Line Tools, actool is not usable.
# Does NOT rebuild or push anything. Re-signs the app afterwards (ad-hoc unless SIGN_IDENTITY is set).
set -eo pipefail
cd "$(dirname "$0")/.."
SRC=$(pwd)
APP=${1:-"$SRC/../dist-release/Loupe.app"}
ICON="$SRC/Resources/AppIcon.icon"
OUT="$SRC/../dist-release/appearance-icon"

if ! xcrun --find actool >/dev/null 2>&1; then
  echo "actool not found. Install Xcode 26 from the App Store, then: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
  exit 1
fi

rm -rf "$OUT"; mkdir -p "$OUT"
echo "==> actool: compiling $ICON"
xcrun actool "$ICON" --compile "$OUT" \
  --output-format human-readable-text --notices --warnings --errors \
  --output-partial-info-plist "$OUT/partial.plist" \
  --app-icon AppIcon --include-all-app-icons \
  --enable-on-demand-resources NO --development-region en \
  --target-device mac --minimum-deployment-target 26.0 --platform macosx
[ -f "$OUT/Assets.car" ] || { echo "No Assets.car produced"; exit 1; }

echo "==> partial Info.plist written by actool (check the icon name it reports):"
cat "$OUT/partial.plist" || true
if xcrun --find assetutil >/dev/null 2>&1; then
  xcrun --sdk macosx assetutil --info "$OUT/Assets.car" > "$OUT/Assets-info.json" || true
  echo "==> icon names inside Assets.car:"
  grep -o '"Name" : "[^"]*"' "$OUT/Assets-info.json" | sort -u || true
fi

if [ -d "$APP" ]; then
  echo "==> installing into $APP"
  cp "$OUT/Assets.car" "$APP/Contents/Resources/Assets.car"
  /usr/libexec/PlistBuddy -c "Delete :CFBundleIconName" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$APP/Contents/Info.plist"
  IDENT=${SIGN_IDENTITY:--}
  TS=$([ "$IDENT" = "-" ] && echo "--timestamp=none" || echo "--timestamp")
  codesign --force --sign "$IDENT" $TS --options runtime --entitlements Resources/Loupe.entitlements "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" || true
  touch "$APP"
  echo "==> done. If Finder/Dock still shows the old icon: killall Dock Finder"
else
  echo "==> $APP not found; Assets.car is in $OUT. scripts/bundle.sh will pick it up on the next build if actool works."
fi
