// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import AppKit
import PrintCore

/// Loupe ▸ Licences…: Loupe's own licence (AGPL-3.0-or-later), a link to the source code and the
/// notices of every third-party library bundled in Contents/Frameworks (THIRD-PARTY-NOTICES.txt
/// and LICENSE are copied into Contents/Resources by scripts/bundle.sh).
@MainActor
enum LicencesWindow {
    private static var window: NSWindow?

    static func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        let scroll = NSTextView.scrollableTextView()
        guard let tv = scroll.documentView as? NSTextView else { return }
        tv.isEditable = false
        tv.isSelectable = true
        tv.isAutomaticLinkDetectionEnabled = false
        tv.textContainerInset = NSSize(width: 14, height: 14)
        tv.textStorage?.setAttributedString(content())
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 660),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Loupe Licences"
        w.contentView = scroll
        w.isReleasedWhenClosed = false
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    static func openSource() { NSWorkspace.shared.open(AppInfo.sourceURL) }

    static func content() -> NSAttributedString {
        let text = NSMutableAttributedString()
        let ui = NSFont.systemFont(ofSize: 12)
        let head = NSFont.systemFont(ofSize: 14, weight: .semibold)
        let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        func add(_ s: String, _ f: NSFont, link: URL? = nil) {
            var a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: NSColor.labelColor]
            if let link { a[.link] = link }
            text.append(NSAttributedString(string: s, attributes: a))
        }
        add("Loupe \(AppInfo.version)\n", head)
        add("Copyright © 2026 Liam Baldwin.\n", ui)
        add("Loupe is free software, licensed under the GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later).\n", ui)
        add("Source code: ", ui)
        add(AppInfo.sourceURL.absoluteString, ui, link: AppInfo.sourceURL)
        add("\n\nLoupe bundles MuPDF and jbig2dec (AGPL-3.0-or-later), GLib and libintl (LGPL-2.1-or-later) and other open-source libraries. Their notices and full licence texts follow.\n\n", ui)
        for (title, file) in [("Third-party notices", "THIRD-PARTY-NOTICES.txt"), ("GNU Affero General Public License v3.0", "LICENSE")] {
            add(title + "\n\n", head)
            let body = Bundle.main.url(forResource: file, withExtension: nil).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                ?? "(\(file) is not in this build. See \(AppInfo.sourceURL.absoluteString).)"
            add(body + "\n\n", mono)
        }
        return text
    }
}
