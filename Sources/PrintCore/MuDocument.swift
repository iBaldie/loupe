// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics
import CMuPDFShim

public struct PPVError: Error, LocalizedError, CustomStringConvertible {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
    public var description: String { message }
}

public struct Plate: Sendable, Hashable {
    public let name: String
    public let cmyk: [Float]   // 0...1
    public let rgb: [Float]    // 0...1
    public let isProcess: Bool
}

/// Swift wrapper around one MuPDF document. Thread-safe via an internal lock
/// (MuPDF contexts must not be used concurrently).
public final class MuDocument: @unchecked Sendable {
    private let handle: OpaquePointer
    private let lock = NSLock()
    public let url: URL

    public static var mupdfVersion: String { String(cString: ppv_mupdf_version()) }

    public init(url: URL) throws {
        self.url = url
        var err = [CChar](repeating: 0, count: 512)
        guard let h = ppv_open(url.path, &err, Int32(err.count)) else {
            throw PPVError("Cannot open \(url.lastPathComponent): \(String(cString: err))")
        }
        handle = h
    }

    deinit { ppv_close(handle) }

    public var pageCount: Int { lock.lock(); defer { lock.unlock() }; return Int(ppv_page_count(handle)) }

    public func analyze(hairlinePt: Double = 0.25, tacLimit: Double = 300, coverageDPI: Double = 72) throws -> DocAnalysis {
        lock.lock(); defer { lock.unlock() }
        var err = [CChar](repeating: 0, count: 512)
        guard let js = ppv_analyze_json(handle, Float(hairlinePt), Float(tacLimit), Float(coverageDPI), &err, Int32(err.count)) else {
            throw PPVError("Analysis failed: \(String(cString: err))")
        }
        defer { ppv_free(js) }
        let data = Data(bytes: js, count: strlen(js))
        do { return try JSONDecoder().decode(DocAnalysis.self, from: data) }
        catch { throw PPVError("Analysis JSON decode failed: \(error)") }
    }

    /// Raw analysis JSON as produced by the C shim.
    public func analyzeRawJSON(hairlinePt: Double = 0.25, tacLimit: Double = 300, coverageDPI: Double = 72) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        var err = [CChar](repeating: 0, count: 512)
        guard let js = ppv_analyze_json(handle, Float(hairlinePt), Float(tacLimit), Float(coverageDPI), &err, Int32(err.count)) else {
            throw PPVError("Analysis failed: \(String(cString: err))")
        }
        defer { ppv_free(js) }
        return Data(bytes: js, count: strlen(js))
    }

    public func renderSeparations(page: Int, dpi: Double) throws -> SeparationRaster {
        lock.lock(); defer { lock.unlock() }
        var plates = ppv_plates()
        var r = ppv_raster()
        var err = [CChar](repeating: 0, count: 512)
        if ppv_render_separations(handle, Int32(page), Float(dpi), &plates, &r, &err, Int32(err.count)) != 0 {
            throw PPVError("Separation render failed: \(String(cString: err))")
        }
        defer { ppv_free_raster(&r) }
        var list: [Plate] = []
        for i in 0..<Int(plates.count) {
            let i32 = Int32(i)
            list.append(Plate(name: String(cString: ppv_plate_name(&plates, i32)),
                              cmyk: (0..<4).map { ppv_plate_cmyk(&plates, i32, Int32($0)) },
                              rgb: (0..<3).map { ppv_plate_rgb(&plates, i32, Int32($0)) },
                              isProcess: ppv_plate_is_process(&plates, i32) != 0))
        }
        let count = Int(r.stride) * Int(r.height)
        let bytes = [UInt8](UnsafeBufferPointer(start: r.samples, count: count))
        return SeparationRaster(page: page, width: Int(r.width), height: Int(r.height), n: Int(r.n), samples: bytes,
                                dpi: Double(r.dpi), pageWidthPt: Double(r.page_w_pt), pageHeightPt: Double(r.page_h_pt), plates: list)
    }

    /// page == nil means all pages. Rect is PDF user space, points.
    public func setBox(page: Int?, box: BoxKind, rect: CGRect) throws {
        lock.lock(); defer { lock.unlock() }
        var err = [CChar](repeating: 0, count: 512)
        if ppv_set_box(handle, Int32(page ?? -1), box.rawValue, Float(rect.minX), Float(rect.minY), Float(rect.maxX), Float(rect.maxY), &err, Int32(err.count)) != 0 {
            throw PPVError("Set \(box.rawValue) failed: \(String(cString: err))")
        }
    }

    /// The page's effective /Rotate (0, 90, 180 or 270).
    public func rotation(page: Int) -> Int {
        lock.lock(); defer { lock.unlock() }
        return Int(ppv_page_rotation(handle, Int32(page)))
    }

    public func save(to path: String, incremental: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        var err = [CChar](repeating: 0, count: 512)
        if ppv_save(handle, path, incremental ? 1 : 0, &err, Int32(err.count)) != 0 {
            throw PPVError("Save failed: \(String(cString: err))")
        }
    }
}

/// CMYK + spot raster for one page (MediaBox), 0 = no ink, 255 = 100 %.
public final class SeparationRaster: @unchecked Sendable {
    public let page, width, height, n: Int
    public let samples: [UInt8]
    public let dpi, pageWidthPt, pageHeightPt: Double
    public let plates: [Plate]

    init(page: Int, width: Int, height: Int, n: Int, samples: [UInt8], dpi: Double, pageWidthPt: Double, pageHeightPt: Double, plates: [Plate]) {
        self.page = page; self.width = width; self.height = height; self.n = n; self.samples = samples
        self.dpi = dpi; self.pageWidthPt = pageWidthPt; self.pageHeightPt = pageHeightPt; self.plates = plates
    }

    /// Ink percentages (0...100) at a pixel.
    public func inks(x: Int, y: Int) -> [Double]? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let o = (y * width + x) * n
        return (0..<n).map { Double(samples[o + $0]) / 255.0 * 100.0 }
    }

    /// Ink percentages at a point measured in points from the MediaBox top-left.
    public func inks(atPointFromTopLeft p: CGPoint) -> [Double]? {
        let s = dpi / 72.0
        return inks(x: Int((p.x * s).rounded(.down)), y: Int((p.y * s).rounded(.down)))
    }

    /// Per-plate mean coverage (%), max TAC (%) and share of area over the limit (%).
    public func stats(tacLimit: Double) -> (coverage: [Double], tacMax: Double, overPct: Double) {
        var sums = [Double](repeating: 0, count: n)
        var tacMax = 0, over = 0
        let lim = Int(tacLimit * 255.0 / 100.0)
        samples.withUnsafeBufferPointer { buf in
            var i = 0
            for _ in 0..<(width * height) {
                var t = 0
                for k in 0..<n { let v = Int(buf[i + k]); sums[k] += Double(v); t += v }
                if t > tacMax { tacMax = t }
                if t > lim { over += 1 }
                i += n
            }
        }
        let px = Double(max(1, width * height))
        return (sums.map { $0 / px / 255.0 * 100.0 }, Double(tacMax) / 255.0 * 100.0, Double(over) / px * 100.0)
    }

    /// Composite the enabled plates to an sRGB image using a multiplicative
    /// (subtractive) ink model. Pixels whose total ink exceeds `tacHighlight`
    /// are painted bright green when non-nil.
    public func composite(enabled: [Bool], tacHighlight: Double? = nil) -> CGImage? {
        let w = width, h = height, n = self.n
        var out = [UInt8](repeating: 255, count: w * h * 4)
        let rgb = plates.map { $0.rgb.map { Double($0) } }
        let on = (0..<n).map { $0 < enabled.count ? enabled[$0] : true }
        let lim = tacHighlight.map { Int($0 * 255.0 / 100.0) } ?? Int.max
        samples.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                var si = 0, di = 0
                for _ in 0..<(w * h) {
                    var r = 1.0, g = 1.0, b = 1.0
                    var t = 0
                    for k in 0..<n {
                        let v = Int(src[si + k]); t += v
                        if v == 0 || !on[k] { continue }
                        let a = Double(v) / 255.0
                        r *= 1 - a * (1 - rgb[k][0]); g *= 1 - a * (1 - rgb[k][1]); b *= 1 - a * (1 - rgb[k][2])
                    }
                    if t > lim { r = r * 0.35; g = g * 0.35 + 0.65 * 0.9; b = b * 0.35 } // tint over-limit areas green, keep detail
                    dst[di] = UInt8(max(0, min(255, r * 255))); dst[di + 1] = UInt8(max(0, min(255, g * 255))); dst[di + 2] = UInt8(max(0, min(255, b * 255)))
                    dst[di + 3] = 255
                    si += n; di += 4
                }
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
