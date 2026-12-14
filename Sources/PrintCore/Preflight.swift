// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics

public enum Severity: String, Codable, Sendable, Comparable {
    case error, warning, info, ok
    var rank: Int { switch self { case .error: return 0; case .warning: return 1; case .info: return 2; case .ok: return 3 } }
    public static func < (a: Severity, b: Severity) -> Bool { a.rank < b.rank }
    public var symbol: String { switch self { case .error: return "✖"; case .warning: return "▲"; case .info: return "ℹ"; case .ok: return "✔" } }
}

public struct Finding: Codable, Sendable {
    public var severity: Severity
    public var category: String
    public var page: Int?          // first page concerned (nil = document level)
    public var message: String
    public var pages: [Int]? = nil // all pages with this identical finding
    public var pageLabel: String { pages.map { Preflight.pageList($0) } ?? page.map(String.init) ?? "" }
}

public struct PreflightSettings: Codable, Sendable {
    public var tacLimit: Double = 300
    public var hairlinePt: Double = 0.25
    public var minImagePPI: Double = 250
    public var errorImagePPI: Double = 150
    public var minBleedMM: Double = 3
    public var richBlackTextMaxPt: Double = 12
    public init() {}
}

public enum Preflight {
    public static func evaluate(_ a: DocAnalysis, _ s: PreflightSettings) -> [Finding] {
        var f: [Finding] = []
        // Document level
        if a.pdfx.version.isEmpty {
            f.append(Finding(severity: .info, category: "PDF/X", page: nil, message: "No PDF/X version declared (PDF \(a.pdfVersion))."))
        } else {
            f.append(Finding(severity: .ok, category: "PDF/X", page: nil, message: "\(a.pdfx.version)\(a.pdfx.conformance.isEmpty ? "" : " (\(a.pdfx.conformance))") declared in \(a.pdfx.source)."))
        }
        if a.outputIntents.isEmpty {
            f.append(Finding(severity: .warning, category: "Output intent", page: nil, message: "No output intent (no destination profile / print condition)."))
        } else {
            for oi in a.outputIntents {
                f.append(Finding(severity: .ok, category: "Output intent", page: nil,
                                 message: "\(oi.subtype): \(oi.identifier)\(oi.info.isEmpty ? "" : " — \(oi.info)")\(oi.hasProfile ? " (embedded \(oi.profileComponents)-channel profile)" : " (no embedded profile)")"))
            }
        }
        for sp in a.spots {
            f.append(Finding(severity: .info, category: "Spot colour", page: nil,
                             message: "\(sp.name): \(sp.colorSpace.isEmpty ? "spot" : sp.colorSpace), alternate \(sp.alternate.isEmpty ? "?" : sp.alternate) ≈ C\(fmt(sp.cmyk[0])) M\(fmt(sp.cmyk[1])) Y\(fmt(sp.cmyk[2])) K\(fmt(sp.cmyk[3])); pages \(pageList(sp.pages))."))
        }
        var missing = Set<String>()
        for p in a.pages {
            for font in p.fonts where !font.embedded { missing.insert(font.name); f.append(Finding(severity: .error, category: "Fonts", page: p.page, message: "Font \(font.name) (\(font.type)) is not embedded.")) }
            // Images
            for im in p.images {
                let limit = im.isMask || im.bpc == 1 ? s.minImagePPI * 2 : s.minImagePPI
                let errLimit = im.isMask || im.bpc == 1 ? s.errorImagePPI * 2 : s.errorImagePPI
                let ppi = im.effectivePPI
                if ppi < errLimit {
                    f.append(Finding(severity: .error, category: "Images", page: p.page, message: "Image #\(im.index) \(im.width)×\(im.height) \(im.colorSpace) is only \(Int(ppi.rounded())) ppi effective."))
                } else if ppi < limit {
                    f.append(Finding(severity: .warning, category: "Images", page: p.page, message: "Image #\(im.index) \(im.width)×\(im.height) \(im.colorSpace) is \(Int(ppi.rounded())) ppi effective (below \(Int(limit)))."))
                }
                if im.colorSpace.contains("RGB") {
                    f.append(Finding(severity: .warning, category: "Images", page: p.page, message: "Image #\(im.index) is RGB (\(im.colorSpace))."))
                }
            }
            if p.hairlineCount > 0 {
                let minW = p.hairlines.map(\.width).min() ?? 0
                f.append(Finding(severity: .warning, category: "Hairlines", page: p.page, message: "\(p.hairlineCount) stroke(s) thinner than \(fmt(s.hairlinePt, 2)) pt (thinnest \(fmt(minW, 3)) pt)."))
            }
            if p.richBlackCount > 0 {
                let small = p.richBlack.filter { ($0.kind.hasPrefix("text") && $0.size > 0 && $0.size < s.richBlackTextMaxPt) || ($0.kind == "stroke" && $0.size < 1) }
                if !small.isEmpty {
                    f.append(Finding(severity: .warning, category: "Rich black", page: p.page, message: "\(small.count) small text/thin line object(s) in rich black (registration risk)."))
                }
                f.append(Finding(severity: .info, category: "Rich black", page: p.page, message: "\(p.richBlackCount) object(s) use rich black (K ≥ 95 % plus other inks)."))
            }
            if p.tacMax > s.tacLimit + 0.5 {
                f.append(Finding(severity: .warning, category: "Ink (TAC)", page: p.page, message: "Total area coverage peaks at \(Int(p.tacMax.rounded())) % (limit \(Int(s.tacLimit)) %); \(fmt(p.tacOverPct, 2)) % of the page is over."))
            }
            if p.overprintFill + p.overprintStroke > 0 {
                f.append(Finding(severity: .info, category: "Overprint", page: p.page, message: "\(p.overprintFill) fill and \(p.overprintStroke) stroke object(s) set to overprint — check with overprint preview."))
            }
            // Boxes
            if let media = p.box(.media)?.cgRect, let trim = p.box(.trim), let bleed = p.box(.bleed) {
                if !trim.explicit { f.append(Finding(severity: .warning, category: "Boxes", page: p.page, message: "No TrimBox (defaults to CropBox).")) }
                let t = trim.cgRect, b = bleed.cgRect
                if !media.insetBy(dx: -0.01, dy: -0.01).contains(b) { f.append(Finding(severity: .error, category: "Boxes", page: p.page, message: "BleedBox extends outside the MediaBox.")) }
                if trim.explicit && !b.insetBy(dx: -0.01, dy: -0.01).contains(t) { f.append(Finding(severity: .error, category: "Boxes", page: p.page, message: "TrimBox extends outside the BleedBox.")) }
                let bleedMM = !trim.explicit ? 99 : min(t.minX - b.minX, t.minY - b.minY, b.maxX - t.maxX, b.maxY - t.maxY) * ptToMM
                if bleedMM < 0.01 { f.append(Finding(severity: .warning, category: "Boxes", page: p.page, message: "No bleed: BleedBox equals TrimBox.")) }
                else if bleedMM + 0.01 < s.minBleedMM { f.append(Finding(severity: .warning, category: "Boxes", page: p.page, message: "Bleed is only \(fmt(bleedMM, 2)) mm (minimum \(fmt(s.minBleedMM, 1)) mm).")) }
            }
        }
        if missing.isEmpty {
            f.append(Finding(severity: .ok, category: "Fonts", page: nil, message: "All \(a.uniqueFonts.count) font(s) embedded."))
        }
        // merge identical per-page findings ("Bleed is only 1.50 mm" on pages 1–12 -> one line)
        var merged: [Finding] = []
        var index: [String: Int] = [:]
        for x in f {
            guard let p = x.page else { merged.append(x); continue }
            let key = "\(x.severity.rawValue)|\(x.category)|\(x.message)"
            if let i = index[key] { merged[i].pages!.append(p) }
            else { var y = x; y.pages = [p]; index[key] = merged.count; merged.append(y) }
        }
        return merged.sorted { ($0.severity, $0.page ?? 0) < ($1.severity, $1.page ?? 0) }
    }

    public static func pageList(_ pages: [Int]) -> String {
        guard !pages.isEmpty else { return "—" }
        var parts: [String] = []
        var start = pages[0], prev = pages[0]
        for p in pages.dropFirst() {
            if p == prev + 1 { prev = p; continue }
            parts.append(start == prev ? "\(start)" : "\(start)–\(prev)"); start = p; prev = p
        }
        parts.append(start == prev ? "\(start)" : "\(start)–\(prev)")
        return parts.joined(separator: ", ")
    }
}
