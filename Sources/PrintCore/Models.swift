// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics

/// Points to millimetres.
public let ptToMM = 25.4 / 72.0

public enum BoxKind: String, CaseIterable, Codable, Sendable {
    case media = "MediaBox", crop = "CropBox", bleed = "BleedBox", trim = "TrimBox", art = "ArtBox"

    public var label: String {
        switch self {
        case .media: return "Media"
        case .crop: return "Crop"
        case .bleed: return "Bleed"
        case .trim: return "Trim"
        case .art: return "Art"
        }
    }

    /// Display colour (sRGB components), distinct per box, roughly following Acrobat's conventions.
    public var rgb: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .media: return (0.20, 0.45, 1.00)   // blue
        case .crop: return (0.55, 0.55, 0.55)    // grey
        case .bleed: return (1.00, 0.10, 0.10)   // red
        case .trim: return (0.05, 0.75, 0.15)    // green
        case .art: return (0.85, 0.35, 1.00)     // purple
        }
    }
}

public struct PDFXInfo: Codable, Sendable { public var version: String; public var conformance: String; public var source: String }

public struct OutputIntentInfo: Codable, Sendable {
    public var subtype, identifier, condition, info, registry: String
    public var hasProfile: Bool
    public var profileComponents: Int
}

public struct BoxInfo: Codable, Sendable {
    public var rect: [Double]
    public var explicit: Bool
    public var cgRect: CGRect { CGRect(x: rect[0], y: rect[1], width: rect[2] - rect[0], height: rect[3] - rect[1]) }
}

public struct FontInfo: Codable, Sendable, Hashable {
    public var resource, name, type: String
    public var embedded, subset: Bool
    public var encoding: String
    public var object: Int
    public var status: String {
        if !embedded { return "MISSING (not embedded)" }
        return subset ? "Embedded subset" : "Embedded (full)"
    }
}

public struct ImageInfo: Codable, Sendable {
    public var index, width, height, bpc, components: Int
    public var colorSpace: String
    public var isMask, hasSoftMask: Bool
    public var widthPt, heightPt, ppiX, ppiY: Double
    public var bbox: [Double]
    public var effectivePPI: Double { min(ppiX, ppiY) }
}

public struct HairlineInfo: Codable, Sendable { public var kind: String; public var width: Double; public var bbox: [Double] }

public struct RichBlackInfo: Codable, Sendable {
    public var kind: String
    public var cmyk: [Double]
    public var spot: Double
    public var size: Double
    public var bbox: [Double]
}

public struct PlateCoverage: Codable, Sendable {
    public var name: String
    public var process: Bool
    public var coverage: Double
    public var max: Double
    public var cmyk: [Double]
}

public struct PageAnalysis: Codable, Sendable {
    public var page, rotate: Int
    public var boxes: [String: BoxInfo]
    public var fonts: [FontInfo]
    public var images: [ImageInfo]
    public var imageCount: Int
    public var hairlines: [HairlineInfo]
    public var hairlineCount: Int
    public var richBlack: [RichBlackInfo]
    public var richBlackCount: Int
    public var overprintFill, overprintStroke: Int
    public var plates: [PlateCoverage]
    public var tacMax, tacOverPct: Double

    public func box(_ k: BoxKind) -> BoxInfo? { boxes[k.rawValue] }
}

public struct SpotInfo: Codable, Sendable {
    public var name, colorSpace, alternate: String
    public var cmyk: [Double]
    public var rgb: [Double]
    public var pages: [Int]
}

public struct DocAnalysis: Codable, Sendable {
    public var mupdf, pdfVersion: String
    public var pageCount: Int
    public var hairlineLimit, tacLimit, coverageDpi: Double
    public var creator, producer: String
    public var pdfx: PDFXInfo
    public var outputIntents: [OutputIntentInfo]
    public var pages: [PageAnalysis]
    public var spots: [SpotInfo]

    /// Unique fonts across the document (by object number, falling back to name).
    public var uniqueFonts: [FontInfo] {
        var seen = Set<String>(); var out: [FontInfo] = []
        for p in pages { for f in p.fonts { let key = f.object > 0 ? "#\(f.object)" : f.name; if seen.insert(key).inserted { out.append(f) } } }
        return out
    }
}

public func mm(_ pt: Double) -> String { String(format: "%.2f", pt * ptToMM) }
public func fmt(_ v: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", v) }
