// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics
import PrintCore

/// Background MuPDF rendering of separation rasters and composites. Main-thread API.
final class RenderCache {
    private let mu: MuDocument
    private let queue = DispatchQueue(label: "ppv.render", qos: .userInitiated)
    private var rasters: [String: SeparationRaster] = [:]
    private var rasterOrder: [String] = []
    private var composites: [String: CGImage] = [:]
    private var compositeOrder: [String] = []
    private var pending = Set<String>()
    var onUpdate: (() -> Void)?

    init(mu: MuDocument) { self.mu = mu }

    static let buckets: [Double] = [72, 108, 144, 216, 288, 432, 600]
    static func bucket(for dpi: Double) -> Double { buckets.first { $0 >= dpi } ?? buckets.last! }

    private func rkey(_ p: Int, _ d: Double) -> String { "\(p)@\(Int(d))" }

    func raster(page: Int, dpi: Double) -> SeparationRaster? {
        let k = rkey(page, dpi)
        if let r = rasters[k] { return r }
        requestRaster(page: page, dpi: dpi, then: nil)
        return nil
    }

    /// Any cached raster for the page (best dpi first).
    func anyRaster(page: Int) -> SeparationRaster? {
        rasters.values.filter { $0.page == page }.max { $0.dpi < $1.dpi }
    }

    private func requestRaster(page: Int, dpi: Double, then: ((SeparationRaster) -> Void)?) {
        let k = rkey(page, dpi)
        guard !pending.contains(k) else { return }
        pending.insert(k)
        let mu = self.mu
        queue.async {
            let r = try? mu.renderSeparations(page: page, dpi: dpi)
            DispatchQueue.main.async {
                self.pending.remove(k)
                guard let r else { return }
                self.rasters[k] = r
                self.rasterOrder.append(k)
                while self.rasterOrder.count > 16 { let old = self.rasterOrder.removeFirst(); self.rasters[old] = nil }
                then?(r)
                self.onUpdate?()
            }
        }
    }

    func composite(page: Int, dpi: Double, enabled: (String) -> Bool, tac: Double?) -> CGImage? {
        guard let r = raster(page: page, dpi: dpi) else { return nil }
        let mask = r.plates.map { enabled($0.name) }
        let ck = "\(rkey(page, dpi))|\(mask.map { $0 ? "1" : "0" }.joined())|\(tac.map { "\(Int($0))" } ?? "-")"
        if let c = composites[ck] { return c }
        guard !pending.contains(ck) else { return nil }
        pending.insert(ck)
        queue.async {
            let img = r.composite(enabled: mask, tacHighlight: tac)
            DispatchQueue.main.async {
                self.pending.remove(ck)
                guard let img else { return }
                self.composites[ck] = img
                self.compositeOrder.append(ck)
                while self.compositeOrder.count > 24 { let old = self.compositeOrder.removeFirst(); self.composites[old] = nil }
                self.onUpdate?()
            }
        }
        return nil
    }

    /// Best already-made composite for the page with the same settings (any dpi), to avoid flashing while zooming.
    func fallbackComposite(page: Int, enabled: (String) -> Bool, tac: Double?) -> CGImage? {
        for d in RenderCache.buckets.reversed() {
            guard let r = rasters[rkey(page, d)] else { continue }
            let mask = r.plates.map { enabled($0.name) }
            let ck = "\(rkey(page, d))|\(mask.map { $0 ? "1" : "0" }.joined())|\(tac.map { "\(Int($0))" } ?? "-")"
            if let c = composites[ck] { return c }
        }
        return nil
    }
}
