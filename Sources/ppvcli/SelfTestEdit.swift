// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics
import CoreText
import PrintCore

extension SelfTest {
    /// One page: an RGB box, a CMYK box, a CMYK-stroked box and three CoreText lines (Helvetica, Times, Helvetica-Bold, all subset-embedded).
    static func makeEditPDF(at url: URL) {
        var box = CGRect(x: 0, y: 0, width: 400, height: 220)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1)); ctx.fill(CGRect(x: 20, y: 20, width: 80, height: 40))
        let cmyk = CGColorSpace(name: CGColorSpace.genericCMYK)!
        ctx.setFillColor(CGColor(colorSpace: cmyk, components: [1, 0.5, 0, 0, 1])!); ctx.fill(CGRect(x: 120, y: 20, width: 80, height: 40))
        ctx.setStrokeColor(CGColor(colorSpace: cmyk, components: [0, 0, 0, 1, 1])!); ctx.setLineWidth(2); ctx.stroke(CGRect(x: 220, y: 20, width: 80, height: 40))
        func line(_ s: String, _ font: String, _ size: CGFloat, _ y: CGFloat) {
            let f = CTFontCreateWithName(font as CFString, size, nil)
            let a = NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): f,
                                                               NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)])
            ctx.textPosition = CGPoint(x: 20, y: y); CTLineDraw(CTLineCreateWithAttributedString(a), ctx)
        }
        line("Invoice date 12 May 2026", "Helvetica", 16, 170)
        line("Teh quick brown fox", "Times-Roman", 16, 140)
        line("Bold total 1,250.00", "Helvetica-Bold", 14, 110)
        ctx.endPDFPage(); ctx.closePDF()
    }

    static func objs(_ url: URL) -> [PageObject] { (try? PageObjects.list(url: url, page: 0)) ?? [] }
    static func pageText(_ o: [PageObject]) -> String { o.compactMap(\.text).joined() }

    static func testEdit(fixtures: URL) {
        print("== editing (Save As only)")
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("loupe-edit-\(UUID().uuidString)")
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let src = tmp.appendingPathComponent("edit.pdf"); makeEditPDF(at: src)
        let cards = fixtures.appendingPathComponent("sample-business-cards.pdf")
        let srcBytes = (try? Data(contentsOf: src)) ?? Data(), cardBytes = (try? Data(contentsOf: cards)) ?? Data()
        func out(_ n: String) -> URL { tmp.appendingPathComponent(n) }
        func run(_ name: String, _ ops: [EditOp], from: URL? = nil, to: URL) -> [EditOutcome]? {
            do { return try EditSession.apply(original: from ?? src, ops: ops, to: to) } catch { check(name, false, "\(error)"); return nil }
        }

        // Object lister (click-to-pick)
        let o0 = objs(src)
        check("objects: 3 paths + 3 text lines with their colours",
              o0.map(\.kind) == ["fill", "fill", "stroke", "text", "text", "text"] && o0[0].fill == "RGB 230 51 26" && o0[1].fill == "CMYK 100 50 0 0" && o0[2].stroke == "CMYK 0 0 0 100" && o0[3].text == "Invoice date 12 May 2026",
              o0.map { "\($0.kind) \($0.fill)/\($0.stroke) \($0.text ?? "")" }.joined(separator: "; "))
        check("pick: a click inside the blue box finds object #1", PageObjects.pick(o0, at: CGPoint(x: 150, y: 40))?.i == 1)
        check("pick: a click on empty paper finds nothing", PageObjects.pick(o0, at: CGPoint(x: 380, y: 200)) == nil)

        // 4. Recolour single objects (spot / RGB / CMYK); neighbours unchanged
        let rc = out("recolour.pdf")
        if run("recolour", [.recolourObject(page: 0, index: 1, stroke: false, to: .spot(name: "PANTONE 485 C", tint: 100, alternate: [0, 95, 100, 0]), label: "#1"),
                            .recolourObject(page: 0, index: 2, stroke: true, to: .rgb(0, 128, 0), label: "#2"),
                            .recolourObject(page: 0, index: 4, stroke: false, to: .cmyk(0, 100, 0, 0), label: "#4")], to: rc) != nil {
            let o = objs(rc)
            check("recolour: fill → spot, stroke → RGB, text fill → CMYK", o.count == 6 && o[1].fill == "Spot PANTONE 485 C 100%" && o[2].stroke == "RGB 0 128 0" && o[4].fill == "CMYK 0 100 0 0",
                  o.map { "\($0.fill)/\($0.stroke)" }.joined(separator: "; "))
            check("recolour: neighbours keep their colours", o.count == 6 && o[0].fill == o0[0].fill && o[2].fill == o0[2].fill && o[3].fill == o0[3].fill && o[5].fill == o0[5].fill && o[1].stroke == o0[1].stroke)
            check("recolour: geometry and text unchanged", o.map(\.bbox) == o0.map(\.bbox) && pageText(o) == pageText(o0))
            if let d = try? EditDiff.compute(before: src, after: rc) {
                check("diff: recolour shows the page changed and the new plate", d.pages.map(\.page) == [0] && d.platesAdded == ["PANTONE 485 C"], d.summaryLines.joined(separator: " | "))
            } else { check("diff: recolour", false) }
            let swapped = out("recolour-swap.pdf")
            if run("swap spot", [.swapColour(from: .spot(name: "PANTONE 485 C", tint: 100, alternate: []), to: .spot(name: "Loupe Violet", tint: 100, alternate: [60, 90, 0, 0]), page: nil, tolerance: 0.5)], from: rc, to: swapped) != nil {
                check("swap: spot → new spot", objs(swapped)[1].fill == "Spot Loupe Violet 100%", objs(swapped)[1].fill)
            }
            let conv = out("recolour-cmyk.pdf")
            if run("convert keeps spots", [.convertToCMYK(page: nil, keepSpots: true, neutralToK: true, images: true)], from: rc, to: conv) != nil {
                let o = objs(conv)
                check("convert: RGB → CMYK, neutral text → K only, spots kept", o.count == 6 && o[0].fill.hasPrefix("CMYK") && o[2].stroke.hasPrefix("CMYK") && o[3].fill == "CMYK 0 0 0 100" && o[1].fill == "Spot PANTONE 485 C 100%",
                      o.map { "\($0.fill)/\($0.stroke)" }.joined(separator: "; "))
            }
        }

        // 2. Document-wide swap on the real business cards fixture: Violet spot → a new spot; process swap on the generated page
        let cs = out("cards-swap.pdf")
        if run("swap Violet", [.swapColour(from: .spot(name: "Violet", tint: 100, alternate: []), to: .spot(name: "Loupe Test Spot", tint: 100, alternate: [0, 50, 0, 0]), page: nil, tolerance: 0.5)], from: cards, to: cs) != nil,
           let a = try? MuDocument(url: cs).analyze(hairlinePt: 0.25, tacLimit: 300, coverageDPI: 36) {
            let names = a.spots.map(\.name)
            check("swap: business cards Violet → Loupe Test Spot", names.contains("Loupe Test Spot") && !names.contains("Violet"), "\(names)")
            if let d = try? EditDiff.compute(before: cards, after: cs) {
                check("diff: swap lists the new and gone plates", d.platesAdded.contains("Loupe Test Spot") && d.platesRemoved.contains("Violet") && !d.pages.isEmpty, d.summaryLines.joined(separator: " | "))
            }
        }
        let csk = out("cards-swap-cmyk.pdf")
        if run("swap then convert", [.convertToCMYK(page: nil, keepSpots: false, neutralToK: true, images: true)], from: cs, to: csk) != nil {
            // the rebuilt DeviceN keeps the process inks and uses the new spot's alternate (0/50/0/0): C 72, M 1-(0.18)(1-0.21·0.5) ≈ 84
            let v = objs(csk)[1].fill.split(separator: " ").compactMap { Double($0) }
            check("swap: rebuilt DeviceN uses the new spot's alternate (C72 M84)", v.count == 4 && abs(v[0] - 72) <= 1 && abs(v[1] - 84) <= 1, objs(csk)[1].fill)
        }
        let ck = out("cards-cmyk.pdf")
        if run("convert spots too", [.convertToCMYK(page: nil, keepSpots: false, neutralToK: true, images: true)], from: cards, to: ck) != nil,
           let a = try? MuDocument(url: ck).analyze(hairlinePt: 0.25, tacLimit: 300, coverageDPI: 36) {
            // DeviceN [C M Y K Violet] 0.72 0.82 0 0 0.21 with Violet's alternate 24.6/55.1/0/0 → C 73 M 84 with InDesign's multiplicative tint transform (exact, no ICC round trip)
            let f = objs(ck)[1].fill
            let v = f.split(separator: " ").compactMap { Double($0) }
            check("convert: spots → CMYK through the tint transform (Violet card = C73 M84)", a.spots.isEmpty && v.count == 4 && abs(v[0] - 73) <= 1 && abs(v[1] - 84) <= 1, "\(a.spots.map(\.name)) \(f)")
        }
        let ps = out("process-swap.pdf")
        if let r = run("process swap", [.swapColour(from: .cmyk(100, 50, 0, 0), to: .cmyk(0, 0, 100, 0), page: nil, tolerance: 0.5)], to: ps) {
            let o = objs(ps)
            check("swap: CMYK 100/50/0/0 → 0/0/100/0, other colours untouched", r[0].changed > 0 && o[1].fill == "CMYK 0 0 100 0" && o[0].fill == o0[0].fill && o[2].stroke == o0[2].stroke, o.map(\.fill).joined(separator: "; "))
        }
        if let r = run("swap nothing", [.swapColour(from: .cmyk(12, 34, 56, 7), to: .cmyk(0, 0, 0, 0), page: nil, tolerance: 0.5)], to: out("noop.pdf")) {
            check("swap: a colour that isn't used reports nothing changed", r[0].changed == 0 && r[0].message.contains("No uses"), r[0].message)
        }

        // 3. Text replace: glyphs present → stays in the subset
        let t1 = out("text-present.pdf")
        if let r = run("replace present", [.replaceText(find: "12 May", replace: "21 May", page: nil, keepInPlace: true),
                                           .replaceText(find: "Teh", replace: "The", page: nil, keepInPlace: true)], to: t1) {
            let o = objs(t1)
            check("text: “12 May” → “21 May”, “Teh” → “The” (glyphs already in the subset)", o.count == 6 && o[3].text == "Invoice date 21 May 2026" && o[4].text == "The quick brown fox", pageText(o))
            check("text: no font added when the subset has the glyphs", r.allSatisfy { $0.fontsAdded.isEmpty }, r.flatMap(\.fontsAdded).joined())
            if let d = try? EditDiff.compute(before: src, after: t1) { check("diff: text edit changes page 1, no new fonts", d.pages.map(\.page) == [0] && d.fontsAdded.isEmpty, d.summaryLines.joined(separator: " | ")) }
        }
        // glyphs missing (€, Ž, Ł not in the WinAnsi subset) → added from the installed font, and the report says which
        let t2 = out("text-missing.pdf")
        if let r = run("replace missing", [.replaceText(find: "1,250.00", replace: "€9,876.50 Ž", page: nil, keepInPlace: true)], to: t2) {
            let o = objs(t2)
            check("text: missing glyphs added, new text reads back", pageText(o).contains("€9,876.50 Ž"), pageText(o))
            let fa = r[0].fontsAdded.joined(separator: " ")
            check("text: report names the installed font used (Helvetica Bold)", fa.contains("Helvetica") && fa.contains("Bold") && fa.contains("€"), fa)
            check("text: report warns the added glyphs may look slightly different", r[0].warnings.contains { $0.contains("slightly different") }, r[0].warnings.joined(separator: " | "))
            if let d = try? EditDiff.compute(before: src, after: t2) { check("diff: the added font shows up", d.fontsAdded.contains { $0.contains("Helvetica") }, "\(d.fontsAdded)") }
        }
        // keep-in-place vs flow: a shorter word either leaves the rest of the line where it was, or pulls it in
        let kp = out("keep.pdf"), fl = out("flow.pdf")
        if run("keep", [.replaceText(find: "quick", replace: "slow", page: nil, keepInPlace: true)], to: kp) != nil,
           run("flow", [.replaceText(find: "quick", replace: "slow", page: nil, keepInPlace: false)], to: fl) != nil {
            let k = objs(kp), f = objs(fl)
            let kEnd = k.filter { ($0.text ?? "").contains("fox") }.map { $0.bbox[2] }.max() ?? 0
            let fEnd = f.filter { ($0.text ?? "").contains("fox") }.map { $0.bbox[2] }.max() ?? 0
            check("text: keep-in-place leaves “brown fox” where it was", abs(kEnd - o0[4].bbox[2]) < 0.5, "\(kEnd) vs \(o0[4].bbox[2])")
            check("text: flow pulls the rest of the line in", fEnd < o0[4].bbox[2] - 3, "\(fEnd) vs \(o0[4].bbox[2])")
            check("text: both read “Teh slow brown fox”", pageText(k).contains("Teh slow brown fox") && pageText(f).contains("Teh slow brown fox"), pageText(k) + " / " + pageText(f))
        }
        if let r = run("replace absent", [.replaceText(find: "Zebra", replace: "Yak", page: nil, keepInPlace: true)], to: out("absent.pdf")) {
            check("text: text that isn't there reports 0 replaced", r[0].changed == 0, r[0].message)
        }
        // font matcher: same font first; an unknown embedded font falls back to the family
        let same = FontMatcher.find(embeddedName: "AAAAAD+Helvetica-Bold", family: "", weight: 700, italic: false, characters: "€")
        check("font match: same PostScript name is found and marked exact", same?.postScriptName == "Helvetica-Bold" && same?.exact == true, "\(String(describing: same))")
        let fam = FontMatcher.find(embeddedName: "QWERTY+HelveticaNoSuch-Bold", family: "Helvetica", weight: 700, italic: false, characters: "€")
        check("font match: unknown font → same family & weight, marked as a substitute", fam != nil && fam!.exact == false && fam!.postScriptName.hasPrefix("Helvetica") && fam!.postScriptName.contains("Bold"), "\(String(describing: fam))")

        // 1. Session: ops replay in order, originals untouched, never overwritten
        let all = out("all.pdf")
        if let r = run("all ops", [.convertToCMYK(page: nil, keepSpots: true, neutralToK: true, images: true),
                                   .replaceText(find: "12 May", replace: "21 May", page: nil, keepInPlace: true),
                                   .recolourObject(page: 0, index: 1, stroke: false, to: .cmyk(0, 0, 0, 40), label: "#1")], to: all) {
            let o = objs(all)
            check("session: ops run recolour → text → convert whatever order they were added", r.map(\.op.order) == [0, 1, 3] && o[1].fill == "CMYK 0 0 0 40" && o[3].text?.contains("21 May") == true && o[0].fill.hasPrefix("CMYK"),
                  r.map(\.op.summary).joined(separator: " | "))
        }
        var refused = false
        do { _ = try EditSession.apply(original: src, ops: [.convertToCMYK(page: nil, keepSpots: true, neutralToK: true, images: true)], to: src) } catch { refused = "\(error)".contains("never overwritten") }
        check("session: saving over the original is refused", refused)
        check("session: originals byte-identical after every edit", (try? Data(contentsOf: src)) == srcBytes && (try? Data(contentsOf: cards)) == cardBytes)
        if let d = try? EditDiff.compute(before: src, after: src) { check("diff: identical files show no changes", d.pages.isEmpty && d.platesAdded.isEmpty && d.fontsAdded.isEmpty, d.summaryLines.joined(separator: " | ")) }
    }
}
