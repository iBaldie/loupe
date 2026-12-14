// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CoreServices
import PrintCore

/// AppKit side of the default-PDF feature: read the current handler, set it, and present the launch sheet.
enum DefaultPDFApp {
    static func currentHandler() -> URL? {
        NSWorkspace.shared.urlForApplication(toOpen: UTType.pdf)
    }

    static func isDefault(bundle: URL = Bundle.main.bundleURL) -> Bool {
        DefaultPDF.isOurApp(currentHandler(), bundle: bundle)
    }

    static func currentHandlerName() -> String? {
        guard let url = currentHandler() else { return nil }
        if let bundle = Bundle(url: url) {
            return (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
        }
        return url.deletingPathExtension().lastPathComponent
    }

    /// Sets Loupe as the default PDF viewer. macOS may show its own confirmation; a cancellation is reported as an error.
    static func setDefault(bundle: URL = Bundle.main.bundleURL, completion: @escaping (Error?) -> Void) {
        if #available(macOS 12.0, *) {
            NSWorkspace.shared.setDefaultApplication(at: bundle, toOpen: UTType.pdf) { error in
                DispatchQueue.main.async { completion(error) }
            }
        } else {
            let status = LSSetDefaultRoleHandlerForContentType(
                "com.adobe.pdf" as CFString,
                LSRolesMask.viewer,
                (Bundle(url: bundle)?.bundleIdentifier ?? Bundle.main.bundleIdentifier ?? "") as CFString
            )
            DispatchQueue.main.async {
                completion(status == noErr ? nil : NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Could not change the default PDF app (status \(status))."]))
            }
        }
    }

    static func describe(_ error: Error) -> String {
        let n = error as NSError
        if n.domain == NSCocoaErrorDomain && (n.code == NSUserCancelledError || n.code == 3072) {
            return "macOS asked you to confirm, and the change was cancelled. The default was left as it is."
        }
        if n.domain == NSOSStatusErrorDomain && (n.code == -128) {
            return "macOS asked you to confirm, and the change was cancelled. The default was left as it is."
        }
        return n.localizedDescription
    }

    static func currentHandlerIdentifier() -> String? {
        LSCopyDefaultRoleHandlerForContentType("com.adobe.pdf" as CFString, LSRolesMask.viewer)?.takeRetainedValue() as String?
    }

    /// If the user already chose Loupe under the old bundle ID, ask macOS to point at this install.
    /// Skipped during automation so About/Settings snapshots are not blocked by the system dialog.
    static func reclaimLegacyDefaultIfNeeded() {
        let o = LaunchOptions.shared
        if o.automation || o.showSettings || o.showAbout { return }
        guard currentHandlerIdentifier() == AppInfo.legacyBundleID else { return }
        if isDefault() { return }
        setDefault { _ in }
    }

    /// After launch, show the “Make Loupe your default PDF app?” sheet when appropriate.
    static func schedulePromptIfNeeded() {
        let o = LaunchOptions.shared
        if o.showSettings || o.showAbout { return }
        let force = o.askDefaultPDF
        if o.automation && !force { return }
        guard force || DefaultPDF.shouldPrompt(isDefault: isDefault()) else { return }
        // Wait until a document window exists so this is a sheet, not a blocking runModal
        // (the document is opened asynchronously after didFinishLaunching).
        let firstDelay: TimeInterval = force ? 0.5 : 1.2
        let deadline = CFAbsoluteTimeGetCurrent() + firstDelay + 8
        func tryPresent() {
            if promptWindow() == nil, CFAbsoluteTimeGetCurrent() < deadline {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { tryPresent() }
                return
            }
            presentPrompt()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + firstDelay) { tryPresent() }
    }

    static func promptWindow() -> NSWindow? {
        NSApp.windows.first(where: { win in
            win.isVisible && win.canBecomeKey && !(win is NSOpenPanel) && win.frame.width > 300
        }) ?? NSApp.keyWindow ?? NSApp.mainWindow
    }

    static func presentPrompt() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.icon = NSApp.applicationIconImage
        alert.messageText = "Make Loupe your default PDF app?"
        var info = "PDFs you open from Finder and other apps will open in Loupe. You can change this later in Settings, or revert to Preview in System Settings."
        if let name = currentHandlerName(), !name.isEmpty, name.lowercased() != "loupe" {
            info = "\(name) is currently opening your PDFs. " + info
        }
        alert.informativeText = info
        alert.addButton(withTitle: "Make Default")
        alert.addButton(withTitle: "Not Now")
        let check = NSButton(checkboxWithTitle: "Don't ask again", target: nil, action: nil)
        check.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        check.translatesAutoresizingMaskIntoConstraints = false
        let wrap = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
        wrap.addSubview(check)
        NSLayoutConstraint.activate([
            check.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            check.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
        ])
        alert.accessoryView = wrap

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            let dontAsk = check.state == .on
            if response == .alertFirstButtonReturn {
                setDefault { error in
                    if let error {
                        // The system confirmation was cancelled or failed: don't store “Don't ask again”.
                        presentError(error)
                    }
                    // Success: no need to snooze or set don't-ask; we are the default now.
                }
            } else if response == .alertSecondButtonReturn {
                // Only an explicit Not Now is stored. Dismissing the sheet as the app quits
                // (automation, or closing the window) must not start a snooze or set Don't ask again.
                DefaultPDF.recordNotNow(dontAskAgain: dontAsk)
            }
        }

        if let win = promptWindow() {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            alert.beginSheetModal(for: win, completionHandler: finish)
        } else if LaunchOptions.shared.automation {
            // Don't block automation with runModal if no window appeared.
            print("default-pdf prompt: no window to attach a sheet to")
        } else {
            finish(alert.runModal())
        }
    }

    static func presentError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn't change the default PDF app"
        alert.informativeText = describe(error)
        alert.addButton(withTitle: "OK")
        if let win = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: win)
        } else {
            alert.runModal()
        }
    }

    static func dismissOpenPanels() {
        for w in NSApp.windows {
            if let p = w as? NSOpenPanel { p.cancel(nil); continue }
            if w.title == "Open" { w.close() }
        }
    }

    /// Settings is an AppKit window hosting the SwiftUI pane, so it always opens — including
    /// when a DocumentGroup open panel would otherwise prevent the SwiftUI Settings scene from appearing.
    private static var settingsWindow: NSWindow?

    static func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        dismissOpenPanels()
        if settingsWindow == nil {
            let host = NSHostingController(rootView: DefaultPDFSettingsPane())
            let win = NSWindow(contentViewController: host)
            win.title = "Settings"
            win.styleMask = [.titled, .closable, .miniaturizable]
            win.setContentSize(NSSize(width: 460, height: 320))
            win.isReleasedWhenClosed = false
            win.identifier = NSUserInterfaceItemIdentifier("loupe-settings")
            win.center()
            settingsWindow = win
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

struct DefaultPDFSettingsPane: View {
    @PState private var isDefault = false
    @PState private var handlerName: String?
    @PState private var busy = false
    @PState private var message: String?
    @PState private var messageIsError = false
    @PState private var willAskAgain = true

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(isDefault ? "Loupe is your default PDF app" : "Loupe is not your default PDF app")
                            .font(.headline)
                        if isDefault {
                            Text("PDFs you open from Finder and other apps will open in Loupe.")
                                .foregroundStyle(.secondary)
                        } else if let handlerName, handlerName.lowercased() != "loupe" {
                            Text("\(handlerName) is currently opening your PDFs.")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Choose Make Default and confirm the macOS dialog if it appears.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                if !isDefault {
                    Button("Make Loupe default PDF app") { makeDefault() }
                        .disabled(busy)
                        .keyboardShortcut(.defaultAction)
                }
                if busy { ProgressView().controlSize(.small) }
                if let message {
                    Text(message).font(.caption).foregroundStyle(messageIsError ? .red : .secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                if willAskAgain {
                    Text("If Loupe isn't the default, it may ask when it starts. After Not Now, it waits two weeks before asking again. Tick Don't ask again on that sheet to stop the prompt.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("You chose not to be asked again when Loupe starts.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Ask again when Loupe starts") {
                        DefaultPDF.resetDontAsk()
                        refresh()
                    }
                }
            }
            Section {
                Link("liambaldwin.uk/loupe", destination: AppInfo.websiteURL)
                Link("Licences", destination: AppInfo.licencesURL)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 420, idealWidth: 440, minHeight: 220)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        isDefault = DefaultPDFApp.isDefault()
        handlerName = DefaultPDFApp.currentHandlerName()
        let snoozed = DefaultPDF.snoozeUntil().map { $0 > Date() } ?? false
        willAskAgain = !DefaultPDF.dontAsk() && !snoozed
    }

    private func makeDefault() {
        busy = true
        message = nil
        DefaultPDFApp.setDefault { error in
            busy = false
            if let error {
                message = DefaultPDFApp.describe(error)
                messageIsError = true
            } else {
                message = "Loupe is now your default PDF app."
                messageIsError = false
            }
            refresh()
        }
    }
}
