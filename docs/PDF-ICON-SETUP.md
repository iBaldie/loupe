# Showing the Loupe PDF icon in Finder

Copyright (c) 2026 Liam Baldwin. Licensed under AGPL-3.0-or-later.

Loupe declares a PDF document type (`com.adobe.pdf`) in its `Info.plist` with
`CFBundleTypeIconFile = LoupePDF`, `CFBundleTypeRole = Viewer` and `LSHandlerRank = Default`.
macOS only draws that icon on PDFs whose **default app is Loupe**.

## 1. Install and open once
1. Drag `Loupe.app` to `/Applications` and open it once (this registers the app with LaunchServices).

## 2. Make Loupe the default PDF app
1. In Finder, select any PDF and press **⌘I** (Get Info).
2. Under **Open with:** choose **Loupe**.
3. Click **Change All…**, then **Continue**.

## 3. If the icon does not change straight away (refresh LaunchServices and Finder)
Run in Terminal. Liam: these were NOT run on your Mac; I will only run them if you say so.

```sh
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Loupe.app
killall Finder
```

`lsregister -f` re-reads the app's Info.plist and icons. `killall Finder` relaunches Finder, which
closes open Finder windows and relaunches by itself. Only if a stale icon is still stuck, log out and in
(or restart). Clearing `/Library/Caches/com.apple.iconservices.store` needs admin rights and a restart.
Don't do that unless it is really needed.

## 4. What to expect
* The Loupe document icon appears in **List/Column view**, **Get Info**, the **Dock** when a file is dragged on
  it, and in **Icon view when "Show icon preview" is off** (View > Show View Options).
* With **Show icon preview** on (the default), Finder draws a thumbnail of each PDF's first page in Icon
  and Gallery view instead of the document icon. This is a macOS behaviour, not a Loupe setting.
* Loupe is ad-hoc signed and not notarised. Icon registration works, but the first launch needs
  right-click > Open (Gatekeeper).
* To undo: Get Info on a PDF > Open with > Preview > Change All…
