// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics
import CoreText
import CMuPDFShim

// MARK: - Colours

/// A colour for the editing tools. CMYK and tints in percent, RGB 0–255, gray as % black.
public enum ColourSpec: Codable, Equatable, Hashable, Sendable {
    case gray(Double)
    case rgb(Double, Double, Double)
    case cmyk(Double, Double, Double, Double)
    case spot(name: String, tint: Double, alternate: [Double])

    /// "cmyk:0,0,0,100", "rgb:255,0,0", "gray:40", "spot:PANTONE 300 C@100=100,44,0,0" (tint and alternate optional).
    public static func parse(_ s: String) throws -> ColourSpec {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let colon = t.firstIndex(of: ":") else { throw PPVError("Colour “\(s)”: use cmyk:, rgb:, gray: or spot:") }
        let kind = t[..<colon].lowercased(), rest = String(t[t.index(after: colon)...])
        func nums(_ x: String) -> [Double] { x.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) } }
        switch kind {
        case "cmyk": let v = nums(rest); guard v.count == 4, v.allSatisfy({ (0...100).contains($0) }) else { throw PPVError("CMYK needs 4 values 0–100") }; return .cmyk(v[0], v[1], v[2], v[3])
        case "rgb": let v = nums(rest); guard v.count == 3, v.allSatisfy({ (0...255).contains($0) }) else { throw PPVError("RGB needs 3 values 0–255") }; return .rgb(v[0], v[1], v[2])
        case "gray", "grey": let v = nums(rest); guard v.count == 1, (0...100).contains(v[0]) else { throw PPVError("Gray needs one value 0–100 (% black)") }; return .gray(v[0])
        case "spot":
            var name = rest, tint = 100.0, alt = [0.0, 0, 0, 100]
            if let eq = name.lastIndex(of: "=") { let v = nums(String(name[name.index(after: eq)...])); if v.count == 4 { alt = v }; name = String(name[..<eq]) }
            if let at = name.lastIndex(of: "@"), let tv = Double(name[name.index(after: at)...]) { tint = tv; name = String(name[..<at]) }
            name = name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw PPVError("A spot colour needs a name") }
            return .spot(name: name, tint: tint, alternate: alt)
        default: throw PPVError("Colour “\(s)”: use cmyk:, rgb:, gray: or spot:")
        }
    }

    public var label: String {
        func f(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(format: "%.1f", d) }
        switch self {
        case .gray(let k): return "Gray \(f(k))%"
        case .rgb(let r, let g, let b): return "RGB \(f(r)) \(f(g)) \(f(b))"
        case .cmyk(let c, let m, let y, let k): return "CMYK \(f(c)) \(f(m)) \(f(y)) \(f(k))"
        case .spot(let n, let t, _): return t == 100 ? n : "\(n) \(f(t))%"
        }
    }

    /// Approximate on-screen colour (0…1 RGB).
    public var previewRGB: (Double, Double, Double) {
        switch self {
        case .gray(let k): let v = 1 - k / 100; return (v, v, v)
        case .rgb(let r, let g, let b): return (r / 255, g / 255, b / 255)
        case .cmyk(let c, let m, let y, let k): return ((1 - c / 100) * (1 - k / 100), (1 - m / 100) * (1 - k / 100), (1 - y / 100) * (1 - k / 100))
        case .spot(_, let t, let a):
            let s = t / 100
            return ((1 - a[0] / 100 * s) * (1 - a[3] / 100 * s), (1 - a[1] / 100 * s) * (1 - a[3] / 100 * s), (1 - a[2] / 100 * s) * (1 - a[3] / 100 * s))
        }
    }

    func withC<T>(_ body: (UnsafePointer<ppv_colour>) throws -> T) rethrows -> T {
        var c = ppv_colour()
        var name: [CChar] = [0]
        switch self {
        case .gray(let k): c.kind = 0; c.v.0 = Float(1 - k / 100)
        case .rgb(let r, let g, let b): c.kind = 1; c.v = (Float(r / 255), Float(g / 255), Float(b / 255), 0)
        case .cmyk(let cc, let m, let y, let k): c.kind = 2; c.v = (Float(cc / 100), Float(m / 100), Float(y / 100), Float(k / 100))
        case .spot(let n, let t, let a):
            c.kind = 3; c.tint = Float(t / 100); name = Array(n.utf8CString)
            let a = a.count >= 4 ? a : [0, 0, 0, 100]   // no alternate given: only matters when a new spot is created
            c.v = (Float(a[0] / 100), Float(a[1] / 100), Float(a[2] / 100), Float(a[3] / 100))
        }
        return try name.withUnsafeBufferPointer { nb in
            c.name = nb.baseAddress
            return try withUnsafePointer(to: &c) { try body($0) }
        }
    }
}

// MARK: - Operations

/// One edit in a session. A session is replayed from the original every time, in a fixed order
/// (object recolours first, because they refer to objects by their position in the original page).
public enum EditOp: Codable, Equatable, Hashable, Sendable {
    case recolourObject(page: Int, index: Int, stroke: Bool, to: ColourSpec, label: String)
    case replaceText(find: String, replace: String, page: Int?, keepInPlace: Bool)
    case swapColour(from: ColourSpec, to: ColourSpec, page: Int?, tolerance: Double)
    case convertToCMYK(page: Int?, keepSpots: Bool, neutralToK: Bool, images: Bool)
    /// Inline editing: move one object by dx, dy points (page space, y up).
    case moveObject(page: Int, index: Int, dx: Double, dy: Double, label: String)
    /// Inline editing: replace the whole text of one text object.
    case setText(page: Int, index: Int, text: String, label: String)
    /// Inline editing: resize one object by sx, sy about the page-space point (ax, ay) (a transform; text is scaled).
    case scaleObject(page: Int, index: Int, sx: Double, sy: Double, ax: Double, ay: Double, label: String)

    /// Phase: 0 = edits of single objects (they refer to objects by their position in the ORIGINAL page),
    /// then whole-document text, swap and convert.
    public var order: Int {
        switch self { case .recolourObject, .moveObject, .setText, .scaleObject: 0; case .replaceText: 1; case .swapColour: 2; case .convertToCMYK: 3 }
    }

    /// (page, index) for single-object edits.
    public var target: (page: Int, index: Int)? {
        switch self {
        case .recolourObject(let p, let i, _, _, _), .moveObject(let p, let i, _, _, _), .setText(let p, let i, _, _): return (p, i)
        case .scaleObject(let p, let i, _, _, _, _, _): return (p, i)
        default: return nil
        }
    }

    /// The order a session is applied in. Single-object edits come first, highest object index first on each page,
    /// so an edit that adds runs (a text edit that needs a fallback font) never shifts an index a later edit uses;
    /// on the same object, move and recolour run before a text edit. Everything else keeps the order it was added in.
    public static func applicationOrder(_ ops: [EditOp]) -> [EditOp] {
        func phase(_ o: EditOp) -> Int { if case .setText = o { return 1 }; return 0 }
        return ops.enumerated().sorted { x, y in
            let a = x.element, b = y.element
            if a.order != b.order { return a.order < b.order }
            if let ta = a.target, let tb = b.target {
                if ta.page != tb.page { return ta.page < tb.page }
                if ta.index != tb.index { return ta.index > tb.index }
                if phase(a) != phase(b) { return phase(a) < phase(b) }
            }
            return x.offset < y.offset
        }.map(\.element)
    }

    public var summary: String {
        func scope(_ p: Int?) -> String { p.map { "page \($0 + 1)" } ?? "all pages" }
        switch self {
        case .recolourObject(let p, _, let s, let to, let label): return "Recolour \(s ? "stroke" : "fill") of \(label) on page \(p + 1) → \(to.label)"
        case .replaceText(let f, let r, let p, _): return "Replace “\(f)” with “\(r)” (\(scope(p)))"
        case .swapColour(let f, let t, let p, _): return "Swap \(f.label) → \(t.label) (\(scope(p)))"
        case .convertToCMYK(let p, let ks, _, let im): return "Convert to CMYK (\(scope(p))\(ks ? ", spots kept" : ", spots too")\(im ? "" : ", images left alone"))"
        case .moveObject(let p, _, let dx, let dy, let label): return "Move \(label) on page \(p + 1) \(PageObjects.moveWords(dx: dx, dy: dy))"
        case .setText(let p, _, let t, let label): return "Change \(label) on page \(p + 1) to “\(t.prefix(40))”"
        case .scaleObject(let p, _, let sx, let sy, _, _, let label): return "Resize \(label) on page \(p + 1) to \(PageObjects.scaleWords(sx: sx, sy: sy))"
        }
    }
}

/// What one operation did when the session was applied.
public struct EditOutcome: Sendable, Equatable {
    public var op: EditOp
    public var changed: Int
    public var message: String
    public var warnings: [String] = []
    /// Installed fonts that supplied missing glyphs, e.g. "Helvetica Bold (/System/Library/Fonts/Helvetica.ttc)".
    public var fontsAdded: [String] = []
}

// MARK: - Font fallback

public struct FontChoice: Sendable, Equatable {
    public var path: String
    public var faceIndex: Int
    public var postScriptName: String
    public var displayName: String
    /// true when it is the same font (PostScript name) as the embedded subset.
    public var exact: Bool
}

/// Finds an installed font to take missing glyphs from: the same font first, then the same family and style,
/// then the closest match that has every needed character. Fonts whose licence forbids embedding are skipped.
public enum FontMatcher {
    public static func find(embeddedName: String, family: String, weight: Int, italic: Bool, characters: String) -> FontChoice? {
        var ps = embeddedName
        if let plus = ps.firstIndex(of: "+"), ps.distance(from: ps.startIndex, to: plus) == 6 { ps = String(ps[ps.index(after: plus)...]) }   // subset tag
        let lower = ps.lowercased()
        let wantBold = weight >= 600 || lower.contains("bold") || lower.contains("black") || lower.contains("heavy")
        let wantItalic = italic || lower.contains("italic") || lower.contains("oblique")
        // 1. the same PostScript name
        if let c = choice(for: CTFontDescriptorCreateWithNameAndSize(ps as CFString, 12), characters: characters, mustMatchName: ps) {
            var x = c; x.exact = true; return x
        }
        // 2. same family, closest style
        var fam = family.trimmingCharacters(in: .whitespaces)
        if fam.isEmpty { fam = String(ps.split(separator: "-").first ?? Substring(ps)) }
        for name in [fam, fam.replacingOccurrences(of: "MT", with: ""), fam.replacingOccurrences(of: "PS", with: ""), splitCamel(fam)] where !name.isEmpty {
            let d = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: name] as CFDictionary)
            if let all = CTFontDescriptorCreateMatchingFontDescriptors(d, NSSet(array: [kCTFontFamilyNameAttribute]) as CFSet) as? [CTFontDescriptor] {
                let ranked = all.sorted { score($0, bold: wantBold, italic: wantItalic) > score($1, bold: wantBold, italic: wantItalic) }
                for cand in ranked { if let c = choice(for: cand, characters: characters, mustMatchName: nil) { return c } }
            }
        }
        // 3. closest match: Core Text's own fallback for these characters, from a sans or serif of the same weight/slant
        let serif = lower.contains("times") || lower.contains("serif") && !lower.contains("sans") || lower.contains("garamond") || lower.contains("georgia")
        let base = CTFontCreateWithName((serif ? "Times New Roman" : "Helvetica") as CFString, 12, nil)
        var traits: CTFontSymbolicTraits = []
        if wantBold { traits.insert(.traitBold) }
        if wantItalic { traits.insert(.traitItalic) }
        let styled = CTFontCreateCopyWithSymbolicTraits(base, 12, nil, traits, traits) ?? base
        let fb = CTFontCreateForString(styled, characters as CFString, CFRange(location: 0, length: (characters as NSString).length))
        return choice(for: CTFontCopyFontDescriptor(fb), characters: characters, mustMatchName: nil)
    }

    static func splitCamel(_ s: String) -> String {
        var out = ""
        for (i, ch) in s.enumerated() { if i > 0, ch.isUppercase, let last = out.last, last.isLowercase { out.append(" ") }; out.append(ch) }
        return out
    }

    static func score(_ d: CTFontDescriptor, bold: Bool, italic: Bool) -> Int {
        let traits = (CTFontDescriptorCopyAttribute(d, kCTFontTraitsAttribute) as? [CFString: Any]) ?? [:]
        let sym = CTFontSymbolicTraits(rawValue: (traits[kCTFontSymbolicTrait] as? UInt32) ?? 0)
        let w = (traits[kCTFontWeightTrait] as? Double) ?? 0
        var s = 0
        if sym.contains(.traitBold) == bold { s += 10 }
        if sym.contains(.traitItalic) == italic { s += 10 }
        s -= Int(abs(w - (bold ? 0.4 : 0)) * 10)
        if sym.contains(.traitCondensed) || sym.contains(.traitExpanded) { s -= 3 }
        return s
    }

    static func choice(for d: CTFontDescriptor, characters: String, mustMatchName: String?) -> FontChoice? {
        guard let url = CTFontDescriptorCopyAttribute(d, kCTFontURLAttribute) as? URL else { return nil }
        let font = CTFontCreateWithFontDescriptor(d, 12, nil)
        let ps = CTFontCopyPostScriptName(font) as String
        if let m = mustMatchName, ps != m { return nil }
        // every character must be in the font
        let utf16 = Array(characters.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        guard CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count), !glyphs.contains(0) else { return nil }
        // licence: OS/2 fsType bit 1 = restricted (no embedding)
        if let os2 = CTFontCopyTable(font, CTFontTableTag(kCTFontTableOS2), []) as Data?, os2.count >= 10 {
            let fsType = UInt16(os2[8]) << 8 | UInt16(os2[9])
            if fsType & 0x000F == 0x0002 { return nil }
        }
        var index = 0
        if let faces = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] {
            index = faces.firstIndex { (CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String) == ps } ?? 0
        }
        let display = (CTFontCopyFullName(font) as String)
        return FontChoice(path: url.path, faceIndex: index, postScriptName: ps, displayName: display, exact: false)
    }
}

// MARK: - Session

/// Applies edit operations to a fresh copy of the original and writes a NEW file. The original is only read.
public enum EditSession {
    public static func apply(original: URL, ops: [EditOp], to output: URL,
                             fonts: (String, String, Int, Bool, String) -> FontChoice? = FontMatcher.find) throws -> [EditOutcome] {
        guard !ops.isEmpty else { throw PPVError("Nothing to save: add an edit first.") }
        if PageArranger.sameFile(original, output) { throw PPVError("Choose a new file name: the original is never overwritten.") }
        var err = [CChar](repeating: 0, count: 1024)
        guard let d = ppv_open(original.path, &err, Int32(err.count)) else { throw PPVError("Cannot open \(original.lastPathComponent): \(String(cString: err))") }
        defer { ppv_close(d) }
        var outcomes: [EditOutcome] = []
        let sorted = EditOp.applicationOrder(ops)
        for op in sorted {
            outcomes.append(try run(op, on: d, fonts: fonts))
        }
        let tmp = output.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).editing.pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        if ppv_save_new(d, tmp.path, &err, Int32(err.count)) != 0 { throw PPVError("Couldn't save: \(String(cString: err))") }
        let fm = FileManager.default
        if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
        try fm.moveItem(at: tmp, to: output)
        return outcomes
    }

    static func run(_ op: EditOp, on d: OpaquePointer, fonts: (String, String, Int, Bool, String) -> FontChoice?) throws -> EditOutcome {
        var err = [CChar](repeating: 0, count: 1024)
        var changed: Int32 = 0
        switch op {
        case .recolourObject(let page, let index, let stroke, let to, let label):
            let rc = to.withC { ppv_recolour_object(d, Int32(page), Int32(index), stroke ? 1 : 0, $0, &err, Int32(err.count)) }
            if rc != 0 { throw PPVError("Recolour \(label): \(String(cString: err))") }
            return EditOutcome(op: op, changed: 1, message: "Recoloured the \(stroke ? "stroke" : "fill") of \(label) to \(to.label).")
        case .swapColour(let from, let to, let page, let tol):
            let rc = from.withC { f in to.withC { t in ppv_swap_colour(d, Int32(page ?? -1), f, t, Float(tol / 100), &changed, &err, Int32(err.count)) } }
            if rc != 0 { throw PPVError("Swap \(from.label): \(String(cString: err))") }
            var o = EditOutcome(op: op, changed: Int(changed), message: changed == 0 ? "No uses of \(from.label) found." : "Changed \(changed) use\(changed == 1 ? "" : "s") of \(from.label) to \(to.label).")
            if changed == 0 { o.warnings.append("Nothing matched \(from.label)\(from.isProcess ? " (within ±\(tol)%)" : "").") }
            o.warnings.append("Images that use \(from.label) are not changed by a swap.")
            return o
        case .convertToCMYK(let page, let keepSpots, let neutral, let images):
            var imgs: Int32 = 0
            if ppv_convert_cmyk(d, Int32(page ?? -1), keepSpots ? 1 : 0, neutral ? 1 : 0, images ? 1 : 0, &changed, &imgs, &err, Int32(err.count)) != 0 {
                throw PPVError("Convert to CMYK: \(String(cString: err))")
            }
            var o = EditOutcome(op: op, changed: Int(changed), message: changed == 0 ? "Everything was already CMYK\(keepSpots ? " or spot" : "")." : "Converted \(changed) colour use\(changed == 1 ? "" : "s")\(imgs > 0 ? ", including \(imgs) image\(imgs == 1 ? "" : "s")," : "") to CMYK.")
            if imgs > 0 { o.warnings.append("Converted images are stored losslessly (Flate), so the file may grow.") }
            return o
        case .moveObject(let page, let index, let dx, let dy, let label):
            if ppv_move_object(d, Int32(page), Int32(index), Float(dx), Float(dy), &err, Int32(err.count)) != 0 { throw PPVError("Move \(label): \(String(cString: err))") }
            return EditOutcome(op: op, changed: 1, message: "Moved \(label) \(PageObjects.moveWords(dx: dx, dy: dy)).")
        case .scaleObject(let page, let index, let sx, let sy, let ax, let ay, let label):
            let m = PageObjects.scaleMatrix(sx: sx, sy: sy, ax: ax, ay: ay)
            if ppv_transform_object(d, Int32(page), Int32(index), Float(m[0]), Float(m[1]), Float(m[2]), Float(m[3]), Float(m[4]), Float(m[5]), &err, Int32(err.count)) != 0 {
                throw PPVError("Resize \(label): \(String(cString: err))")
            }
            return EditOutcome(op: op, changed: 1, message: "Resized \(label) to \(PageObjects.scaleWords(sx: sx, sy: sy)).")
        case .setText(let page, let index, let text, let label):
            guard !text.isEmpty else { throw PPVError("Change \(label): the new text is empty") }
            return try textEdit(op, keep: false, find: label, fonts: fonts) { fb, apply in
                try setObjectText(d, page: page, index: index, text: text, fallbacks: fb, apply: apply)
            }
        case .replaceText(let find, let repl, let page, let keep):
            return try textEdit(op, keep: keep, find: find, fonts: fonts) { fb, apply in
                try textReplace(d, page: page, find: find, repl: repl, fallbacks: fb, keep: keep, apply: apply)
            }
        }
    }

    /// Shared by find/replace and inline text edits: a report pass finds missing glyphs, installed fonts are chosen
    /// for them, then the apply pass writes the text.
    static func textEdit(_ op: EditOp, keep: Bool, find: String, fonts: (String, String, Int, Bool, String) -> FontChoice?,
                         _ pass: (String, Bool) throws -> TextReport) throws -> EditOutcome {
        do {
            // 1. report: which fonts lack which glyphs
            let report = try pass("", false)
            var table = "", added: [String] = [], warnings: [String] = []
            for need in report.needFallback {
                if let c = fonts(need.font, need.family, need.weight, need.italic, need.chars) {
                    table += "\(need.font)\t\(c.path)\t\(c.faceIndex)\t\(c.postScriptName)\n"
                    added.append("“\(need.chars)” from \(c.displayName)\(c.exact ? " (the same font, installed on this Mac)" : " (closest installed match for \(need.font))") — \(c.path)")
                } else {
                    warnings.append("No installed font has “\(need.chars)” to match \(need.font); those replacements were skipped.")
                }
            }
            // 2. apply
            let r = try pass(table, true)
            for m in r.matches { if let p = m.problem { warnings.append("Page \(m.page): \(p)") } }
            let wider = r.matches.filter { $0.widthChangeMM > 0.05 && $0.problem == nil }
            if keep, let w = wider.map(\.widthChangeMM).max() {
                warnings.append(String(format: "The new text is up to %.1f mm wider than the old; the rest of the line stays where it was, so check it doesn't overlap.", w))
            }
            if r.foundInPageText > r.replaced {
                warnings.append("Found \(r.foundInPageText) in the page text but could change \(r.replaced): the rest are split across separate text runs or in forms.")
            }
            if !added.isEmpty { warnings.append("Glyphs added from an installed font may look slightly different from the original subset.") }
            var o: EditOutcome
            if case .setText(_, _, let t, let label) = op {
                o = EditOutcome(op: op, changed: r.replaced, message: r.replaced == 0 ? "\(label.prefix(1).uppercased() + label.dropFirst()) not changed." : "Changed \(label) to “\(t)”.")
                warnings.removeAll { $0.hasPrefix("Found ") }
            } else {
                o = EditOutcome(op: op, changed: r.replaced, message: r.replaced == 0 ? "“\(find)” not changed." : "Replaced \(r.replaced) occurrence\(r.replaced == 1 ? "" : "s") of “\(find)”.")
            }
            o.warnings = warnings; o.fontsAdded = added
            return o
        }
    }

    static func setObjectText(_ d: OpaquePointer, page: Int, index: Int, text: String, fallbacks: String, apply: Bool) throws -> TextReport {
        var err = [CChar](repeating: 0, count: 1024)
        guard let js = ppv_text_set_object(d, Int32(page), Int32(index), text, fallbacks, apply ? 1 : 0, &err, Int32(err.count)) else {
            throw PPVError("Edit text: \(String(cString: err))")
        }
        defer { ppv_free(js) }
        do { return try JSONDecoder().decode(TextReport.self, from: Data(bytes: js, count: strlen(js))) }
        catch { throw PPVError("Edit text: unreadable report (\(error))") }
    }

    struct TextReport: Decodable {
        struct Match: Decodable { var page: Int; var font: String; var missing: String; var widthChangeMM: Double; var fallbackFile: String?; var problem: String? }
        struct Need: Decodable { var font: String; var chars: String; var family: String; var weight: Int; var italic: Bool
            enum CodingKeys: String, CodingKey { case font, chars, family, weight, italic }
            init(from d: Decoder) throws { let c = try d.container(keyedBy: CodingKeys.self); font = try c.decode(String.self, forKey: .font); chars = try c.decode(String.self, forKey: .chars); family = (try? c.decode(String.self, forKey: .family)) ?? ""; weight = (try? c.decode(Int.self, forKey: .weight)) ?? 0; italic = ((try? c.decode(Int.self, forKey: .italic)) ?? 0) != 0 }
        }
        var foundInPageText: Int; var replaced: Int; var matches: [Match]; var needFallback: [Need]
    }

    static func textReplace(_ d: OpaquePointer, page: Int?, find: String, repl: String, fallbacks: String, keep: Bool, apply: Bool) throws -> TextReport {
        var err = [CChar](repeating: 0, count: 1024)
        guard let js = ppv_text_replace(d, Int32(page ?? -1), find, repl, fallbacks, keep ? 1 : 0, apply ? 1 : 0, &err, Int32(err.count)) else {
            throw PPVError("Replace text: \(String(cString: err))")
        }
        defer { ppv_free(js) }
        let data = Data(bytes: js, count: strlen(js))
        do { return try JSONDecoder().decode(TextReport.self, from: data) }
        catch { throw PPVError("Replace text: unreadable report (\(error))") }
    }
}

extension ColourSpec {
    var isProcess: Bool { if case .spot = self { return false }; return true }
}

// MARK: - Objects (click to pick)

public struct PageObject: Decodable, Sendable, Identifiable, Equatable {
    public var i: Int
    public var kind: String
    public var bbox: [Double]
    public var fill: String
    public var stroke: String
    public var text: String?
    public var mov: Int?
    public var id: Int { i }
    /// Paths, text runs, images and forms can be moved; shadings and clipping paths can't.
    public var movable: Bool { (mov ?? 0) != 0 }
    public var canEditText: Bool { kind == "text" && !(text ?? "").isEmpty }
    public init(i: Int, kind: String, bbox: [Double], fill: String, stroke: String, text: String? = nil, mov: Int? = nil) {
        self.i = i; self.kind = kind; self.bbox = bbox; self.fill = fill; self.stroke = stroke; self.text = text; self.mov = mov
    }
    /// The same object moved by dx, dy points.
    public func offset(dx: Double, dy: Double) -> PageObject {
        var o = self; o.bbox = [bbox[0] + dx, bbox[1] + dy, bbox[2] + dx, bbox[3] + dy]; return o
    }
    public var rect: CGRect { CGRect(x: bbox[0], y: bbox[1], width: bbox[2] - bbox[0], height: bbox[3] - bbox[1]) }
    public var canRecolour: Bool { ["fill", "stroke", "fillstroke", "text"].contains(kind) }
    public var hasFill: Bool { kind != "stroke" }
    public var hasStroke: Bool { kind == "stroke" || kind == "fillstroke" }
    public var label: String {
        switch kind {
        case "text": return "text “\((text ?? "").prefix(24))”"
        case "fillstroke": return "path #\(i + 1)"
        case "fill", "stroke": return "path #\(i + 1)"
        default: return "\(kind) #\(i + 1)"
        }
    }
}

public enum PageObjects {
    public static func list(url: URL, page: Int) throws -> [PageObject] {
        var err = [CChar](repeating: 0, count: 1024)
        guard let d = ppv_open(url.path, &err, Int32(err.count)) else { throw PPVError("Cannot open \(url.lastPathComponent): \(String(cString: err))") }
        defer { ppv_close(d) }
        guard let js = ppv_list_objects(d, Int32(page), &err, Int32(err.count)) else { throw PPVError("List objects: \(String(cString: err))") }
        defer { ppv_free(js) }
        return try JSONDecoder().decode([PageObject].self, from: Data(bytes: js, count: strlen(js)))
    }

    /// The topmost recolourable object under a point (PDF user space). Small objects win over large ones that
    /// are painted later only when the point is inside both and the later one is a background-sized rectangle.
    public static func pick(_ objects: [PageObject], at p: CGPoint) -> PageObject? {
        let hits = objects.filter { $0.rect.insetBy(dx: -1.5, dy: -1.5).contains(p) }
        return hits.last(where: { $0.canRecolour }) ?? hits.last
    }
    /// Inline edit mode: the topmost object under the point (images and forms included), preferring ones that can move.
    public static func pickTopmost(_ objects: [PageObject], at p: CGPoint) -> PageObject? {
        let hits = objects.filter { $0.rect.insetBy(dx: -1.5, dy: -1.5).contains(p) }
        return hits.last(where: { $0.movable }) ?? hits.last
    }
    /// The same object scaled by sx, sy about (ax, ay).
    public static func scaled(_ o: PageObject, sx: Double, sy: Double, ax: Double, ay: Double) -> PageObject {
        var r = o
        let x0 = ax + (o.bbox[0] - ax) * sx, x1 = ax + (o.bbox[2] - ax) * sx
        let y0 = ay + (o.bbox[1] - ay) * sy, y1 = ay + (o.bbox[3] - ay) * sy
        r.bbox = [min(x0, x1), min(y0, y1), max(x0, x1), max(y0, y1)]
        return r
    }
    /// Page-space matrix [a b c d e f] that scales by sx, sy about (ax, ay).
    public static func scaleMatrix(sx: Double, sy: Double, ax: Double, ay: Double) -> [Double] {
        [sx, 0, 0, sy, ax * (1 - sx), ay * (1 - sy)]
    }
    /// "120 %" or "120 % × 80 %".
    public static func scaleWords(sx: Double, sy: Double) -> String {
        let a = Int((sx * 100).rounded()), b = Int((sy * 100).rounded())
        return a == b ? "\(a) %" : "\(a) % × \(b) %"
    }

    /// The eight resize handles of a selection box, named by the edge(s) they move.
    public enum Handle: String, CaseIterable, Sendable {
        case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left
        /// -1 = left/bottom edge moves, +1 = right/top edge moves, 0 = that axis doesn't change.
        public var hx: Int { switch self { case .bottomLeft, .left, .topLeft: -1; case .bottom, .top: 0; default: 1 } }
        public var hy: Int { switch self { case .bottomLeft, .bottom, .bottomRight: -1; case .left, .right: 0; default: 1 } }
        /// The handle's point on a rectangle (PDF space, y up).
        public func point(in r: CGRect) -> CGPoint {
            CGPoint(x: hx < 0 ? r.minX : hx > 0 ? r.maxX : r.midX, y: hy < 0 ? r.minY : hy > 0 ? r.maxY : r.midY)
        }
    }

    /// Resize maths for dragging `handle` of the box `r` by (dx, dy) points (y up). The opposite edge or corner stays put
    /// (it is the anchor). Corner handles keep the proportions when `proportional` (Shift); side handles change one axis.
    /// Never flips or collapses: each factor is at least `minSize` points of the box.
    public static func resize(_ r: CGRect, handle h: Handle, dx: Double, dy: Double, proportional: Bool, minSize: Double = 2) -> (sx: Double, sy: Double, ax: Double, ay: Double) {
        let w = max(r.width, 0.001), hgt = max(r.height, 0.001)
        let ax = h.hx < 0 ? r.maxX : h.hx > 0 ? r.minX : r.midX
        let ay = h.hy < 0 ? r.maxY : h.hy > 0 ? r.minY : r.midY
        var sx = h.hx == 0 ? 1 : (w + Double(h.hx) * dx) / w
        var sy = h.hy == 0 ? 1 : (hgt + Double(h.hy) * dy) / hgt
        sx = max(sx, minSize / w); sy = max(sy, minSize / hgt)
        if proportional && h.hx != 0 && h.hy != 0 {
            let k = max(sx, sy); sx = k; sy = k
        }
        return (sx, sy, ax, ay)
    }

    /// Marquee selection: objects whose box touches the rectangle, leaving out ones that contain the whole marquee
    /// (page backgrounds and big panels the drag started inside) and ones that can't be moved.
    public static func pick(_ objects: [PageObject], in marquee: CGRect) -> [PageObject] {
        guard marquee.width > 0.5 || marquee.height > 0.5 else { return [] }
        return objects.filter { o in
            o.movable && o.rect.intersects(marquee) && !(o.rect.contains(marquee) && o.rect.width * o.rect.height > marquee.width * marquee.height * 4)
        }
    }

    /// The box around several objects.
    public static func union(_ objects: [PageObject]) -> CGRect? {
        guard var r = objects.first?.rect else { return nil }
        for o in objects.dropFirst() { r = r.union(o.rect) }
        return r
    }

    /// "12.0 mm right, 3.5 mm down" for a move of dx, dy points (PDF y points up).
    public static func moveWords(dx: Double, dy: Double) -> String {
        var parts: [String] = []
        if abs(dx) >= 0.05 { parts.append(String(format: "%.1f mm %@", abs(dx) * 25.4 / 72, dx > 0 ? "right" : "left")) }
        if abs(dy) >= 0.05 { parts.append(String(format: "%.1f mm %@", abs(dy) * 25.4 / 72, dy > 0 ? "up" : "down")) }
        return parts.isEmpty ? "0 mm" : parts.joined(separator: ", ")
    }
}

// MARK: - Before/after diff

public struct EditDiff: Sendable {
    public struct PageChange: Sendable, Identifiable {
        public var page: Int
        public var bbox: CGRect          // PDF points, origin bottom-left of the MediaBox
        public var changedPercent: Double
        public var id: Int { page }
    }
    public var pages: [PageChange] = []
    public var platesAdded: [String] = []
    public var platesRemoved: [String] = []
    public var plateCoverage: [(name: String, before: Double, after: Double)] = []
    public var fontsAdded: [String] = []
    public var fontsRemoved: [String] = []
    public var boxesChanged: [Int] = []
    public var outputIntentChanged = false
    public var pdfxChanged = false
    public var sizeBefore: Int64 = 0, sizeAfter: Int64 = 0

    public var summaryLines: [String] {
        var out: [String] = []
        out.append(pages.isEmpty ? "No visible change on any page." : "Visible changes on \(pages.count) page\(pages.count == 1 ? "" : "s"): " + pages.map { "\($0.page + 1)" }.joined(separator: ", "))
        if !platesAdded.isEmpty { out.append("New plates: " + platesAdded.joined(separator: ", ")) }
        if !platesRemoved.isEmpty { out.append("Plates now gone: " + platesRemoved.joined(separator: ", ")) }
        if !fontsAdded.isEmpty { out.append("Fonts added: " + fontsAdded.joined(separator: ", ")) }
        if !fontsRemoved.isEmpty { out.append("Fonts no longer used: " + fontsRemoved.joined(separator: ", ")) }
        if !boxesChanged.isEmpty { out.append("Page boxes changed on page(s) " + boxesChanged.map { "\($0 + 1)" }.joined(separator: ", ")) } else { out.append("Page boxes unchanged.") }
        out.append(outputIntentChanged || pdfxChanged ? "Output intent / PDF/X changed!" : "Output intent and PDF/X unchanged.")
        let f = ByteCountFormatter()
        out.append("File size \(f.string(fromByteCount: sizeBefore)) → \(f.string(fromByteCount: sizeAfter)).")
        return out
    }

    public static func compute(before: URL, after: URL, dpi: Double = 36, maxPages: Int = 60) throws -> EditDiff {
        let a = try MuDocument(url: before), b = try MuDocument(url: after)
        let aa = try a.analyze(coverageDPI: dpi), ba = try b.analyze(coverageDPI: dpi)
        var d = EditDiff()
        let size = { (u: URL) -> Int64 in Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        d.sizeBefore = size(before); d.sizeAfter = size(after)
        let fkey = { (f: FontInfo) -> String in "\(cleanFont(f.name)) (\(f.type)\(f.embedded ? (f.subset ? " subset" : ", fully embedded") : ", not embedded"))" }
        let fa = Set(aa.uniqueFonts.map(fkey)), fb = Set(ba.uniqueFonts.map(fkey))
        d.fontsAdded = fb.subtracting(fa).sorted(); d.fontsRemoved = fa.subtracting(fb).sorted()
        d.outputIntentChanged = aa.outputIntents.map(\.identifier) != ba.outputIntents.map(\.identifier)
        d.pdfxChanged = aa.pdfx.version != ba.pdfx.version
        func cover(_ x: DocAnalysis) -> [String: Double] {
            var m: [String: Double] = [:]
            for p in x.pages { for pl in p.plates { m[pl.name, default: 0] += pl.coverage / Double(max(1, x.pages.count)) } }
            return m
        }
        let ca = cover(aa), cb = cover(ba)
        d.platesAdded = cb.filter { $0.value > 0.001 && (ca[$0.key] ?? 0) <= 0.001 }.map(\.key).sorted()
        d.platesRemoved = ca.filter { $0.value > 0.001 && (cb[$0.key] ?? 0) <= 0.001 }.map(\.key).sorted()
        d.plateCoverage = Set(ca.keys).union(cb.keys).sorted().map { ($0, ca[$0] ?? 0, cb[$0] ?? 0) }.filter { abs($0.1 - $0.2) > 0.01 }
        for i in 0..<min(aa.pages.count, ba.pages.count) {
            let x = aa.pages[i].boxes.mapValues(\.rect), y = ba.pages[i].boxes.mapValues(\.rect)
            if x != y { d.boxesChanged.append(i) }
        }
        for i in 0..<min(min(a.pageCount, b.pageCount), maxPages) {
            let ra = try a.renderSeparations(page: i, dpi: dpi), rb = try b.renderSeparations(page: i, dpi: dpi)
            if let c = rasterChange(ra, rb) { d.pages.append(PageChange(page: i, bbox: c.0, changedPercent: c.1)) }
        }
        return d
    }

    static func cleanFont(_ n: String) -> String {
        if n.count > 7, n[n.index(n.startIndex, offsetBy: 6)] == "+" { return String(n.dropFirst(7)) }
        return n
    }

    /// Bounding box (PDF points) and share of pixels whose ink differs by more than 3 %, comparing plates by name.
    static func rasterChange(_ a: SeparationRaster, _ b: SeparationRaster) -> (CGRect, Double)? {
        guard a.width == b.width, a.height == b.height else {
            return (CGRect(x: 0, y: 0, width: b.pageWidthPt, height: b.pageHeightPt), 100)
        }
        let names = Set(a.plates.map(\.name)).union(b.plates.map(\.name))
        let ia = Dictionary(uniqueKeysWithValues: a.plates.enumerated().map { ($1.name, $0) })
        let ib = Dictionary(uniqueKeysWithValues: b.plates.enumerated().map { ($1.name, $0) })
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, count = 0
        for y in 0..<a.height {
            for x in 0..<a.width {
                let base = (y * a.width + x)
                var diff = false
                for n in names {
                    let va = ia[n].map { Int(a.samples[base * a.n + $0]) } ?? 0
                    let vb = ib[n].map { Int(b.samples[base * b.n + $0]) } ?? 0
                    if abs(va - vb) > 8 { diff = true; break }
                }
                if diff { count += 1; minX = min(minX, x); minY = min(minY, y); maxX = max(maxX, x); maxY = max(maxY, y) }
            }
        }
        guard count > 0 else { return nil }
        let s = 72 / a.dpi
        // raster rows run top-down; PDF y runs bottom-up
        let r = CGRect(x: Double(minX) * s, y: a.pageHeightPt - Double(maxY + 1) * s, width: Double(maxX - minX + 1) * s, height: Double(maxY - minY + 1) * s)
        return (r, Double(count) * 100 / Double(a.width * a.height))
    }
}
