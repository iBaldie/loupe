// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation

/// Whether Loupe should offer to become the default PDF app, and the UserDefaults that remember
/// “Not Now” / “Don’t ask again”. The AppKit call that actually changes the handler lives in Loupe.
///
/// `LSHandlerRank` in Info.plist is **Default**, not Owner. Owner is for the format’s vendor
/// (Preview, Adobe). A third-party viewer should use Default so it is offered as a handler without
/// claiming the type. “Make Loupe default” still sets Loupe as the user’s chosen handler.
public enum DefaultPDF {
    public static let dontAskKey = "loupe.defaultPDF.dontAsk"
    public static let snoozeUntilKey = "loupe.defaultPDF.snoozeUntil"
    /// After “Not Now” (without “Don’t ask again”), wait this long before asking on launch again.
    public static let snoozeInterval: TimeInterval = 14 * 24 * 60 * 60

    public static func isOurApp(_ handler: URL?, bundle: URL) -> Bool {
        guard let handler else { return false }
        let a = handler.resolvingSymlinksInPath().standardizedFileURL
        let b = bundle.resolvingSymlinksInPath().standardizedFileURL
        if a.path == b.path { return true }
        // Another copy of the same app already is the default (same bundle identifier).
        let hid = Bundle(url: a)?.bundleIdentifier
        let bid = Bundle(url: b)?.bundleIdentifier
        if let hid, let bid, !hid.isEmpty, hid == bid { return true }
        // Previous identity (com.printevolved.loupe) is the same product after the rebrand.
        let family: Set<String> = [AppInfo.bundleID, AppInfo.legacyBundleID]
        if let hid, let bid, family.contains(hid), family.contains(bid) { return true }
        return false
    }

    public static func dontAsk(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: dontAskKey)
    }

    public static func snoozeUntil(defaults: UserDefaults = .standard) -> Date? {
        let t = defaults.object(forKey: snoozeUntilKey)
        if let d = t as? Date { return d }
        if let n = t as? NSNumber { return Date(timeIntervalSince1970: n.doubleValue) }
        if let i = t as? TimeInterval, i > 0 { return Date(timeIntervalSince1970: i) }
        return nil
    }

    public static func shouldPrompt(isDefault: Bool, now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        if isDefault { return false }
        if dontAsk(defaults: defaults) { return false }
        if let until = snoozeUntil(defaults: defaults), now < until { return false }
        return true
    }

    public static func recordNotNow(dontAskAgain: Bool, now: Date = Date(), defaults: UserDefaults = .standard) {
        if dontAskAgain {
            defaults.set(true, forKey: dontAskKey)
            defaults.removeObject(forKey: snoozeUntilKey)
        } else {
            defaults.set(now.addingTimeInterval(snoozeInterval).timeIntervalSince1970, forKey: snoozeUntilKey)
        }
    }

    /// Clears “Don’t ask again” and any snooze, so the launch prompt can appear again
    /// (only if Loupe is not already the default).
    public static func resetDontAsk(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: dontAskKey)
        defaults.removeObject(forKey: snoozeUntilKey)
    }

    public struct DocumentType: Equatable {
        public var name: String?
        public var iconFile: String?
        public var role: String?
        public var handlerRank: String?
        public var contentTypes: [String]
    }

    public static func pdfDocumentType(fromPlist plist: [String: Any]) -> DocumentType? {
        let types = plist["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        return types.compactMap { t -> DocumentType? in
            let utis = t["LSItemContentTypes"] as? [String] ?? []
            guard utis.contains("com.adobe.pdf") else { return nil }
            return DocumentType(
                name: t["CFBundleTypeName"] as? String,
                iconFile: t["CFBundleTypeIconFile"] as? String,
                role: t["CFBundleTypeRole"] as? String,
                handlerRank: t["LSHandlerRank"] as? String,
                contentTypes: utis
            )
        }.first
    }

    public static func loadPlist(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }
}
