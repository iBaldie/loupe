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
        DispatchQueue.main.async { canvas.relayout(); canvas.handle(.fitPage) }
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        guard let c = context.coordinator.canvas else { return }
        // touch observed properties so SwiftUI re-invokes us when they change
        let sig = "\(model.displayMode.rawValue)|\(model.outputPreview)|\(model.plateEnabled)|\(model.tacOverlay)|\(model.settings.tacLimit)|\(model.showBoxes)|\(model.showBoxMeasurements)|\(model.visibleBoxes.count)|\(model.overrides.count)|\(model.editCount)|\(model.editBoxes)|\(model.dragBox.rawValue)|\(model.currentPage)|\(model.pageCount)|\(model.simulatedHover.map { "\($0.page)" } ?? "")|\(String(describing: model.overrides))|\(model.showCallasHits)|\(model.callasReport?.allHits.count ?? 0)|\(model.callasFocus ?? "")|\(model.edit.picking)|\(model.edit.selected.map { "\($0.page):\($0.object.i)" } ?? "")|\(model.edit.objects.count)"
        if sig != c.lastSignature {
            let layoutChanged = c.lastLayoutSig != "\(model.displayMode.rawValue)|\(model.pageCount)|\(model.displayMode == .single ? model.currentPage : -1)"
            c.lastSignature = sig
            if layoutChanged {
                let wasEmpty = c.pageRects.isEmpty
                c.relayout()
                if wasEmpty && !c.pageRects.isEmpty { DispatchQueue.main.async { c.handle(.fitPage) } }
            }
            c.needsDisplay = true
            c.updateReadoutFromSimulation()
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

final class PageCanvasView: NSView {
    let model: ViewerModel
    weak var scrollView: NSScrollView?
    var lastSignature = ""
    var lastLayoutSig = ""
    private(set) var pageRects: [Int: CGRect] = [:]
    private var tracking: NSTrackingArea?
    private var crosshair: (page: Int, pt: CGPoint)?
    private var drag: DragState?
    private var suppressScrollSync = false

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
    }

    @objc func scrolled() {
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
            if model.outputPreview, let cache = model.cache {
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
            if !drewComposite, let page = model.pdf.page(at: i) {
                ctx.saveGState()
                ctx.clip(to: r)
                ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
                page.draw(with: .mediaBox, to: ctx)
                ctx.restoreGState()
            }
            if model.showBoxes { drawBoxes(ctx, page: i) }
            if model.showCallasHits { drawCallasHits(ctx, page: i) }
            if model.edit.picking { drawPick(ctx, page: i) }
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
        func outline(_ o: PageObject, _ color: NSColor, _ fill: Double, _ w: CGFloat) {
            var r = o.rect
            if r.width < 3 { r = r.insetBy(dx: -1.5, dy: 0) }
            if r.height < 3 { r = r.insetBy(dx: 0, dy: -1.5) }
            let vr = r.applying(t)
            ctx.saveGState()
            ctx.setFillColor(color.withAlphaComponent(fill).cgColor); ctx.fill(vr)
            ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(w / mag); ctx.stroke(vr)
            ctx.restoreGState()
        }
        if let h = hoverObject, h.page == i, h.object.i != model.edit.selected?.object.i { outline(h.object, .systemTeal, 0.10, 1.2) }
        if let s = model.edit.selected, s.page == i { outline(s.object, .systemBlue, 0.18, 2.2) }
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
        if model.edit.picking, let i = page(at: p), let objs = model.edit.objects[i] {
            let o = PageObjects.pick(objs, at: p.applying(userToView(i).inverted()))
            if o?.i != hoverObject?.object.i || hoverObject?.page != i { hoverObject = o.map { (i, $0) }; needsDisplay = true }
            NSCursor.pointingHand.set()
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
        if model.edit.picking {
            guard let i = page(at: p) else { model.edit.selected = nil; needsDisplay = true; return }
            if i != model.currentPage { model.currentPage = i }
            if model.edit.objects[i] == nil { model.edit.loadObjects(url: model.url, page: i); return }
            model.edit.pick(page: i, at: p.applying(userToView(i).inverted()))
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
        if drag != nil { drag = nil; model.boxMessage = "\(model.dragBox.rawValue) edited by dragging (unsaved)." }
    }

    override func magnify(with event: NSEvent) { super.magnify(with: event); model.magnification = mag }
}
