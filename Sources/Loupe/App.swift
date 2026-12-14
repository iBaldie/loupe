// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PrintCore

/// SwiftUI's `@State` is a macro in the macOS 26 SDK whose plugin ships only with Xcode;
/// the Command Line Tools build uses the underlying property-wrapper type through this alias.
typealias PState = SwiftUI.State

@main
struct LoupeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        DocumentGroup(viewing: PDFFileDocument.self) { file in
            if let url = file.fileURL {
                DocumentView(url: url)
            } else {
                ContentUnavailableView("Can't open this PDF", systemImage: "doc.badge.ellipsis",
                                       description: Text("The document has no file location."))
            }
        }
        .defaultSize(width: 1440, height: 900)
        .commands { ViewerCommands() }

    }
}

/// Read-only document wrapper: the real work uses the file URL (PDFKit + MuPDF).
struct PDFFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    init(configuration: ReadConfiguration) throws {}
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { throw CocoaError(.featureUnsupported) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        let o = LaunchOptions.shared
        switch o.appearance {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
    }

    /// Quitting with content edits that were never saved asks first (scripted runs never ask).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard !LaunchOptions.shared.automation else { return .terminateNow }
            let dirty = ViewerModel.modelsWithUnsavedEdits
            guard !dirty.isEmpty else { return .terminateNow }
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = dirty.count == 1
                ? "“\(dirty[0].fileName)” has edits that haven't been saved."
                : "\(dirty.count) documents have edits that haven't been saved."
            a.informativeText = "If you quit now, the edits are lost. Cancel, then use Save Edits (⌘S) in each window to keep them. Original files are never changed."
            a.addButton(withTitle: "Cancel")
            let quit = a.addButton(withTitle: "Quit Anyway")
            quit.hasDestructiveAction = true
            return a.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Timing.startStallMonitor()
        if let path = LaunchOptions.shared.openPath {
            Timing.mark("open-requested", reset: true)
            NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: path), display: true) { _, _, err in
                if let err { FileHandle.standardError.write("open failed: \(err)\n".data(using: .utf8)!) }
            }
        }
        let o = LaunchOptions.shared
        if o.showSettings {
            NSApp.activate()
            Automation.captureSettings()
        } else if o.showAbout {
            NSApp.activate()
            Automation.captureAbout()
        } else if o.automation {
            NSApp.activate()
        }
        IdentityMigration.migrateIfNeeded()
        DefaultPDFApp.reclaimLegacyDefaultIfNeeded()
        DefaultPDFApp.schedulePromptIfNeeded()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        let o = LaunchOptions.shared
        return o.openPath == nil && !o.showAbout && !o.showSettings
    }
}

// MARK: - Menu commands

struct ViewerKey: FocusedValueKey { typealias Value = ViewerModel }
extension FocusedValues {
    var viewer: ViewerModel? { get { self[ViewerKey.self] } set { self[ViewerKey.self] = newValue } }
}

struct ViewerCommands: Commands {
    @FocusedValue(\.viewer) var viewer
    private var undoTitle: String { viewer?.edit.undoName.map { "Undo \($0)" } ?? "Undo" }
    private var redoTitle: String { viewer?.edit.redoName.map { "Redo \($0)" } ?? "Redo" }
    @MainActor static var textFieldFocused: Bool { NSApp.keyWindow?.firstResponder is NSText }
    /// Sends undo:/redo: to the focused text field (if any). Returns true when it handled it.
    @MainActor static func sendToTextField(_ action: String) -> Bool {
        guard textFieldFocused else { return false }
        return NSApp.sendAction(Selector((action)), to: nil, from: nil)
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Licences…") { LicencesWindow.show() }
            Button("Loupe Source Code") { LicencesWindow.openSource() }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { DefaultPDFApp.openSettings() }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(after: .toolbar) {
            Button("Zoom In") { viewer?.zoom(by: 1.25) }.keyboardShortcut("+", modifiers: .command)
            Button("Zoom In") { viewer?.zoom(by: 1.25) }.keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") { viewer?.zoom(by: 0.8) }.keyboardShortcut("-", modifiers: .command)
            Button("Actual Size") { viewer?.request(.actual) }.keyboardShortcut("0", modifiers: .command)
            Button("Fit Page") { viewer?.request(.fitPage) }.keyboardShortcut("9", modifiers: .command)
            Button("Fit Width") { viewer?.request(.fitWidth) }.keyboardShortcut("8", modifiers: .command)
            Divider()
            Button("Next Page") { viewer?.go(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Button("Previous Page") { viewer?.go(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Divider()
            Button("Toggle Output Preview") { viewer?.outputPreview.toggle() }.keyboardShortcut("y", modifiers: [.command, .shift])
            Button("Toggle Page Boxes") { viewer?.showBoxes.toggle() }.keyboardShortcut("b", modifiers: [.command, .shift])
            Button("Toggle Box Measurements") { viewer?.showBoxMeasurements.toggle() }.keyboardShortcut("m", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .undoRedo) {
            // Text fields keep their own typing undo; otherwise Undo/Redo step through the content edits.
            Button(undoTitle) { if !Self.sendToTextField("undo:") { viewer?.edit.undo() } }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!(viewer?.edit.canUndo ?? false) && !Self.textFieldFocused)
            Button(redoTitle) { if !Self.sendToTextField("redo:") { viewer?.edit.redo() } }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!(viewer?.edit.canRedo ?? false) && !Self.textFieldFocused)
        }
        // Loupe documents are read-only, so the File menu's save items are about content edits:
        // ⌘S writes them to the file chosen the first time; ⇧⌘S always asks for a new file and opens it.
        CommandGroup(replacing: .saveItem) {
            Button("Save Edits") { viewer?.saveEditsInPlace() }.keyboardShortcut("s", modifiers: .command)
                .disabled(!(viewer?.edit.hasOps ?? false) || (viewer?.edit.busy ?? true))
            Button("Save Edits As…") { viewer?.saveEdits() }.keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!(viewer?.edit.hasOps ?? false))
        }
        CommandGroup(after: .saveItem) {
            Button(viewer?.edit.inline == true ? "Stop Editing Content" : "Edit Content") { if let v = viewer { v.setInlineEdit(!v.edit.inline) } }
                .keyboardShortcut("e", modifiers: [.command, .option])
            Button("Arrange Pages") { viewer?.toggleArranging() }.keyboardShortcut("a", modifiers: [.command, .option])
            Button("Save Box Edits as Copy") { viewer?.saveCopy() }.keyboardShortcut("s", modifiers: [.command, .option])
            Button("Export Preflight Report") { viewer?.exportReports() }.keyboardShortcut("e", modifiers: [.command, .shift])
        }
    }
}
