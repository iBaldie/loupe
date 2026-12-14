// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import PrintCore

extension SelfTest {
    static let testPrefsPrefixes = ["loupe.callas.test.", "loupe.defaultPDF.test.", "loupe.identity.test.", "loupe.boxMeasurements.test.", "loupe.sticky.test."]
    /// Throwaway suites live as plist files in a temp folder (an absolute suite name), never in ~/Library/Preferences,
    /// so nothing is left behind there even if cfprefsd writes a domain back after the test removed it.
    static let testPrefsFolder = FileManager.default.temporaryDirectory.appendingPathComponent("loupe-selftest-prefs-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    static let testPrefsPrefix = testPrefsPrefixes[0]
    static var testSuiteNames: [String] = []

    /// A throwaway UserDefaults suite; removed again by `cleanupTestPrefs()` at the end of the self-test.
    static func testDefaults(_ prefix: String = testPrefsPrefix) -> UserDefaults {
        try? FileManager.default.createDirectory(at: testPrefsFolder, withIntermediateDirectories: true)
        let name = testPrefsFolder.appendingPathComponent(prefix + UUID().uuidString).path
        testSuiteNames.append(name)
        return UserDefaults(suiteName: name)!
    }

    /// Removes this run's test suites and any left behind by older self-test runs
    /// (~/Library/Preferences/loupe.callas.test.* and loupe.defaultPDF.test.*.plist). Returns how many are still there afterwards.
    @discardableResult
    static func cleanupTestPrefs() -> Int {
        let fm = FileManager.default
        let prefs = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        func leftovers() -> [String] {
            ((try? fm.contentsOfDirectory(atPath: prefs.path)) ?? []).filter { f in
                testPrefsPrefixes.contains(where: { f.hasPrefix($0) }) && f.hasSuffix(".plist")
            }
        }
        for n in testSuiteNames {
            UserDefaults(suiteName: n)?.removePersistentDomain(forName: n)
            if isOwnTestPrefsFile(n) { try? fm.removeItem(atPath: n + ".plist") }
        }
        try? fm.removeItem(at: testPrefsFolder)
        var names = Set<String>()
        for f in leftovers() { names.insert(String(f.dropLast(".plist".count))) }
        for n in names {
            UserDefaults.standard.removePersistentDomain(forName: n)
            try? fm.removeItem(at: prefs.appendingPathComponent(n + ".plist"))
        }
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        for n in names { try? fm.removeItem(at: prefs.appendingPathComponent(n + ".plist")) }
        testSuiteNames.removeAll()
        return leftovers().count
    }

    /// True only for a test suite this run created in the self-test temp folder whose file name is loupe.*.test.*.
    static func isOwnTestPrefsFile(_ suiteName: String) -> Bool {
        guard testSuiteNames.contains(suiteName), suiteName.hasPrefix(testPrefsFolder.path + "/") else { return false }
        let f = (suiteName as NSString).lastPathComponent
        return f.hasPrefix("loupe.") && f.contains(".test.")
    }

    static func testBoxMeasurements() {
        print("== page box measurements default")
        let fresh = testDefaults("loupe.boxMeasurements.test.")
        check("measurements default is off when the key has never been set", BoxMeasurements.isEnabled(defaults: fresh) == false,
              "expected false, got \(BoxMeasurements.isEnabled(defaults: fresh))")
        check("missing measurements key is not treated as an explicit choice", fresh.object(forKey: BoxMeasurements.defaultsKey) == nil)

        BoxMeasurements.setEnabled(true, defaults: fresh)
        check("measurements stay on after the user turns them on", BoxMeasurements.isEnabled(defaults: fresh) == true)
        BoxMeasurements.setEnabled(false, defaults: fresh)
        check("measurements stay off after the user turns them off", BoxMeasurements.isEnabled(defaults: fresh) == false)
        check("an explicit off is stored, not a missing key", fresh.object(forKey: BoxMeasurements.defaultsKey) != nil)

        // A leftover true under any previous key must not turn measurements back on.
        let bumped = testDefaults("loupe.boxMeasurements.test.")
        bumped.set(true, forKey: "showBoxMeasurements")
        bumped.set(true, forKey: "loupe.showBoxes")
        check("an old or unversioned measurements key is ignored after the pref key bump",
              BoxMeasurements.isEnabled(defaults: bumped) == false)
    }
}
