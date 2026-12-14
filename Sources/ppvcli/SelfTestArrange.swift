// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics
import PrintCore

extension SelfTest {
    /// A PDF whose pages have the given (width, height) MediaBoxes, so a page can be recognised by its size.
    static func makePDF(_ sizes: [(Double, Double)], at url: URL) {
        var first = CGRect(x: 0, y: 0, width: sizes[0].0, height: sizes[0].1)
        guard let ctx = CGContext(url as CFURL, mediaBox: &first, nil) else { return }
        for s in sizes {
            var box = CGRect(x: 0, y: 0, width: s.0, height: s.1)
            let info = [kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary
            ctx.beginPDFPage(info)
            ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
            ctx.fill(CGRect(x: 10, y: 10, width: 30, height: 20))
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    static func pageSizes(_ url: URL) -> [String] {
        guard let d = try? MuDocument(url: url), let a = try? d.analyze(hairlinePt: 0.25, tacLimit: 300, coverageDPI: 36) else { return ["unreadable"] }
        return a.pages.map { p in
            let r = p.box(.media)?.rect ?? [0, 0, 0, 0]
            return "\(Int((r[2] - r[0]).rounded()))x\(Int((r[3] - r[1]).rounded()))"
        }
    }

    static func testArrange(fixtures: URL) {
        print("== page arranging")
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("loupe-arrange-\(UUID().uuidString)")
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let main = tmp.appendingPathComponent("main.pdf"), other = tmp.appendingPathComponent("other.pdf")
        makePDF([(200, 100), (210, 110), (220, 120), (230, 130)], at: main)
        makePDF([(300, 300), (310, 310)], at: other)
        let mainBytes = (try? Data(contentsOf: main)) ?? Data()
        let otherBytes = (try? Data(contentsOf: other)) ?? Data()
        check("arrange: test PDFs have the expected pages", pageSizes(main) == ["200x100", "210x110", "220x120", "230x130"] && pageSizes(other) == ["300x300", "310x310"], "\(pageSizes(main)) \(pageSizes(other))")

        // reorder
        let out1 = tmp.appendingPathComponent("reordered.pdf")
        do {
            try PageArranger.write(main: main, items: [4, 2, 1, 3].map { ArrangeItem(page: $0 - 1) }, to: out1)
            check("arrange: reorder 4,2,1,3", pageSizes(out1) == ["230x130", "210x110", "200x100", "220x120"], "\(pageSizes(out1))")
        } catch { check("arrange: reorder", false, "\(error)") }

        // delete
        let out2 = tmp.appendingPathComponent("deleted.pdf")
        do {
            try PageArranger.write(main: main, items: [1, 4].map { ArrangeItem(page: $0 - 1) }, to: out2)
            check("arrange: delete pages 2 and 3", pageSizes(out2) == ["200x100", "230x130"], "\(pageSizes(out2))")
        } catch { check("arrange: delete", false, "\(error)") }

        // rotate (and rotate again from an already rotated file)
        let out3 = tmp.appendingPathComponent("rotated.pdf"), out3b = tmp.appendingPathComponent("rotated-twice.pdf")
        do {
            try PageArranger.write(main: main, items: [ArrangeItem(page: 0, rotation: 90), ArrangeItem(page: 1), ArrangeItem(page: 2, rotation: -90), ArrangeItem(page: 3, rotation: 180)], to: out3)
            let d = try MuDocument(url: out3)
            check("arrange: rotations 90, 0, 270, 180", (0..<4).map { d.rotation(page: $0) } == [90, 0, 270, 180], "\((0..<4).map { d.rotation(page: $0) })")
            try PageArranger.write(main: out3, items: [ArrangeItem(page: 0, rotation: 90), ArrangeItem(page: 2, rotation: 90)], to: out3b)
            let e = try MuDocument(url: out3b)
            check("arrange: turning a turned page adds up (90+90, 270+90)", e.rotation(page: 0) == 180 && e.rotation(page: 1) == 0, "\(e.rotation(page: 0)) \(e.rotation(page: 1))")
        } catch { check("arrange: rotate", false, "\(error)") }

        // insert / append from another PDF
        let out4 = tmp.appendingPathComponent("inserted.pdf")
        do {
            let items = [ArrangeItem(page: 0), ArrangeItem(source: 1, page: 1, rotation: 90), ArrangeItem(source: 1, page: 0), ArrangeItem(page: 1), ArrangeItem(page: 2), ArrangeItem(page: 3)]
            try PageArranger.write(main: main, extras: [other], items: items, to: out4)
            let d = try MuDocument(url: out4)
            check("arrange: insert 2 pages from another PDF after page 1 (reversed, one turned)", pageSizes(out4) == ["200x100", "310x310", "300x300", "210x110", "220x120", "230x130"] && d.rotation(page: 1) == 90, "\(pageSizes(out4))")
            let out5 = tmp.appendingPathComponent("appended.pdf")
            try PageArranger.write(main: main, extras: [other], items: (0..<4).map { ArrangeItem(page: $0) } + [ArrangeItem(source: 1, page: 0), ArrangeItem(source: 1, page: 1)], to: out5)
            check("arrange: append all pages of another PDF", pageSizes(out5) == ["200x100", "210x110", "220x120", "230x130", "300x300", "310x310"], "\(pageSizes(out5))")
        } catch { check("arrange: insert", false, "\(error)") }

        // the originals are never touched, and cannot be a destination
        check("arrange: original and inserted-from file byte-identical after all that", (try? Data(contentsOf: main)) == mainBytes && (try? Data(contentsOf: other)) == otherBytes)
        do { try PageArranger.write(main: main, items: [ArrangeItem(page: 0)], to: main); check("arrange: refuses to overwrite the original", false) }
        catch { check("arrange: refuses to overwrite the original", (try? Data(contentsOf: main)) == mainBytes, "\(error)") }
        let link = tmp.appendingPathComponent("link.pdf")
        try? fm.createSymbolicLink(at: link, withDestinationURL: main)
        do { try PageArranger.write(main: main, items: [ArrangeItem(page: 0)], to: link); check("arrange: refuses to overwrite the original through a symlink", false) }
        catch { check("arrange: refuses to overwrite the original through a symlink", (try? Data(contentsOf: main)) == mainBytes) }
        do { try PageArranger.write(main: main, extras: [other], items: [ArrangeItem(page: 0)], to: other); check("arrange: refuses to overwrite an inserted-from file", false) }
        catch { check("arrange: refuses to overwrite an inserted-from file", (try? Data(contentsOf: other)) == otherBytes) }
        do { try PageArranger.write(main: main, items: [], to: tmp.appendingPathComponent("none.pdf")); check("arrange: refuses an empty document", false) }
        catch { check("arrange: refuses an empty document", !fm.fileExists(atPath: tmp.appendingPathComponent("none.pdf").path)) }
        do { try PageArranger.write(main: main, items: [ArrangeItem(page: 9)], to: tmp.appendingPathComponent("bad.pdf")); check("arrange: out-of-range page fails cleanly", false) }
        catch { check("arrange: out-of-range page fails cleanly, no file left", !fm.fileExists(atPath: tmp.appendingPathComponent("bad.pdf").path) && ((try? fm.contentsOfDirectory(atPath: tmp.path))?.allSatisfy { !$0.hasSuffix(".arranging.pdf") } ?? false)) }

        // command-line spec
        if let items = try? PageArranger.parse(spec: "3,1r90,2:1,1:2r270", extrasCount: 2) {
            check("arrange: spec parser", items == [ArrangeItem(page: 2), ArrangeItem(page: 0, rotation: 90), ArrangeItem(source: 2, page: 0), ArrangeItem(source: 1, page: 1, rotation: 270)], "\(items)")
        } else { check("arrange: spec parser", false) }
        check("arrange: spec parser rejects bad tokens", (try? PageArranger.parse(spec: "0", extrasCount: 0)) == nil && (try? PageArranger.parse(spec: "1r45", extrasCount: 0)) == nil && (try? PageArranger.parse(spec: "2:1", extrasCount: 1)) == nil)

        check("arrange: page range text", PageArranger.parseRange("1-3, 5", count: 6) == [0, 1, 2, 4] && PageArranger.parseRange("", count: 3) == [0, 1, 2] && PageArranger.parseRange("7", count: 6) == nil && PageArranger.parseRange("3-1", count: 6) == nil && PageArranger.parseRange("a", count: 6) == nil)

        // print data survives: a one-page extract of the business-card file keeps its boxes and spot colours
        let cards = fixtures.appendingPathComponent("sample-business-cards.pdf")
        let outC = tmp.appendingPathComponent("cards-extract.pdf")
        do {
            let a0 = try MuDocument(url: cards).analyze(hairlinePt: 0.25, tacLimit: 300, coverageDPI: 36)
            try PageArranger.write(main: main, extras: [cards], items: [ArrangeItem(page: 0), ArrangeItem(source: 1, page: 0)], to: outC)
            let a1 = try MuDocument(url: outC).analyze(hairlinePt: 0.25, tacLimit: 300, coverageDPI: 36)
            let same = zip(a0.pages[0].boxes.sorted { $0.key < $1.key }, a1.pages[1].boxes.sorted { $0.key < $1.key }).allSatisfy { $0.key == $1.key && zip($0.value.rect, $1.value.rect).allSatisfy { abs($0 - $1) < 0.01 } }
            check("arrange: an inserted print page keeps its Media/Crop/Bleed/Trim boxes", same && a0.pages[0].boxes.count == a1.pages[1].boxes.count && a1.pageCount == 2, "\(a0.pages[0].boxes.keys) vs \(a1.pages[1].boxes.keys)")
            let n0 = Set(a0.spots.map(\.name)), n1 = Set(a1.spots.map(\.name))
            check("arrange: an inserted print page keeps its spot colours (\(n0.sorted().joined(separator: ", ")))", n0 == n1, "\(n0) vs \(n1)")
        } catch { check("arrange: print data survives", false, "\(error)") }
    }
}
