// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation

public struct PreflightReport: Codable, Sendable {
    public var generator: String
    public var generated: String
    public var file: String
    public var settings: PreflightSettings
    public var findings: [Finding]
    public var analysis: DocAnalysis

    public init(file: URL, analysis: DocAnalysis, settings: PreflightSettings) {
        generator = "Loupe \(AppInfo.version) (MuPDF \(analysis.mupdf))"
        let f = ISO8601DateFormatter(); f.timeZone = .current; f.formatOptions = [.withInternetDateTime]
        generated = f.string(from: Date())
        self.file = file.path
        self.settings = settings
        self.analysis = analysis
        findings = Preflight.evaluate(analysis, settings)
    }

    public func jsonData() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }

    public func html() -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let a = analysis
        var h = """
        <!doctype html><html><head><meta charset="utf-8"><title>Preflight – \(esc(URL(fileURLWithPath: file).lastPathComponent))</title>
        <style>
        body{font:13px -apple-system,Helvetica,Arial,sans-serif;margin:24px;color:#222}
        h1{font-size:20px;margin:0 0 4px} h2{font-size:15px;margin:22px 0 6px;border-bottom:1px solid #ccc;padding-bottom:3px}
        table{border-collapse:collapse;margin:4px 0 8px} td,th{border:1px solid #ddd;padding:3px 7px;text-align:left;vertical-align:top}
        th{background:#f3f3f3} .error{color:#b00020;font-weight:600} .warning{color:#a15c00;font-weight:600} .info{color:#225} .ok{color:#17702a}
        .sw{display:inline-block;width:12px;height:12px;border:1px solid #888;vertical-align:middle;margin-right:4px}
        .muted{color:#777}
        </style></head><body>
        <h1>Preflight report</h1>
        <div class="muted">\(esc(file))<br>\(esc(generator)) · \(esc(generated))</div>
        <h2>Summary</h2>
        <table><tr><th>PDF version</th><td>\(esc(a.pdfVersion))</td><th>Pages</th><td>\(a.pageCount)</td></tr>
        <tr><th>PDF/X</th><td>\(a.pdfx.version.isEmpty ? "none declared" : esc(a.pdfx.version + " " + a.pdfx.conformance))</td><th>Output intent</th><td>\(a.outputIntents.isEmpty ? "none" : esc(a.outputIntents.map { $0.identifier + ($0.info.isEmpty ? "" : " – " + $0.info) }.joined(separator: "; ")))</td></tr>
        <tr><th>Creator</th><td>\(esc(a.creator))</td><th>Producer</th><td>\(esc(a.producer))</td></tr>
        <tr><th>TAC limit</th><td>\(Int(settings.tacLimit)) %</td><th>Hairline limit</th><td>\(fmt(settings.hairlinePt, 2)) pt</td></tr></table>
        <h2>Findings</h2><table><tr><th></th><th>Category</th><th>Page</th><th>Message</th></tr>
        """
        for f in findings {
            h += "<tr><td class=\"\(f.severity.rawValue)\">\(f.severity.symbol) \(f.severity.rawValue)</td><td>\(esc(f.category))</td><td>\(f.pageLabel)</td><td>\(esc(f.message))</td></tr>\n"
        }
        h += "</table><h2>Inks</h2><table><tr><th>Plate</th><th>Type</th><th>Alternate</th><th>CMYK equivalent</th><th>Pages</th></tr>"
        for n in ["Cyan", "Magenta", "Yellow", "Black"] { h += "<tr><td>\(n)</td><td>Process</td><td></td><td></td><td>all</td></tr>" }
        for s in a.spots {
            let rgb = s.rgb.map { Int(($0 * 255).rounded()) }
            h += "<tr><td><span class=\"sw\" style=\"background:rgb(\(rgb[0]),\(rgb[1]),\(rgb[2]))\"></span>\(esc(s.name))</td><td>Spot (\(esc(s.colorSpace)))</td><td>\(esc(s.alternate))</td><td>C \(fmt(s.cmyk[0])) M \(fmt(s.cmyk[1])) Y \(fmt(s.cmyk[2])) K \(fmt(s.cmyk[3]))</td><td>\(Preflight.pageList(s.pages))</td></tr>"
        }
        h += "</table><h2>Page boxes (mm)</h2><table><tr><th>Page</th>" + BoxKind.allCases.map { "<th>\($0.rawValue)</th>" }.joined() + "</tr>"
        for p in a.pages {
            h += "<tr><td>\(p.page)</td>"
            for k in BoxKind.allCases {
                if let b = p.box(k) { let r = b.cgRect; h += "<td>\(mm(r.width)) × \(mm(r.height))<br><span class=\"muted\">@ \(mm(r.minX)), \(mm(r.minY))\(b.explicit ? "" : " (inherited)")</span></td>" } else { h += "<td></td>" }
            }
            h += "</tr>"
        }
        h += "</table><h2>Fonts</h2><table><tr><th>Page</th><th>Font</th><th>Type</th><th>Status</th><th>Encoding</th><th>Object</th></tr>"
        for p in a.pages { for f in p.fonts { h += "<tr><td>\(p.page)</td><td>\(esc(f.name))</td><td>\(esc(f.type))</td><td class=\"\(f.embedded ? "ok" : "error")\">\(esc(f.status))</td><td>\(esc(f.encoding))</td><td>\(f.object)</td></tr>" } }
        h += "</table><h2>Images</h2>"
        let imgs = a.pages.flatMap { p in p.images.map { (p.page, $0) } }
        if imgs.isEmpty { h += "<p class=\"muted\">No images.</p>" } else {
            h += "<table><tr><th>Page</th><th>#</th><th>Pixels</th><th>Colour space</th><th>bpc</th><th>Placed size (mm)</th><th>Effective ppi</th></tr>"
            for (pg, im) in imgs { h += "<tr><td>\(pg)</td><td>\(im.index)</td><td>\(im.width) × \(im.height)</td><td>\(esc(im.colorSpace))</td><td>\(im.bpc)</td><td>\(mm(im.widthPt)) × \(mm(im.heightPt))</td><td>\(Int(im.ppiX.rounded())) × \(Int(im.ppiY.rounded()))</td></tr>" }
            h += "</table>"
        }
        h += "<h2>Ink coverage (\(Int(a.coverageDpi)) dpi raster)</h2><table><tr><th>Page</th><th>Plates (mean coverage %)</th><th>Max TAC %</th><th>Area over limit %</th><th>Hairlines</th><th>Rich black</th><th>Overprint objs</th></tr>"
        for p in a.pages {
            h += "<tr><td>\(p.page)</td><td>\(p.plates.map { "\(esc($0.name)) \(fmt($0.coverage, 2))" }.joined(separator: " · "))</td><td>\(fmt(p.tacMax))</td><td>\(fmt(p.tacOverPct, 2))</td><td>\(p.hairlineCount)</td><td>\(p.richBlackCount)</td><td>\(p.overprintFill + p.overprintStroke)</td></tr>"
        }
        h += "</table></body></html>"
        return h
    }
}

public enum AppInfo {
    public static let version = "1.1.0"
    public static let bundleID = "uk.liambaldwin.loupe"
    /// Previous identity, used to migrate preferences and a stale default-PDF handler.
    public static let legacyBundleID = "com.printevolved.loupe"
    public static let copyright = "Copyright © 2026 Liam Baldwin. Licensed under AGPL-3.0-or-later."
    public static let licence = "AGPL-3.0-or-later"
    public static let sourceURL = URL(string: "https://github.com/iBaldie/loupe")!
    public static let websiteURL = URL(string: "https://liambaldwin.uk/loupe/")!
    public static let licencesURL = URL(string: "https://liambaldwin.uk/loupe/licences/")!
}
