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
            default:
                if !a.hasPrefix("-") && a.lowercased().hasSuffix(".pdf") && openPath == nil { openPath = a }
                else if a.hasPrefix("-Apple") || a.hasPrefix("-NS") { i += 1 } // user-defaults args
            }
            i += 1
        }
    }
}
