// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import AppKit

/// Opt-in launch/open profiling: `LOUPE_TIMING=1 Loupe …` prints `[timing] +123.4 ms label` lines to stderr.
/// Times are relative to the first `mark("open-requested")`. Also reports main-thread stalls over 50 ms.
enum Timing {
    static let enabled = ProcessInfo.processInfo.environment["LOUPE_TIMING"] != nil
    nonisolated(unsafe) private static var t0: CFAbsoluteTime = 0
    private static let lock = NSLock()

    static func mark(_ label: String, reset: Bool = false) {
        guard enabled else { return }
        lock.lock(); defer { lock.unlock() }
        let now = CFAbsoluteTimeGetCurrent()
        if reset || t0 == 0 { t0 = now }
        let line = String(format: "[timing] +%7.1f ms  %@%@\n", (now - t0) * 1000, label, Thread.isMainThread ? "" : "  (bg)")
        FileHandle.standardError.write(Data(line.utf8))
    }

    /// Times a block on whatever thread it runs on.
    @discardableResult static func span<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        guard enabled else { return try body() }
        let s = CFAbsoluteTimeGetCurrent()
        defer { mark(String(format: "%@ took %.1f ms", label, (CFAbsoluteTimeGetCurrent() - s) * 1000)) }
        return try body()
    }

    /// Main-run-loop heartbeat: logs any gap > 50 ms between ticks (= the UI was blocked).
    @MainActor static func startStallMonitor() {
        guard enabled else { return }
        var last = CFAbsoluteTimeGetCurrent()
        Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { _ in
            let now = CFAbsoluteTimeGetCurrent()
            if now - last > 0.05 { mark(String(format: "MAIN THREAD STALL %.0f ms", (now - last) * 1000)) }
            last = now
        }
        if let s = ProcessInfo.processInfo.environment["LOUPE_TIMING_QUIT"], let sec = Double(s) {
            DispatchQueue.main.asyncAfter(deadline: .now() + sec) { NSApp.terminate(nil) }
        }
    }
}
