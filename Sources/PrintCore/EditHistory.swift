// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation

/// The inline editor's session: the list of edits plus undo/redo snapshots of it.
/// Each step (a drag, a nudge, a colour, a text change, a document-wide tool) is one undo step.
public struct EditHistory: Sendable, Equatable {
    public struct Step: Sendable, Equatable { public var ops: [EditOp]; public var name: String }
    public private(set) var ops: [EditOp] = []
    public private(set) var undoStack: [Step] = []
    public private(set) var redoStack: [Step] = []
    public init(ops: [EditOp] = []) { self.ops = ops }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoName: String? { undoStack.last?.name }
    public var redoName: String? { redoStack.last?.name }

    /// Records a change. Returns false (and records nothing) when it changes nothing.
    @discardableResult public mutating func commit(_ new: [EditOp], _ name: String) -> Bool {
        guard new != ops else { return false }
        undoStack.append(Step(ops: ops, name: name))
        redoStack.removeAll()
        ops = new
        return true
    }
    @discardableResult public mutating func undo() -> Bool {
        guard let s = undoStack.popLast() else { return false }
        redoStack.append(Step(ops: ops, name: s.name))
        ops = s.ops
        return true
    }
    @discardableResult public mutating func redo() -> Bool {
        guard let s = redoStack.popLast() else { return false }
        undoStack.append(Step(ops: ops, name: s.name))
        ops = s.ops
        return true
    }
    /// Takes back the last change without offering it for redo (used when an edit turns out to fail).
    @discardableResult public mutating func revertLast() -> Bool {
        guard let s = undoStack.popLast() else { return false }
        ops = s.ops
        return true
    }

    // MARK: building the next list of edits

    /// Adds a move; repeated moves of the same object merge into one edit (the deltas add up) unless the object was
    /// resized in between (a resize is about a fixed point, so the order of move and resize matters).
    public static func addingMove(_ ops: [EditOp], page: Int, index: Int, dx: Double, dy: Double, label: String) -> [EditOp] {
        var new = ops
        let lastScale = new.lastIndex(where: { if case .scaleObject(let p, let i, _, _, _, _, _) = $0 { return p == page && i == index }; return false }) ?? -1
        if let k = new.lastIndex(where: { if case .moveObject(let p, let i, _, _, _) = $0 { return p == page && i == index }; return false }),
           k > lastScale,
           case .moveObject(_, _, let ox, let oy, let l) = new[k] {
            let nx = ox + dx, ny = oy + dy
            if abs(nx) < 1e-6 && abs(ny) < 1e-6 { new.remove(at: k) }       // moved back to where it was
            else { new[k] = .moveObject(page: page, index: index, dx: nx, dy: ny, label: l) }
        } else {
            new.append(.moveObject(page: page, index: index, dx: dx, dy: dy, label: label))
        }
        return new
    }

    /// Moves several objects by the same amount (one undo step when committed together).
    public static func addingMoves(_ ops: [EditOp], page: Int, objects: [(index: Int, label: String)], dx: Double, dy: Double) -> [EditOp] {
        objects.reduce(ops) { addingMove($0, page: page, index: $1.index, dx: dx, dy: dy, label: $1.label) }
    }

    /// Resizes objects about one page-space anchor (a group resize scales every member about the group's anchor).
    public static func addingScale(_ ops: [EditOp], page: Int, objects: [(index: Int, label: String)], sx: Double, sy: Double, ax: Double, ay: Double) -> [EditOp] {
        guard abs(sx - 1) > 1e-6 || abs(sy - 1) > 1e-6 else { return ops }
        var new = ops
        for o in objects { new.append(.scaleObject(page: page, index: o.index, sx: sx, sy: sy, ax: ax, ay: ay, label: o.label)) }
        return new
    }

    /// Recolours several objects (fill or stroke) to the same colour.
    public static func addingRecolours(_ ops: [EditOp], page: Int, objects: [(index: Int, label: String)], stroke: Bool, to c: ColourSpec) -> [EditOp] {
        objects.reduce(ops) { addingRecolour($0, page: page, index: $1.index, stroke: stroke, to: c, label: $1.label) }
    }

    /// Where each object's box is after the moves and resizes so far (in edit order), for hit-testing while the
    /// live page is being rebuilt.
    public static func placed(_ objects: [PageObject], ops: [EditOp], page: Int) -> [PageObject] {
        var out = objects
        for op in ops {
            switch op {
            case .moveObject(let p, let i, let dx, let dy, _) where p == page:
                if let k = out.firstIndex(where: { $0.i == i }) { out[k] = out[k].offset(dx: dx, dy: dy) }
            case .scaleObject(let p, let i, let sx, let sy, let ax, let ay, _) where p == page:
                if let k = out.firstIndex(where: { $0.i == i }) { out[k] = PageObjects.scaled(out[k], sx: sx, sy: sy, ax: ax, ay: ay) }
            default: break
            }
        }
        return out
    }

    /// Sets an object's fill or stroke colour, replacing an earlier colour edit of the same side of the same object.
    public static func addingRecolour(_ ops: [EditOp], page: Int, index: Int, stroke: Bool, to c: ColourSpec, label: String) -> [EditOp] {
        var new = ops.filter { if case .recolourObject(let p, let i, let s, _, _) = $0 { return !(p == page && i == index && s == stroke) }; return true }
        new.append(.recolourObject(page: page, index: index, stroke: stroke, to: c, label: label))
        return new
    }

    /// Changes a text object's text; setting it back to the original removes the edit.
    public static func addingText(_ ops: [EditOp], page: Int, index: Int, text: String, original: String) -> [EditOp] {
        var new = ops.filter { if case .setText(let p, let i, _, _) = $0 { return !(p == page && i == index) }; return true }
        if text != original { new.append(.setText(page: page, index: index, text: text, label: "text “\(original.prefix(24))”")) }
        return new
    }

    /// Total move applied to each object on a page so far.
    public static func moves(_ ops: [EditOp], page: Int) -> [Int: (dx: Double, dy: Double)] {
        var off: [Int: (dx: Double, dy: Double)] = [:]
        for op in ops { if case .moveObject(let p, let i, let dx, let dy, _) = op, p == page { let o = off[i] ?? (0, 0); off[i] = (o.dx + dx, o.dy + dy) } }
        return off
    }
}

public extension LoupePrefs {
    /// The remembered profile, if it is still in the library.
    static func lastProfile(_ path: String?, in library: [URL]) -> URL? {
        guard let path else { return nil }
        return library.first { $0.standardizedFileURL.path == path }
    }
    /// Index after moving the selection up or down a list by `d` (clamped; from nothing, down picks the first).
    static func movedIndex(_ current: Int?, by d: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let i = current ?? (d > 0 ? -1 : count)
        return max(0, min(count - 1, i + d))
    }
}
