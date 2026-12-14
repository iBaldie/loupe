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

    var body: some Commands {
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
        CommandGroup(after: .saveItem) {
            Button("Arrange Pages") { viewer?.toggleArranging() }.keyboardShortcut("a", modifiers: [.command, .option])
            Button("Save Box Edits as Copy") { viewer?.saveCopy() }.keyboardShortcut("s", modifiers: [.command, .option])
            Button("Export Preflight Report") { viewer?.exportReports() }.keyboardShortcut("e", modifiers: [.command, .shift])
        }
    }
}
