// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation

/// Loupe's remembered settings. Every option the user turns on or off is kept here under the `loupe.` prefix, so it
/// sticks across documents and app restarts. A key that has never been written falls back to the first-run default;
/// a saved choice always wins. The self-test points `store` at a throwaway suite.
public enum LoupePrefs {
    nonisolated(unsafe) public static var store: UserDefaults = .standard

    public enum Key {
        public static let displayMode = "loupe.view.displayMode"
        public static let zoomMode = "loupe.view.zoomMode"            // fitPage | fitWidth | actual | custom
        public static let magnification = "loupe.view.magnification"  // used when zoomMode == custom
        public static let showInspector = "loupe.view.showInspector"
        public static let inspectorTab = "loupe.view.inspectorTab"
        public static let sidebarShown = "loupe.view.sidebarShown"
        public static let outputPreview = "loupe.separations.outputPreview"
        public static let tacOverlay = "loupe.separations.tacOverlay"
        public static let showBoxes = "loupe.boxes.show"
        public static let visibleBoxes = "loupe.boxes.visible"
        public static let dragBox = "loupe.boxes.dragBox"
        public static let scopeAll = "loupe.boxes.scopeAllPages"
        public static let fontsDocumentScope = "loupe.fonts.documentScope"
        public static let preflightSettings = "loupe.preflight.settings"
        public static let callasLastProfile = "loupe.callas.lastProfile"
        public static let callasShowHits = "loupe.callas.showHits"
        public static let callasPlanStepsOpen = "loupe.callas.planStepsOpen"
        public static let editForms = "loupe.edit.forms"
        /// Every key above, for tests and for "reset".
        public static let all = [displayMode, zoomMode, magnification, showInspector, inspectorTab, sidebarShown, outputPreview, tacOverlay,
                                 showBoxes, visibleBoxes, dragBox, scopeAll, fontsDocumentScope, preflightSettings, callasLastProfile,
                                 callasShowHits, callasPlanStepsOpen, editForms]
    }

    public static func bool(_ key: String, default d: Bool, in u: UserDefaults = store) -> Bool {
        u.object(forKey: key) == nil ? d : u.bool(forKey: key)
    }
    public static func string(_ key: String, in u: UserDefaults = store) -> String? { u.string(forKey: key) }
    public static func double(_ key: String, default d: Double, in u: UserDefaults = store) -> Double {
        u.object(forKey: key) == nil ? d : u.double(forKey: key)
    }
    public static func strings(_ key: String, in u: UserDefaults = store) -> [String]? { u.stringArray(forKey: key) }
    public static func set(_ value: Any?, _ key: String, in u: UserDefaults = store) {
        if let value { u.set(value, forKey: key) } else { u.removeObject(forKey: key) }
    }
    public static func decode<T: Decodable>(_ type: T.Type, _ key: String, in u: UserDefaults = store) -> T? {
        guard let d = u.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    public static func encode<T: Encodable>(_ value: T, _ key: String, in u: UserDefaults = store) {
        if let d = try? JSONEncoder().encode(value) { u.set(d, forKey: key) }
    }
}
