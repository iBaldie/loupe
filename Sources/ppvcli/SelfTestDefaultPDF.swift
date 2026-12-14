// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import PrintCore

extension SelfTest {
    static func testDefaultPDF(fixtures: URL) {
        print("== default PDF app (plist and “ask again” logic)")

        // Info.plist: document type, icon, Viewer, Default (not Owner).
        var dir = fixtures
        var plistURL: URL?
        for _ in 0..<6 {
            let c = dir.appendingPathComponent("Resources/Info.plist")
            if FileManager.default.isReadableFile(atPath: c.path) { plistURL = c; break }
            dir.deleteLastPathComponent()
        }
        check("Info.plist is next to the tests (repo Resources/Info.plist)", plistURL != nil, dir.path)
        let plist = plistURL.flatMap { DefaultPDF.loadPlist(at: $0) }
        let pdf = plist.flatMap { DefaultPDF.pdfDocumentType(fromPlist: $0) }
        check("Info.plist declares a PDF document type for com.adobe.pdf", pdf != nil, "\(String(describing: plist?["CFBundleDocumentTypes"]))")
        check("PDF type uses the LoupePDF document icon", pdf?.iconFile == "LoupePDF", pdf?.iconFile ?? "nil")
        check("PDF type role is Viewer (edits are Save As; the original is not overwritten)", pdf?.role == "Viewer", pdf?.role ?? "nil")
        check("PDF type LSHandlerRank is Default, not Owner (Owner is for Preview/Adobe; Default is usual for a third-party viewer)", pdf?.handlerRank == "Default", pdf?.handlerRank ?? "nil")
        check("PDF type is named", pdf?.name == "PDF Document", pdf?.name ?? "nil")
        check("Info.plist bundle identifier is uk.liambaldwin.loupe",
              (plist?["CFBundleIdentifier"] as? String) == AppInfo.bundleID,
              "\(String(describing: plist?["CFBundleIdentifier"]))")
        check("AppInfo still knows the previous identifier", AppInfo.legacyBundleID == "com.printevolved.loupe")

        // The document iconset exists so a replacement artwork can drop in, and bundle.sh compiles it.
        let iconset = plistURL?.deletingLastPathComponent().appendingPathComponent("LoupePDF.iconset")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: iconset?.path ?? "")) ?? []
        check("Resources/LoupePDF.iconset has all ten iconset sizes", Set(names.filter { $0.hasSuffix(".png") }).isSuperset(of: [
            "icon_16x16.png", "icon_16x16@2x.png", "icon_32x32.png", "icon_32x32@2x.png",
            "icon_128x128.png", "icon_128x128@2x.png", "icon_256x256.png", "icon_256x256@2x.png",
            "icon_512x512.png", "icon_512x512@2x.png",
        ]), names.sorted().joined(separator: ", "))
        var scriptDir = fixtures
        var bundleSH: String?
        for _ in 0..<6 {
            let c = scriptDir.appendingPathComponent("scripts/bundle.sh")
            if let t = try? String(contentsOf: c, encoding: .utf8) { bundleSH = t; break }
            scriptDir.deleteLastPathComponent()
        }
        check("bundle.sh compiles LoupePDF.iconset to LoupePDF.icns and copies it into the app",
              (bundleSH?.contains("iconutil -c icns") ?? false) && (bundleSH?.contains("LoupePDF.icns") ?? false)
                && (bundleSH?.contains("LoupePDF.iconset") ?? false),
              "bundle.sh missing")

        // URL comparison used to decide whether Loupe is already the default.
        let a = URL(fileURLWithPath: "/Applications/Loupe.app")
        check("same bundle URL counts as our app", DefaultPDF.isOurApp(a, bundle: a))
        check("trailing slash is the same app", DefaultPDF.isOurApp(URL(fileURLWithPath: "/Applications/Loupe.app/"), bundle: a))
        check("a different app is not our app", !DefaultPDF.isOurApp(URL(fileURLWithPath: "/System/Applications/Preview.app"), bundle: a))
        check("no handler is not our app", !DefaultPDF.isOurApp(nil, bundle: a))

        // Same bundle identifier, different install path, still counts as Loupe.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("loupe-defaultpdf-id-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        func writeApp(_ name: String, id: String) throws -> URL {
            let app = tmp.appendingPathComponent("\(name).app")
            let contents = app.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL", "CFBundleName": name]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            return app
        }
        do {
            let copyA = try writeApp("LoupeA", id: AppInfo.bundleID)
            let copyB = try writeApp("LoupeB", id: AppInfo.bundleID)
            let legacy = try writeApp("LoupeLegacy", id: AppInfo.legacyBundleID)
            let other = try writeApp("PreviewStandIn", id: "com.apple.Preview")
            check("another copy of Loupe (same bundle id) counts as our app", DefaultPDF.isOurApp(copyB, bundle: copyA))
            check("the previous com.printevolved.loupe identity still counts as our app", DefaultPDF.isOurApp(legacy, bundle: copyA))
            check("a different bundle id is not our app", !DefaultPDF.isOurApp(other, bundle: copyA))
        } catch {
            check("could not write throwaway bundles to test same-id comparison", false, "\(error)")
        }


        // Ask / snooze / don't-ask, in a throwaway suite (cleaned at the end of the self-test).
        let d = testDefaults("loupe.defaultPDF.test.")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        check("fresh defaults, not the default: ask on launch", DefaultPDF.shouldPrompt(isDefault: false, now: now, defaults: d))
        check("already the default: never ask", !DefaultPDF.shouldPrompt(isDefault: true, now: now, defaults: d))
        DefaultPDF.recordNotNow(dontAskAgain: false, now: now, defaults: d)
        check("Not Now snoozes the prompt", !DefaultPDF.shouldPrompt(isDefault: false, now: now.addingTimeInterval(60), defaults: d))
        check("Not Now asks again after the snooze (14 days)", DefaultPDF.shouldPrompt(isDefault: false, now: now.addingTimeInterval(DefaultPDF.snoozeInterval + 1), defaults: d))
        check("snooze interval is 14 days", DefaultPDF.snoozeInterval == 14 * 24 * 60 * 60, "\(DefaultPDF.snoozeInterval)")
        DefaultPDF.recordNotNow(dontAskAgain: true, now: now, defaults: d)
        check("Don't ask again suppresses the prompt", !DefaultPDF.shouldPrompt(isDefault: false, now: now.addingTimeInterval(DefaultPDF.snoozeInterval * 4), defaults: d))
        check("Don't ask again is stored under loupe.defaultPDF.dontAsk", d.bool(forKey: DefaultPDF.dontAskKey))
        DefaultPDF.resetDontAsk(defaults: d)
        check("reset Don't ask again allows the prompt again", DefaultPDF.shouldPrompt(isDefault: false, now: now, defaults: d))
        check("reset clears the stored flag", !d.bool(forKey: DefaultPDF.dontAskKey) && d.object(forKey: DefaultPDF.snoozeUntilKey) == nil)

        // Preference migration from the previous bundle identifier.
        // Throwaway suites in the self-test temp folder (absolute suite names), like the other test suites,
        // so no loupe.identity.test.*.plist is ever written to ~/Library/Preferences.
        let legacyUD = testDefaults("loupe.identity.test.legacy.")
        let currentUD = testDefaults("loupe.identity.test.current.")
        let legacyName = testSuiteNames[testSuiteNames.count - 2]
        let currentName = testSuiteNames[testSuiteNames.count - 1]
        defer {
            legacyUD.removePersistentDomain(forName: legacyName)
            currentUD.removePersistentDomain(forName: currentName)
            // Also remove the plist files themselves (removePersistentDomain can leave an empty {} file behind).
            for n in [legacyName, currentName] where SelfTest.isOwnTestPrefsFile(n) {
                try? FileManager.default.removeItem(atPath: n + ".plist")
            }
        }
        legacyUD.set("type", forKey: "loupe.callas.grouping")
        legacyUD.set(true, forKey: "loupe.defaultPDF.dontAsk")
        legacyUD.synchronize()
        // persistentDomain(forName:) reads the on-disk domain; we pass the suite name as the domain.
        let copied = IdentityMigration.migratePreferences(from: legacyUD, to: currentUD, legacyDomain: legacyName)
        check("migration copies existing preference keys", copied >= 2, "copied \(copied)")
        check("migration brought over grouping", currentUD.string(forKey: "loupe.callas.grouping") == "type")
        check("migration brought over don't-ask", currentUD.bool(forKey: "loupe.defaultPDF.dontAsk"))
        check("migration records the source domain", currentUD.string(forKey: IdentityMigration.flagKey) == legacyName)
        currentUD.set("kept", forKey: "already")
        let second = IdentityMigration.migratePreferences(from: legacyUD, to: currentUD, legacyDomain: legacyName)
        check("migration is one-time and does not run again", second == 0)
        check("migration does not overwrite keys already set", currentUD.string(forKey: "already") == "kept")
    }
}
