// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CMuPDFShim

/// One page of the arranged document: where it comes from and how much it is turned.
public struct ArrangeItem: Equatable, Sendable {
    /// 0 = the document being arranged, k > 0 = the k-th file in `extras`.
    public var source: Int
    /// 0-based page in that source.
    public var page: Int
    /// Extra clockwise turn in degrees (a multiple of 90) added to the page's own rotation.
    public var rotation: Int
    public init(source: Int = 0, page: Int, rotation: Int = 0) { self.source = source; self.page = page; self.rotation = rotation }
}

/// Reorder, rotate, delete and insert pages with MuPDF, always into a NEW file.
public enum PageArranger {
    /// Writes `items` (in order) to `output`. `main` and `extras` are only read; `output` may not be any of them.
    public static func write(main: URL, extras: [URL] = [], items: [ArrangeItem], to output: URL) throws {
        guard !items.isEmpty else { throw PPVError("A PDF needs at least one page. Keep at least one page before saving.") }
        let out = output.standardizedFileURL
        for u in [main] + extras where sameFile(u, out) {
            throw PPVError("Choose a new file name: the original is never overwritten.")
        }
        // Write beside the destination first, so a failed save never leaves a half-written file.
        let tmp = out.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).arranging.pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var err = [CChar](repeating: 0, count: 512)
        let cItems = items.map { ppv_arrange_item(src: Int32($0.source), page: Int32($0.page), rotate: Int32($0.rotation)) }
        let extraC = extras.map { strdup($0.path) }
        defer { extraC.forEach { free($0) } }
        var ptrs: [UnsafePointer<CChar>?] = extraC.map { UnsafePointer($0) }
        let rc = ptrs.withUnsafeMutableBufferPointer { buf in
            cItems.withUnsafeBufferPointer { itemBuf in
                ppv_arrange(main.path, buf.baseAddress, Int32(extras.count), itemBuf.baseAddress, Int32(items.count), tmp.path, &err, Int32(err.count))
            }
        }
        if rc != 0 { throw PPVError("Couldn't arrange the pages: \(String(cString: err))") }
        let fm = FileManager.default
        if fm.fileExists(atPath: out.path) { try fm.removeItem(at: out) }   // the user chose this name in a save panel
        try fm.moveItem(at: tmp, to: out)
    }

    /// True when both paths are the same file (same path, or the same inode through a link).
    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        if a.standardizedFileURL.path == b.standardizedFileURL.path { return true }
        var sa = stat(), sb = stat()
        guard stat(a.path, &sa) == 0, stat(b.path, &sb) == 0 else { return false }
        return sa.st_ino == sb.st_ino && sa.st_dev == sb.st_dev
    }

    /// "3,1r90,2:1" -> main page 3, main page 1 turned 90°, page 1 of extra #2... (command-line spec; 1-based)
    /// A token is `[k:]page[rDEG]`; `k:` picks the k-th extra file, `rDEG` turns it clockwise.
    public static func parse(spec: String, extrasCount: Int) throws -> [ArrangeItem] {
        try spec.split(separator: ",").map { tok in
            var t = String(tok).trimmingCharacters(in: .whitespaces)
            var source = 0, rot = 0
            if let r = t.firstIndex(of: "r") { rot = Int(t[t.index(after: r)...]) ?? .min; t = String(t[..<r]) }
            if let c = t.firstIndex(of: ":") { source = Int(t[..<c]) ?? -1; t = String(t[t.index(after: c)...]) }
            guard let p = Int(t), p >= 1, rot != .min, rot % 90 == 0, source >= 0, source <= extrasCount else { throw PPVError("Bad page token “\(tok)”") }
            return ArrangeItem(source: source, page: p - 1, rotation: rot)
        }
    }

    /// "1-3, 5" -> [0,1,2,4]; empty means every page. nil when anything is out of range or unreadable.
    public static func parseRange(_ text: String, count: Int) -> [Int]? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return Array(0..<count) }
        var out: [Int] = []
        for part in t.split(whereSeparator: { $0 == "," || $0 == ";" }) {
            let bits = part.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if bits.count == 1, let a = Int(bits[0]), (1...count).contains(a) { out.append(a - 1) }
            else if bits.count == 2, let a = Int(bits[0]), let b = Int(bits[1]), (1...count).contains(a), (1...count).contains(b), a <= b { out.append(contentsOf: (a - 1)...(b - 1)) }
            else { return nil }
        }
        return out
    }
}
