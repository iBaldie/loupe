// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import SwiftUI
import AppKit
import PrintCore

// Inline editing: the pencil in the toolbar turns the page itself into the editor.
// The bar at the top of the page holds the session (undo/redo, document-wide tools, Save As, Done);
// a small bar floats next to the selected object with its fill/stroke colours and Edit Text.

struct EditModeBar: View {
    let model: ViewerModel
    private var e: EditModel { model.edit }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "pencil.circle.fill").foregroundStyle(.tint).font(.title3)
                Text(hint).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    .frame(minWidth: 120, maxWidth: 440, alignment: .leading)
                if let s = e.savedTo, !e.hasUnsavedEdits, e.hasOps {
                    Label("Saved", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                        .help("Saved to \(s.path)")
                }
                if e.liveBusy || !e.loadingObjects.isEmpty { ProgressView().controlSize(.small) }
                Divider().frame(height: 18)
                ControlGroup {
                    Button { e.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                        .disabled(!e.canUndo).help(e.undoName.map { "Undo \($0) (⌘Z)" } ?? "Undo (⌘Z)")
                    Button { e.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                        .disabled(!e.canRedo).help(e.redoName.map { "Redo \($0) (⇧⌘Z)" } ?? "Redo (⇧⌘Z)")
                }
                .controlGroupStyle(.navigation).fixedSize()
                Menu {
                    Section("Whole document") {
                        Button { e.tool = .swap } label: { Label("Swap Colour…", systemImage: "arrow.left.arrow.right") }
                        Button { e.tool = .convert } label: { Label("Convert to CMYK…", systemImage: "drop.halffull") }
                        Button { e.tool = .replace } label: { Label("Find & Replace Text…", systemImage: "text.magnifyingglass") }
                    }
                    Section("This session") {
                        Button { e.tool = .list } label: { Label("Edits (\(e.ops.count))…", systemImage: "list.bullet.rectangle") }
                        Button { model.saveEdits() } label: { Label("Save As New File…", systemImage: "square.and.arrow.down.on.square") }
                            .disabled(!e.hasOps || e.busy)
                        Button { e.preview(original: model.url, focusPage: model.currentPage) } label: { Label("Before / After…", systemImage: "rectangle.split.2x1") }
                            .disabled(!e.hasOps || e.busy)
                    }
                } label: { Label(e.hasOps ? "\(e.ops.count) edit\(e.ops.count == 1 ? "" : "s")" : "Tools", systemImage: "slider.horizontal.3") }
                .fixedSize().help("Swap, convert and find & replace for the whole document; the list of edits; before/after")
                Button { model.saveEditsInPlace() } label: { Text(e.savedTo == nil ? "Save…" : "Save") }
                    .disabled(!e.hasUnsavedEdits || e.busy)
                    .help(e.savedTo.map { "Save the edits to \($0.lastPathComponent) (⌘S). The original is never changed." }
                          ?? "Save the edited PDF as a new file (⌘S). The original is never changed.")
                Button { model.setInlineEdit(false) } label: { Text("Done") }
                    .buttonStyle(.borderedProminent).help("Stop editing (Esc)")
            }
            if let err = e.error {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(err).font(.caption).lineLimit(2)
                    Button { e.error = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
                }
            } else if let note = e.fontNotes.first {
                Label("Font used: \(note)", systemImage: "textformat.alt").font(.caption).foregroundStyle(.orange).lineLimit(1)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
    }

    private var hint: String {
        if e.textEditing != nil { return "Typing: Return to apply, Esc to cancel" }
        if e.isMultiSelection {
            return "\(e.selection.count) objects · drag to move, handles to resize · Shift-click to add or remove"
        }
        if let s = e.selected {
            var parts = [s.object.label.prefix(1).uppercased() + s.object.label.dropFirst()]
            parts.append(s.object.movable ? "drag to move, handles to resize" : "can't be moved")
            if s.object.canEditText { parts.append("double-click to edit") }
            return parts.joined(separator: " · ")
        }
        return "Click an object to select it, Shift-click or drag a box for more. Double-click text to edit. Esc to finish."
    }
}

/// Places the floating selection bar next to the selected object.
struct SelectionBarLayer: View {
    let model: ViewerModel
    var body: some View {
        GeometryReader { geo in
            if let f = model.edit.selectionFrame, let s = model.edit.selected, model.edit.textEditing == nil, model.edit.dragging == nil, model.edit.resizing == nil {
                let w: CGFloat = 330, h: CGFloat = 40
                let x = min(max(f.midX, w / 2 + 8), geo.size.width - w / 2 - 8)
                let above = f.minY - h / 2 - 10
                let y = above > 70 + h / 2 ? above : min(f.maxY + h / 2 + 10, geo.size.height - h / 2 - 50)
                SelectionBar(model: model, page: s.page, object: s.object)
                    .fixedSize()
                    .position(x: x, y: y)
            }
        }
    }
}

struct SelectionBar: View {
    let model: ViewerModel
    let page: Int
    let object: PageObject
    private var e: EditModel { model.edit }

    var body: some View {
        @Bindable var em = model.edit
        HStack(spacing: 8) {
            Image(systemName: e.isMultiSelection ? "square.on.square.dashed" : icon).foregroundStyle(.secondary)
            if e.isMultiSelection {
                Text("\(e.selection.count) selected").font(.callout.weight(.medium))
                Divider().frame(height: 18)
            }
            if object.canRecolour {
                if object.hasFill || object.kind == "text" {
                    swatchButton("Fill", object.fill, .fill)
                        .popover(item: Binding(get: { e.colourPopover == .fill ? EditModel.ColourTarget.fill : nil }, set: { e.colourPopover = $0 }), arrowEdge: .bottom) { _ in
                            ColourPopover(model: model, page: page, object: object, stroke: false)
                        }
                }
                if object.hasStroke || object.kind == "text" {
                    swatchButton("Stroke", object.stroke, .stroke)
                        .popover(item: Binding(get: { e.colourPopover == .stroke ? EditModel.ColourTarget.stroke : nil }, set: { e.colourPopover = $0 }), arrowEdge: .bottom) { _ in
                            ColourPopover(model: model, page: page, object: object, stroke: true)
                        }
                }
            } else {
                Text(object.kind == "image" ? "Image: move only (Swap/Convert in Tools)" : "Move only").font(.caption).foregroundStyle(.secondary)
            }
            if object.canEditText && !e.isMultiSelection {
                Divider().frame(height: 18)
                Button { model.requestTextEdit() } label: { Label("Edit Text", systemImage: "character.cursor.ibeam") }
                    .help("Edit this text in place (double-click or Return)")
            }
            if !object.movable {
                Image(systemName: "lock.fill").foregroundStyle(.secondary).help("This object is clipped or painted in a way Loupe can't move safely")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator.opacity(0.6)))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    }

    private var icon: String {
        switch object.kind {
        case "text": "textformat"
        case "image": "photo"
        case "form": "square.on.square"
        case "shading": "circle.lefthalf.filled"
        default: "scribble"
        }
    }

    private func swatchButton(_ title: String, _ desc: String, _ target: EditModel.ColourTarget) -> some View {
        // a colour chosen in this session is shown exactly as chosen (a new spot's alternate isn't in the analysis yet)
        let chosen: ColourSpec? = e.ops.reversed().lazy.compactMap { op -> ColourSpec? in
            if case .recolourObject(let p, let i, let s, let c, _) = op, p == page, i == object.i, s == (target == .stroke) { return c }
            return nil
        }.first
        let d = ColourDraft(description: desc, spots: model.analysis?.spots ?? [])
        let c = (chosen ?? (try? d.spec()))?.previewRGB ?? (0.5, 0.5, 0.5)
        return Button { e.colourPopover = target } label: {
            HStack(spacing: 5) {
                if target == .stroke {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(Color(red: c.0, green: c.1, blue: c.2), lineWidth: 3).frame(width: 16, height: 14)
                } else {
                    RoundedRectangle(cornerRadius: 3).fill(Color(red: c.0, green: c.1, blue: c.2)).frame(width: 16, height: 14)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.separator))
                }
                Text(title)
                Text(shortDesc(desc)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .help("\(title): \(desc). Click to change.")
    }
    private func shortDesc(_ d: String) -> String { d.count > 18 ? String(d.prefix(17)) + "…" : d }
}

/// Fill or stroke colour for the selected object. Starts from the object's own colour; the last colour applied is
/// one click away (and remembered between launches).
struct ColourPopover: View {
    let model: ViewerModel
    let page: Int
    let object: PageObject
    let stroke: Bool
    @PState private var draft = ColourDraft(kind: .cmyk)
    @PState private var ready = false
    private var e: EditModel { model.edit }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(stroke ? "Stroke colour" : "Fill colour").font(.headline)
            Text("Now: \(stroke ? object.stroke : object.fill)").font(.caption).foregroundStyle(.secondary)
            ColourDraftEditor(draft: $draft, spots: model.analysis?.spots ?? [])
            let last = stroke ? e.strokeTo : e.recolourTo
            if let ls = try? last.spec() {
                Button { apply(ls) } label: {
                    HStack(spacing: 6) {
                        let c = ls.previewRGB
                        RoundedRectangle(cornerRadius: 3).fill(Color(red: c.0, green: c.1, blue: c.2)).frame(width: 18, height: 12)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.separator))
                        Text("Last used: \(ls.label)").font(.caption)
                    }
                }.buttonStyle(.link)
            }
            HStack {
                Spacer()
                Button("Cancel") { e.colourPopover = nil }.keyboardShortcut(.cancelAction)
                Button("Apply") { if let s = try? draft.spec() { apply(s) } }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled((try? draft.spec()) == nil)
            }
        }
        .padding(14)
        .frame(width: 320)
        .onAppear {
            guard !ready else { return }
            ready = true
            let d = ColourDraft(description: stroke ? object.stroke : object.fill, spots: model.analysis?.spots ?? [])
            draft = (try? d.spec()) != nil ? d : (stroke ? e.strokeTo : e.recolourTo)
        }
    }

    private func apply(_ s: ColourSpec) {
        if stroke { e.strokeTo = ColourDraft(s) } else { e.recolourTo = ColourDraft(s) }
        e.recolourSelection(stroke: stroke, to: s)
        e.colourPopover = nil
    }
}

extension ColourDraft {
    /// From the engine's colour description ("CMYK 0 100 100 0", "RGB 255 0 0", "Gray 40%", "Spot PANTONE 485 C 100%").
    init(description d: String, spots: [SpotInfo]) {
        let parts = d.split(separator: " ").map(String.init)
        func num(_ s: String) -> Double { Double(s.replacingOccurrences(of: "%", with: "")) ?? 0 }
        switch parts.first {
        case "CMYK" where parts.count >= 5: self.init(kind: .cmyk, values: parts[1...4].map(num))
        case "RGB" where parts.count >= 4: self.init(kind: .rgb, values: parts[1...3].map(num) + [0])
        case "Gray" where parts.count >= 2: self.init(kind: .gray, values: [num(parts[1]), 0, 0, 0])
        case "Spot" where parts.count >= 3:
            let name = parts[1..<(parts.count - 1)].joined(separator: " ")
            let alt = spots.first { $0.name == name }?.cmyk.map { ($0 * 100).rounded() }
            self.init(kind: .spot, spotName: name, tint: num(parts.last!), values: (alt?.count == 4 ? alt! : [0, 0, 0, 100]))
        default: self.init(kind: .cmyk, spotName: "", tint: 100, values: [0, 0, 0, 0])
        }
    }
}
