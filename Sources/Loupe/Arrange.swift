// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers
import PrintCore

/// One page in the working arrangement.
struct ArrangeEntry: Identifiable, Equatable {
    let id = UUID()
    var item: ArrangeItem
}

struct InsertPrompt: Identifiable {
    enum Position: String, CaseIterable, Identifiable {
        case afterSelection = "After the selected page", atStart = "At the start", atEnd = "At the end"
        var id: String { rawValue }
    }
    let id = UUID()
    var url: URL
    var pageCount: Int
    var range = ""
    var position: Position = .afterSelection
}

/// Page arranging: a working list of pages (reorder, rotate, delete, insert from other PDFs) that is only ever
/// written to a NEW file ("Save As…"). The open document and every file inserted from are never modified.
@MainActor @Observable
final class PageArrangement {
    var active = false
    var entries: [ArrangeEntry] = []
    var selection: Set<UUID> = []
    var extras: [URL] = []
    var thumbs: [String: NSImage] = [:]
    var error: String?
    var saving = false
    var savedTo: URL?
    var insertPrompt: InsertPrompt?

    private(set) var mainURL = URL(fileURLWithPath: "/")
    private(set) var mainPageCount = 0

    @ObservationIgnored private var pending = Set<String>()
    @ObservationIgnored private var docs: [String: PDFDocument] = [:]    // touched on `queue` only
    @ObservationIgnored private let queue = DispatchQueue(label: "ppv.arrange.thumbs", qos: .utility)

    var isModified: Bool { entries.map(\.item) != (0..<mainPageCount).map { ArrangeItem(page: $0) } }
    var changeSummary: String {
        guard isModified else { return "No changes yet" }
        var parts: [String] = []
        let kept = entries.filter { $0.item.source == 0 }
        let removed = mainPageCount - kept.count
        if removed > 0 { parts.append("\(removed) deleted") }
        let inserted = entries.count - kept.count
        if inserted > 0 { parts.append("\(inserted) inserted") }
        let turned = entries.filter { $0.item.rotation != 0 }.count
        if turned > 0 { parts.append("\(turned) turned") }
        let order = kept.map(\.item.page)
        if order != order.sorted() { parts.append("reordered") }
        return parts.joined(separator: ", ")
    }

    func begin(url: URL, pageCount: Int) {
        mainURL = url; mainPageCount = pageCount
        entries = (0..<pageCount).map { ArrangeEntry(item: ArrangeItem(page: $0)) }
        selection = []; extras = []; error = nil; savedTo = nil; insertPrompt = nil
        active = true
    }

    func end() { active = false; insertPrompt = nil; thumbs = [:]; pending = []; queue.async { self.docs = [:] } }

    func reset() { begin(url: mainURL, pageCount: mainPageCount) }

    // MARK: editing

    private var targets: [ArrangeEntry] { entries.filter { selection.contains($0.id) } }

    func turn(_ degrees: Int, ids: Set<UUID>? = nil) {
        let ids = ids ?? selection
        for i in entries.indices where ids.contains(entries[i].id) {
            entries[i].item.rotation = (((entries[i].item.rotation + degrees) % 360) + 360) % 360
        }
    }

    func delete(ids: Set<UUID>? = nil) {
        let ids = ids ?? selection
        guard !ids.isEmpty else { return }
        if ids.count >= entries.count { error = "A PDF needs at least one page. Keep at least one page."; return }
        error = nil
        entries.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
    }

    func move(from: IndexSet, to: Int) { entries.move(fromOffsets: from, toOffset: to) }

    /// Moves the selected pages one step earlier or later (the keyboard way of dragging).
    func nudge(_ delta: Int) {
        let idx = entries.indices.filter { selection.contains(entries[$0].id) }
        guard !idx.isEmpty else { return }
        if delta < 0, let f = idx.first, f > 0 { entries.move(fromOffsets: IndexSet(idx), toOffset: f - 1) }
        else if delta > 0, let l = idx.last, l < entries.count - 1 { entries.move(fromOffsets: IndexSet(idx), toOffset: l + 2) }
    }

    func chooseInsertFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.pdf]
        p.allowsMultipleSelection = false
        p.message = "Choose a PDF to take pages from. It is only read, never changed."
        p.prompt = "Choose"
        guard p.runModal() == .OK, let url = p.url else { return }
        guard let d = PDFDocument(url: url), d.pageCount > 0 else { error = "Couldn't read pages from \(url.lastPathComponent)."; return }
        error = nil
        insertPrompt = InsertPrompt(url: url, pageCount: d.pageCount)
    }

    func confirmInsert(_ p: InsertPrompt) {
        insertPrompt = nil
        guard let pages = Self.parseRange(p.range, count: p.pageCount) else {
            error = "“\(p.range)” isn't a page range of \(p.url.lastPathComponent) (1–\(p.pageCount)). Use for example 1-3, 5."
            return
        }
        insert(url: p.url, pages: pages, position: p.position)
    }

    func insert(url: URL, pages: [Int], position: InsertPrompt.Position) {
        let src: Int
        if url.standardizedFileURL == mainURL.standardizedFileURL { src = 0 }
        else if let i = extras.firstIndex(where: { $0.standardizedFileURL == url.standardizedFileURL }) { src = i + 1 }
        else { extras.append(url); src = extras.count }
        let new = pages.map { ArrangeEntry(item: ArrangeItem(source: src, page: $0)) }
        var at = entries.count
        switch position {
        case .atStart: at = 0
        case .atEnd: at = entries.count
        case .afterSelection: if let last = entries.indices.last(where: { selection.contains(entries[$0].id) }) { at = last + 1 }
        }
        entries.insert(contentsOf: new, at: at)
        selection = Set(new.map(\.id))
        error = nil
    }

    static func parseRange(_ text: String, count: Int) -> [Int]? { PageArranger.parseRange(text, count: count) }

    // MARK: thumbnails

    func source(of e: ArrangeEntry) -> URL { e.item.source == 0 ? mainURL : extras[e.item.source - 1] }
    func key(_ e: ArrangeEntry) -> String { "\(e.item.source):\(e.item.page)" }

    func thumbnail(for e: ArrangeEntry) -> NSImage? {
        guard let base = thumbs[key(e)] else { return nil }
        return e.item.rotation == 0 ? base : Self.rotated(base, by: e.item.rotation)
    }

    func requestThumbnail(for e: ArrangeEntry) {
        let k = key(e)
        guard thumbs[k] == nil, !pending.contains(k) else { return }
        pending.insert(k)
        let url = source(of: e), page = e.item.page
        queue.async {
            let doc = self.docs[url.path] ?? PDFDocument(url: url)
            if let doc { self.docs[url.path] = doc }
            let img = doc?.page(at: page)?.thumbnail(of: CGSize(width: 300, height: 300), for: .mediaBox)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.pending.remove(k)
                if let img { self.thumbs[k] = img }
            } }
        }
    }

    nonisolated static func rotated(_ img: NSImage, by degrees: Int) -> NSImage {
        let d = ((degrees % 360) + 360) % 360
        guard d != 0 else { return img }
        let s = img.size
        let out = (d == 180) ? s : NSSize(width: s.height, height: s.width)
        return NSImage(size: out, flipped: false) { rect in
            let t = NSAffineTransform()
            t.translateX(by: rect.width / 2, yBy: rect.height / 2)
            t.rotate(byDegrees: -CGFloat(d))      // PDF rotation is clockwise; AppKit's is counter-clockwise
            t.translateX(by: -s.width / 2, yBy: -s.height / 2)
            t.concat()
            img.draw(in: NSRect(origin: .zero, size: s))
            return true
        }
    }

    // MARK: saving

    func suggestedName() -> String { mainURL.deletingPathExtension().lastPathComponent + " arranged.pdf" }

    func chooseSaveLocation() -> URL? {
        let p = NSSavePanel()
        p.allowedContentTypes = [.pdf]
        p.nameFieldStringValue = suggestedName()
        p.directoryURL = mainURL.deletingLastPathComponent()
        p.canCreateDirectories = true
        p.message = "Saves the arranged pages as a new PDF. The original is not changed."
        p.prompt = "Save"
        return p.runModal() == .OK ? p.url : nil
    }

    /// Writes the arranged pages to `out` (a new file) in the background; `done` runs on the main actor.
    func save(to out: URL, done: @escaping @MainActor (URL?) -> Void) {
        guard !saving else { return }
        saving = true; error = nil
        let main = mainURL, ex = extras, items = entries.map(\.item)
        Task.detached(priority: .userInitiated) {
            let r = Result { try PageArranger.write(main: main, extras: ex, items: items, to: out) }
            await MainActor.run {
                self.saving = false
                switch r {
                case .success: self.savedTo = out; done(out)
                case .failure(let e): self.error = "\(e)"; done(nil)
                }
            }
        }
    }
}

// MARK: - Sidebar

struct ArrangeSidebar: View {
    let model: ViewerModel
    private var a: PageArrangement { model.arrangement }

    var body: some View {
        @Bindable var arr = model.arrangement
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Button { a.turn(-90) } label: { Image(systemName: "rotate.left") }.help("Turn selected pages left")
                Button { a.turn(90) } label: { Image(systemName: "rotate.right") }.help("Turn selected pages right")
                Button { a.delete() } label: { Image(systemName: "trash") }.help("Delete selected pages (⌫)")
                Divider().frame(height: 14).padding(.horizontal, 3)
                Button { a.chooseInsertFile() } label: { Image(systemName: "plus.rectangle.on.rectangle") }.help("Insert pages from another PDF…")
                Spacer(minLength: 0)
            }
            .buttonStyle(.borderless)
            .disabled(a.saving)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .disabled(false)
            Divider()
            List(selection: $arr.selection) {
                ForEach(Array(arr.entries.enumerated()), id: \.element.id) { n, e in
                    ArrangeRow(model: model, entry: e, number: n + 1)
                        .tag(e.id)
                        .contextMenu {
                            Button("Turn Left") { a.turn(-90, ids: ctx(e)) }
                            Button("Turn Right") { a.turn(90, ids: ctx(e)) }
                            Button("Delete", role: .destructive) { a.delete(ids: ctx(e)) }
                            Divider()
                            Button("Insert Pages from PDF…") { a.selection = [e.id]; a.chooseInsertFile() }
                        }
                }
                .onMove { a.move(from: $0, to: $1) }
            }
            .listStyle(.sidebar)
            .onDeleteCommand { a.delete() }
            .onChange(of: arr.selection) { _, s in
                if s.count == 1, let e = arr.entries.first(where: { s.contains($0.id) }), e.item.source == 0 { model.goTo(e.item.page) }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(a.changeSummary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if let e = a.error { Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                if let s = a.savedTo { Label("Saved \(s.lastPathComponent)", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green).lineLimit(1) }
                HStack {
                    Button("Save As…") { model.saveArrangement() }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(!a.isModified || a.saving)
                    if a.saving { ProgressView().controlSize(.small) }
                    Spacer()
                    Button(a.isModified ? "Cancel" : "Done") { a.end() }.controlSize(.small)
                }
                Text("The original file is never changed.").font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(10)
        }
        .sheet(item: $arr.insertPrompt) { p in
            InsertPagesSheet(prompt: p, onInsert: { a.confirmInsert($0) }, onCancel: { a.insertPrompt = nil })
        }
    }

    /// A right-click on a page outside the selection acts on that page only.
    private func ctx(_ e: ArrangeEntry) -> Set<UUID> { a.selection.contains(e.id) ? a.selection : [e.id] }
}

struct ArrangeRow: View {
    let model: ViewerModel
    let entry: ArrangeEntry
    let number: Int
    var body: some View {
        let a = model.arrangement
        VStack(spacing: 4) {
            Group {
                if let img = a.thumbnail(for: entry) {
                    Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                } else {
                    RoundedRectangle(cornerRadius: 2).fill(.quaternary).aspectRatio(1.4, contentMode: .fit)
                }
            }
            .frame(maxWidth: .infinity)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            HStack(spacing: 4) {
                Text("\(number)").font(.caption.monospacedDigit()).foregroundStyle(.primary)
                if entry.item.source != 0 {
                    Text("from \(a.source(of: entry).deletingPathExtension().lastPathComponent) p\(entry.item.page + 1)")
                        .font(.caption2).lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                }
                if entry.item.rotation != 0 {
                    Label("\(entry.item.rotation)°", systemImage: "rotate.right").font(.caption2).labelStyle(.titleAndIcon).foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 5).padding(.horizontal, 6)
        .onAppear { a.requestThumbnail(for: entry) }
    }
}

struct InsertPagesSheet: View {
    @PState var range = ""
    @PState var position: InsertPrompt.Position = .afterSelection
    let prompt: InsertPrompt
    var onInsert: (InsertPrompt) -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Insert pages", systemImage: "plus.rectangle.on.rectangle").font(.headline)
            Text("\(prompt.url.lastPathComponent) · \(prompt.pageCount) page\(prompt.pageCount == 1 ? "" : "s")")
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            TextField("Pages (empty = all), e.g. 1-3, 5", text: $range).textFieldStyle(.roundedBorder)
            if PageArrangement.parseRange(range, count: prompt.pageCount) == nil {
                Text("Pages must be within 1–\(prompt.pageCount).").font(.caption).foregroundStyle(.red)
            }
            Picker("Where", selection: $position) { ForEach(InsertPrompt.Position.allCases) { Text($0.rawValue).tag($0) } }
            Text("The PDF is only read; its pages are copied into the new file you save.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button("Insert") { var p = prompt; p.range = range; p.position = position; onInsert(p) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(PageArrangement.parseRange(range, count: prompt.pageCount) == nil)
            }
        }
        .padding(20).frame(width: 380)
    }
}
