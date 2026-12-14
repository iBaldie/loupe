// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics
import PrintCore

extension SelfTest {
    /// Resize handles, Shift-click / marquee multi-selection, and group move / resize / recolour.
    static func testResizeAndMultiSelect() {
        print("== inline editing: resize and multi-selection")
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("loupe-resize-\(UUID().uuidString)")
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let src = tmp.appendingPathComponent("edit.pdf"); makeEditPDF(at: src)
        let srcBytes = (try? Data(contentsOf: src)) ?? Data()
        func out(_ n: String) -> URL { tmp.appendingPathComponent(n) }
        func run(_ name: String, _ ops: [EditOp], from: URL? = nil, to: URL) -> Bool {
            do { _ = try EditSession.apply(original: from ?? src, ops: ops, to: to); return true } catch { check(name, false, "\(error)"); return false }
        }
        func sc(_ b: [Double], _ sx: Double, _ sy: Double, _ ax: Double, _ ay: Double) -> [Double] {
            [ax + (b[0] - ax) * sx, ay + (b[1] - ay) * sy, ax + (b[2] - ax) * sx, ay + (b[3] - ay) * sy]
        }
        let o0 = objs(src)
        guard o0.count == 6 else { check("resize: fixture objects", false, "\(o0.count)"); return }

        // handle maths (PDF space, y up)
        let r = CGRect(x: 0, y: 0, width: 100, height: 50)
        let tr = PageObjects.resize(r, handle: .topRight, dx: 50, dy: 0, proportional: false)
        check("resize: top-right handle grows to the right, anchored at the bottom-left corner", abs(tr.sx - 1.5) < 1e-9 && abs(tr.sy - 1) < 1e-9 && tr.ax == 0 && tr.ay == 0, "\(tr)")
        let rt = PageObjects.resize(r, handle: .right, dx: -25, dy: 99, proportional: true)
        check("resize: a side handle changes one axis only (Shift ignored), anchored at the opposite side",
              abs(rt.sx - 0.75) < 1e-9 && rt.sy == 1 && rt.ax == 0 && rt.ay == 25, "\(rt)")
        let bl = PageObjects.resize(r, handle: .bottomLeft, dx: -20, dy: -40, proportional: true)
        check("resize: Shift on a corner keeps the proportions, anchored at the opposite corner",
              abs(bl.sx - 1.8) < 1e-9 && abs(bl.sy - 1.8) < 1e-9 && bl.ax == 100 && bl.ay == 50, "\(bl)")
        let tiny = PageObjects.resize(r, handle: .right, dx: -500, dy: 0, proportional: false)
        check("resize: dragging past the opposite edge never flips or collapses the object", tiny.sx > 0 && abs(tiny.sx * 100 - 2) < 1e-6, "\(tiny)")
        check("resize: described as a percentage", PageObjects.scaleWords(sx: 1.5, sy: 1.5) == "150 %" && PageObjects.scaleWords(sx: 1.2, sy: 0.8) == "120 % × 80 %")
        check("resize: handle points sit on the box", PageObjects.Handle.top.point(in: r) == CGPoint(x: 50, y: 50) && PageObjects.Handle.bottomLeft.point(in: r) == .zero)

        // engine: resize a filled path, a stroked path (line width scales too), a text line and an image
        let b1 = o0[1].bbox
        if run("resize path", [.scaleObject(page: 0, index: 1, sx: 2, sy: 1.5, ax: b1[0], ay: b1[1], label: "#1")], to: out("scale-path.pdf")) {
            let o = objs(out("scale-path.pdf"))
            check("resize: the blue box is twice as wide and 1.5× as tall, its bottom-left corner fixed",
                  o.count == 6 && near(o[1].bbox, sc(b1, 2, 1.5, b1[0], b1[1])), "\(o.map(\.bbox))")
            check("resize: other objects stay put and colours are unchanged", o.count == 6 && [0, 2, 3, 4, 5].allSatisfy { near(o[$0].bbox, o0[$0].bbox) } && o[1].fill == o0[1].fill)
        }
        let b2 = o0[2].bbox
        if run("resize stroke", [.scaleObject(page: 0, index: 2, sx: 0.5, sy: 0.5, ax: (b2[0] + b2[2]) / 2, ay: (b2[1] + b2[3]) / 2, label: "#2")], to: out("scale-stroke.pdf")) {
            let o = objs(out("scale-stroke.pdf"))
            check("resize: a stroked box halves about its centre (the stroke scales with it)",
                  o.count == 6 && near(o[2].bbox, sc(b2, 0.5, 0.5, (b2[0] + b2[2]) / 2, (b2[1] + b2[3]) / 2), 1.0) && o[2].stroke == o0[2].stroke, "\(o.count) \(o.map(\.bbox))")
        }
        let b4 = o0[4].bbox
        if run("resize text", [.scaleObject(page: 0, index: 4, sx: 1.5, sy: 1.5, ax: b4[0], ay: b4[1], label: "#4")], to: out("scale-text.pdf")) {
            let o = objs(out("scale-text.pdf"))
            check("resize: text is scaled as a whole and still reads the same",
                  o.count == 6 && near(o[4].bbox, sc(b4, 1.5, 1.5, b4[0], b4[1]), 1.5) && o[4].text == o0[4].text, "\(o.map(\.bbox))")
            check("resize: the other text lines are not affected", o.count == 6 && near(o[3].bbox, o0[3].bbox) && near(o[5].bbox, o0[5].bbox))
        }
        let isrc = out("image.pdf"); makeImagePDF(at: isrc)
        let i0 = objs(isrc)
        if let img = i0.first(where: { $0.kind == "image" }) {
            let b = img.bbox
            if run("resize image", [.scaleObject(page: 0, index: img.i, sx: 0.5, sy: 0.5, ax: b[2], ay: b[3], label: "img")], from: isrc, to: out("scale-image.pdf")) {
                let o = objs(out("scale-image.pdf"))
                check("resize: an image halves towards its top-right corner", o.count == i0.count && near(o[img.i].bbox, sc(b, 0.5, 0.5, b[2], b[3])), "\(o.map(\.bbox))")
            }
        }

        // multi-selection: marquee rules
        let bg = PageObject(i: 0, kind: "fill", bbox: [0, 0, 300, 200], fill: "", stroke: "", mov: 1)
        let a = PageObject(i: 1, kind: "fill", bbox: [10, 10, 40, 40], fill: "", stroke: "", mov: 1)
        let bb = PageObject(i: 2, kind: "stroke", bbox: [60, 10, 90, 40], fill: "", stroke: "", mov: 1)
        let far = PageObject(i: 3, kind: "fill", bbox: [200, 150, 250, 190], fill: "", stroke: "", mov: 1)
        let locked = PageObject(i: 4, kind: "shading", bbox: [30, 20, 70, 30], fill: "", stroke: "", mov: 0)
        let picked = PageObjects.pick([bg, a, bb, far, locked], in: CGRect(x: 30, y: 5, width: 40, height: 20))
        check("marquee: picks every movable object it touches", picked.map(\.i) == [1, 2], "\(picked.map(\.i))")
        check("marquee: a background that contains the whole marquee is left out, and locked objects too", !picked.contains { $0.i == 0 || $0.i == 4 })
        check("marquee: a click-sized marquee selects nothing", PageObjects.pick([a], in: CGRect(x: 20, y: 20, width: 0.2, height: 0.2)).isEmpty)
        check("multi-selection: the selection box surrounds all selected objects", PageObjects.union([a, bb]) == CGRect(x: 10, y: 10, width: 80, height: 30))

        // group move, resize and recolour are each ONE undo step
        var h = EditHistory()
        let group: [(index: Int, label: String)] = [(1, "#1"), (2, "#2")]
        h.commit(EditHistory.addingMoves(h.ops, page: 0, objects: group, dx: 10, dy: -5), "Move 2 Objects")
        check("group move: one edit per object, one undo step", h.ops.count == 2 && h.undoStack.count == 1, "\(h.ops)")
        let un = PageObjects.union([o0[1], o0[2]].map { $0.offset(dx: 10, dy: -5) })!
        h.commit(EditHistory.addingScale(h.ops, page: 0, objects: group, sx: 1.25, sy: 1.25, ax: un.minX, ay: un.minY), "Resize 2 Objects")
        check("group resize: both objects scale about the group's corner, one undo step", h.ops.count == 4 && h.undoStack.count == 2)
        // a mixed selection recolours only the objects that have that side (the UI filters like this; #2 is stroke-only)
        let fillable = [o0[1], o0[2], o0[3]].filter { $0.hasFill }.map { (index: $0.i, label: "#\($0.i)") }
        check("group recolour: a stroke-only object is left out of a fill recolour", fillable.map(\.index) == [1, 3])
        h.commit(EditHistory.addingRecolours(h.ops, page: 0, objects: fillable, stroke: false, to: .cmyk(0, 100, 0, 0)), "Fill Colour (2)")
        check("group recolour: both objects, one undo step", h.ops.count == 6 && h.undoStack.count == 3)
        if run("group", h.ops, to: out("group.pdf")) {
            let o = objs(out("group.pdf"))
            let want1 = sc(shifted(o0[1].bbox, 10, -5), 1.25, 1.25, un.minX, un.minY)
            let want2 = sc(shifted(o0[2].bbox, 10, -5), 1.25, 1.25, un.minX, un.minY)
            check("group: moved, resized and recoloured together; the rest untouched",
                  o.count == 6 && near(o[1].bbox, want1) && near(o[2].bbox, want2, 1.0) && o[1].fill == "CMYK 0 100 0 0" && o[3].fill == "CMYK 0 100 0 0" && o[2].stroke == o0[2].stroke && near(o[4].bbox, o0[4].bbox),
                  o.map { "\($0.fill) \($0.bbox.map { Int($0) })" }.joined(separator: "; "))
            let predicted = EditHistory.placed(o0, ops: h.ops, page: 0)
            check("hit test: predicted boxes after moves and resizes match the engine", near(predicted[1].bbox, o[1].bbox) && near(predicted[2].bbox, o[2].bbox, 1.0))
        }
        h.undo()
        check("undo: takes back the group recolour in one step", h.ops.count == 4 && !h.ops.contains { if case .recolourObject = $0 { return true }; return false })
        h.undo()
        check("undo: takes back the group resize in one step", h.ops.count == 2 && h.ops.allSatisfy { if case .moveObject = $0 { return true }; return false })
        h.redo(); h.redo()
        check("redo: group resize and recolour come back", h.ops.count == 6 && !h.canRedo)

        // order matters once an object has been resized: a later move is NOT merged into an earlier one
        var ops = EditHistory.addingMove([], page: 0, index: 1, dx: 20, dy: 0, label: "#1")
        ops = EditHistory.addingScale(ops, page: 0, objects: [(1, "#1")], sx: 2, sy: 2, ax: b1[0], ay: b1[1])
        ops = EditHistory.addingMove(ops, page: 0, index: 1, dx: 0, dy: 15, label: "#1")
        check("resize: a move after a resize stays a separate edit (order kept)", ops.count == 3, "\(ops)")
        if run("move-resize-move", ops, to: out("mrm.pdf")) {
            let o = objs(out("mrm.pdf"))
            check("resize: move, resize, move land where the preview says", o.count == 6 && near(o[1].bbox, EditHistory.placed(o0, ops: ops, page: 0)[1].bbox), "\(o.map(\.bbox))")
        }
        check("resize: a 100 % resize is not an edit", EditHistory.addingScale([], page: 0, objects: group, sx: 1, sy: 1, ax: 0, ay: 0).isEmpty)
        check("resize: described in the edits list", EditOp.scaleObject(page: 0, index: 1, sx: 1.5, sy: 1.5, ax: 0, ay: 0, label: "path #2").summary == "Resize path #2 on page 1 to 150 %")
        var refused = false
        do { _ = try EditSession.apply(original: src, ops: [.scaleObject(page: 0, index: 1, sx: 0, sy: 1, ax: 0, ay: 0, label: "")], to: out("zero.pdf")) } catch { refused = true }
        check("resize: scaling to nothing is refused", refused)
        check("resize: the original is byte-identical after every resize", (try? Data(contentsOf: src)) == srcBytes)
    }
}
