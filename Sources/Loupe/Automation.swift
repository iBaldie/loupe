// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import AppKit
import SwiftUI
import PrintCore

/// Drives the UI from LaunchOptions and captures the app's own window.
/// `screencapture` needs Screen Recording permission, which the build agent does not
/// have, so the app captures *its own* window through the window server
/// (CGWindowListCreateImage, looked up at runtime because the Swift SDK marks it unavailable).
@MainActor
enum Automation {
    static var started = false

    static func start(model: ViewerModel) {
        let o = LaunchOptions.shared
        if o.showSettings || o.showAbout { return }
        guard !started else { return }
        started = true
        model.whenLoaded { begin(model: model, options: o) }
    }

    private static func begin(model: ViewerModel, options o: LaunchOptions) {
        model.applyLaunchOptions(o)
        guard o.automation || o.zoom != nil || o.window != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard let win = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.title.contains(model.fileName) }) ?? NSApp.windows.first(where: { $0.isVisible }) else {
                print("automation: no visible window to capture (\(NSApp.windows.map { "\($0.title) visible=\($0.isVisible)" }.joined(separator: "; ")))"); fflush(stdout)
                return
            }
            if let s = o.window { win.setContentSize(s); win.center() }
            NSApp.activate()
            win.makeKeyAndOrderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                switch o.zoom {
                case nil: model.request(model.initialZoom)
                case "fit": model.request(.fitPage)
                case "width": model.request(.fitWidth)
                case let z?: if let v = Double(z) { model.request(.magnify(v)) }
                }
                let target = max(0, min(model.pageCount - 1, (o.page ?? 1) - 1))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { model.currentPage = target; model.request(.scrollToPage(target)) }
            }
            // Wait for a running Callas job (up to 6 min), then give the result window time to open before capturing.
            let busyDeadline = CFAbsoluteTimeGetCurrent() + 360
            var settled = false
            @MainActor func snapNow() {
                if (model.callasRunning || model.licenseTestRunning || model.callasLibraryLoading || model.edit.busy || model.edit.liveBusy || !model.edit.loadingObjects.isEmpty) && CFAbsoluteTimeGetCurrent() < busyDeadline {
                    if ProcessInfo.processInfo.environment["LOUPE_DEBUG_AUTOMATION"] != nil {
                        print("waiting: callasRunning=\(model.callasRunning) licence=\(model.licenseTestRunning) library=\(model.callasLibraryLoading) edit=\(model.edit.busy) live=\(model.edit.liveBusy) objects=\(model.edit.loadingObjects)"); fflush(stdout)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { snapNow() }
                    return
                }
                if !settled && o.callasRun { settled = true; DispatchQueue.main.asyncAfter(deadline: .now() + 4) { snapNow() }; return }
                if let d = o.exportDir { model.exportReports(to: URL(fileURLWithPath: d)) }
                if let s = o.saveCopyPath { model.saveCopy(to: URL(fileURLWithPath: s)); print("box save: \(model.boxMessage ?? "")") }
                if o.editClosePrompt && win.attachedSheet == nil && model.edit.hasUnsavedEdits { model.confirmClose(window: win) }
                if let sp = o.snapshotSheet {
                    // The launch prompt is scheduled after 0.5–1.2s; wait a few seconds, not the Callas 6-min budget.
                    let sheetDeadline = busyDeadline - 360 + 8
                    if win.attachedSheet == nil && CFAbsoluteTimeGetCurrent() < sheetDeadline {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { snapNow() }
                        return
                    }
                    if let sheet = win.attachedSheet, let img = capture(window: sheet, includeFrame: true) {
                        let rep = NSBitmapImageRep(cgImage: img)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: sp))
                        print("snapshot \(sp) \(img.width)x\(img.height) of attached sheet")
                    } else {
                        print("snapshot-sheet: no attached sheet to capture")
                    }
                }
                if let path = o.snapshotAll { snapshotAllWindows(to: path) }
                if let path = o.snapshot {
                    if let img0 = capture(window: win) {
                        let img = withPopovers(img0, over: win)
                        let rep = NSBitmapImageRep(cgImage: img)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                        print("snapshot \(path) \(img.width)x\(img.height) via window-server capture of own window")
                    } else if let v = win.contentView?.superview {
                        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                        print("snapshot \(path) via cacheDisplay fallback")
                    }
                }
                if o.quit || o.snapshot != nil || o.snapshotAll != nil || o.snapshotSheet != nil {
                    // an open sheet (e.g. the edit compare sheet) would cancel termination
                    for w in NSApp.windows { if let s = w.attachedSheet { w.endSheet(s) } }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { fflush(stdout); exit(0) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + o.delay) { snapNow() }
        }
    }


    /// Captures every visible document window and lays them out left to right in one PNG
    /// (used for the "original and result side by side" screenshot).
    static func snapshotAllWindows(to path: String) {
        let wins = NSApp.windows.filter { $0.isVisible && $0.contentView != nil && $0.frame.width > 300 && !($0 is NSPanel) }
            .sorted { $0.frame.minX < $1.frame.minX }
        let imgs = wins.compactMap { capture(window: $0) }
        guard !imgs.isEmpty else { return }
        let targetH = 1300.0, gap = 24.0
        let sizes = imgs.map { CGSize(width: Double($0.width) * targetH / Double($0.height), height: targetH) }
        let totalW = sizes.reduce(0) { $0 + $1.width } + gap * Double(imgs.count - 1)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(totalW), pixelsHigh: Int(targetH), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(white: 0.5, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: totalW, height: targetH).fill()
        var x = 0.0
        for (img, sz) in zip(imgs, sizes) {
            NSImage(cgImage: img, size: .zero).draw(in: NSRect(x: x, y: 0, width: sz.width, height: sz.height))
            x += sz.width + gap
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("snapshot \(path) \(Int(totalW))x\(Int(targetH)) of \(imgs.count) windows side by side: \(wins.map(\.title).joined(separator: " | "))")
    }

    /// Opens the standard About Loupe panel and writes a snapshot of that window.
    static func captureAbout() {
        let o = LaunchOptions.shared
        NSApp.activate()
        // Copyright is taken from NSHumanReadableCopyright in Info.plist.
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Loupe",
            .applicationVersion: AppInfo.version,
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1.2, o.delay)) {
            let about = NSApp.windows.first(where: { $0.isVisible && !($0 is NSOpenPanel) && $0.contentView != nil })
            if let path = o.snapshot, let win = about {
                if let img = capture(window: win, includeFrame: true) {
                    let rep = NSBitmapImageRep(cgImage: img)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    print("snapshot \(path) \(img.width)x\(img.height) via window-server capture of About panel")
                } else if let v = win.contentView {
                    let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    print("snapshot \(path) via cacheDisplay fallback of About panel")
                }
            }
            if o.quit || o.snapshot != nil { NSApp.terminate(nil) }
        }
    }

    /// Opens Loupe > Settings and writes a snapshot of that window.
    static func captureSettings() {
        let o = LaunchOptions.shared
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { DefaultPDFApp.openSettings() }
        let deadline = CFAbsoluteTimeGetCurrent() + max(2.5, o.delay) + 4
        func snapSettings() {
            let visible = NSApp.windows.filter { $0.isVisible && !($0 is NSOpenPanel) && $0.frame.width > 200 }
            let settings = visible.first(where: { win in
                let t = win.title.lowercased()
                return t.contains("settings") || t.contains("preferences") || t.contains("default pdf")
                    || win.identifier?.rawValue == "loupe-settings"
            })
            if settings == nil, CFAbsoluteTimeGetCurrent() < deadline {
                DefaultPDFApp.openSettings()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { snapSettings() }
                return
            }
            if settings == nil {
                print("settings snapshot: no window (titles: \(NSApp.windows.map { "\($0.title) visible=\($0.isVisible) \(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator: "; ")))")
            }
            if let path = o.snapshot, let win = settings {
                if let img = capture(window: win, includeFrame: true) {
                    let rep = NSBitmapImageRep(cgImage: img)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    print("snapshot \(path) \(img.width)x\(img.height) via window-server capture of Settings (title: \(win.title))")
                } else if let v = win.contentView {
                    let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    print("snapshot \(path) via cacheDisplay fallback of Settings (title: \(win.title))")
                }
            }
            if o.quit || o.snapshot != nil { NSApp.terminate(nil) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(2.5, o.delay)) { snapSettings() }
    }

    static func capture(window: NSWindow) -> CGImage? { capture(window: window, includeFrame: false) }

    /// Draws the app's open popovers (e.g. the inline colour popover) on top of the window capture, where they sit on screen.
    static func withPopovers(_ base: CGImage, over win: NSWindow) -> CGImage {
        let pops = NSApp.windows.filter { $0 !== win && $0.isVisible && String(describing: type(of: $0)).contains("Popover") && $0.frame.intersects(win.frame) }
        guard !pops.isEmpty else { return base }
        let scale = CGFloat(base.width) / win.frame.width
        guard let ctx = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return base }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        for p in pops {
            guard let img = capture(window: p, includeFrame: false) else { continue }
            let r = CGRect(x: (p.frame.minX - win.frame.minX) * scale, y: (p.frame.minY - win.frame.minY) * scale,
                           width: p.frame.width * scale, height: p.frame.height * scale)
            ctx.draw(img, in: r)
        }
        return ctx.makeImage() ?? base
    }

    static func offscreen(_ window: NSWindow) -> CGImage? {
        guard let v = window.contentView?.superview ?? window.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        // Behind-window vibrancy is composited by the window server, which isn't drawing: render those
        // backgrounds within the window for the capture, then put them back.
        var saved: [(NSVisualEffectView, NSVisualEffectView.BlendingMode, NSVisualEffectView.State, NSVisualEffectView.Material)] = []
        func walk(_ x: NSView) {
            if let e = x as? NSVisualEffectView { saved.append((e, e.blendingMode, e.state, e.material)); e.blendingMode = .withinWindow; e.state = .inactive; e.material = .windowBackground }
            x.subviews.forEach(walk)
        }
        walk(v)
        v.layoutSubtreeIfNeeded(); v.displayIfNeeded()
        v.cacheDisplay(in: v.bounds, to: rep)
        for (e, b, st, m) in saved { e.blendingMode = b; e.state = st; e.material = m }
        return rep.cgImage
    }

    static func capture(window: NSWindow, includeFrame: Bool) -> CGImage? {
        // With the lid closed / display asleep the window server returns a black image: draw the window ourselves.
        if ProcessInfo.processInfo.environment["LOUPE_SNAPSHOT_OFFSCREEN"] != nil || CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            return offscreen(window)
        }
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let h = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let sym = dlsym(h, "CGWindowListCreateImage") else { return nil }
        let f = unsafeBitCast(sym, to: Fn.self)
        // kCGWindowListOptionIncludingWindow = 1<<3
        // kCGWindowImageDefault = 0 (includes framing); BoundsIgnoreFraming = 1<<0
        let opts: UInt32 = includeFrame ? 0 : (1 << 0)
        return f(.null, 1 << 3, UInt32(window.windowNumber), opts)?.takeRetainedValue()
    }
}

enum ReportPDF {
    /// Paginated A4 PDF from the HTML report via AppKit's HTML importer.
    @MainActor static func write(html: String, to url: URL) throws {
        guard let data = html.data(using: .utf8),
              let attr = NSAttributedString(html: data, options: [.characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil) else {
            throw PPVError("cannot render report HTML")
        }
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595.28, height: 841.89)
        info.topMargin = 36; info.bottomMargin = 36; info.leftMargin = 36; info.rightMargin = 36
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        tv.textStorage?.setAttributedString(attr)
        tv.isVerticallyResizable = true
        tv.sizeToFit()
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        let used = tv.layoutManager?.usedRect(for: tv.textContainer!) ?? tv.bounds
        tv.setFrameSize(NSSize(width: width, height: used.height + 20))
        let out = NSMutableData()
        let op = NSPrintOperation.pdfOperation(with: tv, inside: tv.bounds, to: out, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        guard op.run() else { throw PPVError("PDF export failed") }
        try (out as Data).write(to: url)
    }
}
