// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import PrintCore

extension SelfTest {
    static func testStickySettings() {
        print("== remembered settings (loupe.* preferences)")
        let d = testDefaults("loupe.sticky.test.")
        check("prefs: every key uses the loupe. prefix and is unique",
              LoupePrefs.Key.all.allSatisfy { $0.hasPrefix("loupe.") } && Set(LoupePrefs.Key.all).count == LoupePrefs.Key.all.count)
        // first-run defaults
        check("prefs: an unset toggle uses the first-run default", LoupePrefs.bool(LoupePrefs.Key.showBoxes, default: true, in: d) == true
              && LoupePrefs.bool(LoupePrefs.Key.outputPreview, default: false, in: d) == false)
        check("prefs: measurements are off on first run", BoxMeasurements.isEnabled(defaults: d) == false)
        // a saved choice wins over the default
        LoupePrefs.set(false, LoupePrefs.Key.showBoxes, in: d)
        LoupePrefs.set(true, LoupePrefs.Key.outputPreview, in: d)
        BoxMeasurements.setEnabled(true, defaults: d)
        LoupePrefs.set("spreads", LoupePrefs.Key.displayMode, in: d)
        LoupePrefs.set("custom", LoupePrefs.Key.zoomMode, in: d)
        LoupePrefs.set(2.5, LoupePrefs.Key.magnification, in: d)
        LoupePrefs.set(["TrimBox", "BleedBox"], LoupePrefs.Key.visibleBoxes, in: d)
        var ps = PreflightSettings(); ps.tacLimit = 280; ps.hairlinePt = 0.1
        LoupePrefs.encode(ps, LoupePrefs.Key.preflightSettings, in: d)
        d.synchronize()
        // read back through a second handle on the same suite (as a relaunch would)
        let again = UserDefaults(suiteName: testSuiteNames.last!)!
        check("prefs: a saved off beats the on default", LoupePrefs.bool(LoupePrefs.Key.showBoxes, default: true, in: again) == false)
        check("prefs: a saved on beats the off default", LoupePrefs.bool(LoupePrefs.Key.outputPreview, default: false, in: again) == true)
        check("prefs: measurements stay on once chosen", BoxMeasurements.isEnabled(defaults: again))
        check("prefs: view mode and zoom round-trip", LoupePrefs.string(LoupePrefs.Key.displayMode, in: again) == "spreads"
              && LoupePrefs.string(LoupePrefs.Key.zoomMode, in: again) == "custom" && LoupePrefs.double(LoupePrefs.Key.magnification, default: 1, in: again) == 2.5)
        check("prefs: visible boxes round-trip", LoupePrefs.strings(LoupePrefs.Key.visibleBoxes, in: again) == ["TrimBox", "BleedBox"])
        let ps2 = LoupePrefs.decode(PreflightSettings.self, LoupePrefs.Key.preflightSettings, in: again)
        check("prefs: preflight settings round-trip", ps2?.tacLimit == 280 && ps2?.hairlinePt == 0.1)
        LoupePrefs.set(nil, LoupePrefs.Key.showBoxes, in: d)
        check("prefs: clearing a key brings the default back", LoupePrefs.bool(LoupePrefs.Key.showBoxes, default: true, in: d) == true)

        // callas: profile options and the last profile
        var cs = CallasSettings(); cs.openResultInNewWindow = false; cs.includeBundledLibrary = true
        CallasSettingsStore.save(cs, defaults: d)
        let cs2 = CallasSettingsStore.load(defaults: again)
        check("callas: profile options stick (open result in new window off, bundled library on)", cs2.openResultInNewWindow == false && cs2.includeBundledLibrary == true)
        let lib = [URL(fileURLWithPath: "/tmp/a/Fix bleed.kfpx"), URL(fileURLWithPath: "/tmp/b/Check PDF-X.kfpx")]
        LoupePrefs.set(lib[1].path, LoupePrefs.Key.callasLastProfile, in: d)
        check("callas: the last profile is re-selected when it's still in the library",
              LoupePrefs.lastProfile(LoupePrefs.string(LoupePrefs.Key.callasLastProfile, in: again), in: lib) == lib[1])
        check("callas: a remembered profile that's gone selects nothing", LoupePrefs.lastProfile("/tmp/gone.kfpx", in: lib) == nil)
        check("callas: arrow keys move through the list and stop at the ends",
              LoupePrefs.movedIndex(nil, by: 1, count: 3) == 0 && LoupePrefs.movedIndex(0, by: -1, count: 3) == 0 && LoupePrefs.movedIndex(1, by: 1, count: 3) == 2 && LoupePrefs.movedIndex(2, by: 1, count: 3) == 2)
        // variables sheet values per profile
        let vfile = FileManager.default.temporaryDirectory.appendingPathComponent("loupe-sticky-vars-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: vfile) }
        var vs = CallasVariableStore(); vs.remember(["BLEED": "5"], for: lib[0]); vs.save(to: vfile)
        let vars = [CallasVariable(key: "BLEED", name: "Bleed", comment: "", defaultValue: "3", choices: [], closedList: false, kind: .number, computed: false, editable: true)]
        check("callas: variable values are remembered per profile", CallasVariableStore.load(from: vfile).values(for: lib[0], variables: vars)["BLEED"] == "5"
              && CallasVariableStore.load(from: vfile).values(for: lib[1], variables: vars)["BLEED"] == "3")

        // test suites never land in ~/Library/Preferences
        let prefs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        let inLibrary = ((try? FileManager.default.contentsOfDirectory(atPath: prefs.path)) ?? []).filter { $0.hasPrefix("loupe.sticky.test.") }
        check("prefs: self-test preferences are kept out of ~/Library/Preferences", inLibrary.isEmpty, inLibrary.joined(separator: ", "))
    }
}
