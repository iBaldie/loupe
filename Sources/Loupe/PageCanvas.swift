// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import SwiftUI
import AppKit
import PDFKit
import PrintCore

/// SwiftUI wrapper around an NSScrollView (native pinch / smooth magnification)
/// hosting the page canvas.
struct CanvasView: NSViewRepresentable {
    let model: ViewerModel

    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSScrollView()
        sv.contentView = CenteringClipView()
        sv.hasVerticalScroller = true
        sv.hasHorizontalScroller = true
        sv.autohidesScrollers = true
        sv.allowsMagnification = true
        sv.minMagnification = 0.1
        sv.maxMagnification = 32
        sv.drawsBackground = true
        sv.backgroundColor = .underPageBackgroundColor
        sv.scrollerStyle = .overlay
        let canvas = PageCanvasView(model: model)
        sv.documentView = canvas
        canvas.scrollView = sv
        context.coordinator.canvas = canvas
        model.requestHandler = { [weak canvas] r in canvas?.handle(r) }
        NotificationCenter.default.addObserver(canvas, selector: #selector(PageCanvasView.magnificationChanged), name: NSScrollView.didEndLiveMagnifyNotification, object: sv)
        NotificationCenter.default.addObserver(canvas, selector: #selector(PageCanvasView.scrolled), name: NSView.boundsDidChangeNotification, object: sv.contentView)
        sv.contentView.postsBoundsChangedNotifications = true
        DispatchQueue.main.async { canvas.relayout(); canvas.handle(model.initialZoom) }
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        guard let c = context.coordinator.canvas else { return }
        // touch observed properties so SwiftUI re-invokes us when they change
        let sig = "\(model.displayMode.rawValue)|\(model.outputPreview)|\(model.plateEnabled)|\(model.tacOverlay)|\(model.settings.tacLimit)|\(model.showBoxes)|\(model.showBoxMeasurements)|\(model.visibleBoxes.count)|\(model.overrides.count)|\(model.editCount)|\(model.editBoxes)|\(model.dragBox.rawValue)|\(model.currentPage)|\(model.pageCount)|\(model.simulatedHover.map { "\($0.page)" } ?? "")|\(String(describing: model.overrides))|\(model.showCallasHits)|\(model.callasReport?.allHits.count ?? 0)|\(model.callasFocus ?? "")|\(model.edit.inline)|\(model.edit.selected.map { "\($0.page):\($0.object.i):\($0.object.rect)" } ?? "")|\(model.edit.objects.count)|\(model.edit.liveObjects.count)|\(model.edit.livePDF.map { ObjectIdentifier($0).hashValue } ?? 0)|\(model.edit.dragging.map { "\($0.index):\($0.dx):\($0.dy)" } ?? "")|\(model.edit.textEditing.map { "\($0.object.i)" } ?? "")|\(model.edit.extra.map { "\($0.i):\($0.rect)" })|\(model.edit.resizing.map { "\($0.sx):\($0.sy)" } ?? "")|\(model.edit.marquee.map { "\($0.rect)" } ?? "")"
        if sig != c.lastSignature {
            let layoutChanged = c.lastLayoutSig != "\(model.displayMode.rawValue)|\(model.pageCount)|\(model.displayMode == .single ? model.currentPage : -1)"
            c.lastSignature = sig
            if layoutChanged {
                let wasEmpty = c.pageRects.isEmpty
                c.relayout()
                if wasEmpty && !c.pageRects.isEmpty { DispatchQueue.main.async { c.handle(model.initialZoom) } }
            }
            c.needsDisplay = true
            c.updateReadoutFromSimulation()
            c.syncTextEditor()
            DispatchQueue.main.async { c.publishSelectionFrame() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { weak var canvas: PageCanvasView? }
}

final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        guard let doc = documentView else { return r }
        if r.width > doc.frame.width { r.origin.x = (doc.frame.width - r.width) / 2 }
        if r.height > doc.frame.height { r.origin.y = (doc.frame.height - r.height) / 2 }
        return r
    }
}

final class PageCanvasView: NSView, NSTextFieldDelegate {
    let model: ViewerModel
    weak var scrollView: NSScrollView?
    var lastSignature = ""
    var lastLayoutSig = ""
    private(set) var pageRects: [Int: CGRect] = [:]
    private var tracking: NSTrackingArea?
    private var crosshair: (page: Int, pt: CGPoint)?
    private var drag: DragState?
    private var suppressScrollSync = false
    private var objDrag: (page: Int, object: PageObject, start: CGPoint)?
    private var ghosts: [String: CGImage] = [:]
    private var resizeDrag: (page: Int, handle: PageObjects.Handle, box: CGRect, start: CGPoint)?
    private var marqueeDrag: (page: Int, start: CGPoint, adding: Bool, base: [PageObject])?
    private var textField: NSTextField?

    nonisolated(unsafe) static var firstDrawLogged = false
    static let margin: CGFloat = 28
    static let gap: CGFloat = 22

    struct DragState { var page: Int; var kind: BoxKind; var start: CGRect; var startPt: CGPoint; var edges: Edges }
    struct Edges: OptionSet { let rawValue: Int; static let left = Edges(rawValue: 1), right = Edges(rawValue: 2), bottom = Edges(rawValue: 4), top = Edges(rawValue: 8); static let move: Edges = [.left, .right, .bottom, .top] }

    init(model: ViewerModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    var mag: CGFloat { scrollView?.magnification ?? 1 }

    // MARK: layout
    func displaySize(_ i: Int) -> CGSize {
        guard let p = model.pdf.page(at: i) else { return CGSize(width: 612, height: 792) }
        let b = p.bounds(for: .mediaBox)
        return (p.rotation % 180 == 0) ? b.size : CGSize(width: b.height, height: b.width)
    }

    func relayout() {
        let rlStart = CFAbsoluteTimeGetCurrent()
        defer { if Timing.enabled { Timing.mark(String(format: "relayout (%d pages) took %.1f ms", model.pageCount, (CFAbsoluteTimeGetCurrent() - rlStart) * 1000)) } }
        let n = model.pageCount
        lastLayoutSig = "\(model.displayMode.rawValue)|\(n)|\(model.displayMode == .single ? model.currentPage : -1)"
        var rows: [[Int]] = []
        switch model.displayMode {
        case .single: rows = n > 0 ? [[min(model.currentPage, n - 1)]] : []
        case .continuous: rows = (0..<n).map { [$0] }
        case .spreads: rows = stride(from: 0, to: n, by: 2).map { Array($0..<min($0 + 2, n)) }
        case .spreadsCover: rows = n > 0 ? [[0]] + stride(from: 1, to: n, by: 2).map { Array($0..<min($0 + 2, n)) } : []
        }
        var rects: [Int: CGRect] = [:]
        let rowWidths = rows.map { r in r.map { displaySize($0).width }.reduce(0, +) + CGFloat(max(0, r.count - 1)) * 2 }
        let maxW = rowWidths.max() ?? 0
        var y = Self.margin
        for (ri, r) in rows.enumerated() {
            var x = Self.margin + (maxW - rowWidths[ri]) / 2
            // in cover mode a single right-hand page sits right of the spine
            if model.displayMode == .spreadsCover && ri == 0 && maxW > rowWidths[ri] { x = Self.margin + maxW / 2 }
            let h = r.map { displaySize($0).height }.max() ?? 0
            for i in r { let s = displaySize(i); rects[i] = CGRect(x: x, y: y + (h - s.height) / 2, width: s.width, height: s.height); x += s.width + 2 }
            y += h + Self.gap
        }
        pageRects = rects
        let size = CGSize(width: maxW + 2 * Self.margin, height: max(y - Self.gap + Self.margin, 100))
        setFrameSize(size)
        needsDisplay = true
    }

    // MARK: requests
    func handle(_ r: CanvasRequest) {
        guard let sv = scrollView else { return }
        let clip = sv.contentView.bounds.size.applying(CGAffineTransform(scaleX: mag, y: mag))
        switch r {
        case .fitPage, .fitWidth:
            let rows = visiblePageGroup()
            let w = rows.map { pageRects[$0]?.width ?? 0 }.reduce(0, +) + 2 * Self.margin
            let h = (rows.compactMap { pageRects[$0]?.height }.max() ?? 1) + 2 * Self.margin
            let m = r == .fitWidth ? clip.width / w : min(clip.width / w, clip.height / h)
            setMag(m, centerOn: model.currentPage)
        case .actual: setMag(1, centerOn: model.currentPage)
        case .magnify(let m): setMag(m, centerOn: nil)
        case .scrollToPage(let p):
            if model.displayMode == .single { relayout() }
            scrollTo(page: p)
        case .focus: window?.makeFirstResponder(self)
        }
    }

    private func visiblePageGroup() -> [Int] {
        guard let r = pageRects[model.currentPage] else { return [model.currentPage] }
        return pageRects.filter { abs($0.value.minY - r.minY) < 1 || abs($0.value.midY - r.midY) < 1 }.map(\.key)
    }

    private func setMag(_ m: Double, centerOn page: Int?) {
        guard let sv = scrollView else { return }
        let m = max(sv.minMagnification, min(sv.maxMagnification, m))
        let center: CGPoint
        if let p = page, let r = pageRects[p] { center = CGPoint(x: r.midX, y: r.midY) }
        else { let b = sv.contentView.bounds; center = CGPoint(x: b.midX, y: b.midY) }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.allowsImplicitAnimation = true
            sv.animator().setMagnification(m, centeredAt: center)
        } completionHandler: { [weak self] in self?.magnificationChanged() }
        model.magnification = m
    }

    func scrollTo(page: Int) {
        guard let sv = scrollView, let r = pageRects[page] else { return }
        suppressScrollSync = true
        let b = sv.contentView.bounds
        let target = NSPoint(x: max(0, r.midX - b.width / 2), y: max(0, r.minY - Self.margin / 2))
        if LaunchOptions.shared.automation {
            sv.contentView.setBoundsOrigin(target); sv.reflectScrolledClipView(sv.contentView)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.suppressScrollSync = false }
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            sv.contentView.animator().setBoundsOrigin(target)
        } completionHandler: { [weak self] in
            sv.reflectScrolledClipView(sv.contentView); self?.suppressScrollSync = false
        }
    }

    @objc func magnificationChanged() {
        model.magnification = mag
        needsDisplay = true
        publishSelectionFrame()
    }

    @objc func scrolled() {
        publishSelectionFrame()
        guard !suppressScrollSync, !LaunchOptions.shared.automation, model.displayMode != .single, let sv = scrollView else { return }
        let b = sv.contentView.bounds
        // the page with the largest visible area wins; ties go to the lower page number
        var best: Int? = nil
        var bestArea: CGFloat = 0
        for (i, r) in pageRects {
            let x = r.intersection(b)
            let area: CGFloat = x.isNull ? 0 : x.width * x.height
            if area > bestArea || (area == bestArea && area > 0 && i < (best ?? Int.max)) { best = i; bestArea = area }
        }
        if let best, best != model.currentPage, !(visiblePageGroup().contains(best) && visiblePageGroup().contains(model.currentPage)) { model.currentPage = best }
    }
    private func dist(_ r: CGRect, _ p: CGPoint) -> CGFloat { r.contains(p) ? 0 : hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY)) }

    // MARK: geometry
    /// PDF user space (points) -> view coordinates.
    func userToView(_ i: Int) -> CGAffineTransform {
        guard let p = model.pdf.page(at: i), let r = pageRects[i] else { return .identity }
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: r.minX, ty: r.maxY)
        return p.transform(for: .mediaBox).concatenating(flip)
    }

    func page(at p: CGPoint) -> Int? { pageRects.first { $0.value.contains(p) }?.key }

    // MARK: drawing
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let drawStart = CFAbsoluteTimeGetCurrent()
        defer {
            if Timing.enabled {
                if !Self.firstDrawLogged, !pageRects.isEmpty { Self.firstDrawLogged = true; Timing.mark("FIRST PAGE DRAWN") }
                let ms = (CFAbsoluteTimeGetCurrent() - drawStart) * 1000
                if ms > 30 { Timing.mark(String(format: "draw() took %.0f ms", ms)) }
            }
        }
        model.cache?.onUpdate = { [weak self] in self?.needsDisplay = true; if self?.model.simulatedHover != nil { self?.updateReadoutFromSimulation() } }
        NSColor.underPageBackgroundColor.setFill()
        dirtyRect.fill()
        let dpiWanted = RenderCache.bucket(for: 72 * Double(mag) * Double(window?.backingScaleFactor ?? 2))
        let tac = model.tacOverlay ? model.settings.tacLimit : nil
        for (i, r) in pageRects where r.insetBy(dx: -20, dy: -20).intersects(dirtyRect) {
            // shadowed white sheet
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 2 / mag), blur: 10 / mag, color: NSColor.black.withAlphaComponent(0.35).cgColor)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(r)
            ctx.restoreGState()

            var drewComposite = false
            let live = model.edit.livePDF
            if model.outputPreview, live == nil, let cache = model.cache {
                let img = cache.composite(page: i, dpi: dpiWanted, enabled: model.isEnabled, tac: tac)
                    ?? cache.fallbackComposite(page: i, enabled: model.isEnabled, tac: tac)
                if let img {
                    ctx.saveGState()
                    ctx.interpolationQuality = .high
                    ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(img, in: CGRect(origin: .zero, size: r.size))
                    ctx.restoreGState()
                    drewComposite = true
                }
            }
            if !drewComposite, let page = live?.page(at: i) ?? model.pdf.page(at: i) {
                ctx.saveGState()
                ctx.clip(to: r)
                ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
                page.draw(with: .mediaBox, to: ctx)
                ctx.restoreGState()
            }
            if model.showBoxes { drawBoxes(ctx, page: i) }
            if model.showCallasHits { drawCallasHits(ctx, page: i) }
            if model.edit.inline { drawPick(ctx, page: i) }
        }
        if let c = crosshair, let r = pageRects[c.page] { drawCrosshair(ctx, CGPoint(x: r.minX + c.pt.x, y: r.minY + c.pt.y)) }
    }

    private func drawBoxes(_ ctx: CGContext, page i: Int) {
        let t = userToView(i)
        let lw = 1.25 / mag
        for k in BoxKind.allCases.reversed() where model.visibleBoxes.contains(k) {
            let br = model.box(page: i, k).applying(t)
            let (cr, cg, cb) = k.rgb
            let color = CGColor(srgbRed: cr, green: cg, blue: cb, alpha: 1)
            ctx.saveGState()
            ctx.setStrokeColor(color)
            ctx.setLineWidth(k == model.dragBox && model.editBoxes ? lw * 1.8 : lw)
            if k == .crop || k == .art { ctx.setLineDash(phase: 0, lengths: [5 / mag, 3 / mag]) }
            ctx.stroke(br)
            ctx.restoreGState()
            if model.editBoxes && k == model.dragBox { drawHandles(ctx, br, color) }
        }
        // labels for the current page only, stacked in the top-left corner to stay legible
        guard model.showBoxMeasurements else { return }
        guard i == model.currentPage || model.displayMode == .single else { return }
        var y: CGFloat = 0
        for k in [BoxKind.trim, .bleed, .media, .crop, .art] where model.visibleBoxes.contains(k) {
            let b = model.box(page: i, k)
            let br = b.applying(t)
            let text = "\(k.label)  \(mm(b.width)) × \(mm(b.height)) mm"
            let font = NSFont.systemFont(ofSize: 10 / mag, weight: .semibold)
            let (cr, cg, cb) = k.rgb
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
            let s = NSAttributedString(string: text, attributes: attrs)
            let sz = s.size()
            guard let pr = pageRects[i] else { continue }
            let origin = CGPoint(x: pr.minX + 6 / mag, y: pr.minY + 6 / mag + y)
            _ = br
            let pill = CGRect(x: origin.x, y: origin.y, width: sz.width + 10 / mag, height: sz.height + 4 / mag)
            let path = NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2)
            NSColor(srgbRed: cr, green: cg, blue: cb, alpha: 0.92).setFill()
            path.fill()
            s.draw(at: CGPoint(x: pill.minX + 5 / mag, y: pill.minY + 2 / mag))
            y += pill.height + 4 / mag
        }
    }


    private func drawCallasHits(_ ctx: CGContext, page i: Int) {
        guard let report = model.callasReport else { return }
        let t = userToView(i)
        let lw = 1.4 / mag
        let focus = model.callasFocus
        for f in report.findings {
            let isFocus = focus == f.id
            let dim = focus != nil && !isFocus
            let color: CGColor
            switch f.severity {
            case .error: color = CGColor(srgbRed: 0.86, green: 0.15, blue: 0.15, alpha: 0.95)
            case .warning: color = CGColor(srgbRed: 0.90, green: 0.55, blue: 0.05, alpha: 0.95)
            case .info: color = CGColor(srgbRed: 0.15, green: 0.40, blue: 0.90, alpha: 0.90)
            case .ok: color = CGColor(srgbRed: 0.15, green: 0.65, blue: 0.30, alpha: 0.90)
            }
            for hit in f.hits where (hit.page ?? (i + 1)) == i + 1 {
                guard var r = hit.rect, r.width > 0 || r.height > 0 else { continue }
                if r.width < 4 { r = r.insetBy(dx: -2, dy: 0) }
                if r.height < 4 { r = r.insetBy(dx: 0, dy: -2) }
                let vr = r.applying(t)
                ctx.saveGState()
                ctx.setFillColor(color.copy(alpha: isFocus ? 0.30 : (dim ? 0.06 : 0.16))!)
                ctx.fill(vr)
                ctx.setStrokeColor(color.copy(alpha: dim ? 0.4 : 0.95)!)
                ctx.setLineWidth(isFocus ? lw * 2 : lw)
                ctx.setLineDash(phase: 0, lengths: [4 / mag, 2.5 / mag])
                ctx.stroke(vr)
                ctx.restoreGState()
            }
        }
    }

    var hoverObject: (page: Int, object: PageObject)?

    private func drawPick(_ ctx: CGContext, page i: Int) {
        if model.edit.objects[i] == nil { let u = model.url; DispatchQueue.main.async { [weak self] in self?.model.edit.loadObjects(url: u, page: i) } }
        let t = userToView(i)
        let em = model.edit
        func viewRect(_ o: PageObject) -> CGRect { viewRectOf(o.rect, t) }
        func outline(_ r: CGRect, _ color: NSColor, _ fill: Double, _ w: CGFloat, dashed: Bool = false) {
            ctx.saveGState()
            ctx.setFillColor(color.withAlphaComponent(fill).cgColor); ctx.fill(r)
            ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(w / mag)
            if dashed { ctx.setLineDash(phase: 0, lengths: [4 / mag, 3 / mag]) }
            ctx.stroke(r)
            ctx.restoreGState()
        }
        let selectedIDs = Set(em.selection.map(\.i))
        if let h = hoverObject, h.page == i, !selectedIDs.contains(h.object.i), em.dragging == nil, em.resizing == nil, em.marquee == nil {
            outline(viewRect(h.object), .systemTeal, 0.06, 1.2, dashed: true)
        }
        // marquee being dragged: the box, and what it would select
        if let mq = em.marquee, mq.page == i {
            for o in PageObjects.pick(em.currentObjects(page: i) ?? [], in: mq.rect) { outline(viewRect(o), .systemBlue, 0.10, 1.0) }
            let r = mq.rect.applying(t)
            ctx.saveGState()
            ctx.setFillColor(NSColor.systemBlue.withAlphaComponent(0.08).cgColor); ctx.fill(r)
            ctx.setStrokeColor(NSColor.systemBlue.cgColor); ctx.setLineWidth(1 / mag); ctx.setLineDash(phase: 0, lengths: [5 / mag, 3 / mag]); ctx.stroke(r)
            ctx.restoreGState()
            return
        }
        guard let s = em.selected, s.page == i else { return }
        let sel = em.selection
        if em.textEditing?.object.i == s.object.i { return }
        let d = em.dragging.flatMap { $0.page == i ? $0 : nil }
        let rz = em.resizing.flatMap { $0.page == i ? $0 : nil }
        if d != nil || rz != nil {
            // mid-drag / mid-resize: dim each object where it was, draw a ghost of it where it is going
            for o in sel where o.movable {
                let from = viewRect(o)
                let target: PageObject
                if let d { target = o.offset(dx: d.dx, dy: d.dy) } else if let rz { target = PageObjects.scaled(o, sx: rz.sx, sy: rz.sy, ax: rz.ax, ay: rz.ay) } else { target = o }
                let to = viewRect(target)
                ctx.saveGState()
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.55).cgColor); ctx.fill(from.insetBy(dx: -1 / mag, dy: -1 / mag))
                ctx.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.5).cgColor); ctx.setLineWidth(1 / mag); ctx.setLineDash(phase: 0, lengths: [3 / mag, 3 / mag]); ctx.stroke(from)
                ctx.restoreGState()
                if let g = ghostImage(page: i, object: o, viewRect: from) {
                    ctx.saveGState()
                    ctx.setAlpha(0.9)
                    ctx.setBlendMode(.multiply)   // the snapshot's paper-white background disappears; the object shows
                    ctx.translateBy(x: to.minX, y: to.maxY); ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(g, in: CGRect(origin: .zero, size: to.size))
                    ctx.restoreGState()
                }
                outline(to, .systemBlue, 0.0, sel.count > 1 ? 1.0 : 1.6)
            }
            if let box = em.selectionBox(page: i) {
                let vb = box.applying(t)
                if sel.count > 1 { outline(vb, .systemBlue, 0, 1.2, dashed: true) }
                drawHandles(ctx, vb, NSColor.systemBlue.cgColor)
                if let rz { drawSizeLabel(ctx, vb, box: box, sx: rz.sx, sy: rz.sy) }
            }
            return
        }
        for o in sel { outline(viewRect(o), .systemBlue, 0.07, sel.count > 1 ? 1.2 : 1.6) }
        if let box = em.selectionBox(page: i) {
            let vb = sel.count > 1 ? box.applying(t) : viewRect(s.object)
            if sel.count > 1 { outline(vb, .systemBlue, 0, 1.2, dashed: true) }
            if sel.contains(where: \.movable) { drawHandles(ctx, vb, NSColor.systemBlue.cgColor) }
        }
    }

    private func viewRectOf(_ rect: CGRect, _ t: CGAffineTransform) -> CGRect {
        var r = rect
        if r.width < 3 { r = r.insetBy(dx: -1.5, dy: 0) }
        if r.height < 3 { r = r.insetBy(dx: 0, dy: -1.5) }
        return r.applying(t)
    }

    /// "62.3 × 40.1 mm · 120 %" next to a box being resized.
    private func drawSizeLabel(_ ctx: CGContext, _ vb: CGRect, box: CGRect, sx: Double, sy: Double) {
        let text = String(format: "%.1f × %.1f mm · %@", box.width * ptToMM, box.height * ptToMM, PageObjects.scaleWords(sx: sx, sy: sy))
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11 / mag, weight: .medium), .foregroundColor: NSColor.white]
        let a = NSAttributedString(string: text, attributes: attrs)
        let sz = a.size()
        let pad = 5 / mag
        let r = CGRect(x: vb.midX - sz.width / 2 - pad, y: vb.maxY + 8 / mag, width: sz.width + pad * 2, height: sz.height + pad)
        ctx.saveGState()
        ctx.setFillColor(NSColor.systemBlue.cgColor)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 4 / mag, cornerHeight: 4 / mag, transform: nil)); ctx.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: isFlipped)
        a.draw(at: CGPoint(x: r.minX + pad, y: r.minY + pad / 2))
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    /// The resize handle (if any) under a view point, on the current selection's box.
    private func handle(at p: CGPoint, page i: Int) -> PageObjects.Handle? {
        let em = model.edit
        guard em.inline, em.textEditing == nil, let s = em.selected, s.page == i, em.selection.contains(where: \.movable),
              let box = em.isMultiSelection ? em.selectionBox(page: i) : s.object.rect else { return nil }
        let t = userToView(i)
        let vb = em.isMultiSelection ? box.applying(t) : viewRectOf(box, t)
        let tol = 7 / mag
        let vpts: [(PageObjects.Handle, CGPoint)] = PageObjects.Handle.allCases.map { h in
            // view space is flipped relative to PDF space: map the handle's PDF corner through the transform
            (h, h.point(in: box).applying(t))
        }
        _ = vb
        return vpts.first { hypot($0.1.x - p.x, $0.1.y - p.y) <= tol }?.0
    }

    private func resizeCursor(_ h: PageObjects.Handle) -> NSCursor {
        switch h {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        default: return .crosshair
        }
    }

    /// A picture of one object's area, taken from the page as it is drawn now.
    private func ghostImage(page i: Int, object o: PageObject, viewRect vr: CGRect) -> CGImage? {
        let key = "\(i):\(o.i):\(o.rect):\(mag)"
        if let g = ghosts[key] { return g }
        guard let page = model.edit.livePDF?.page(at: i) ?? model.pdf.page(at: i), let pr = pageRects[i] else { return nil }
        let scale = min(4, max(1, mag * (window?.backingScaleFactor ?? 2)))
        let w = max(1, Int(vr.width * scale)), h = max(1, Int(vr.height * scale))
        guard w * h < 40_000_000, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // view (flipped) -> bitmap: bitmap y up, origin at the rect's bottom-left in view terms
        c.scaleBy(x: scale, y: scale)
        c.translateBy(x: -vr.minX, y: vr.maxY)
        c.scaleBy(x: 1, y: -1)
        c.translateBy(x: pr.minX, y: pr.maxY); c.scaleBy(x: 1, y: -1)
        page.draw(with: .mediaBox, to: c)
        guard let img = c.makeImage() else { return nil }
        if ghosts.count > 40 { ghosts.removeAll() }
        ghosts[key] = img
        return img
    }

    private func drawHandles(_ ctx: CGContext, _ r: CGRect, _ c: CGColor) {
        let s = 7 / mag
        let pts = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY),
                   CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY)]
        for p in pts {
            let h = CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
            ctx.setFillColor(NSColor.white.cgColor); ctx.fillEllipse(in: h)
            ctx.setStrokeColor(c); ctx.setLineWidth(1.5 / mag); ctx.strokeEllipse(in: h)
        }
    }

    private func drawCrosshair(_ ctx: CGContext, _ p: CGPoint) {
        let s = 9 / mag
        ctx.saveGState()
        for (w, col) in [(3.0 / mag, NSColor.white.cgColor), (1.2 / mag, NSColor.systemPink.cgColor)] {
            ctx.setLineWidth(w); ctx.setStrokeColor(col)
            ctx.strokeLineSegments(between: [CGPoint(x: p.x - s, y: p.y), CGPoint(x: p.x - s / 3, y: p.y), CGPoint(x: p.x + s / 3, y: p.y), CGPoint(x: p.x + s, y: p.y),
                                             CGPoint(x: p.x, y: p.y - s), CGPoint(x: p.x, y: p.y - s / 3), CGPoint(x: p.x, y: p.y + s / 3), CGPoint(x: p.x, y: p.y + s)])
            ctx.strokeEllipse(in: CGRect(x: p.x - s / 3, y: p.y - s / 3, width: 2 * s / 3, height: 2 * s / 3))
        }
        ctx.restoreGState()
    }

    // MARK: mouse
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        tracking = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(tracking!)
    }

    override func mouseMoved(with e: NSEvent) {
        if model.simulatedHover != nil || LaunchOptions.shared.automation { return } // automation pins the readout point
        let p = convert(e.locationInWindow, from: nil)
        updateReadout(at: p)
        if model.edit.inline {
            if let i = page(at: p), let objs = model.edit.currentObjects(page: i) {
                let o = PageObjects.pickTopmost(objs, at: p.applying(userToView(i).inverted()))
                if o?.i != hoverObject?.object.i || hoverObject?.page != i { hoverObject = o.map { (i, $0) }; needsDisplay = true }
                if let h = handle(at: p, page: i) { resizeCursor(h).set() }
                else if let o, model.edit.selected?.page == i, model.edit.selection.contains(where: { $0.i == o.i }), o.movable { NSCursor.openHand.set() }
                else if o != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
            } else if hoverObject != nil { hoverObject = nil; needsDisplay = true }
            return
        }
        if model.editBoxes, let i = page(at: p) ?? nearestPage(p) { cursor(for: edges(at: p, page: i)).set() }
    }

    override func mouseExited(with event: NSEvent) { if model.simulatedHover == nil { model.readout = nil; crosshair = nil; needsDisplay = true } }

    private func nearestPage(_ p: CGPoint) -> Int? { pageRects.min { dist($0.value, p) < dist($1.value, p) }?.key }

    func updateReadoutFromSimulation() {
        guard let h = model.simulatedHover, let r = pageRects[h.page] else { return }
        updateReadout(at: CGPoint(x: r.minX + h.pt.x, y: r.minY + h.pt.y), persistent: true)
    }

    func updateReadout(at p: CGPoint, persistent: Bool = false) {
        guard let i = page(at: p), let r = pageRects[i], let cache = model.cache else {
            if !persistent { model.readout = nil; if crosshair != nil { crosshair = nil; needsDisplay = true } }
            return
        }
        let local = CGPoint(x: p.x - r.minX, y: p.y - r.minY)
        if persistent { crosshair = (i, local); needsDisplay = true }
        guard let raster = cache.raster(page: i, dpi: 144) ?? cache.anyRaster(page: i), let inks = raster.inks(atPointFromTopLeft: local) else {
            if persistent { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.updateReadoutFromSimulation() } }
            return
        }
        let vals = zip(raster.plates, inks).map { (name: $0.0.name, value: $0.1) }
        model.readout = Readout(page: i, mmFromTopLeft: CGPoint(x: local.x * ptToMM, y: local.y * ptToMM), values: vals, tac: inks.reduce(0, +))
    }

    private func edges(at p: CGPoint, page i: Int) -> Edges {
        guard model.editBoxes else { return [] }
        let inv = userToView(i).inverted()
        let u = p.applying(inv)
        let r = model.box(page: i, model.dragBox)
        let tol = 7 / mag
        var e: Edges = []
        let inY = u.y > r.minY - tol && u.y < r.maxY + tol, inX = u.x > r.minX - tol && u.x < r.maxX + tol
        if abs(u.x - r.minX) < tol && inY { e.insert(.left) }
        if abs(u.x - r.maxX) < tol && inY { e.insert(.right) }
        if abs(u.y - r.minY) < tol && inX { e.insert(.bottom) }
        if abs(u.y - r.maxY) < tol && inX { e.insert(.top) }
        if e.isEmpty && r.contains(u) { return .move }
        return e
    }

    private func cursor(for e: Edges) -> NSCursor {
        if e == .move { return .openHand }
        if e.contains(.left) || e.contains(.right) { return e.contains(.top) || e.contains(.bottom) ? .crosshair : .resizeLeftRight }
        if e.contains(.top) || e.contains(.bottom) { return .resizeUpDown }
        return .arrow
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(e.locationInWindow, from: nil)
        if model.edit.inline {
            if model.edit.textEditing != nil { commitTextEdit() }
            guard let i = page(at: p) else { model.edit.selected = nil; needsDisplay = true; return }
            if i != model.currentPage { model.currentPage = i }
            if model.edit.objects[i] == nil { model.edit.loadObjects(url: model.url, page: i); return }
            let u = p.applying(userToView(i).inverted())
            let em = model.edit
            // 1. a resize handle of the selection
            if let h = handle(at: p, page: i), let box = em.isMultiSelection ? em.selectionBox(page: i) : em.selected?.object.rect {
                resizeDrag = (i, h, box, u)
                resizeCursor(h).set()
                return
            }
            let shift = e.modifierFlags.contains(.shift)
            let objs = em.currentObjects(page: i) ?? []
            let hit = PageObjects.pickTopmost(objs, at: u)
            // 2. Shift-click adds or removes an object; Shift-drag on empty page adds a marquee's objects
            if shift {
                if hit != nil { em.toggle(page: i, at: u); needsDisplay = true; return }
                marqueeDrag = (i, u, true, em.selected?.page == i ? em.selection : [])
                return
            }
            let before = em.selected?.object.i
            // 3. a click inside the selection keeps it (so an object under another one can still be dragged)
            let inside = em.selection.contains { $0.rect.insetBy(dx: -2, dy: -2).contains(u) } && em.selected?.page == i
            if inside { em.refreshSelection() }
            else if hit != nil { em.pick(page: i, at: u) }
            else {
                // 4. empty page: start a marquee
                em.selected = nil
                marqueeDrag = (i, u, false, [])
                needsDisplay = true
                return
            }
            if let s = em.selected {
                if e.clickCount >= 2, !em.isMultiSelection, s.object.canEditText { beginTextEdit(); return }
                if em.selection.contains(where: \.movable) { objDrag = (i, s.object, u); if before == s.object.i { NSCursor.closedHand.set() } }
            }
            needsDisplay = true
            return
        }
        guard model.editBoxes, let i = page(at: p) ?? nearestPage(p) else { return }
        let ed = edges(at: p, page: i)
        guard !ed.isEmpty else { return }
        if i != model.currentPage { model.currentPage = i }
        drag = DragState(page: i, kind: model.dragBox, start: model.box(page: i, model.dragBox), startPt: p.applying(userToView(i).inverted()), edges: ed)
        if ed == .move { NSCursor.closedHand.set() }
    }

    override func mouseDragged(with e: NSEvent) {
        if let rd = resizeDrag {
            let u = convert(e.locationInWindow, from: nil).applying(userToView(rd.page).inverted())
            let r = PageObjects.resize(rd.box, handle: rd.handle, dx: u.x - rd.start.x, dy: u.y - rd.start.y, proportional: e.modifierFlags.contains(.shift))
            model.edit.resizing = (rd.page, r.sx, r.sy, r.ax, r.ay)
            needsDisplay = true
            return
        }
        if let md = marqueeDrag {
            let u = convert(e.locationInWindow, from: nil).applying(userToView(md.page).inverted())
            let r = CGRect(x: min(u.x, md.start.x), y: min(u.y, md.start.y), width: abs(u.x - md.start.x), height: abs(u.y - md.start.y))
            if r.width * mag > 3 || r.height * mag > 3 { model.edit.marquee = (md.page, r) }
            needsDisplay = true
            return
        }
        if let od = objDrag {
            let u = convert(e.locationInWindow, from: nil).applying(userToView(od.page).inverted())
            var dx = u.x - od.start.x, dy = u.y - od.start.y
            if e.modifierFlags.contains(.shift) { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } } // constrain to one axis
            if model.edit.dragging == nil && hypot(dx, dy) * mag < 3 { return }                     // ignore tiny jitter on a click
            NSCursor.closedHand.set()
            model.edit.dragging = (od.page, od.object.i, dx, dy)
            needsDisplay = true
            return
        }
        guard let d = drag else { return }
        let p = convert(e.locationInWindow, from: nil)
        let u = p.applying(userToView(d.page).inverted())
        var dx = u.x - d.startPt.x, dy = u.y - d.startPt.y
        if e.modifierFlags.contains(.shift) { // snap to 0.5 mm
            let s = 0.5 / ptToMM; dx = (dx / s).rounded() * s; dy = (dy / s).rounded() * s
        }
        var r = d.start
        var x0 = r.minX, y0 = r.minY, x1 = r.maxX, y1 = r.maxY
        if d.edges == .move { x0 += dx; x1 += dx; y0 += dy; y1 += dy }
        else {
            if d.edges.contains(.left) { x0 += dx }
            if d.edges.contains(.right) { x1 += dx }
            if d.edges.contains(.bottom) { y0 += dy }
            if d.edges.contains(.top) { y1 += dy }
        }
        r = CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
        model.setBox(page: d.page, d.kind, r)
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        if resizeDrag != nil {
            resizeDrag = nil
            if let r = model.edit.resizing {
                model.edit.resizing = nil
                model.edit.scaleSelection(sx: r.sx, sy: r.sy, ax: r.ax, ay: r.ay)
            }
            needsDisplay = true
            return
        }
        if let md = marqueeDrag {
            marqueeDrag = nil
            if let mq = model.edit.marquee {
                model.edit.marquee = nil
                var picked = PageObjects.pick(model.edit.currentObjects(page: md.page) ?? [], in: mq.rect)
                if md.adding { picked = md.base + picked.filter { p in !md.base.contains { $0.i == p.i } } }
                model.edit.select(page: md.page, objects: picked)
            }
            needsDisplay = true
            return
        }
        if let od = objDrag {
            objDrag = nil
            if let d = model.edit.dragging {
                model.edit.dragging = nil
                _ = od
                if hypot(d.dx, d.dy) > 0.2 { model.edit.moveSelection(dx: d.dx, dy: d.dy) }
                NSCursor.openHand.set()
            }
            needsDisplay = true
            return
        }
        if drag != nil { drag = nil; model.boxMessage = "\(model.dragBox.rawValue) edited by dragging (unsaved)." }
    }

    override func magnify(with event: NSEvent) { super.magnify(with: event); model.magnification = mag; model.rememberZoom("custom", magnification: mag) }

    // MARK: inline edit: keys, in-place text editor, floating bar anchor
    override func keyDown(with e: NSEvent) {
        guard model.edit.inline else { super.keyDown(with: e); return }
        let big = e.modifierFlags.contains(.shift) ? 10.0 : 1.0
        switch e.keyCode {
        case 53: escape()                                                  // Esc
        case 36, 76: if model.edit.selected?.object.canEditText == true { beginTextEdit() } // Return: edit text
        case 123: nudge(-big, 0)
        case 124: nudge(big, 0)
        case 125: nudge(0, -big)
        case 126: nudge(0, big)
        default: super.keyDown(with: e)
        }
    }
    override func cancelOperation(_ sender: Any?) { escape() }

    /// Esc: end text editing, then clear the selection, then leave edit mode.
    func escape() {
        if model.edit.textEditing != nil { cancelTextEdit() }
        else if model.edit.colourPopover != nil { model.edit.colourPopover = nil }
        else if model.edit.selected != nil { model.edit.selected = nil; needsDisplay = true }
        else if model.edit.inline { model.setInlineEdit(false) }
    }

    private func nudge(_ dx: Double, _ dy: Double) {
        guard model.edit.selection.contains(where: \.movable) else { NSSound.beep(); return }
        model.edit.moveSelection(dx: dx, dy: dy)
    }

    func beginTextEdit() {
        guard let s = model.edit.selected, s.object.canEditText else { return }
        model.edit.textDraft = model.edit.currentText(page: s.page, object: s.object)
        model.edit.textEditing = s
        syncTextEditor()
    }

    /// Shows, moves or removes the text field that edits a text object where it sits on the page.
    func syncTextEditor() {
        guard let te = model.edit.textEditing, pageRects[te.page] != nil else {
            if let f = textField { textField = nil; f.removeFromSuperview(); window?.makeFirstResponder(self) }
            return
        }
        let vr = te.object.rect.applying(userToView(te.page))
        let fontSize = max(6, vr.height * 0.78)
        let f: NSTextField
        if let tf = textField { f = tf } else {
            f = NSTextField(string: model.edit.textDraft)
            f.delegate = self
            f.isBezeled = false
            f.isBordered = false
            f.focusRingType = .none
            f.backgroundColor = .white
            f.textColor = .black
            f.drawsBackground = true
            f.wantsLayer = true
            f.layer?.borderColor = NSColor.systemBlue.cgColor
            f.layer?.cornerRadius = 2
            f.cell?.isScrollable = true
            f.setAccessibilityLabel("Edit text")
            addSubview(f)
            textField = f
        }
        f.font = NSFont.systemFont(ofSize: fontSize)
        f.layer?.borderWidth = 1.5 / mag
        // opaque, and a little larger than the text it replaces, so the original line doesn't show through
        let w = max(vr.width + fontSize * 2, 120 / mag)
        let h = max(vr.height + 6 / mag, fontSize * 1.4)
        f.frame = CGRect(x: vr.minX - 4 / mag, y: vr.midY - h / 2, width: w, height: h)
        if f.stringValue != model.edit.textDraft { f.stringValue = model.edit.textDraft }
        if window?.firstResponder !== f.currentEditor() {
            window?.makeFirstResponder(f)
            f.currentEditor()?.selectAll(nil)
        }
        needsDisplay = true
    }

    func controlTextDidChange(_ n: Notification) { if let f = textField { model.edit.textDraft = f.stringValue } }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { commitTextEdit(); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { cancelTextEdit(); return true }
        return false
    }

    func commitTextEdit() {
        guard let te = model.edit.textEditing else { return }
        let text = textField?.stringValue ?? model.edit.textDraft
        model.edit.textEditing = nil
        syncTextEditor()
        if text.trimmingCharacters(in: .whitespaces).isEmpty { model.edit.error = "Text can't be empty. To remove text, use Find & Replace."; return }
        model.edit.setText(page: te.page, object: te.object, to: text)
    }

    func cancelTextEdit() {
        model.edit.textEditing = nil
        syncTextEditor()
    }

    /// Tells the floating colour bar where the selection is, in the canvas view's top-left coordinates.
    func publishSelectionFrame() {
        var frame: CGRect? = nil
        if model.edit.inline, let s = model.edit.selected, let sv = scrollView, pageRects[s.page] != nil,
           let box = model.edit.selectionBox(page: s.page) {
            let vr = box.applying(userToView(s.page))
            let r = sv.convert(vr, from: self)
            frame = CGRect(x: r.minX, y: sv.isFlipped ? r.minY : sv.bounds.height - r.maxY, width: r.width, height: r.height)
        }
        if frame != model.edit.selectionFrame { model.edit.selectionFrame = frame }
    }
}
