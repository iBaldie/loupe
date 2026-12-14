import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers
import PrintCore

/// Editing (phase 2): a list of operations that is replayed from the ORIGINAL file into a new file on every
/// preview and on "Save As…". The open document is never modified.
@MainActor @Observable
final class EditModel {
    var ops: [EditOp] = []
    var busy = false
    var error: String?
    var outcomes: [EditOutcome] = []
    var savedTo: URL?

    // click-to-pick
    var picking = false
    var objects: [Int: [PageObject]] = [:]
    var loadingObjects = Set<Int>()
    var selected: (page: Int, object: PageObject)?

    // before/after
    var previewURL: URL?
    var diff: EditDiff?
    var showCompare = false
    var compareBefore: NSImage?
    var compareAfter: NSImage?
    var comparePage = 0

    // form state (kept here so it survives tab switches)
    var swapFrom = ColourDraft(kind: .spot)
    var swapTo = ColourDraft(kind: .spot, spotName: "New Spot", values: [0, 100, 0, 0])
    var swapThisPage = false
    var convKeepSpots = true
    var convNeutralK = true
    var convImages = true
    var convThisPage = false
    var findText = ""
    var replaceText = ""
    var keepInPlace = true
    var textThisPage = false
    var recolourStroke = false
    var recolourTo = ColourDraft(kind: .cmyk, values: [0, 100, 100, 0])

    @ObservationIgnored private var tempDir: URL = FileManager.default.temporaryDirectory.appendingPathComponent("loupe-edit-\(UUID().uuidString)", isDirectory: true)

    var hasOps: Bool { !ops.isEmpty }

    func add(_ op: EditOp) { ops.append(op); invalidatePreview() }
    func remove(at i: Int) { guard ops.indices.contains(i) else { return }; ops.remove(at: i); invalidatePreview() }
    func clear() { ops.removeAll(); outcomes = []; invalidatePreview() }
    func invalidatePreview() { previewURL = nil; diff = nil; error = nil }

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

    /// `p` in PDF user space of `page`.
    func pick(page: Int, at p: CGPoint) {
        guard let objs = objects[page] else { return }
        if let o = PageObjects.pick(objs, at: p) {
            selected = (page, o)
            recolourStroke = o.kind == "stroke"
        } else { selected = nil }
    }

    func addRecolourForSelection() {
        guard let s = selected, let c = try? recolourTo.spec() else { return }
        add(.recolourObject(page: s.page, index: s.object.i, stroke: recolourStroke, to: c, label: s.object.label))
    }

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
        busy = true; error = nil
        let ops = self.ops
        Task.detached(priority: .userInitiated) {
            let r = Result { try EditSession.apply(original: original, ops: ops, to: out) }
            await MainActor.run {
                self.busy = false
                switch r {
                case .success(let oc): self.outcomes = oc; self.savedTo = out; done(out)
                case .failure(let e): self.error = "\(e)"; done(nil)
                }
            }
        }
    }

    var fontNotes: [String] { outcomes.flatMap(\.fontsAdded) }
}

/// Editable colour in the inspector.
struct ColourDraft: Equatable {
    enum Kind: String, CaseIterable, Identifiable { case spot = "Spot", cmyk = "CMYK", rgb = "RGB", gray = "Gray"; var id: String { rawValue } }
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

// MARK: - Inspector tab

struct EditTab: View {
    let model: ViewerModel
    private var e: EditModel { model.edit }

    var body: some View {
        @Bindable var em = model.edit
        VStack(alignment: .leading, spacing: 12) {
            Label("Edits are saved to a new file with Save As. The original PDF is never changed.", systemImage: "lock.doc")
                .font(.callout).foregroundStyle(.secondary)

            Card(title: "Edit session", symbol: "list.bullet.rectangle") {
                if e.ops.isEmpty {
                    Text("No edits yet. Add one below; each is replayed from the original when you preview or save.").font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(e.ops.enumerated()), id: \.offset) { i, op in
                        HStack(alignment: .top) {
                            Image(systemName: symbol(op)).foregroundStyle(.secondary).frame(width: 16)
                            Text(op.summary).font(.callout).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button { e.remove(at: i) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).help("Remove this edit")
                        }
                    }
                }
                HStack {
                    Button { e.preview(original: model.url, focusPage: model.currentPage) } label: { Label("Preview & Compare", systemImage: "rectangle.split.2x1") }
                        .disabled(!e.hasOps || e.busy)
                    Button { model.saveEdits() } label: { Label("Save As…", systemImage: "square.and.arrow.down") }
                        .buttonStyle(.borderedProminent).disabled(!e.hasOps || e.busy)
                    if e.busy { ProgressView().controlSize(.small) }
                    Spacer()
                    if e.hasOps { Button("Clear") { e.clear() }.buttonStyle(.borderless) }
                }
                if let err = e.error { Label(err, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout) }
                if !e.outcomes.isEmpty { outcomesView }
            }

            Card(title: "Pick & recolour", symbol: "cursorarrow.click.2") {
                Toggle("Click an object on the page to select it", isOn: Binding(get: { e.picking }, set: { model.setPicking($0) }))
                if e.picking && e.loadingObjects.contains(model.currentPage) { ProgressView("Reading page objects…").controlSize(.small) }
                if let s = e.selected {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Page \(s.page + 1): \(s.object.label)").font(.callout.weight(.semibold))
                        Text("Fill: \(s.object.fill)" + (s.object.hasStroke ? "   Stroke: \(s.object.stroke)" : "")).font(.caption).foregroundStyle(.secondary)
                        Text(String(format: "%.1f × %.1f mm", s.object.rect.width * 25.4 / 72, s.object.rect.height * 25.4 / 72)).font(.caption).foregroundStyle(.secondary)
                    }
                    if s.object.canRecolour {
                        Picker("Change", selection: $em.recolourStroke) {
                            Text("Fill").tag(false)
                            if s.object.hasStroke || s.object.kind == "text" { Text("Stroke").tag(true) }
                        }.pickerStyle(.segmented)
                        ColourDraftEditor(draft: $em.recolourTo, spots: model.analysis?.spots ?? [])
                        Button { e.addRecolourForSelection() } label: { Label("Add recolour", systemImage: "plus") }.disabled((try? e.recolourTo.spec()) == nil)
                    } else {
                        Text("This \(s.object.kind) can't be recoloured here (use Swap colour or Convert for images and shadings).").font(.caption).foregroundStyle(.secondary)
                    }
                } else if e.picking {
                    Text("Click a shape or text on the page.").font(.caption).foregroundStyle(.secondary)
                }
            }

            Card(title: "Swap colour (whole document)", symbol: "arrow.left.arrow.right") {
                Text("From").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ColourDraftEditor(draft: $em.swapFrom, spots: model.analysis?.spots ?? [], matchOnly: true)
                Text("To").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ColourDraftEditor(draft: $em.swapTo, spots: model.analysis?.spots ?? [])
                Toggle("This page only", isOn: $em.swapThisPage)
                Button { addSwap() } label: { Label("Add swap", systemImage: "plus") }
                    .disabled((try? e.swapFrom.spec()) == nil || (try? e.swapTo.spec()) == nil)
            }

            Card(title: "Convert to CMYK", symbol: "drop.halffull") {
                Toggle("Keep spot colours", isOn: $em.convKeepSpots)
                Toggle("Neutral greys and black → K only", isOn: $em.convNeutralK)
                Toggle("Convert RGB images too", isOn: $em.convImages)
                Toggle("This page only", isOn: $em.convThisPage)
                if let oi = model.analysis?.outputIntents.first { Text("Uses the output intent: \(oi.identifier)").font(.caption).foregroundStyle(.secondary) }
                else { Text("No output intent: uses the default CMYK profile.").font(.caption).foregroundStyle(.secondary) }
                Button { e.add(.convertToCMYK(page: e.convThisPage ? model.currentPage : nil, keepSpots: e.convKeepSpots, neutralToK: e.convNeutralK, images: e.convImages)) } label: { Label("Add convert", systemImage: "plus") }
            }

            Card(title: "Find & replace text", symbol: "character.cursor.ibeam") {
                TextField("Find", text: $em.findText).textFieldStyle(.roundedBorder)
                TextField("Replace with", text: $em.replaceText).textFieldStyle(.roundedBorder)
                Toggle("Keep the rest of the line in place", isOn: $em.keepInPlace)
                Toggle("This page only", isOn: $em.textThisPage)
                Text("If the embedded font subset lacks a character, Loupe adds it from the same font installed on this Mac (or the closest match) and tells you which.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button { e.add(.replaceText(find: e.findText, replace: e.replaceText, page: e.textThisPage ? model.currentPage : nil, keepInPlace: e.keepInPlace)) } label: { Label("Add replace", systemImage: "plus") }
                    .disabled(e.findText.isEmpty)
            }
        }
        .sheet(isPresented: $em.showCompare) { EditCompareSheet(model: model) }
    }

    private var outcomesView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            ForEach(Array(e.outcomes.enumerated()), id: \.offset) { _, o in
                Label(o.message, systemImage: o.changed > 0 ? "checkmark.circle.fill" : "circle.dashed").font(.caption)
                    .foregroundStyle(o.changed > 0 ? Color.green : Color.secondary)
                ForEach(o.fontsAdded, id: \.self) { f in
                    Label("Font used: \(f)", systemImage: "textformat.alt").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(o.warnings, id: \.self) { w in Text("• " + w).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            if let s = e.savedTo {
                HStack { Label("Saved \(s.lastPathComponent)", systemImage: "doc.badge.plus").font(.caption); Button("Show in Finder") { model.revealInFinder(s) }.buttonStyle(.link).font(.caption) }
            }
        }
    }

    private func addSwap() {
        guard let f = try? e.swapFrom.spec(), let t = try? e.swapTo.spec() else { return }
        e.add(.swapColour(from: f, to: t, page: e.swapThisPage ? model.currentPage : nil, tolerance: 0.5))
    }

    private func symbol(_ op: EditOp) -> String {
        switch op {
        case .recolourObject: "paintbrush.pointed"
        case .replaceText: "character.cursor.ibeam"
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
        default: throw PPVError("unknown edit op \(kind)")
        }
    }
}
