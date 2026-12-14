// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import SwiftUI
import AppKit
import PrintCore

// ⌘S for content edits, and a warning before a window (or the app) closes with edits that were never saved.
// The open document is read-only: edits are always written to a NEW file, never over the original.

/// Hands the hosting NSWindow to a closure once the view is in a window.
struct WindowReader: NSViewRepresentable {
    var onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> ReaderView { ReaderView(onWindow: onWindow) }
    func updateNSView(_ v: ReaderView, context: Context) { if let w = v.window { onWindow(w) } }
    final class ReaderView: NSView {
        let onWindow: (NSWindow) -> Void
        init(onWindow: @escaping (NSWindow) -> Void) { self.onWindow = onWindow; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if let w = window { onWindow(w) } }
    }
}

/// Sits in front of SwiftUI's own window delegate: it answers windowShouldClose (asking about unsaved edits)
/// and forwards every other delegate message to the original delegate unchanged.
final class CloseGuard: NSObject, NSWindowDelegate {
    weak var original: NSWindowDelegate?
    weak var model: ViewerModel?
    init(original: NSWindowDelegate?, model: ViewerModel) { self.original = original; self.model = model }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }
    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        (original?.responds(to: aSelector) ?? false) ? original : nil
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let o = original, o.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))), o.windowShouldClose?(sender) == false { return false }
        return MainActor.assumeIsolated {
            guard let m = model, m.edit.hasUnsavedEdits, !m.closeConfirmed else { return true }
            m.confirmClose(window: sender)
            return false
        }
    }
}

@MainActor
extension ViewerModel {
    /// Every open document window's model (weak), for the quit check.
    static let openModels = NSHashTable<ViewerModel>.weakObjects()

    /// Installs the close guard on this document's window (again, if SwiftUI replaced the delegate).
    func attachWindow(_ w: NSWindow) {
        ViewerModel.openModels.add(self)
        if let g = closeGuard, w.delegate === g { return }
        let g = CloseGuard(original: w.delegate, model: self)
        closeGuard = g
        w.delegate = g
    }

    /// ⌘S: writes the edits to the file chosen the first time (Save As panel), then to the same file again.
    /// Never writes over the open original. Does not open a new window (Save As… does).
    func saveEditsInPlace(then done: ((Bool) -> Void)? = nil) {
        guard edit.hasOps else { done?(true); return }
        let dest: URL
        if let s = edit.savedTo, s.standardizedFileURL != url.standardizedFileURL { dest = s }
        else if let chosen = edit.chooseSaveLocation(url) { dest = chosen }
        else { done?(false); return }
        edit.save(original: url, to: dest) { saved in done?(saved != nil) }
    }

    /// The "unsaved edits" sheet on a window that is about to close.
    func confirmClose(window w: NSWindow) {
        guard w.attachedSheet == nil else { return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Save your edits to “\(fileName)” before closing?"
        a.informativeText = edit.savedTo == nil
            ? "You have \(edit.ops.count) unsaved edit\(edit.ops.count == 1 ? "" : "s"). Edits are saved as a new PDF; the original file is never changed. If you don't save, they are lost."
            : "Your latest edits aren't in \(edit.savedTo!.lastPathComponent) yet. If you don't save, they are lost. The original file is never changed."
        a.addButton(withTitle: edit.savedTo == nil ? "Save…" : "Save")
        let dont = a.addButton(withTitle: "Don't Save")
        dont.keyEquivalent = "d"; dont.keyEquivalentModifierMask = .command
        let cancel = a.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\u{1b}"
        a.beginSheetModal(for: w) { [weak self, weak w] resp in
            guard let self, let w else { return }
            switch resp {
            case .alertFirstButtonReturn:
                // let the sheet finish closing before a save panel opens
                DispatchQueue.main.async {
                    self.saveEditsInPlace { ok in
                        if ok { self.closeConfirmed = true; w.performClose(nil) }
                    }
                }
            case .alertSecondButtonReturn:
                self.closeConfirmed = true
                w.performClose(nil)
            default: break
            }
        }
    }

    /// For the quit check: documents with edits that were never saved.
    static var modelsWithUnsavedEdits: [ViewerModel] {
        openModels.allObjects.filter { $0.edit.hasUnsavedEdits && !$0.closeConfirmed }
    }
}
