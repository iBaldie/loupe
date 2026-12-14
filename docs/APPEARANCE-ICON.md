# Loupe appearance-aware app icon (macOS 26)

Light appearance: the same loupe on a white / very light grey squircle.
Dark appearance: the approved solid #000 squircle icon (loupe-icon-black-1024).
Clear and Tinted: macOS renders these itself from the layers.

## Files
- Resources/AppIcon.icon/  Icon Composer bundle
  - icon.json: background fill white gradient (light) and solid black (dark); two groups.
    Group "Loupe" (front): loupe-light.png, with loupe-dark.png for the dark appearance.
    Group "Background": background-light.png (white gradient plus a faint squircle edge line),
    with background-dark.png (#000) for the dark appearance. Glass, specular and shadow are off
    so the photoreal artwork stays as approved.
  - Assets/: the four 1024x1024 PNGs above.
- Resources/AppIcon.iconset -> AppIcon.icns: the black fallback icon (the approved solid #000 squircle), used
  where the appearance-aware icon is not available (CFBundleIconFile). The previous site-style B iconset is
  kept in Resources/AppIcon-siteB-backup/.
- scripts/bundle.sh: compiles the .icon with actool when it is available, copies Assets.car into
  Contents/Resources and adds CFBundleIconName=AppIcon. Without actool it builds exactly as before.
  SKIP_APPEARANCE_ICON=1 turns the step off.
- scripts/compile-appearance-icon.sh: compiles the .icon and installs it into an existing Loupe.app.

## On the Mac
1. Full Xcode 26 is needed for actool (Command Line Tools alone are not enough).
2. cd ~/Builds/loupe/src && scripts/bundle.sh ../dist-release
   or, for an already built app: scripts/compile-appearance-icon.sh ../dist-release/Loupe.app
3. Optional check: open Resources/AppIcon.icon in Icon Composer and look at Default, Dark, Clear and Tinted.
   If the background covers the loupe, drag the Background group below the Loupe group and save.
4. Switch System Settings > Appearance between Light and Dark; try Icon & widget style Dark, Clear, Tinted.
