// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation

/// Dimension labels drawn on page boxes (for example “Trim  210.00 × 297.00 mm”).
/// Box outlines are a separate setting; this only covers the measurement overlays.
public enum BoxMeasurements {
    /// New key, so a missing value means the user has never set this and the default is off —
    /// including existing installs that never had a measurements toggle.
    public static let defaultsKey = "loupe.showBoxMeasurements"

    /// Off unless the user has explicitly turned the setting on.
    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: defaultsKey) != nil else { return false }
        return defaults.bool(forKey: defaultsKey)
    }

    public static func setEnabled(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: defaultsKey)
    }
}
