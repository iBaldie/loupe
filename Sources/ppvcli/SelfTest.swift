// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics
import PrintCore

/// Compares the MuPDF-based analysis with independent ground truth from
/// Ghostscript tiffsep, poppler and pikepdf (tests/groundtruth.py).
enum SelfTest {
    static var passed = 0, failed = 0

    static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS \(name)") } else { failed += 1; print("FAIL \(name): \(detail())") }
    }

    static func run(groundTruth: URL, fixtures: URL) -> Int32 {
        guard let data = try? Data(contentsOf: groundTruth),
              let gt = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let files = gt["files"] as? [String: [String: Any]] else { print("cannot read ground truth"); return 2 }
        let dpi = (gt["dpi"] as? Double) ?? 72
        for (fn, exp) in files.sorted(by: { $0.key < $1.key }) {
            print("== \(fn)")
            let url = fixtures.appendingPathComponent(fn)
            do { try testFile(url: url, exp: exp, dpi: dpi) } catch { check("\(fn) analysis", false, "\(error)") }
        }
        testBoxSave(fixtures.appendingPathComponent("sample-business-cards.pdf"))
        testComposite(fixtures.appendingPathComponent("sample-business-cards.pdf"))
        testFindings(fixtures.appendingPathComponent("synthetic-preflight.pdf"))
        check("pageList", Preflight.pageList([1, 2, 3, 5, 7, 8]) == "1–3, 5, 7–8", Preflight.pageList([1, 2, 3, 5, 7, 8]))
        testCallas(fixtures: fixtures, ppvcliPath: CommandLine.arguments[0])
        testArrange(fixtures: fixtures)
        testCallasPlans(fixtures: fixtures)
        testEdit(fixtures: fixtures)
        testInlineEdit()
        testResizeAndMultiSelect()
        testDefaultPDF(fixtures: fixtures)
        testBoxMeasurements()
        testStickySettings()
        let repoRoot = fixtures.deletingLastPathComponent().deletingLastPathComponent()
        let notices = (try? String(contentsOf: repoRoot.appendingPathComponent("THIRD-PARTY-NOTICES.txt"), encoding: .utf8)) ?? ""
        check("licence: AGPL-3.0-or-later with the source link, no 'All rights reserved'",
              AppInfo.licence == "AGPL-3.0-or-later" && AppInfo.sourceURL.absoluteString == "https://github.com/iBaldie/loupe" && !AppInfo.copyright.contains("All rights reserved"))
        check("licence: THIRD-PARTY-NOTICES covers MuPDF, jbig2dec, GLib, libintl and the LGPL relinking note",
              ["MuPDF", "jbig2dec", "libglib-2.0.0.dylib", "libintl.8.dylib", "LGPL relinking"].allSatisfy { notices.contains($0) })
        let left = cleanupTestPrefs()
        check("self-test removed its throwaway test preferences", left == 0, "\(left) left in ~/Library/Preferences")
        print("\nRESULT: \(passed) passed, \(failed) failed")
        return failed == 0 ? 0 : 1
    }

    static func testFile(url: URL, exp: [String: Any], dpi: Double) throws {
        let fn = url.lastPathComponent
        let t0 = Date()
        let doc = try MuDocument(url: url)
        let a = try doc.analyze(hairlinePt: 0.25, tacLimit: 300, coverageDPI: dpi)
        print("   (analysis took \(fmt(Date().timeIntervalSince(t0) * 1000, 0)) ms)")
        let meta = exp["meta"] as! [String: Any]
        check("\(fn) page count", a.pageCount == meta["pages"] as! Int, "\(a.pageCount)")
        check("\(fn) PDF version", a.pdfVersion == meta["pdfVersion"] as! String, a.pdfVersion)
        check("\(fn) PDF/X version", a.pdfx.version == meta["pdfx"] as! String, "'\(a.pdfx.version)'")
        let ois = (meta["outputIntents"] as! [[String: Any]]).map { $0["identifier"] as! String }
        check("\(fn) output intents", a.outputIntents.map(\.identifier) == ois, "\(a.outputIntents.map(\.identifier)) vs \(ois)")

        // Boxes (pdfinfo prints 2 decimals)
        let boxes = exp["boxes"] as! [String: [String: [Double]]]
        var boxFail: [String] = []
        for p in a.pages {
            for k in BoxKind.allCases {
                guard let want = boxes["\(p.page)"]?[k.rawValue], let got = p.box(k)?.rect else { boxFail.append("p\(p.page) \(k.rawValue) missing"); continue }
                if zip(want, got).contains(where: { abs($0 - $1) > 0.006 }) { boxFail.append("p\(p.page) \(k.rawValue) \(got) vs \(want)") }
            }
        }
        check("\(fn) page boxes (5 boxes × \(a.pageCount) pages vs pdfinfo -box)", boxFail.isEmpty, boxFail.prefix(3).joined(separator: "; "))

        // Fonts per page vs pdffonts
        let fonts = exp["fonts"] as! [String: [[String: Any]]]
        var fontFail: [String] = []
        for p in a.pages {
            let want = Set((fonts["\(p.page)"] ?? []).map { "\($0["name"]!)|\($0["type"]!)|\($0["embedded"]!)|\($0["subset"]!)|\($0["object"]!)" })
            let got = Set(p.fonts.map { "\($0.name)|\($0.type)|\($0.embedded ? 1 : 0)|\($0.subset ? 1 : 0)|\($0.object)" })
            let want2 = Set(want.map { $0.replacingOccurrences(of: "|true|", with: "|1|").replacingOccurrences(of: "|false|", with: "|0|").replacingOccurrences(of: "|true", with: "|1").replacingOccurrences(of: "|false", with: "|0") })
            let normWant = Set(want2.map { s -> String in var c = s.components(separatedBy: "|"); c[2] = (c[2] == "1" ? "1" : "0"); c[3] = (c[3] == "1" ? "1" : "0"); return c.joined(separator: "|") })
            if got != normWant { fontFail.append("p\(p.page): \(got.sorted()) vs \(normWant.sorted())") }
        }
        check("\(fn) fonts per page vs pdffonts (\(a.uniqueFonts.count) unique)", fontFail.isEmpty, fontFail.prefix(2).joined(separator: "; "))

        // Images vs pdfimages -list
        let imgs = exp["images"] as! [[String: Any]]
        var imgFail: [String] = []
        let got = a.pages.flatMap { p in p.images.map { (p.page, $0) } }
        if got.count != imgs.count { imgFail.append("count \(got.count) vs \(imgs.count)") }
        for (g, w) in zip(got, imgs) {
            let (pg, im) = g
            let cs = (w["color"] as! String)
            let csOK = (cs == "cmyk" && im.colorSpace.contains("CMYK")) || (cs == "rgb" && im.colorSpace.contains("RGB")) || (cs == "gray" && im.colorSpace.contains("Gray")) || !["cmyk", "rgb", "gray"].contains(cs)
            if pg != w["page"] as! Int || im.width != w["width"] as! Int || im.height != w["height"] as! Int
                || abs(im.ppiX.rounded() - (w["ppiX"] as! Double)) > 1 || abs(im.ppiY.rounded() - (w["ppiY"] as! Double)) > 1 || !csOK {
                imgFail.append("p\(pg) \(im.width)x\(im.height) \(im.colorSpace) \(fmt(im.ppiX))x\(fmt(im.ppiY)) vs \(w)")
            }
        }
        check("\(fn) images: size, colour space, effective ppi (\(got.count) images)", imgFail.isEmpty, imgFail.joined(separator: "; "))

        // Plates & coverage vs Ghostscript tiffsep
        let seps = exp["separations"] as! [String: [String: Any]]
        var plateFail: [String] = [], covFail: [String] = [], tacFail: [String] = [], sampleFail: [String] = []
        var worstCov = 0.0, samplesChecked = 0
        for p in a.pages {
            guard let s = seps["\(p.page)"] else { continue }
            let cov = s["interiorCoverage"] as! [String: Double]
            let names = Set(p.plates.map(\.name))
            if names != Set(cov.keys) { plateFail.append("p\(p.page) \(names.sorted()) vs \(cov.keys.sorted())") }
            // Compare the page interior (1-px border excluded): RIPs disagree on the partial
            // edge pixels where artwork runs past the MediaBox.
            let r = try doc.renderSeparations(page: p.page - 1, dpi: dpi)
            var sums = [Double](repeating: 0, count: r.n); var tmax = 0
            for y in 1..<(r.height - 1) { for x in 1..<(r.width - 1) { var t = 0; for k in 0..<r.n { let v = Int(r.samples[(y * r.width + x) * r.n + k]); sums[k] += Double(v); t += v }; tmax = max(tmax, t) } }
            let npx = Double((r.width - 2) * (r.height - 2))
            for (k, pl) in r.plates.enumerated() { if let w = cov[pl.name] { let got = sums[k] / npx / 255 * 100; let d = abs(got - w); worstCov = max(worstCov, d); if d > 0.8 { covFail.append("p\(p.page) \(pl.name) \(fmt(got, 3)) vs \(fmt(w, 3))") } } }
            let tac = s["interiorTacMax"] as! Double, gotTac = Double(tmax) / 255 * 100
            if abs(gotTac - tac) > 2 { tacFail.append("p\(p.page) \(fmt(gotTac)) vs \(fmt(tac))") }
            // whole-page coverage from the analysis JSON vs tiffsep (looser: includes edge pixels)
            let whole = s["coverage"] as! [String: Double]
            for pl in p.plates { if let w = whole[pl.name], abs(pl.coverage - w) > 1.0 { covFail.append("whole-page p\(p.page) \(pl.name) \(fmt(pl.coverage, 3)) vs \(fmt(w, 3))") } }
            for sm in (s["samples"] as! [[String: Any]]) {
                let x = sm["x"] as! Int, y = sm["y"] as! Int
                let want = sm["inks"] as! [String: Double]
                guard let inks = r.inks(x: x, y: y) else { sampleFail.append("p\(p.page) (\(x),\(y)) outside"); continue }
                samplesChecked += 1
                for (pl, v) in zip(r.plates, inks) { if let w = want[pl.name], abs(w - v) > 1.5 { sampleFail.append("p\(p.page) (\(x),\(y)) \(pl.name) \(fmt(v)) vs \(fmt(w))\(sm["label"].map { " [\($0)]" } ?? "")") } }
            }
        }
        check("\(fn) plate list per page vs tiffsep", plateFail.isEmpty, plateFail.prefix(3).joined(separator: "; "))
        check("\(fn) plate coverage within 0.8 pp (≈2 × 8-bit LSB) of tiffsep (interior worst Δ \(fmt(worstCov, 3)); whole page within 1 pp)", covFail.isEmpty, covFail.prefix(4).joined(separator: "; "))
        check("\(fn) max TAC (interior) within 2 pp of tiffsep", tacFail.isEmpty, tacFail.prefix(3).joined(separator: "; "))
        check("\(fn) ink readout at \(samplesChecked) sample pixels within 1.5 pp of tiffsep", sampleFail.isEmpty && samplesChecked > 0, sampleFail.prefix(4).joined(separator: "; "))

        // Spot alternates
        let spots = exp["spots"] as! [String: [Double]]
        var spotFail: [String] = []
        for sp in a.spots {
            guard let w = spots[sp.name] else { spotFail.append("unexpected spot \(sp.name)"); continue }
            if zip(sp.cmyk, w).contains(where: { abs($0 - $1) > 0.6 }) { spotFail.append("\(sp.name) \(sp.cmyk) vs \(w)") }
        }
        if Set(a.spots.map(\.name)) != Set(spots.keys) { spotFail.append("names \(a.spots.map(\.name)) vs \(spots.keys.sorted())") }
        check("\(fn) spot colours + alternate CMYK (\(a.spots.map(\.name).joined(separator: ", ")))", spotFail.isEmpty, spotFail.joined(separator: "; "))

        for (key, label, get) in [("hairlines", "hairlines < 0.25 pt", { (p: PageAnalysis) in p.hairlineCount }),
                                  ("richBlack", "rich black objects", { (p: PageAnalysis) in p.richBlackCount }),
                                  ("overprint", "overprint objects", { (p: PageAnalysis) in p.overprintFill + p.overprintStroke })] {
            guard let want = exp[key] as? [String: Int] else { continue }
            let all = a.pages.map(get)
            if want.isEmpty { check("\(fn) \(label) (expect none)", all.allSatisfy { $0 == 0 }, "\(all)"); continue }
            let bad = want.filter { (Int($0.key).map { all[$0 - 1] } ?? -1) != $0.value }
            check("\(fn) \(label) per page \(want.sorted { $0.key < $1.key }.map { "p\($0.key)=\($0.value)" }.joined(separator: " "))", bad.isEmpty, "got \(all)")
        }
    }

    static func testBoxSave(_ src: URL) {
        print("== box save round trip")
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("ppv-selftest-\(UUID().uuidString)")
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        do {
            let orig = try Data(contentsOf: src)
            let one = tmp.appendingPathComponent("bleed-page1.pdf")
            let r1 = CGRect(x: 1.25, y: 1.25, width: 258.29, height: 150.57)
            try BoxSaver.save(source: src, edits: [BoxEdit(page: 0, box: .bleed, rect: r1)], destination: one, overwrite: false)
            let a1 = try MuDocument(url: one).analyze()
            let got1 = a1.pages[0].box(.bleed)!.cgRect, got2 = a1.pages[1].box(.bleed)!.cgRect
            check("set BleedBox on page 1 only", abs(got1.minX - 1.25) < 0.01 && abs(got1.maxX - 259.54) < 0.01 && abs(got2.minX) < 0.01, "\(got1) / p2 \(got2)")
            let saved = try Data(contentsOf: one)
            check("save is incremental (original bytes preserved)", saved.count > orig.count && saved.prefix(orig.count) == orig, "\(saved.count) vs \(orig.count)")
            let all = tmp.appendingPathComponent("bleed-all.pdf")
            let r2 = CGRect(x: 2, y: 2, width: 256.79, height: 149.07)
            try BoxSaver.save(source: src, edits: [BoxEdit(page: nil, box: .bleed, rect: r2), BoxEdit(page: nil, box: .trim, rect: CGRect(x: 4.25, y: 4.25, width: 252.28, height: 144.57))], destination: all, overwrite: false)
            let a2 = try MuDocument(url: all).analyze()
            check("set BleedBox on all pages", a2.pages.allSatisfy { abs($0.box(.bleed)!.cgRect.minX - 2) < 0.01 && abs($0.box(.bleed)!.cgRect.maxY - 151.07) < 0.01 }, "\(a2.pages.map { $0.box(.bleed)!.rect })")
            // overwrite with backup
            let ow = tmp.appendingPathComponent("overwrite.pdf")
            try fm.copyItem(at: src, to: ow)
            let backup = try BoxSaver.save(source: ow, edits: [BoxEdit(page: 2, box: .bleed, rect: r1)], destination: nil, overwrite: true)
            let a3 = try MuDocument(url: ow).analyze()
            let bOK = backup.map { (try? Data(contentsOf: $0)) == orig } ?? false
            check("overwrite keeps a byte-identical backup", bOK && abs(a3.pages[2].box(.bleed)!.cgRect.minX - 1.25) < 0.01, "\(backup?.path ?? "none")")
        } catch { check("box save", false, "\(error)") }
    }

    static func testComposite(_ src: URL) {
        print("== separations composite / plate toggle")
        do {
            let r = try MuDocument(url: src).renderSeparations(page: 0, dpi: 72)
            guard let vi = r.plates.firstIndex(where: { $0.name == "Violet" }) else { check("Violet plate present", false, "\(r.plates.map(\.name))"); return }
            let all = r.composite(enabled: Array(repeating: true, count: r.n))!
            var en = Array(repeating: true, count: r.n); en[vi] = false
            let off = r.composite(enabled: en)!
            func bytes(_ i: CGImage) -> [UInt8] { let d = i.dataProvider!.data! as Data; return [UInt8](d) }
            let a = bytes(all), b = bytes(off)
            var changed = 0, violetPx = 0
            for p in 0..<(r.width * r.height) {
                if r.samples[p * r.n + vi] > 0 { violetPx += 1; if a[p * 4] != b[p * 4] || a[p * 4 + 1] != b[p * 4 + 1] || a[p * 4 + 2] != b[p * 4 + 2] { changed += 1 } }
            }
            check("toggling Violet off changes every Violet pixel (\(violetPx) px)", violetPx > 0 && changed == violetPx, "\(changed)/\(violetPx)")
            let st = r.stats(tacLimit: 300)
            check("TAC stats computed", st.tacMax > 0 && st.tacMax <= 500, "\(st.tacMax)")
            let tacImg = r.composite(enabled: Array(repeating: true, count: r.n), tacHighlight: 150)
            check("TAC highlight composite renders", tacImg != nil)
        } catch { check("composite", false, "\(error)") }
    }

    static func testFindings(_ src: URL) {
        print("== preflight findings (synthetic)")
        do {
            let a = try MuDocument(url: src).analyze()
            let f = Preflight.evaluate(a, PreflightSettings())
            func has(_ sev: Severity, _ cat: String, _ needle: String) -> Bool { f.contains { $0.severity == sev && $0.category == cat && $0.message.contains(needle) } }
            check("finding: missing font error", has(.error, "Fonts", "Helvetica"))
            check("finding: 50 ppi image error", has(.error, "Images", "50 ppi"))
            check("finding: 150 ppi image warning", has(.warning, "Images", "150 ppi"))
            check("finding: RGB image warning", has(.warning, "Images", "RGB"))
            check("finding: hairline warning", has(.warning, "Hairlines", "2 stroke"))
            check("finding: TAC over 300 %", has(.warning, "Ink (TAC)", "400 %"))
            check("finding: small bleed (0.35 mm)", has(.warning, "Boxes", "0.35 mm"))
            check("finding: page 2 has no TrimBox", f.contains { $0.category == "Boxes" && ($0.pages ?? []).contains(2) && $0.message.contains("No TrimBox") })
            check("finding: rich black small text", has(.warning, "Rich black", "small text"))
            check("finding: overprint info", has(.info, "Overprint", "1 fill"))
            check("finding: PDF/X-4 + output intent ok", has(.ok, "PDF/X", "PDF/X-4") && has(.ok, "Output intent", "FOGRA39"))
            let rep = PreflightReport(file: src, analysis: a, settings: PreflightSettings())
            let html = rep.html()
            check("HTML report renders", html.contains("<h2>Fonts</h2>") && html.contains("PANTONE 185 C"))
            let js = try rep.jsonData()
            check("JSON report round-trips", (try? JSONDecoder().decode(PreflightReport.self, from: js)) != nil)
        } catch { check("findings", false, "\(error)") }
    }
}
