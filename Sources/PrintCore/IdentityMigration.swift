// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation

/// One-time copy of preferences (and an old Application Support folder, if any)
/// from the previous bundle identifier `com.printevolved.loupe` to `uk.liambaldwin.loupe`.
public enum IdentityMigration {
    public static let flagKey = "loupe.identity.migratedFrom"

    /// Copies keys that are not already set on `current`. Returns the number of keys copied.
    /// Marks the destination so this is only attempted once.
    @discardableResult
    public static func migratePreferences(
        from legacy: UserDefaults,
        to current: UserDefaults,
        legacyDomain: String = AppInfo.legacyBundleID
    ) -> Int {
        if current.string(forKey: flagKey) != nil { return 0 }
        defer { if current.string(forKey: flagKey) == nil { current.set("none", forKey: flagKey) } }
        guard let domain = legacy.persistentDomain(forName: legacyDomain), !domain.isEmpty else {
            current.set("none", forKey: flagKey)
            return 0
        }
        var copied = 0
        for (key, value) in domain {
            if current.object(forKey: key) == nil {
                current.set(value, forKey: key)
                copied += 1
            }
        }
        current.set(legacyDomain, forKey: flagKey)
        return copied
    }

    /// If a leftover `~/Library/Application Support/com.printevolved.loupe` folder exists,
    /// copy any files that are not already in the current `Loupe` support folder.
    @discardableResult
    public static func migrateApplicationSupport(fileManager fm: FileManager = .default) -> Int {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let legacy = base.appendingPathComponent(AppInfo.legacyBundleID, isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: legacy.path, isDirectory: &isDir), isDir.boolValue else { return 0 }
        let dest = supportFolder
        try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
        var copied = 0
        let items = (try? fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil)) ?? []
        for item in items {
            let target = dest.appendingPathComponent(item.lastPathComponent)
            if fm.fileExists(atPath: target.path) { continue }
            do {
                try fm.copyItem(at: item, to: target)
                copied += 1
            } catch {
                continue
            }
        }
        return copied
    }

    /// Run both migrations against the live defaults and Application Support folder.
    public static func migrateIfNeeded() {
        let legacy = UserDefaults(suiteName: AppInfo.legacyBundleID) ?? UserDefaults()
        _ = migratePreferences(from: legacy, to: .standard)
        _ = migrateApplicationSupport()
    }
}
