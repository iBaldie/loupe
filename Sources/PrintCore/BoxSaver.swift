// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics

public struct BoxEdit: Sendable, Equatable {
    public var page: Int?   // nil = all pages
    public var box: BoxKind
    public var rect: CGRect // PDF user space, points
    public init(page: Int?, box: BoxKind, rect: CGRect) { self.page = page; self.box = box; self.rect = rect }
}

public enum BoxSaver {
    /// Writes the edits as an incremental update (original bytes untouched).
    /// - overwrite == true: `source` is backed up next to itself first, then updated in place.
    /// - otherwise: `source` is copied to `destination` and the copy is updated.
    /// Returns the backup URL when one was made.
    @discardableResult
    public static func save(source: URL, edits: [BoxEdit], destination: URL?, overwrite: Bool) throws -> URL? {
        let fm = FileManager.default
        var backup: URL? = nil
        let target: URL
        if overwrite || destination == nil || destination!.standardizedFileURL == source.standardizedFileURL {
            let df = DateFormatter(); df.dateFormat = "yyyyMMdd-HHmmss"
            let b = source.deletingPathExtension().appendingPathExtension("backup-\(df.string(from: Date())).pdf")
            try fm.copyItem(at: source, to: b)
            backup = b
            target = source
        } else {
            target = destination!
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.copyItem(at: source, to: target)
        }
        do {
            let doc = try MuDocument(url: target)
            for e in edits { try doc.setBox(page: e.page, box: e.box, rect: e.rect) }
            do { try doc.save(to: target.path, incremental: true) }
            catch {
                // Fall back to a full rewrite via a temp file if an incremental update is refused (e.g. repaired file).
                let tmp = target.deletingLastPathComponent().appendingPathComponent(".ppv-tmp-\(UUID().uuidString).pdf")
                try doc.save(to: tmp.path, incremental: false)
                _ = try fm.replaceItemAt(target, withItemAt: tmp)
            }
        } catch {
            if let b = backup, overwrite { _ = try? fm.replaceItemAt(source, withItemAt: b) }
            throw error
        }
        return backup
    }
}
