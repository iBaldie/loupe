// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics

/// Command-line options, mainly used to drive the UI for automated screenshots/tests:
///   Loupe --open file.pdf --page 2 --tab separations --output-preview --plate-off Orange
///                  --hover 30,20 --appearance dark --zoom fit --snapshot out.png --quit
final class LaunchOptions {
    static let shared = LaunchOptions(CommandLine.arguments)

    var openPath: String?
    var page: Int?
    var tab: String?
    var outputPreview = false
    var platesOff: [String] = []
    var tacOverlay = false
    var tacLimit: Double?
    var hoverMM: CGPoint?
    var editBoxes = false
    var dragBox: String?
    var boxEdits: [(String, [Double])] = []   // "BleedBox=x0,y0,x1,y1" (mm)
    var scopeAll = false
    var mode: String?
    var zoom: String?
    var window: CGSize?
    var snapshot: String?
    var delay: Double = 3
    var appearance: String?
    var exportDir: String?
    var saveCopyPath: String?
    var fontsScope: String?
    var hideSidebar = false
    var quit = false
    var showAbout = false
    var showSettings = false
    var askDefaultPDF = false
    var callasCLI: String?
    var callasFolder: String?
    var callasProfile: String?
    var callasLicense: String?
    var callasRun = false
    var callasCompare = false
    var snapshotSheet: String?
    var callasShowSettings = false
    var callasTestLicense = false
    var callasNoOpenResult = false
    var callasBundledLibrary = false
    var snapshotAll: String?
    var arrange = false
    var arrangeSpec: String?
    var arrangeExtras: [String] = []
    var arrangeSave: String?
    var callasVars: [String: String] = [:]
    var callasVariablesSheet = false
    // editing
    var editTab = false
    var editOps: [String] = []        // "swap:FROM>TO", "convert[:spots][:noimages]", "replace:FIND>REPL[>flow]"
    var editPickMM: CGPoint?          // click at x,y mm from the page's top-left (pick mode)
    var editRecolour: String?         // colour for the picked object, e.g. spot:PANTONE 485 C=0,95,100,0
    var editRecolourStroke = false
    var editRecolourAdd = false
    var editPreview = false
    var editSave: String?
    // inline edit automation (mm, x right / y down; applied in this order after --edit-pick selects an object)
    var editMoveMM: CGPoint?          // --edit-move dx,dy   commit a move of the selection
    var editSetText: String?          // --edit-text TEXT    change the selected text object
    var editUndo = 0                  // --edit-undo N
    var editRedo = 0                  // --edit-redo N
    var editDragMM: CGPoint?          // --edit-drag dx,dy   show a drag in progress (not committed)
    var editTextOpen: String?         // --edit-text-open [TEXT]  open the in-place text editor (optionally with typed text)
    var editPopover: String?          // --edit-popover fill|stroke
    var editTool: String?             // --edit-tool swap|convert|replace|list
    var boxesOn: Bool?                // --boxes on|off
    var measurementsOn: Bool?         // --measurements on|off
    var inspectorOn: Bool?            // --inspector on|off
    /// Normally automation never changes the remembered settings; this lets a scripted run set them on purpose.
    var persistLaunchOptions = false
    var inspectorScroll: String?        // --inspector-scroll=bottom (callas: end of the profile list) | end (very bottom); screenshots only
    var callasActivate = false          // --callas-activate  run the selected profile the way a double-click / Return does
    var editPickAddMM: [CGPoint] = []   // --edit-pick-add x,y  (repeatable) Shift-click more objects
    var editMarqueeMM: CGRect?          // --edit-marquee x0,y0,x1,y1  select with a marquee
    var editMarqueeShow = false         // --edit-marquee-show  leave the marquee drawn instead of selecting (screenshots)
    var editResize: (handle: String, d: CGPoint)?      // --edit-resize HANDLE:dx,dy  commit a resize (mm)
    var editResizeDrag: (handle: String, d: CGPoint)?  // --edit-resize-drag HANDLE:dx,dy  show a resize in progress
    var editClosePrompt = false         // --edit-close-prompt  show the unsaved-edits close sheet (screenshots)
    var callasGrouping: String?         // --callas-grouping=type|folder|mine  (screenshots)
    var callasFilter: String?           // --callas-filter=TEXT  (screenshots)
    var automation: Bool { snapshot != nil || snapshotSheet != nil || exportDir != nil || saveCopyPath != nil || showAbout || showSettings || askDefaultPDF || callasRun || callasTestLicense || snapshotAll != nil || arrangeSave != nil || editSave != nil || editPreview }

    init(_ rawArgv: [String]) {
        // `--flag=value` is accepted too. Use it for flags whose value is an existing path
        // (e.g. --callas-cli=/path/pdfToolbox): AppKit treats a bare existing path in argv as a
        // document to open, and would show an "unable to open" alert.
        let argv = rawArgv.enumerated().flatMap { (idx, a) -> [String] in
            guard idx > 0, a.hasPrefix("--"), let eq = a.firstIndex(of: "=") else { return [a] }
            return [String(a[..<eq]), String(a[a.index(after: eq)...])]
        }
        var i = 1
        func next() -> String? {
            guard i + 1 < argv.count else { return nil }
            let v = argv[i + 1]
            if v.hasPrefix("--") { return nil }
            i += 1
            return v
        }
        while i < argv.count {
            let a = argv[i]
            switch a {
            case "--open": openPath = next()
            case "--page": page = next().flatMap(Int.init)
            case "--tab": tab = next()
            case "--output-preview": outputPreview = true
            case "--plate-off": if let v = next() { platesOff.append(v) }
            case "--tac-overlay": tacOverlay = true
            case "--tac-limit": tacLimit = next().flatMap(Double.init)
            case "--hover": if let v = next() { let p = v.split(separator: ",").compactMap { Double($0) }; if p.count == 2 { hoverMM = CGPoint(x: p[0], y: p[1]) } }
            case "--edit-boxes": editBoxes = true
            case "--drag-box": dragBox = next()
            case "--box": if let v = next(), let eq = v.firstIndex(of: "=") { boxEdits.append((String(v[..<eq]), v[v.index(after: eq)...].split(separator: ",").compactMap { Double($0) })) }
            case "--scope-all": scopeAll = true
            case "--mode": mode = next()
            case "--zoom": zoom = next()
            case "--window": if let v = next() { let p = v.split(separator: "x").compactMap { Double($0) }; if p.count == 2 { window = CGSize(width: p[0], height: p[1]) } }
            case "--snapshot": snapshot = next()
            case "--delay": delay = next().flatMap(Double.init) ?? 3
            case "--appearance": appearance = next()
            case "--export-report": exportDir = next()
            case "--save-copy": saveCopyPath = next()
            case "--fonts-scope": fontsScope = next()
            case "--hide-sidebar": hideSidebar = true
            case "--quit": quit = true
            case "--about": showAbout = true
            case "--settings": showSettings = true
            case "--ask-default-pdf": askDefaultPDF = true
            case "--callas-cli": callasCLI = next()
            case "--callas-folder": callasFolder = next()
            case "--callas-profile": callasProfile = next()
            case "--callas-license": callasLicense = next()
            case "--callas-run": callasRun = true
            case "--callas-compare": callasCompare = true
            case "--snapshot-sheet": snapshotSheet = next()
            case "--callas-show-settings": callasShowSettings = true
            case "--callas-test-license": callasTestLicense = true
            case "--callas-no-open-result": callasNoOpenResult = true
            case "--callas-bundled-library": callasBundledLibrary = true
            case "--snapshot-all": snapshotAll = next()
            case "--arrange": arrange = true
            case "--arrange-spec": arrange = true; arrangeSpec = next()
            case "--arrange-extra": if let v = next() { arrangeExtras.append(v) }
            case "--arrange-save": arrange = true; arrangeSave = next()
            case "--callas-var": if let v = next(), let eq = v.firstIndex(of: "=") { callasVars[String(v[..<eq])] = String(v[v.index(after: eq)...]) }
            case "--callas-variables-sheet": callasVariablesSheet = true
            case "--edit": editTab = true
            case "--edit-op": if let v = next() { editOps.append(v) }
            case "--edit-pick": if let v = next() { let p = v.split(separator: ",").compactMap { Double($0) }; if p.count == 2 { editPickMM = CGPoint(x: p[0], y: p[1]) } }
            case "--edit-recolour": editRecolour = next()
            case "--edit-recolour-stroke": editRecolourStroke = true
            case "--edit-recolour-add": editRecolourAdd = true
            case "--edit-preview": editPreview = true
            case "--edit-save": editSave = next()
            case "--inline-edit": editTab = true
            case "--edit-move": if let v = next() { let p = v.split(separator: ",").compactMap { Double($0) }; if p.count == 2 { editMoveMM = CGPoint(x: p[0], y: p[1]) } }
            case "--edit-drag": if let v = next() { let p = v.split(separator: ",").compactMap { Double($0) }; if p.count == 2 { editDragMM = CGPoint(x: p[0], y: p[1]) } }
            case "--edit-text": editSetText = next()
            case "--edit-text-open": editTextOpen = next() ?? ""
            case "--edit-undo": editUndo = next().flatMap(Int.init) ?? 1
            case "--edit-redo": editRedo = next().flatMap(Int.init) ?? 1
            case "--edit-popover": editPopover = next()
            case "--edit-tool": editTool = next()
            case "--boxes": boxesOn = next().map { $0 == "on" }
            case "--measurements": measurementsOn = next().map { $0 == "on" }
            case "--inspector": inspectorOn = next().map { $0 == "on" }
            case "--persist-launch-options": persistLaunchOptions = true
            case "--inspector-scroll": inspectorScroll = next()
            case "--callas-activate": callasActivate = true
            case "--edit-close-prompt": editClosePrompt = true
            case "--edit-pick-add": if let v = next() { let p = v.split(separator: ",").compactMap { Double($0) }; if p.count == 2 { editPickAddMM.append(CGPoint(x: p[0], y: p[1])) } }
            case "--edit-marquee": if let v = next() { let p = v.split(separator: ",").compactMap { Double($0) }; if p.count == 4 { editMarqueeMM = CGRect(x: min(p[0], p[2]), y: min(p[1], p[3]), width: abs(p[2] - p[0]), height: abs(p[3] - p[1])) } }
            case "--edit-marquee-show": editMarqueeShow = true
            case "--edit-resize", "--edit-resize-drag":
                if let v = next(), let c = v.firstIndex(of: ":") {
                    let p = v[v.index(after: c)...].split(separator: ",").compactMap { Double($0) }
                    if p.count == 2 { let r = (String(v[..<c]), CGPoint(x: p[0], y: p[1])); if a == "--edit-resize" { editResize = r } else { editResizeDrag = r } }
                }
            case "--callas-grouping": callasGrouping = next()
            case "--callas-filter": callasFilter = next()
            default:
                if !a.hasPrefix("-") && a.lowercased().hasSuffix(".pdf") && openPath == nil { openPath = a }
                else if a.hasPrefix("-Apple") || a.hasPrefix("-NS") { i += 1 } // user-defaults args
            }
            i += 1
        }
    }
}
