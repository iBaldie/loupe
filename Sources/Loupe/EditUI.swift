// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers
import PrintCore

/// Editing: a list of operations that is replayed from the ORIGINAL file into a new file on every change
/// (the live view), on "Before / after" and on "Save As…". The open document is never modified.
@MainActor @Observable
final class EditModel {
    /// The session: edits plus undo/redo (PrintCore.EditHistory, covered by the self-test).
    private(set) var history = EditHistory()
    var ops: [EditOp] { history.ops }
    var busy = false
    var error: String?
    var outcomes: [EditOutcome] = []
    var savedTo: URL?
    /// The edits as they were when last saved (to `savedTo`); differs from `ops` while there are unsaved edits.
    var savedOps: [EditOp] = []
    var hasUnsavedEdits: Bool { hasOps && ops != savedOps }

    // inline edit mode (pencil in the toolbar)
    var inline = false
    var objects: [Int: [PageObject]] = [:]          // listed from the original file (indices every edit refers to)
    var loadingObjects = Set<Int>()
    /// The primary selection (the floating bar describes it). More objects on the same page can be added (`extra`).
    var selected: (page: Int, object: PageObject)? {
        didSet { if selected == nil || selected?.page != oldValue?.page { extra = [] } }
    }
    /// Objects added with Shift-click or a marquee (same page as `selected`).
    var extra: [PageObject] = []
    var selection: [PageObject] { selected.map { [$0.object] + extra } ?? [] }
    var isMultiSelection: Bool { selected != nil && !extra.isEmpty }
    /// A resize in progress, about a page-space anchor (drawn as a preview; one edit on mouse-up).
    var resizing: (page: Int, sx: Double, sy: Double, ax: Double, ay: Double)?
    /// A marquee being dragged (PDF space of `page`).
    var marquee: (page: Int, rect: CGRect)?
    var textEditing: (page: Int, object: PageObject)?
    /// The page as edited so far (nil = no edits; the canvas then draws the original).
    var livePDF: PDFDocument?
    var liveObjects: [Int: [PageObject]] = [:]
    var liveBusy = false
    /// The selection's rectangle in the canvas's own (SwiftUI, top-left) coordinates, for the floating bar.
    var selectionFrame: CGRect?
    /// A move in progress (drawn as a ghost; committed as one edit on mouse-up).
    var dragging: (page: Int, index: Int, dx: Double, dy: Double)?
    /// Text typed into the in-place editor so far (automation can preset it).
    var textDraft = ""
    var colourPopover: ColourTarget?
    var tool: EditTool?
    enum ColourTarget: String, Identifiable { case fill, stroke; var id: String { rawValue } }
    enum EditTool: String, Identifiable { case swap, convert, replace, list; var id: String { rawValue } }

    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }
    var undoName: String? { history.undoName }
    var redoName: String? { history.redoName }

    // before/after
    var previewURL: URL?
    var diff: EditDiff?
    var showCompare = false
    var compareBefore: NSImage?
    var compareAfter: NSImage?
    var comparePage = 0

    // form state, remembered between launches (see EditForms)
    var swapFrom = ColourDraft(kind: .spot) { didSet { persist() } }
    var swapTo = ColourDraft(kind: .spot, spotName: "New Spot", values: [0, 100, 0, 0]) { didSet { persist() } }
    var swapThisPage = false { didSet { persist() } }
    var convKeepSpots = true { didSet { persist() } }
    var convNeutralK = true { didSet { persist() } }
    var convImages = true { didSet { persist() } }
    var convThisPage = false { didSet { persist() } }
    var findText = ""
    var replaceText = ""
    var keepInPlace = true { didSet { persist() } }
    var textThisPage = false { didSet { persist() } }
    var recolourStroke = false
    /// The colour last chosen in the floating bar (fill and stroke are remembered separately).
    var recolourTo = ColourDraft(kind: .cmyk, values: [0, 100, 100, 0]) { didSet { persist() } }
    var strokeTo = ColourDraft(kind: .cmyk, values: [0, 0, 0, 100]) { didSet { persist() } }

    @ObservationIgnored var original: URL?
    @ObservationIgnored private var restoring = false
    @ObservationIgnored private var liveVersion = 0
    @ObservationIgnored private(set) var liveURL: URL?
    @ObservationIgnored private var tempDir: URL = FileManager.default.temporaryDirectory.appendingPathComponent("loupe-edit-\(UUID().uuidString)", isDirectory: true)

    init() { restoreForms() }

    var hasOps: Bool { !ops.isEmpty }

    // MARK: remembered form state
    struct EditForms: Codable {
        var swapFrom: ColourDraft?, swapTo: ColourDraft?, swapThisPage: Bool?
        var convKeepSpots: Bool?, convNeutralK: Bool?, convImages: Bool?, convThisPage: Bool?
        var keepInPlace: Bool?, textThisPage: Bool?, fill: ColourDraft?, stroke: ColourDraft?
    }
    private func restoreForms() {
        guard let f = LoupePrefs.decode(EditForms.self, LoupePrefs.Key.editForms) else { return }
        restoring = true; defer { restoring = false }
        if let v = f.swapFrom { swapFrom = v }; if let v = f.swapTo { swapTo = v }; if let v = f.swapThisPage { swapThisPage = v }
        if let v = f.convKeepSpots { convKeepSpots = v }; if let v = f.convNeutralK { convNeutralK = v }
        if let v = f.convImages { convImages = v }; if let v = f.convThisPage { convThisPage = v }
        if let v = f.keepInPlace { keepInPlace = v }; if let v = f.textThisPage { textThisPage = v }
        if let v = f.fill { recolourTo = v }; if let v = f.stroke { strokeTo = v }
    }
    @ObservationIgnored var persistSuspended = false
    private func persist() {
        guard !restoring, !persistSuspended else { return }
        LoupePrefs.encode(EditForms(swapFrom: swapFrom, swapTo: swapTo, swapThisPage: swapThisPage, convKeepSpots: convKeepSpots,
                                    convNeutralK: convNeutralK, convImages: convImages, convThisPage: convThisPage,
                                    keepInPlace: keepInPlace, textThisPage: textThisPage, fill: recolourTo, stroke: strokeTo),
                          LoupePrefs.Key.editForms)
    }

    // MARK: session changes (all undoable)
    func commit(_ newOps: [EditOp], _ name: String) {
        if history.commit(newOps, name) { changed() }
    }
    func undo() {
        textEditing = nil
        if history.undo() { changed() }
    }
    func redo() {
        textEditing = nil
        if history.redo() { changed() }
    }
    private func changed() { outcomes = []; invalidatePreview(); regenerate() }

    func add(_ op: EditOp) { commit(ops + [op], EditModel.name(for: op)) }
    func remove(at i: Int) { guard ops.indices.contains(i) else { return }; var o = ops; o.remove(at: i); commit(o, "Remove Edit") }
    func clear() { commit([], "Clear Edits") }
    func invalidatePreview() { previewURL = nil; diff = nil; error = nil }

    static func name(for op: EditOp) -> String {
        switch op {
        case .moveObject: "Move"
        case .recolourObject: "Colour Change"
        case .setText: "Text Edit"
        case .scaleObject: "Resize"
        case .replaceText: "Replace Text"
        case .swapColour: "Swap Colour"
        case .convertToCMYK: "Convert to CMYK"
        }
    }

    // MARK: inline actions on the selection
    /// Moves an object; consecutive moves of the same object merge into one edit (one undo step per drag or nudge).
    func move(page: Int, object o: PageObject, dx: Double, dy: Double) {
        guard o.movable, abs(dx) > 0.01 || abs(dy) > 0.01 else { return }
        commit(EditHistory.addingMove(ops, page: page, index: o.i, dx: dx, dy: dy, label: o.label), "Move")
        if let s = selected, s.page == page, s.object.i == o.i { selected = (page, s.object.offset(dx: dx, dy: dy)) }
    }

    func recolour(page: Int, object o: PageObject, stroke: Bool, to c: ColourSpec) {
        commit(EditHistory.addingRecolour(ops, page: page, index: o.i, stroke: stroke, to: c, label: o.label), stroke ? "Stroke Colour" : "Fill Colour")
    }

    // MARK: multi-selection (Shift-click, marquee) and resize
    /// Moves every movable selected object by the same amount: one undo step.
    func moveSelection(dx: Double, dy: Double) {
        guard let s = selected, abs(dx) > 0.01 || abs(dy) > 0.01 else { return }
        let objs = selection.filter(\.movable)
        guard !objs.isEmpty else { return }
        commit(EditHistory.addingMoves(ops, page: s.page, objects: objs.map { ($0.i, $0.label) }, dx: dx, dy: dy),
               objs.count > 1 ? "Move \(objs.count) Objects" : "Move")
        let moved = Set(objs.map(\.i))
        let keep = extra.map { moved.contains($0.i) ? $0.offset(dx: dx, dy: dy) : $0 }
        selected = (s.page, moved.contains(s.object.i) ? s.object.offset(dx: dx, dy: dy) : s.object)
        extra = keep
    }

    /// Resizes every movable selected object about one page-space anchor: one undo step.
    func scaleSelection(sx: Double, sy: Double, ax: Double, ay: Double) {
        guard let s = selected else { return }
        let objs = selection.filter(\.movable)
        guard !objs.isEmpty, abs(sx - 1) > 1e-4 || abs(sy - 1) > 1e-4 else { return }
        commit(EditHistory.addingScale(ops, page: s.page, objects: objs.map { ($0.i, $0.label) }, sx: sx, sy: sy, ax: ax, ay: ay),
               objs.count > 1 ? "Resize \(objs.count) Objects" : "Resize")
        let moved = Set(objs.map(\.i))
        func f(_ o: PageObject) -> PageObject { moved.contains(o.i) ? PageObjects.scaled(o, sx: sx, sy: sy, ax: ax, ay: ay) : o }
        let keep = extra.map(f)
        selected = (s.page, f(s.object))
        extra = keep
    }

    /// Fill or stroke of every selected object that has one: one undo step.
    func recolourSelection(stroke: Bool, to c: ColourSpec) {
        guard let s = selected else { return }
        let objs = selection.filter { $0.canRecolour && (stroke ? ($0.hasStroke || $0.kind == "text") : ($0.hasFill || $0.kind == "text")) }
        guard !objs.isEmpty else { return }
        if objs.count == 1 { recolour(page: s.page, object: objs[0], stroke: stroke, to: c); return }
        commit(EditHistory.addingRecolours(ops, page: s.page, objects: objs.map { ($0.i, $0.label) }, stroke: stroke, to: c),
               stroke ? "Stroke Colour (\(objs.count))" : "Fill Colour (\(objs.count))")
    }

    /// Selects exactly these objects (marquee).
    func select(page: Int, objects objs: [PageObject]) {
        guard let first = objs.first else { selected = nil; return }
        selected = (page, first)
        extra = Array(objs.dropFirst())
        recolourStroke = first.kind == "stroke"
    }

    /// Shift-click: adds the object under the point to the selection, or takes it out again.
    func toggle(page: Int, at p: CGPoint) {
        guard let objs = currentObjects(page: page), let o = PageObjects.pickTopmost(objs, at: p) else { return }
        guard let s = selected, s.page == page else { selected = (page, o); return }
        if s.object.i == o.i {
            if let next = extra.first { let rest = Array(extra.dropFirst()); selected = (page, next); extra = rest } else { selected = nil }
        } else if let k = extra.firstIndex(where: { $0.i == o.i }) {
            extra.remove(at: k)
        } else {
            extra.append(o)
        }
    }

    /// The box around the selection, as it is drawn now (with a drag or resize in progress applied).
    func selectionBox(page: Int) -> CGRect? {
        guard let s = selected, s.page == page else { return nil }
        var objs = selection
        if let d = dragging, d.page == page { objs = objs.map { $0.movable ? $0.offset(dx: d.dx, dy: d.dy) : $0 } }
        if let r = resizing, r.page == page { objs = objs.map { $0.movable ? PageObjects.scaled($0, sx: r.sx, sy: r.sy, ax: r.ax, ay: r.ay) : $0 } }
        return PageObjects.union(objs)
    }

    func setText(page: Int, object o: PageObject, to text: String) {
        guard o.canEditText else { return }
        commit(EditHistory.addingText(ops, page: page, index: o.i, text: text, original: originalText(page: page, object: o)), "Text Edit")
    }

    /// The text an object shows now (after any earlier inline text edit of it).
    func currentText(page: Int, object o: PageObject) -> String {
        for op in ops.reversed() { if case .setText(let p, let i, let t, _) = op, p == page, i == o.i { return t } }
        return originalText(page: page, object: o)
    }
    func originalText(page: Int, object o: PageObject) -> String { objects[page]?.first { $0.i == o.i }?.text ?? o.text ?? "" }

    // MARK: objects (hit testing)
    func loadObjects(url: URL, page: Int) {
        guard objects[page] == nil, !loadingObjects.contains(page) else { return }
        loadingObjects.insert(page)
        Task.detached(priority: .userInitiated) {
            let r = Result { try PageObjects.list(url: url, page: page) }
            await MainActor.run {
                self.loadingObjects.remove(page)
                switch r {
                case .success(let o): self.objects[page] = o
                case .failure(let e): self.error = "\(e)"; self.objects[page] = []
                }
            }
        }
    }

    /// Objects as they are now: listed from the live file when its objects still line up with the original's,
    /// otherwise the original positions plus any moves. Indices are always the original's.
    func currentObjects(page: Int) -> [PageObject]? {
        guard let orig = objects[page] else { return nil }
        guard hasOps else { return orig }
        if let live = liveObjects[page], live.count == orig.count { return live }
        if liveObjects[page] == nil { loadLiveObjects(page: page) }
        return EditHistory.placed(orig, ops: ops, page: page)
    }

    private func loadLiveObjects(page: Int) {
        guard let u = liveURL, !loadingObjects.contains(-1 - page) else { return }
        loadingObjects.insert(-1 - page)
        let v = liveVersion
        Task.detached(priority: .userInitiated) {
            let r = try? PageObjects.list(url: u, page: page)
            await MainActor.run {
                self.loadingObjects.remove(-1 - page)
                guard v == self.liveVersion else { return }
                self.liveObjects[page] = r ?? []
                self.refreshSelection()
            }
        }
    }

    /// `p` in PDF user space of `page`. The topmost object under the point.
    func pick(page: Int, at p: CGPoint) {
        guard let objs = currentObjects(page: page) else { return }
        if let o = (inline ? PageObjects.pickTopmost(objs, at: p) : PageObjects.pick(objs, at: p)) {
            selected = (page, o)
            extra = []
            recolourStroke = o.kind == "stroke"
        } else { selected = nil }
    }

    func refreshSelection() {
        guard let s = selected, let objs = currentObjects(page: s.page) else { return }
        let keep = extra.map { e in objs.first(where: { $0.i == e.i }) ?? e }
        if let o = objs.first(where: { $0.i == s.object.i }) { selected = (s.page, o) }
        extra = keep
    }

    func addRecolourForSelection() {
        guard selected != nil, let c = try? (recolourStroke ? strokeTo : recolourTo).spec() else { return }
        recolourSelection(stroke: recolourStroke, to: c)
    }

    // MARK: live view
    /// Replays the session into a temporary file and shows it. A failing edit is taken back off (and explained).
    func regenerate() {
        liveVersion += 1
        let v = liveVersion
        liveObjects = [:]
        guard hasOps, let original else { livePDF = nil; liveURL = nil; liveBusy = false; refreshSelection(); return }
        liveBusy = true
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let out = tempDir.appendingPathComponent("live-\(v).pdf")
        let ops = self.ops
        Task.detached(priority: .userInitiated) {
            let r = Result { try EditSession.apply(original: original, ops: ops, to: out) }
            let doc = (try? r.get()) != nil ? PDFDocument(url: out) : nil
            await MainActor.run {
                guard v == self.liveVersion else { try? FileManager.default.removeItem(at: out); return }
                self.liveBusy = false
                switch r {
                case .success(let oc):
                    if let old = self.liveURL, old != out { try? FileManager.default.removeItem(at: old) }
                    self.outcomes = oc; self.liveURL = out; self.livePDF = doc
                    self.refreshSelection()
                case .failure(let e):
                    self.error = "\(e)"
                    // take the failing change back off so the view and the session agree
                    if self.history.revertLast() { self.regenerateKeepingError() }
                }
            }
        }
    }
    private func regenerateKeepingError() { let e = error; regenerate(); error = e }

    /// Applies the ops to a temporary copy and computes the before/after diff; shows the compare sheet.
    func preview(original: URL, focusPage: Int, show: Bool = true) {
        guard !busy, hasOps else { return }
        busy = true; error = nil
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let out = tempDir.appendingPathComponent(original.deletingPathExtension().lastPathComponent + " (preview \(UUID().uuidString.prefix(6))).pdf")
        let ops = self.ops
        Task.detached(priority: .userInitiated) {
            let r = Result { () throws -> ([EditOutcome], EditDiff) in
                let oc = try EditSession.apply(original: original, ops: ops, to: out)
                return (oc, try EditDiff.compute(before: original, after: out))
            }
            await MainActor.run {
                self.busy = false
                switch r {
                case .success(let (oc, d)):
                    self.outcomes = oc; self.diff = d; self.previewURL = out
                    self.comparePage = d.pages.first?.page ?? focusPage
                    self.renderCompare(original: original)
                    if show { self.showCompare = true }
                case .failure(let e): self.error = "\(e)"
                }
            }
        }
    }

    func renderCompare(original: URL) {
        guard let after = previewURL ?? savedTo else { return }
        let i = comparePage
        let box = diff?.pages.first { $0.page == i }?.bbox
        compareBefore = Self.thumb(original, page: i, highlight: box)
        compareAfter = Self.thumb(after, page: i, highlight: box)
    }

    static func thumb(_ url: URL, page: Int, highlight: CGRect?) -> NSImage? {
        guard let doc = PDFDocument(url: url), let p = doc.page(at: page) else { return nil }
        let b = p.bounds(for: .mediaBox)
        let scale = min(520 / b.width, 520 / b.height)
        let size = NSSize(width: b.width * scale, height: b.height * scale)
        let img = NSImage(size: size)
        img.lockFocus()
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(origin: .zero, size: size))
            ctx.saveGState(); ctx.scaleBy(x: scale, y: scale); ctx.translateBy(x: -b.minX, y: -b.minY)
            p.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
            if let h = highlight {
                let r = CGRect(x: (h.minX - b.minX) * scale, y: (h.minY - b.minY) * scale, width: h.width * scale, height: h.height * scale).insetBy(dx: -3, dy: -3)
                ctx.setStrokeColor(NSColor.systemPink.cgColor); ctx.setLineWidth(2); ctx.setLineDash(phase: 0, lengths: [6, 3]); ctx.stroke(r)
            }
        }
        img.unlockFocus()
        return img
    }

    func suggestedName(_ original: URL) -> String { original.deletingPathExtension().lastPathComponent + " edited.pdf" }

    func chooseSaveLocation(_ original: URL) -> URL? {
        let p = NSSavePanel()
        p.allowedContentTypes = [.pdf]
        p.nameFieldStringValue = suggestedName(original)
        p.directoryURL = original.deletingLastPathComponent()
        p.canCreateDirectories = true
        p.message = "Saves the edited PDF as a new file. The original is not changed."
        p.prompt = "Save"
        return p.runModal() == .OK ? p.url : nil
    }

    func save(original: URL, to out: URL, done: @escaping @MainActor (URL?) -> Void) {
        guard !busy, hasOps else { return }
        if original.standardizedFileURL.resolvingSymlinksInPath() == out.standardizedFileURL.resolvingSymlinksInPath() {
            error = "Choose a different file name: the original PDF is never overwritten."
            done(nil); return
        }
        busy = true; error = nil
        let ops = self.ops
        Task.detached(priority: .userInitiated) {
            let r = Result { try EditSession.apply(original: original, ops: ops, to: out) }
            await MainActor.run {
                self.busy = false
                switch r {
                case .success(let oc): self.outcomes = oc; self.savedTo = out; self.savedOps = ops; done(out)
                case .failure(let e): self.error = "\(e)"; done(nil)
                }
            }
        }
    }

    var fontNotes: [String] { outcomes.flatMap(\.fontsAdded) }
}

/// Editable colour in the inspector.
struct ColourDraft: Equatable, Codable {
    enum Kind: String, CaseIterable, Identifiable, Codable { case spot = "Spot", cmyk = "CMYK", rgb = "RGB", gray = "Gray"; var id: String { rawValue } }
    var kind: Kind
    var spotName = ""
    var tint: Double = 100
    var values: [Double] = [0, 0, 0, 100]   // CMYK % / RGB 0–255 / gray %; spot: alternate CMYK %

    func spec() throws -> ColourSpec {
        switch kind {
        case .spot:
            let n = spotName.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty else { throw PPVError("Give the spot colour a name") }
            return .spot(name: n, tint: tint, alternate: Array(values.prefix(4)))
        case .cmyk: return .cmyk(values[0], values[1], values[2], values[3])
        case .rgb: return .rgb(values[0], values[1], values[2])
        case .gray: return .gray(values[0])
        }
    }
}

struct ColourDraftEditor: View {
    @Binding var draft: ColourDraft
    var spots: [SpotInfo] = []
    var matchOnly = false     // "from" side of a swap: a spot is chosen by name only
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("", selection: $draft.kind) { ForEach(ColourDraft.Kind.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
                .onChange(of: draft.kind) { _, k in
                    switch k {
                    case .rgb: if draft.values.count < 3 || draft.values.prefix(3).allSatisfy({ $0 <= 100 }) { draft.values = [255, 0, 0, 0] }
                    case .gray: draft.values = [100, 0, 0, 0]
                    case .cmyk, .spot: if draft.values.prefix(3).contains(where: { $0 > 100 }) { draft.values = [0, 0, 0, 100] }
                    }
                }
            switch draft.kind {
            case .spot:
                HStack {
                    if !spots.isEmpty {
                        Menu {
                            ForEach(spots, id: \.name) { s in
                                Button(s.name) { draft.spotName = s.name; if s.cmyk.count == 4 { draft.values = s.cmyk.map { ($0 * 100).rounded() } } }
                            }
                        } label: { Image(systemName: "list.bullet") }.menuStyle(.borderlessButton).frame(width: 30).help("Spot colours in this document")
                    }
                    TextField("Spot name", text: $draft.spotName).textFieldStyle(.roundedBorder)
                }
                if !matchOnly {
                    HStack(spacing: 4) { Text("Alternate").font(.caption).foregroundStyle(.secondary); numFields(4, max: 100, labels: ["C", "M", "Y", "K"]) }
                }
            case .cmyk: numFields(4, max: 100, labels: ["C", "M", "Y", "K"])
            case .rgb: numFields(3, max: 255, labels: ["R", "G", "B"])
            case .gray: numFields(1, max: 100, labels: ["K %"])
            }
            if let s = try? draft.spec() {
                HStack(spacing: 6) {
                    let c = s.previewRGB
                    RoundedRectangle(cornerRadius: 3).fill(Color(red: c.0, green: c.1, blue: c.2)).frame(width: 18, height: 12)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.separator))
                    Text(s.label).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func numFields(_ n: Int, max: Double, labels: [String]) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<n, id: \.self) { i in
                HStack(spacing: 2) {
                    Text(labels[i]).font(.caption2).foregroundStyle(.secondary)
                    TextField(labels[i], value: Binding(get: { draft.values[safe: i] ?? 0 },
                                                       set: { v in while draft.values.count <= i { draft.values.append(0) }; draft.values[i] = Swift.max(0, Swift.min(max, v)) }),
                              format: .number.precision(.fractionLength(0...1)))
                        .textFieldStyle(.roundedBorder).frame(width: 46)
                }
            }
        }
    }
}

// MARK: - Document-wide tools (formerly the Edit tab), shown as sheets from the edit bar's "Document" menu

struct EditToolSheet: View {
    let model: ViewerModel
    let tool: EditModel.EditTool
    @Environment(\.dismiss) private var dismiss
    private var e: EditModel { model.edit }

    var body: some View {
        @Bindable var em = model.edit
        VStack(alignment: .leading, spacing: 12) {
            switch tool {
            case .swap:
                Label("Swap colour (whole document)", systemImage: "arrow.left.arrow.right").font(.title3.weight(.semibold))
                Text("From").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ColourDraftEditor(draft: $em.swapFrom, spots: model.analysis?.spots ?? [], matchOnly: true)
                Text("To").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ColourDraftEditor(draft: $em.swapTo, spots: model.analysis?.spots ?? [])
                Toggle("This page only", isOn: $em.swapThisPage)
                footer("Swap") { addSwap() }.disabled((try? e.swapFrom.spec()) == nil || (try? e.swapTo.spec()) == nil)
            case .convert:
                Label("Convert to CMYK", systemImage: "drop.halffull").font(.title3.weight(.semibold))
                Toggle("Keep spot colours", isOn: $em.convKeepSpots)
                Toggle("Neutral greys and black → K only", isOn: $em.convNeutralK)
                Toggle("Convert RGB images too", isOn: $em.convImages)
                Toggle("This page only", isOn: $em.convThisPage)
                if let oi = model.analysis?.outputIntents.first { Text("Uses the output intent: \(oi.identifier)").font(.caption).foregroundStyle(.secondary) }
                else { Text("No output intent: uses the default CMYK profile.").font(.caption).foregroundStyle(.secondary) }
                footer("Convert") { e.add(.convertToCMYK(page: e.convThisPage ? model.currentPage : nil, keepSpots: e.convKeepSpots, neutralToK: e.convNeutralK, images: e.convImages)) }
            case .replace:
                Label("Find & replace text", systemImage: "character.cursor.ibeam").font(.title3.weight(.semibold))
                TextField("Find", text: $em.findText).textFieldStyle(.roundedBorder)
                TextField("Replace with", text: $em.replaceText).textFieldStyle(.roundedBorder)
                Toggle("Keep the rest of the line in place", isOn: $em.keepInPlace)
                Toggle("This page only", isOn: $em.textThisPage)
                Text("If the embedded font subset lacks a character, Loupe adds it from the same font installed on this Mac (or the closest match) and tells you which.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                footer("Replace") { e.add(.replaceText(find: e.findText, replace: e.replaceText, page: e.textThisPage ? model.currentPage : nil, keepInPlace: e.keepInPlace)) }
                    .disabled(e.findText.isEmpty)
            case .list:
                EditListView(model: model)
                HStack {
                    if e.hasOps { Button("Clear All") { e.clear() } }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    private func footer(_ verb: String, _ action: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(verb) { action(); dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
    }

    private func addSwap() {
        guard let f = try? e.swapFrom.spec(), let t = try? e.swapTo.spec() else { return }
        e.add(.swapColour(from: f, to: t, page: e.swapThisPage ? model.currentPage : nil, tolerance: 0.5))
    }
}

/// The session's edits, with results, font notes and remove buttons.
struct EditListView: View {
    let model: ViewerModel
    private var e: EditModel { model.edit }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Edits", systemImage: "list.bullet.rectangle").font(.title3.weight(.semibold))
            Text("Each edit is replayed from the original when you save with Save As. The original PDF is never changed.").font(.caption).foregroundStyle(.secondary)
            if e.ops.isEmpty {
                Text("No edits yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(Array(e.ops.enumerated()), id: \.offset) { i, op in
                    HStack(alignment: .top) {
                        Image(systemName: EditOp.symbol(op)).foregroundStyle(.secondary).frame(width: 16)
                        Text(op.summary).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button { e.remove(at: i) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).help("Remove this edit")
                    }
                }
            }
            if let err = e.error { Label(err, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
            if !e.outcomes.isEmpty {
                Divider()
                ForEach(Array(e.outcomes.enumerated()), id: \.offset) { _, o in
                    Label(o.message, systemImage: o.changed > 0 ? "checkmark.circle.fill" : "circle.dashed").font(.caption)
                        .foregroundStyle(o.changed > 0 ? Color.green : Color.secondary)
                    ForEach(o.fontsAdded, id: \.self) { f in
                        Label("Font used: \(f)", systemImage: "textformat.alt").font(.caption.weight(.semibold)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(o.warnings, id: \.self) { w in Text("• " + w).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            if let s = e.savedTo {
                HStack { Label("Saved \(s.lastPathComponent)", systemImage: "doc.badge.plus").font(.caption); Button("Show in Finder") { model.revealInFinder(s) }.buttonStyle(.link).font(.caption) }
            }
        }
    }
}

extension EditOp {
    static func symbol(_ op: EditOp) -> String {
        switch op {
        case .recolourObject: "paintbrush.pointed"
        case .moveObject: "arrow.up.and.down.and.arrow.left.and.right"
        case .setText: "character.cursor.ibeam"
        case .scaleObject: "arrow.up.left.and.arrow.down.right"
        case .replaceText: "text.magnifyingglass"
        case .swapColour: "arrow.left.arrow.right"
        case .convertToCMYK: "drop.halffull"
        }
    }
}

// MARK: - Compare sheet

struct EditCompareSheet: View {
    let model: ViewerModel
    @Environment(\.dismiss) private var dismiss
    private var e: EditModel { model.edit }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Before / after").font(.title2.weight(.semibold))
                Spacer()
                if let d = e.diff, d.pages.count > 1 {
                    Picker("Page", selection: Binding(get: { e.comparePage }, set: { e.comparePage = $0; e.renderCompare(original: model.url) })) {
                        ForEach(d.pages) { p in Text("Page \(p.page + 1)").tag(p.page) }
                    }.frame(width: 140)
                }
            }
            HStack(alignment: .top, spacing: 14) {
                pane("Original (unchanged)", e.compareBefore)
                pane("Edited (preview)", e.compareAfter)
            }
            if let d = e.diff {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(d.summaryLines, id: \.self) { Text("• " + $0).font(.callout) }
                    if let pc = d.pages.first(where: { $0.page == e.comparePage }) {
                        Text(String(format: "Changed area on page %d: %.1f × %.1f mm (%.1f%% of the page), outlined in pink.", pc.page + 1, pc.bbox.width * 25.4 / 72, pc.bbox.height * 25.4 / 72, pc.changedPercent))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(e.fontNotes, id: \.self) { f in Label("Font used: \(f). The added glyphs may look slightly different from the original subset.", systemImage: "textformat.alt").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save As…") { dismiss(); DispatchQueue.main.async { model.saveEdits() } }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(minWidth: 860)
    }

    private func pane(_ title: String, _ img: NSImage?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Group {
                if let img { Image(nsImage: img).resizable().aspectRatio(contentMode: .fit) }
                else { Rectangle().fill(.quaternary) }
            }
            .frame(width: 410, height: 300)
            .background(Color(nsColor: .underPageBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

extension ColourDraft {
    init(_ s: ColourSpec) {
        switch s {
        case .spot(let n, let t, let a): self.init(kind: .spot, spotName: n, tint: t, values: a.count == 4 ? a : [0, 0, 0, 100])
        case .cmyk(let c, let m, let y, let k): self.init(kind: .cmyk, values: [c, m, y, k])
        case .rgb(let r, let g, let b): self.init(kind: .rgb, values: [r, g, b, 0])
        case .gray(let k): self.init(kind: .gray, values: [k, 0, 0, 0])
        }
    }
}

extension EditOp {
    /// Automation: "swap:FROM>TO", "convert[:spots][:noimages][:page]", "replace:FIND>REPL[>flow]", "recolour:PAGE:INDEX:fill|stroke:COLOUR".
    static func parseLaunch(_ s: String, currentPage: Int) throws -> EditOp {
        guard let colon = s.firstIndex(of: ":") else {
            if s == "convert" { return .convertToCMYK(page: nil, keepSpots: true, neutralToK: true, images: true) }
            throw PPVError("unknown edit op \(s)")
        }
        let kind = String(s[..<colon]), rest = String(s[s.index(after: colon)...])
        switch kind {
        case "swap":
            let p = rest.components(separatedBy: ">")
            guard p.count == 2 else { throw PPVError("swap needs FROM>TO") }
            return .swapColour(from: try ColourSpec.parse(p[0]), to: try ColourSpec.parse(p[1]), page: nil, tolerance: 0.5)
        case "convert":
            let f = Set(rest.split(separator: ":").map(String.init))
            return .convertToCMYK(page: f.contains("page") ? currentPage : nil, keepSpots: !f.contains("spots"), neutralToK: true, images: !f.contains("noimages"))
        case "replace":
            let p = rest.components(separatedBy: ">")
            guard p.count >= 2 else { throw PPVError("replace needs FIND>REPL") }
            return .replaceText(find: p[0], replace: p[1], page: nil, keepInPlace: !(p.count > 2 && p[2] == "flow"))
        case "recolour":
            let p = rest.split(separator: ":", maxSplits: 3).map(String.init)
            guard p.count == 4, let pg = Int(p[0]), let ix = Int(p[1]) else { throw PPVError("recolour needs PAGE:INDEX:fill|stroke:COLOUR") }
            return .recolourObject(page: pg - 1, index: ix, stroke: p[2] == "stroke", to: try ColourSpec.parse(p[3]), label: "object #\(ix + 1)")
        case "move":
            let p = rest.split(separator: ":").map(String.init)
            guard p.count == 4, let pg = Int(p[0]), let ix = Int(p[1]), let dx = Double(p[2]), let dy = Double(p[3]) else { throw PPVError("move needs PAGE:INDEX:DX:DY (points)") }
            return .moveObject(page: pg - 1, index: ix, dx: dx, dy: dy, label: "object #\(ix + 1)")
        case "text":
            let p = rest.split(separator: ":", maxSplits: 2).map(String.init)
            guard p.count == 3, let pg = Int(p[0]), let ix = Int(p[1]) else { throw PPVError("text needs PAGE:INDEX:TEXT") }
            return .setText(page: pg - 1, index: ix, text: p[2], label: "text #\(ix + 1)")
        default: throw PPVError("unknown edit op \(kind)")
        }
    }
}
