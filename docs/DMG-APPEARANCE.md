# Loupe DMG: appearance-neutral design

Finder cannot switch a DMG window background or the volume icon with Light/Dark appearance:
the window stores one background picture (.background/background.tiff, referenced from .DS_Store),
and the volume icon is a plain .VolumeIcon.icns. Finder also draws icon labels in the system label
colour (near-black in Light, white in Dark), and that colour cannot be set.

Chosen: one appearance-neutral DMG rather than separate Light and Dark downloads.

- Background: dmg/backgrounds/bg-neutral.png and bg-neutral@2x.png, made by dmg/appearance/make_neutral.py
  from the black design (bg-site-black). Ground #ECECEF; chevrons, "Drag to / Applications" caption and the
  baked "Applications" label recoloured dark. A mid-grey #767676 capsule sits behind Finder's own "Loupe"
  label so it reads in both appearances (about 4.6:1 contrast for black and for white text).
- App icon inside the DMG: the app bundle's icon, so on macOS 26 it follows appearance once
  Assets.car is compiled (see docs/APPEARANCE-ICON.md). Otherwise it is the black .icns.
- Volume icon: dmg/VolumeIcon-neutral.iconset, a mid-grey #767676 squircle with the same loupe.
- scripts/make-dmg.sh now defaults to style "neutral" and uses the neutral volume icon for it.
  Older styles still work: scripts/make-dmg.sh <App.app> black
- scripts/bundle.sh still builds a plain DMG with no background; the styled DMG comes from make-dmg.sh.

Previews (mock-ups, not real Finder screenshots): dmg/appearance/dmg-preview-light.png, dmg-preview-dark.png.
The Applications folder in the mock-ups is a stand-in; Finder draws the real one.

On the Mac:
  scripts/bundle.sh ../dist-release
  scripts/make-dmg.sh ../dist-release/Loupe.app            # neutral (default)
