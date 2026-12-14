// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics
import PrintCore

extension SelfTest {
    /// A page with an image (for move tests on images).
    static func makeImagePDF(at url: URL) {
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 1)); ctx.fill(CGRect(x: 10, y: 10, width: 30, height: 30))
        let w = 8, h = 8
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) { px[i * 4] = UInt8((i * 29) % 255); px[i * 4 + 1] = 120; px[i * 4 + 2] = UInt8(255 - (i * 13) % 255); px[i * 4 + 3] = 255 }
        if let prov = CGDataProvider(data: Data(px) as CFData),
           let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: prov, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
            ctx.draw(img, in: CGRect(x: 100, y: 60, width: 80, height: 60))
        }
        ctx.endPDFPage(); ctx.closePDF()
    }

    static func near(_ a: [Double], _ b: [Double], _ tol: Double = 0.6) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= tol } }
    static func shifted(_ b: [Double], _ dx: Double, _ dy: Double) -> [Double] { [b[0] + dx, b[1] + dy, b[2] + dx, b[3] + dy] }

    static func testInlineEdit() {
        print("== inline editing (select, move, recolour, text in place, undo/redo)")
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("loupe-inline-\(UUID().uuidString)")
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let src = tmp.appendingPathComponent("edit.pdf"); makeEditPDF(at: src)
        let srcBytes = (try? Data(contentsOf: src)) ?? Data()
        func out(_ n: String) -> URL { tmp.appendingPathComponent(n) }
        func run(_ name: String, _ ops: [EditOp], from: URL? = nil, to: URL) -> [EditOutcome]? {
            do { return try EditSession.apply(original: from ?? src, ops: ops, to: to) } catch { check(name, false, "\(error)"); return nil }
        }
        let o0 = objs(src)
        guard o0.count == 6 else { check("inline: fixture objects", false, "\(o0.count)"); return }

        // hit testing
        check("hit test: paths and text are movable", o0.allSatisfy(\.movable), o0.map { "\($0.kind):\($0.mov ?? -1)" }.joined(separator: " "))
        check("hit test: a click on a text line picks that line", PageObjects.pick(o0, at: CGPoint(x: 60, y: 145))?.i == 4)
        check("move: described in plain directions", PageObjects.moveWords(dx: 72, dy: -36) == "25.4 mm right, 12.7 mm down", PageObjects.moveWords(dx: 72, dy: -36))
        check("hit test: only text objects offer Edit Text", o0.filter(\.canEditText).map(\.i) == [3, 4, 5])
        let moved = EditHistory.moves([.moveObject(page: 0, index: 1, dx: 100, dy: 100, label: "")], page: 0)
        let after = o0.map { o in moved[o.i].map { o.offset(dx: $0.dx, dy: $0.dy) } ?? o }
        check("hit test: after a move the object is found at its new place, not the old one",
              PageObjects.pick(after, at: CGPoint(x: 250, y: 140))?.i == 1 && PageObjects.pick(after, at: CGPoint(x: 150, y: 40))?.i != 1)

        // move a path
        if run("move path", [.moveObject(page: 0, index: 1, dx: 30, dy: 10, label: "#1")], to: out("move-path.pdf")) != nil {
            let o = objs(out("move-path.pdf"))
            check("move: the blue box moved 30 pt right, 10 pt up", o.count == 6 && near(o[1].bbox, shifted(o0[1].bbox, 30, 10)), "\(o.map(\.bbox))")
            check("move: other objects stay put, colours unchanged", o.count == 6 && [0, 2, 3, 4, 5].allSatisfy { near(o[$0].bbox, o0[$0].bbox) } && o[1].fill == o0[1].fill)
        }
        // move a stroked path (bbox includes the line width)
        if run("move stroke", [.moveObject(page: 0, index: 2, dx: -15, dy: 40, label: "#2")], to: out("move-stroke.pdf")) != nil {
            let o = objs(out("move-stroke.pdf"))
            check("move: stroked box moves with its stroke", o.count == 6 && near(o[2].bbox, shifted(o0[2].bbox, -15, 40)) && o[2].stroke == o0[2].stroke)
        }
        // move a text line
        if run("move text", [.moveObject(page: 0, index: 4, dx: 12, dy: -25, label: "#4")], to: out("move-text.pdf")) != nil {
            let o = objs(out("move-text.pdf"))
            check("move: text line moved, still reads the same", o.count == 6 && near(o[4].bbox, shifted(o0[4].bbox, 12, -25)) && o[4].text == o0[4].text, "\(o.count) \(o.map(\.bbox))")
            check("move: the other text lines stay where they were", o.count == 6 && near(o[3].bbox, o0[3].bbox) && near(o[5].bbox, o0[5].bbox))
        }
        // move an image
        let isrc = out("image.pdf"); makeImagePDF(at: isrc)
        let i0 = objs(isrc)
        if let img = i0.first(where: { $0.kind == "image" }) {
            check("hit test: images are movable but not recolourable", img.movable && !img.canRecolour)
            check("hit test: in edit mode a click on an image over a background picks the image", PageObjects.pickTopmost(i0, at: CGPoint(x: img.rect.midX, y: img.rect.midY))?.i == img.i)
            if run("move image", [.moveObject(page: 0, index: img.i, dx: -50, dy: 20, label: "img")], from: isrc, to: out("move-image.pdf")) != nil {
                let o = objs(out("move-image.pdf"))
                check("move: image moved 50 pt left, 20 pt up", o.count == i0.count && near(o[img.i].bbox, shifted(img.bbox, -50, 20)) && near(o[0].bbox, i0[0].bbox), "\(o.map(\.bbox))")
            }
        } else { check("image fixture lists an image object", false, i0.map(\.kind).joined(separator: ",")) }

        // text in place
        if let r = run("set text", [.setText(page: 0, index: 3, text: "Invoice date 14 May 2026", label: "#3")], to: out("set-text.pdf")) {
            let o = objs(out("set-text.pdf"))
            // the engine may split the line into runs around the changed characters; read it back as page text
            check("text edit: the double-clicked line now reads the new text", pageText(o).contains("Invoice date 14 May 2026") && !pageText(o).contains("12 May"), "\(o.map { $0.text ?? "-" })")
            check("text edit: other lines untouched", o.contains { $0.text == o0[4].text && near($0.bbox, o0[4].bbox) } && o.contains { $0.text == o0[5].text && near($0.bbox, o0[5].bbox) })
            check("text edit: reported as one change", r.first?.changed == 1, r.first?.message ?? "")
        }
        if run("set text new glyph", [.setText(page: 0, index: 5, text: "Bold total €9,999.00", label: "#5")], to: out("set-text-euro.pdf")) != nil {
            let o = objs(out("set-text-euro.pdf"))
            check("text edit: characters missing from the subset are added (font embed)", pageText(o).contains("Bold total €9,999.00"), pageText(o))
        }
        var refused = false
        do { _ = try EditSession.apply(original: src, ops: [.setText(page: 0, index: 1, text: "x", label: "")], to: out("bad.pdf")) } catch { refused = true }
        check("text edit: a non-text object is refused", refused)

        // everything at once, in the order a user would do it (indices stay valid)
        let combo: [EditOp] = [.moveObject(page: 0, index: 1, dx: 20, dy: 0, label: ""),
                               .recolourObject(page: 0, index: 1, stroke: false, to: .spot(name: "PANTONE 485 C", tint: 100, alternate: [0, 95, 100, 0]), label: ""),
                               .setText(page: 0, index: 4, text: "The quick brown fox", label: ""),
                               .moveObject(page: 0, index: 4, dx: 0, dy: -10, label: ""),
                               .recolourObject(page: 0, index: 3, stroke: false, to: .cmyk(0, 100, 0, 0), label: "")]
        if run("combo", combo, to: out("combo.pdf")) != nil {
            let o = objs(out("combo.pdf"))
            check("combined: move + spot recolour + text + move + recolour all land on the right objects",
                  o.count == 6 && near(o[1].bbox, shifted(o0[1].bbox, 20, 0)) && o[1].fill == "Spot PANTONE 485 C 100%" && o[4].text == "The quick brown fox"
                    && abs(o[4].bbox[1] - (o0[4].bbox[1] - 10)) < 0.6 && o[3].fill == "CMYK 0 100 0 0" && near(o[0].bbox, o0[0].bbox),
                  o.map { "\($0.fill) \($0.bbox.map { Int($0) }) \($0.text ?? "")" }.joined(separator: "; "))
        }
        let ord = EditOp.applicationOrder(combo)
        check("apply order: per-object edits first, highest index first; text after move/recolour of the same object",
              ord.prefix(5).allSatisfy { $0.order == 0 } && ord.firstIndex(where: { if case .moveObject(_, 4, _, _, _) = $0 { return true }; return false })! < ord.firstIndex(where: { if case .setText(_, 4, _, _) = $0 { return true }; return false })!
                && ord.firstIndex(where: { if case .moveObject(_, 4, _, _, _) = $0 { return true }; return false })! < ord.firstIndex(where: { if case .moveObject(_, 1, _, _, _) = $0 { return true }; return false })!,
              ord.map(\.summary).joined(separator: " | "))

        // undo / redo
        var h = EditHistory()
        h.commit(EditHistory.addingMove(h.ops, page: 0, index: 1, dx: 5, dy: 0, label: "#1"), "Move")
        h.commit(EditHistory.addingMove(h.ops, page: 0, index: 1, dx: 3, dy: 2, label: "#1"), "Move")
        check("undo: two drags of one object merge into one edit", h.ops == [.moveObject(page: 0, index: 1, dx: 8, dy: 2, label: "#1")] && h.undoStack.count == 2, "\(h.ops)")
        h.commit(EditHistory.addingRecolour(h.ops, page: 0, index: 1, stroke: false, to: .cmyk(0, 0, 0, 50), label: "#1"), "Fill Colour")
        h.commit(EditHistory.addingRecolour(h.ops, page: 0, index: 1, stroke: false, to: .cmyk(0, 0, 0, 80), label: "#1"), "Fill Colour")
        check("undo: a second fill colour replaces the first", h.ops.count == 2 && h.ops.last == .recolourObject(page: 0, index: 1, stroke: false, to: .cmyk(0, 0, 0, 80), label: "#1"))
        h.commit(EditHistory.addingText(h.ops, page: 0, index: 3, text: "New", original: "Old"), "Text Edit")
        check("undo: names the step", h.undoName == "Text Edit")
        h.undo()
        check("undo: takes back the text edit", h.ops.count == 2 && h.canRedo && h.redoName == "Text Edit")
        h.undo(); h.undo()
        check("undo: colour steps undo one at a time", h.ops == [.moveObject(page: 0, index: 1, dx: 8, dy: 2, label: "#1")], "\(h.ops)")
        h.redo(); h.redo(); h.redo()
        check("redo: replays to the latest state", h.ops.count == 3 && !h.canRedo)
        h.undo()
        h.commit(EditHistory.addingMove(h.ops, page: 0, index: 5, dx: 0, dy: 1, label: "#5"), "Move")
        check("redo: a new edit after undo clears redo", !h.canRedo && h.ops.count == 3)
        check("undo: a change that changes nothing is not a step", !h.commit(h.ops, "Nothing"))
        let back = EditHistory.addingMove([.moveObject(page: 0, index: 2, dx: 4, dy: 4, label: "")], page: 0, index: 2, dx: -4, dy: -4, label: "")
        check("move: dragging back to the start removes the edit", back.isEmpty)
        check("text edit: typing the original text back removes the edit", EditHistory.addingText([.setText(page: 0, index: 3, text: "X", label: "")], page: 0, index: 3, text: "Old", original: "Old").isEmpty)
        var f = EditHistory(); f.commit([.moveObject(page: 0, index: 0, dx: 1, dy: 1, label: "")], "Move"); f.revertLast()
        check("undo: a failing edit is reverted without a redo step", f.ops.isEmpty && !f.canRedo && !f.canUndo)
        // the undo result really renders the earlier state
        var u = EditHistory()
        u.commit([.moveObject(page: 0, index: 0, dx: 40, dy: 0, label: "")], "Move")
        u.commit(EditHistory.addingRecolour(u.ops, page: 0, index: 0, stroke: false, to: .cmyk(100, 0, 0, 0), label: ""), "Fill Colour")
        u.undo()
        if run("undo result", u.ops, to: out("undo.pdf")) != nil {
            let o = objs(out("undo.pdf"))
            check("undo: the saved file has the move but not the undone colour", o.count == 6 && near(o[0].bbox, shifted(o0[0].bbox, 40, 0)) && o[0].fill == o0[0].fill)
        }
        check("inline: the original is byte-identical after every inline edit", (try? Data(contentsOf: src)) == srcBytes)
    }
}
