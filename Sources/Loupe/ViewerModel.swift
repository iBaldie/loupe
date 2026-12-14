// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import SwiftUI
import AppKit
import PDFKit
import Observation
import PrintCore

enum DisplayMode: String, CaseIterable, Identifiable {
    case single, continuous, spreads, spreadsCover
    var id: String { rawValue }
    var label: String { switch self { case .single: "Single Page"; case .continuous: "Continuous"; case .spreads: "Spreads (1–2, 3–4)"; case .spreadsCover: "Spreads with Cover" } }
    var symbol: String { switch self { case .single: "doc"; case .continuous: "rectangle.stack"; case .spreads: "book"; case .spreadsCover: "book.closed" } }
}

enum InspectorTab: String, CaseIterable, Identifiable {
    case separations, boxes, fonts, preflight, callas
    var id: String { rawValue }
    var label: String { rawValue == "callas" ? "Callas" : rawValue.capitalized }
    var symbol: String { switch self { case .separations: "square.3.layers.3d"; case .boxes: "rectangle.dashed"; case .fonts: "textformat"; case .preflight: "checkmark.seal"; case .callas: "doc.badge.gearshape" } }
}

enum CanvasRequest: Equatable { case fitPage, fitWidth, actual, magnify(Double), scrollToPage(Int), focus }

struct Readout: Equatable {
    var page: Int
    var mmFromTopLeft: CGPoint
    var values: [(name: String, value: Double)]
    var tac: Double
    static func == (a: Readout, b: Readout) -> Bool { a.page == b.page && a.mmFromTopLeft == b.mmFromTopLeft && a.tac == b.tac && a.values.map(\.value) == b.values.map(\.value) }
}

struct PlateRow: Identifiable {
    var id: String { name }
    var name: String
    var isProcess: Bool
    var color: Color
    var cmyk: [Double]
    var coverage: Double?
    var detail: String
}

@MainActor
@Observable
final class ViewerModel {
    private(set) var url: URL
    private(set) var pdf: PDFDocument
    private(set) var mu: MuDocument?
    private(set) var analysis: DocAnalysis?
    private(set) var analysisError: String?
    private(set) var analyzing = false
    @ObservationIgnored private(set) var cache: RenderCache?

    // Options the user turns on or off are remembered (LoupePrefs, `loupe.` keys) and become the default for the next
    // window and the next launch. `persistSuspended` is set while automation flags are applied, so a scripted run
    // doesn't overwrite the user's choices (unless --persist-launch-options asks for exactly that).
    @ObservationIgnored var persistSuspended = false
    private func remember(_ value: Any?, _ key: String) { if !persistSuspended { LoupePrefs.set(value, key) } }

    var currentPage = 0
    var displayMode: DisplayMode = DisplayMode(rawValue: LoupePrefs.string(LoupePrefs.Key.displayMode) ?? "") ?? .continuous {
        didSet { remember(displayMode.rawValue, LoupePrefs.Key.displayMode) }
    }
    var magnification: Double = 1
    @ObservationIgnored var requestHandler: ((CanvasRequest) -> Void)?
    var showInspector = LoupePrefs.bool(LoupePrefs.Key.showInspector, default: true) {
        didSet { remember(showInspector, LoupePrefs.Key.showInspector) }
    }
    var sidebarVisibility: NavigationSplitViewVisibility = LoupePrefs.bool(LoupePrefs.Key.sidebarShown, default: true) ? .all : .detailOnly {
        didSet { remember(sidebarVisibility != .detailOnly, LoupePrefs.Key.sidebarShown) }
    }
    var tab: InspectorTab = InspectorTab(rawValue: LoupePrefs.string(LoupePrefs.Key.inspectorTab) ?? "") ?? .separations {
        didSet { remember(tab.rawValue, LoupePrefs.Key.inspectorTab) }
    }
    /// How the page was last fitted: fitPage, fitWidth, actual or custom (then `magnification` is reused).
    var zoomMode: String = LoupePrefs.string(LoupePrefs.Key.zoomMode) ?? "fitPage" {
        didSet { remember(zoomMode, LoupePrefs.Key.zoomMode) }
    }
    func rememberZoom(_ mode: String, magnification m: Double? = nil) {
        zoomMode = mode
        if let m { remember(m, LoupePrefs.Key.magnification) }
    }
    /// The zoom to open a window at: the last one the user chose.
    var initialZoom: CanvasRequest {
        switch zoomMode {
        case "fitWidth": .fitWidth
        case "actual": .actual
        case "custom": .magnify(LoupePrefs.double(LoupePrefs.Key.magnification, default: 1))
        default: .fitPage
        }
    }

    // Separations / output preview
    var outputPreview = LoupePrefs.bool(LoupePrefs.Key.outputPreview, default: false) {
        didSet { remember(outputPreview, LoupePrefs.Key.outputPreview) }
    }
    var plateEnabled: [String: Bool] = [:]
    var tacOverlay = LoupePrefs.bool(LoupePrefs.Key.tacOverlay, default: false) {
        didSet { remember(tacOverlay, LoupePrefs.Key.tacOverlay) }
    }
    var readout: Readout?
    var simulatedHover: (page: Int, pt: CGPoint)?   // automation: pt from page top-left

    // Boxes
    var showBoxes = LoupePrefs.bool(LoupePrefs.Key.showBoxes, default: true) {
        didSet { remember(showBoxes, LoupePrefs.Key.showBoxes) }
    }
    var showBoxMeasurements = BoxMeasurements.isEnabled(defaults: LoupePrefs.store) {
        didSet { if !persistSuspended { BoxMeasurements.setEnabled(showBoxMeasurements, defaults: LoupePrefs.store) } }
    }
    var visibleBoxes: Set<BoxKind> = LoupePrefs.strings(LoupePrefs.Key.visibleBoxes).map { Set($0.compactMap(BoxKind.init(rawValue:))) } ?? Set(BoxKind.allCases) {
        didSet { remember(BoxKind.allCases.filter { visibleBoxes.contains($0) }.map(\.rawValue), LoupePrefs.Key.visibleBoxes) }
    }
    var editBoxes = false
    var dragBox: BoxKind = BoxKind(rawValue: LoupePrefs.string(LoupePrefs.Key.dragBox) ?? "") ?? .bleed {
        didSet { remember(dragBox.rawValue, LoupePrefs.Key.dragBox) }
    }
    var scopeAll = LoupePrefs.bool(LoupePrefs.Key.scopeAll, default: false) {
        didSet { remember(scopeAll, LoupePrefs.Key.scopeAll) }
    }
    var overrides: [Int: [BoxKind: CGRect]] = [:]
    var boxMessage: String?
    var lastSavedURL: URL?

    // Fonts / preflight
    var fontsDocumentScope = LoupePrefs.bool(LoupePrefs.Key.fontsDocumentScope, default: false) {
        didSet { remember(fontsDocumentScope, LoupePrefs.Key.fontsDocumentScope) }
    }
    var settings = LoupePrefs.decode(PreflightSettings.self, LoupePrefs.Key.preflightSettings) ?? PreflightSettings() {
        didSet { if !persistSuspended { LoupePrefs.encode(settings, LoupePrefs.Key.preflightSettings) } }
    }
    var reportMessage: String?
    var lastReportURL: URL?

    // Callas pdfToolbox
    var callasSettings = CallasSettingsStore.load() {
        didSet { if !persistSuspended, callasSettings != oldValue { CallasSettingsStore.save(callasSettings) } }
    }
    var callasLibrary: [CallasProfile] = []
    /// The chosen profile. Choosing one loads it at once (name, summary, variables with their remembered values)
    /// and remembers it, so the next launch comes back to it.
    var callasSelected: URL? {
        didSet { if callasSelected != oldValue { callasSelectionChanged() } }
    }
    var callasSelectedVariables: [CallasVariable] = []
    var callasSelectedValues: [String: String] = [:]
    var callasSelectedComputed = 0
    var callasSelectedLoading = false
    @ObservationIgnored private var callasInfoToken = 0
    var callasReport: CallasReport?
    var callasRunning = false
    /// Page arranging (reorder, rotate, delete, insert); saves to a new file only.
    let arrangement = PageArrangement()
    /// Phase 2 editing (colour swap / convert, text replace, per-object recolour); Save As only.
    let edit = EditModel()
    /// Set while the "values for this profile" sheet is up (profiles with editable variables).
    var callasVariablePrompt: CallasVariablePrompt?
    var callasVariableStore = CallasVariableStore.load()
    /// Set when a run opened its output in a new window (shown in the results card).
    var callasOpenedResult: URL?
    var callasError: String?
    var showCallasHits = LoupePrefs.bool(LoupePrefs.Key.callasShowHits, default: true) {
        didSet { remember(showCallasHits, LoupePrefs.Key.callasShowHits) }
    }
    var showCallasCompare = false
    var callasImporter = false
    var callasFolderImporter = false
    var callasExport = false
    var callasStatus: CallasStatus = .cliMissing
    var callasFocus: String?
    var callasEngineName = ""
    var licenseTest: CallasLicenseTestResult?
    var licenseTestRunning = false
    /// Why a run made no PDF, in plain words (nil when it did make one).
    func callasOutcome(for r: CallasReport) -> CallasOutcome? {
        let prof = callasLibrary.first { $0.url == callasSelected }
        return CallasOutcomeExplainer.explain(profile: prof, report: r, inputSpots: analysis?.spots.map(\.name))
    }
    var callasSelectedKind: CallasKind? { callasLibrary.first { $0.url == callasSelected }?.kind }


    var thumbnails: [Int: NSImage] = [:]

    // Opening is asynchronous: page 1 appears as soon as PDFKit has the file; everything else follows in the background.
    private(set) var isLoading = true
    private(set) var loadMessage = "Opening…"
    @ObservationIgnored private var afterLoad: [() -> Void] = []
    @ObservationIgnored private var thumbDoc: PDFDocument?
    @ObservationIgnored private var thumbPending = Set<Int>()
    @ObservationIgnored private let thumbQueue = DispatchQueue(label: "ppv.thumbs", qos: .utility)
    var callasLibraryLoading = false

    // Library organisation (view state is remembered between launches; groups live in Application Support)
    enum LibraryGrouping: String, CaseIterable, Identifiable {
        case type, folder, mine
        var id: String { rawValue }
        var label: String { switch self { case .type: "Type"; case .folder: "Folder"; case .mine: "My groups" } }
    }
    var libraryGrouping: LibraryGrouping = LibraryGrouping(rawValue: UserDefaults.standard.string(forKey: "loupe.callas.grouping") ?? "") ?? .type {
        didSet { UserDefaults.standard.set(libraryGrouping.rawValue, forKey: "loupe.callas.grouping") }
    }
    var librarySearch = ""
    var collapsedSections: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "loupe.callas.collapsed") ?? []) {
        didSet { UserDefaults.standard.set(Array(collapsedSections).sorted(), forKey: "loupe.callas.collapsed") }
    }
    var callasGroups = CallasGroupStore.load()
    @ObservationIgnored private var callasLibraryRequested = false

    /// Set once the user chose Don't Save (or saved) in the close prompt, so the window may close.
    @ObservationIgnored var closeConfirmed = false
    @ObservationIgnored var closeGuard: CloseGuard?

    init(url: URL) {
        self.url = url
        Timing.mark("ViewerModel.init begin")
        let lo = LaunchOptions.shared
        persistSuspended = lo.automation && !lo.persistLaunchOptions
        edit.persistSuspended = persistSuspended
        edit.original = url
        pdf = PDFDocument()
        refreshCallasStatus()          // a directory listing, microseconds; no process is started
        beginLoad()
        Timing.mark("ViewerModel.init end")
    }

    var pageCount: Int { pdf.pageCount }
    var fileName: String { url.lastPathComponent }

    /// Runs `block` now if the document is open, otherwise once it has opened.
    func whenLoaded(_ block: @escaping () -> Void) {
        if isLoading { afterLoad.append(block) } else { block() }
    }

    /// True for a OneDrive/iCloud placeholder whose bytes are not on disk yet (reading it downloads it).
    private static func isDataless(_ url: URL) -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return false }
        return (st.st_flags & 0x4000_0000) != 0     // SF_DATALESS
    }

    private final class Opened: @unchecked Sendable {
        var pdf: PDFDocument?; var thumbs: PDFDocument?; var mu: MuDocument?; var error: String?
    }

    /// Opens the PDF off the main thread (a placeholder file may need downloading first).
    private func beginLoad() {
        isLoading = true
        let url = self.url
        loadMessage = Self.isDataless(url) ? "Downloading from the cloud…" : "Opening…"
        Task.detached(priority: .userInitiated) {
            let o = Opened()
            Timing.mark("load: start")
            o.pdf = Timing.span("PDFDocument(url:)") { PDFDocument(url: url) }
            o.thumbs = PDFDocument(url: url)
            do { o.mu = try Timing.span("MuDocument(url:)") { try MuDocument(url: url) } } catch { o.error = "\(error)" }
            await MainActor.run { self.finishLoad(o) }
        }
    }

    private func finishLoad(_ o: Opened) {
        pdf = o.pdf ?? PDFDocument()
        thumbDoc = o.thumbs
        if let m = o.mu { mu = m; cache = RenderCache(mu: m) }
        if o.pdf == nil { analysisError = o.error ?? "Can't open this PDF." }
        isLoading = false
        Timing.mark("document ready, pages=\(pdf.pageCount)")
        runAnalysis()
        let blocks = afterLoad; afterLoad = []
        for b in blocks { b() }
    }

    func reload() {
        pdf = PDFDocument()
        overrides = [:]
        thumbnails = [:]; thumbPending = []
        mu = nil; cache = nil; analysis = nil
        beginLoad()
    }

    func runAnalysis() {
        guard mu != nil else { return }
        analyzing = true
        let s = settings
        let url = self.url
        Task.detached(priority: .utility) {
            // A private MuPDF document, so the analysis never holds the lock that page rendering needs.
            let result = Result { () throws -> DocAnalysis in
                let doc = try MuDocument(url: url)
                return try Timing.span("mu.analyze (whole document)") { try doc.analyze(hairlinePt: s.hairlinePt, tacLimit: s.tacLimit, coverageDPI: 72) }
            }
            await MainActor.run {
                Timing.mark("analysis applied")
                self.analyzing = false
                switch result {
                case .success(let a): self.analysis = a; self.analysisError = nil
                case .failure(let e): self.analysisError = "\(e)"
                }
            }
        }
    }

    /// Thumbnails are made when a sidebar row scrolls into view, on a background queue.
    func requestThumbnail(_ i: Int) {
        guard thumbnails[i] == nil, !thumbPending.contains(i), let doc = thumbDoc else { return }
        thumbPending.insert(i)
        let box = Opened(); box.thumbs = doc
        thumbQueue.async {
            let img = box.thumbs?.page(at: i)?.thumbnail(of: CGSize(width: 300, height: 300), for: .mediaBox)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.thumbPending.remove(i)
                if let img { self.thumbnails[i] = img }
            } }
        }
    }

    // MARK: navigation & zoom
    func request(_ r: CanvasRequest) {
        switch r {
        case .fitPage: rememberZoom("fitPage")
        case .fitWidth: rememberZoom("fitWidth")
        case .actual: rememberZoom("actual")
        case .magnify(let m): rememberZoom("custom", magnification: m)
        default: break
        }
        requestHandler?(r)
    }
    func zoom(by f: Double) { request(.magnify(min(32, max(0.1, magnification * f)))) }
    func go(_ delta: Int) { goTo(currentPage + delta) }
    func goTo(_ p: Int) {
        let n = max(0, min(pageCount - 1, p))
        currentPage = n
        request(.scrollToPage(n))
    }

    @ObservationIgnored private var statsMemo: [String: (coverage: [Double], tacMax: Double, overPct: Double)] = [:]
    /// TAC statistics for the current limit from the 144 dpi raster (nil until rendered).
    func tacStats(page: Int) -> (tacMax: Double, overPct: Double)? {
        guard let r = cache?.raster(page: page, dpi: 144) else { return nil }
        let k = "\(page)|\(settings.tacLimit)"
        if let m = statsMemo[k] { return (m.tacMax, m.overPct) }
        let st = r.stats(tacLimit: settings.tacLimit)
        statsMemo[k] = st
        return (st.tacMax, st.overPct)
    }

    // MARK: plates
    var pageAnalysis: PageAnalysis? { analysis?.pages[safe: currentPage] }

    func swatch(for name: String) -> Color {
        switch name {
        case "Cyan": return Color(red: 0, green: 0.68, blue: 0.94)
        case "Magenta": return Color(red: 0.93, green: 0, blue: 0.55)
        case "Yellow": return Color(red: 1, green: 0.95, blue: 0)
        case "Black": return Color(red: 0.14, green: 0.12, blue: 0.13)
        default:
            if let s = analysis?.spots.first(where: { $0.name == name }), s.rgb.count == 3 { return Color(red: s.rgb[0], green: s.rgb[1], blue: s.rgb[2]) }
            return .gray
        }
    }

    var plateRows: [PlateRow] {
        guard let p = pageAnalysis else { return [] }
        return p.plates.map { pl in
            let spot = analysis?.spots.first { $0.name == pl.name }
            let detail = pl.process ? "Process" : "Spot · \(spot?.colorSpace ?? "") → \(spot?.alternate ?? "") C\(fmt(pl.cmyk[0], 0)) M\(fmt(pl.cmyk[1], 0)) Y\(fmt(pl.cmyk[2], 0)) K\(fmt(pl.cmyk[3], 0))"
            return PlateRow(name: pl.name, isProcess: pl.process, color: swatch(for: pl.name), cmyk: pl.cmyk, coverage: pl.coverage, detail: detail)
        }
    }

    /// Every plate in the document (process + all spots), for consistent toggles across pages.
    var allPlateNames: [String] { ["Cyan", "Magenta", "Yellow", "Black"] + (analysis?.spots.map(\.name) ?? []) }

    func isEnabled(_ plate: String) -> Bool { plateEnabled[plate] ?? true }
    func setEnabled(_ plate: String, _ on: Bool) {
        plateEnabled[plate] = on
        if !on { outputPreview = true }
    }
    func showOnly(process: Bool?) {
        for n in allPlateNames {
            let isProc = ["Cyan", "Magenta", "Yellow", "Black"].contains(n)
            plateEnabled[n] = process == nil ? true : (process! == isProc)
        }
        outputPreview = true
    }

    // MARK: boxes
    func originalBox(page: Int, _ k: BoxKind) -> CGRect {
        guard let p = pdf.page(at: page) else { return .zero }
        switch k {
        case .media: return p.bounds(for: .mediaBox)
        case .crop: return p.bounds(for: .cropBox)
        case .bleed: return p.bounds(for: .bleedBox)
        case .trim: return p.bounds(for: .trimBox)
        case .art: return p.bounds(for: .artBox)
        }
    }
    func box(page: Int, _ k: BoxKind) -> CGRect { overrides[page]?[k] ?? originalBox(page: page, k) }
    func isExplicit(page: Int, _ k: BoxKind) -> Bool {
        if overrides[page]?[k] != nil { return true }
        return analysis?.pages[safe: page]?.box(k)?.explicit ?? true
    }

    func setBox(page: Int, _ k: BoxKind, _ r: CGRect) {
        let rect = r.standardized
        let pages = scopeAll ? Array(0..<pageCount) : [page]
        for p in pages { overrides[p, default: [:]][k] = rect }
        boxMessage = nil
    }

    var editCount: Int { overrides.values.reduce(0) { $0 + $1.count } }
    var edits: [BoxEdit] { overrides.sorted { $0.key < $1.key }.flatMap { p, d in d.sorted { $0.key.rawValue < $1.key.rawValue }.map { BoxEdit(page: p, box: $0.key, rect: $0.value) } } }

    func revertBoxes() { overrides = [:]; boxMessage = "Edits reverted." }

    func copyBoxesToAllPages() {
        let src = currentPage
        for p in 0..<pageCount where p != src {
            for k in BoxKind.allCases { overrides[p, default: [:]][k] = box(page: src, k) }
        }
        for k in BoxKind.allCases { overrides[src, default: [:]][k] = box(page: src, k) }
        boxMessage = "Copied page \(src + 1) boxes to all \(pageCount) pages (unsaved)."
    }

    func bleedFromTrim(mm: Double) {
        let d = mm / ptToMM
        let pages = scopeAll ? Array(0..<pageCount) : [currentPage]
        for p in pages {
            let t = box(page: p, .trim)
            let media = box(page: p, .media)
            let b = t.insetBy(dx: -d, dy: -d).intersection(media)
            overrides[p, default: [:]][.bleed] = b
        }
        boxMessage = "BleedBox = TrimBox + \(fmt(mm, 1)) mm (clipped to MediaBox) on \(scopeAll ? "all pages" : "page \(currentPage + 1)")."
    }

    func defaultCopyURL() -> URL {
        let base = url.deletingPathExtension().lastPathComponent
        var u = url.deletingLastPathComponent().appendingPathComponent("\(base)-boxes.pdf")
        var n = 2
        while FileManager.default.fileExists(atPath: u.path) { u = url.deletingLastPathComponent().appendingPathComponent("\(base)-boxes-\(n).pdf"); n += 1 }
        return u
    }

    func saveCopy(to dest: URL? = nil) {
        guard editCount > 0 else { boxMessage = "No box edits to save."; return }
        let d = dest ?? defaultCopyURL()
        do {
            try BoxSaver.save(source: url, edits: edits, destination: d, overwrite: false)
            lastSavedURL = d
            boxMessage = "Saved copy with \(editCount) box edit(s): \(d.lastPathComponent)"
        } catch { boxMessage = "Save failed: \(error)" }
    }

    func saveCopyAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = defaultCopyURL().lastPathComponent
        panel.directoryURL = url.deletingLastPathComponent()
        if panel.runModal() == .OK, let u = panel.url { saveCopy(to: u) }
    }

    func overwrite() {
        guard editCount > 0 else { boxMessage = "No box edits to save."; return }
        do {
            let backup = try BoxSaver.save(source: url, edits: edits, destination: nil, overwrite: true)
            lastSavedURL = url
            let msg = "Saved into \(url.lastPathComponent) (incremental update). Backup: \(backup?.lastPathComponent ?? "—")"
            reload()
            boxMessage = msg
        } catch { boxMessage = "Save failed: \(error)" }
    }

    // MARK: report
    var findings: [Finding] { analysis.map { Preflight.evaluate($0, settings) } ?? [] }

    func exportReports(to dir: URL? = nil) {
        guard let a = analysis else { reportMessage = "Analysis not ready."; return }
        let folder = dir ?? url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent + "-preflight"
        let rep = PreflightReport(file: url, analysis: a, settings: settings)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let html = folder.appendingPathComponent(base + ".html")
            let json = folder.appendingPathComponent(base + ".json")
            let pdfURL = folder.appendingPathComponent(base + ".pdf")
            try rep.html().write(to: html, atomically: true, encoding: .utf8)
            try rep.jsonData().write(to: json)
            try ReportPDF.write(html: rep.html(), to: pdfURL)
            lastReportURL = html
            reportMessage = "Exported \(base).html, .json and .pdf next to the PDF."
        } catch { reportMessage = "Export failed: \(error)" }
    }

    func reveal(_ u: URL?) { if let u { NSWorkspace.shared.activateFileViewerSelecting([u]) } }

    // MARK: automation
    func applyLaunchOptions(_ o: LaunchOptions) {
        if let p = o.page { currentPage = max(0, min(pageCount - 1, p - 1)) }
        if let t = o.tab, let tt = InspectorTab(rawValue: t) { tab = tt }
        if let m = o.mode, let mm = DisplayMode(rawValue: m) { displayMode = mm }
        if o.outputPreview { outputPreview = true }
        for p in o.platesOff { setEnabled(p, false) }
        if o.tacOverlay { tacOverlay = true; outputPreview = true }
        if let l = o.tacLimit { settings.tacLimit = l }
        if o.editBoxes { editBoxes = true }
        if let d = o.dragBox, let k = BoxKind(rawValue: d) { dragBox = k }
        if o.scopeAll { scopeAll = true }
        for (name, v) in o.boxEdits where v.count == 4 {
            if let k = BoxKind(rawValue: name) { setBox(page: currentPage, k, CGRect(x: v[0] / ptToMM, y: v[1] / ptToMM, width: (v[2] - v[0]) / ptToMM, height: (v[3] - v[1]) / ptToMM)) }
        }
        if o.fontsScope == "document" { fontsDocumentScope = true }
        if o.hideSidebar { sidebarVisibility = .detailOnly }
        if let v = o.boxesOn { showBoxes = v }
        if let v = o.measurementsOn { showBoxMeasurements = v }
        if let v = o.inspectorOn { showInspector = v }
        if let h = o.hoverMM { simulatedHover = (currentPage, CGPoint(x: h.x / ptToMM, y: h.y / ptToMM)) }
        applyCallasLaunchOptions(o)
        applyArrangeLaunchOptions(o)
        applyEditLaunchOptions(o)
    }

    func applyEditLaunchOptions(_ o: LaunchOptions) {
        guard o.editTab || !o.editOps.isEmpty || o.editPickMM != nil || o.editMarqueeMM != nil || o.editSave != nil || o.editPreview else { return }
        showBoxes = false      // box labels would sit on top of the content being edited
        if o.editTab || o.editPickMM != nil || o.editMarqueeMM != nil { setInlineEdit(true) }
        for spec in o.editOps {
            do { edit.add(try EditOp.parseLaunch(spec, currentPage: currentPage)) } catch { edit.error = "\(error)" }
        }
        let page = currentPage
        let b = pdf.page(at: page)?.bounds(for: .mediaBox) ?? .zero
        func waitForObjects(_ attempts: Int, _ then: @escaping () -> Void) {
            if edit.objects[page] == nil || edit.liveBusy {
                if attempts > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { waitForObjects(attempts - 1, then) } }
                return
            }
            then()
        }
        func steps(_ list: [() -> Void]) {   // one step at a time, each after the live view has caught up
            guard let first = list.first else { return }
            waitForObjects(60) { first(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { steps(Array(list.dropFirst())) } }
        }
        var list: [() -> Void] = []
        if let mm = o.editPickMM {
            list.append { [self] in edit.pick(page: page, at: CGPoint(x: b.minX + mm.x / ptToMM, y: b.maxY - mm.y / ptToMM)) }
        }
        func pt(_ mm: CGPoint) -> CGPoint { CGPoint(x: b.minX + mm.x / ptToMM, y: b.maxY - mm.y / ptToMM) }
        for mm in o.editPickAddMM { list.append { [self] in edit.toggle(page: page, at: pt(mm)) } }
        if let r = o.editMarqueeMM {
            let a = pt(CGPoint(x: r.minX, y: r.minY)), z = pt(CGPoint(x: r.maxX, y: r.maxY))
            let rect = CGRect(x: min(a.x, z.x), y: min(a.y, z.y), width: abs(z.x - a.x), height: abs(z.y - a.y))
            list.append { [self] in
                if o.editMarqueeShow { edit.marquee = (page, rect) }
                else { edit.select(page: page, objects: PageObjects.pick(edit.currentObjects(page: page) ?? [], in: rect)) }
            }
        }
        if let d = o.editMoveMM { list.append { [self] in edit.moveSelection(dx: d.x / ptToMM, dy: -d.y / ptToMM) } }
        for (spec, commit) in [(o.editResize, true), (o.editResizeDrag, false)] {
            guard let spec, let h = PageObjects.Handle(rawValue: spec.handle) else { continue }
            list.append { [self] in
                guard let s = edit.selected, let box = edit.isMultiSelection ? edit.selectionBox(page: s.page) : s.object.rect else { return }
                let r = PageObjects.resize(box, handle: h, dx: spec.d.x / ptToMM, dy: -spec.d.y / ptToMM, proportional: false)
                if commit { edit.scaleSelection(sx: r.sx, sy: r.sy, ax: r.ax, ay: r.ay) } else { edit.resizing = (s.page, r.sx, r.sy, r.ax, r.ay) }
            }
        }
        if let c = o.editRecolour, let spec = try? ColourSpec.parse(c) {
            list.append { [self] in
                if o.editRecolourStroke { edit.recolourStroke = true; edit.strokeTo = ColourDraft(spec) } else { edit.recolourTo = ColourDraft(spec) }
                if o.editRecolourAdd { edit.addRecolourForSelection() }
            }
        }
        if let t = o.editSetText { list.append { [self] in if let s = edit.selected { edit.setText(page: s.page, object: s.object, to: t) } } }
        if o.editUndo > 0 { list.append { [self] in for _ in 0..<o.editUndo { edit.undo() } } }
        if o.editRedo > 0 { list.append { [self] in for _ in 0..<o.editRedo { edit.redo() } } }
        if let d = o.editDragMM { list.append { [self] in if let s = edit.selected { edit.dragging = (s.page, s.object.i, d.x / ptToMM, -d.y / ptToMM) } } }
        if let t = o.editTextOpen { list.append { [self] in if let s = edit.selected, s.object.canEditText { edit.textDraft = t.isEmpty ? edit.currentText(page: s.page, object: s.object) : t; edit.textEditing = s } } }
        if let pop = o.editPopover { list.append { [self] in edit.colourPopover = pop == "stroke" ? .stroke : .fill } }
        if let t = o.editTool, let tool = EditModel.EditTool(rawValue: t) { list.append { [self] in edit.tool = tool } }
        list.append { [self] in afterEditOpsReady(o) }
        steps(list)
    }

    private func afterEditOpsReady(_ o: LaunchOptions) {
        if o.editPreview { edit.preview(original: url, focusPage: currentPage) }
        if let s = o.editSave { saveEdits(to: URL(fileURLWithPath: s)) }
    }

    /// "Edit Text" in the floating bar: opens the in-place editor on the selected text.
    func requestTextEdit() {
        guard let s = edit.selected, s.object.canEditText else { return }
        edit.textDraft = edit.currentText(page: s.page, object: s.object)
        edit.textEditing = s
    }

    /// The pencil: edit page content in place (select, drag, recolour, double-click text).
    func setInlineEdit(_ on: Bool) {
        guard on != edit.inline else { return }
        if on {
            if arrangement.active { toggleArranging() }
            editBoxes = false
            edit.inline = true
            edit.loadObjects(url: url, page: currentPage)
            request(.focus)
        } else {
            edit.textEditing = nil
            edit.colourPopover = nil
            edit.dragging = nil
            edit.selected = nil
            edit.inline = false
        }
    }

    /// Save As… (or a forced path from automation): replays the edits from the original into a new file, then opens it.
    func saveEdits(to forced: URL? = nil) {
        guard edit.hasOps, let out = forced ?? edit.chooseSaveLocation(url) else { return }
        edit.save(original: url, to: out) { [weak self] saved in
            guard let self, let saved else { return }
            self.openInNewLoupeWindow(saved)
        }
    }

    func applyArrangeLaunchOptions(_ o: LaunchOptions) {
        guard o.arrange, pageCount > 0 else { return }
        toggleArranging()
        if let spec = o.arrangeSpec {
            let extras = o.arrangeExtras.map { URL(fileURLWithPath: $0) }
            do {
                let items = try PageArranger.parse(spec: spec, extrasCount: extras.count)
                arrangement.extras = extras
                arrangement.entries = items.map { ArrangeEntry(item: $0) }
            } catch { arrangement.error = "\(error)" }
        }
        if let out = o.arrangeSave {
            saveArrangement(to: URL(fileURLWithPath: out))
        }
    }

    // MARK: Callas
    func applyCallasLaunchOptions(_ o: LaunchOptions) {
        if let p = o.callasCLI, !p.isEmpty { callasSettings.cliPath = p }
        if let ls = o.callasLicense, !ls.isEmpty {
            callasSettings.licenseServer = ls
            callasSettings.engine = .licenseServer
        }
        var folders: [URL] = []
        if let f = o.callasFolder { folders.append(URL(fileURLWithPath: f, isDirectory: true)) }
        if !folders.isEmpty { callasLibrary = CallasLibrary.scan(folders: folders) }
        else if o.callasProfile != nil || o.tab == "callas" { ensureCallasLibrary() }
        if let g = o.callasGrouping, let v = LibraryGrouping(rawValue: g) { libraryGrouping = v }
        if let f = o.callasFilter { librarySearch = f }
        if let name = o.callasProfile {
            callasSelected = callasLibrary.first { $0.name == name || $0.url.lastPathComponent == name || $0.url.deletingPathExtension().lastPathComponent == name || $0.url.path.hasSuffix(name) }?.url
                ?? (name.hasSuffix(".kfpx") ? URL(fileURLWithPath: name) : callasSelected)
            if let sel = callasSelected, !callasLibrary.contains(where: { $0.url == sel }), let p = try? KfpxMetadata.load(url: sel) {
                callasLibrary.append(p)
            }
        } else if callasSelected == nil {
            restoreLastCallasProfile()
            if callasSelected == nil { callasSelected = callasLibrary.first?.url }
        }
        refreshCallasStatus()
        if o.callasNoOpenResult { callasSettings.openResultInNewWindow = false }
        if o.callasBundledLibrary { callasSettings.includeBundledLibrary = true; if bundledLibraryFolder != nil { setIncludeBundled(true) } }
        if o.persistLaunchOptions, let f = o.callasFolder, !callasSettings.libraryFolders.contains(f) { addLibraryFolders([URL(fileURLWithPath: f, isDirectory: true)]) }
        if o.callasRun { startCallasRun(prompt: false) }
        else if o.callasTestLicense { testLicenseServer() }
        else if o.callasActivate { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.startCallasRun(prompt: true) } }
    }

    /// Recomputes whether pdfToolbox can run (CLI present and executable, licence server well-formed).
    func refreshCallasStatus() {
        callasStatus = CallasEnvironment.status(callasSettings)
    }

    func saveCallasSettings() {
        if !persistSuspended { CallasSettingsStore.save(callasSettings) }
        refreshCallasStatus()
    }

    /// Called when the Callas tab is first shown (never at open). Shows what was remembered last time at once,
    /// then rescans the folders in the background, reading only new or changed profiles.
    func ensureCallasLibrary() {
        guard !callasLibraryRequested else { return }
        callasLibraryRequested = true
        refreshCallasLibrary()
    }

    /// The CLI's own profile library, when it exists and the user has switched it on.
    var bundledLibraryFolder: URL? {
        guard case .ready(let bin) = callasStatus else { return nil }
        return CallasLibrary.bundledFolder(cli: bin)
    }

    private var libraryScanFolders: [URL] {
        var f = callasSettings.libraryFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if callasSettings.includeBundledLibrary, let b = bundledLibraryFolder { f.append(b) }
        return f
    }

    func refreshCallasLibrary() {
        let folders = libraryScanFolders
        guard !folders.isEmpty else { return }
        callasLibraryRequested = true
        let cache = CallasLibraryCache.load()
        merge(into: cache.profiles(under: folders))
        callasLibraryLoading = true
        Task.detached(priority: .utility) {
            var c: CallasLibraryCache? = cache
            let lib = Timing.span("callas library scan (background)") { CallasLibrary.scan(folders: folders, cache: &c) }
            c?.save()
            await MainActor.run {
                self.callasLibraryLoading = false
                self.callasLibrary = self.callasLibrary.filter { p in !folders.contains { p.url.path.hasPrefix($0.standardizedFileURL.path + "/") } }
                self.merge(into: lib)
            }
        }
    }

    /// Folder label for "Folder" grouping: the first sub-folder under the library folder it came from.
    func folderGroup(for p: CallasProfile) -> String {
        for root in libraryScanFolders {
            let r = root.standardizedFileURL.path + "/"
            if p.url.path.hasPrefix(r) {
                let rel = String(p.url.path.dropFirst(r.count))
                let comps = rel.split(separator: "/")
                let top = comps.count > 1 ? String(comps[0]) : root.lastPathComponent
                return root == bundledLibraryFolder ? "callas library · \(top)" : top
            }
        }
        return p.url.deletingLastPathComponent().lastPathComponent
    }

    func setIncludeBundled(_ on: Bool) {
        callasSettings.includeBundledLibrary = on
        saveCallasSettings()
        guard let b = bundledLibraryFolder else { return }
        if on {
            // callas ships ~20 groups; start them collapsed so the list stays short
            let tops = (try? FileManager.default.contentsOfDirectory(atPath: b.path)) ?? []
            for t in tops where !t.hasPrefix(".") { collapsedSections.insert("folder:callas library · \(t)") }
            refreshCallasLibrary()
        } else {
            callasLibrary.removeAll { $0.url.path.hasPrefix(b.standardizedFileURL.path + "/") }
        }
    }

    func toggleCollapsed(_ key: String) {
        if collapsedSections.contains(key) { collapsedSections.remove(key) } else { collapsedSections.insert(key) }
    }

    // MARK: user-defined groups (paths only; the .kfpx files are never touched)
    func newGroup(_ name: String, adding p: CallasProfile? = nil) {
        if let id = callasGroups.add(group: name) {
            if let p { callasGroups.add(path: p.url.path, to: id) }
            callasGroups.save()
        }
    }
    func renameGroup(_ id: String, to name: String) { callasGroups.rename(id, to: name); callasGroups.save() }
    func deleteGroup(_ id: String) { callasGroups.delete(id); callasGroups.save() }
    func addToGroup(_ p: CallasProfile, _ id: String) { callasGroups.add(path: p.url.path, to: id); callasGroups.save() }
    func removeFromGroup(_ p: CallasProfile, _ id: String) { callasGroups.remove(path: p.url.path, from: id); callasGroups.save() }

    private func merge(into profiles: [CallasProfile]) {
        var lib = callasLibrary
        for p in profiles where !lib.contains(where: { $0.url == p.url }) { lib.append(p) }
        callasLibrary = lib.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        restoreLastCallasProfile()
    }

    private func callasSelectionChanged() {
        if let u = callasSelected { remember(u.standardizedFileURL.path, LoupePrefs.Key.callasLastProfile) }
        callasError = nil
        loadCallasSelection()
    }

    /// Reads the selected profile's variables and the values remembered for it (shown in the pinned run header).
    func loadCallasSelection() {
        callasInfoToken += 1
        let token = callasInfoToken
        callasSelectedVariables = []; callasSelectedValues = [:]; callasSelectedComputed = 0
        guard let u = callasSelected else { callasSelectedLoading = false; return }
        callasSelectedLoading = true
        let store = callasVariableStore
        Task.detached(priority: .userInitiated) {
            let all = CallasVariables.load(url: u)
            let values = store.values(for: u, variables: all)
            await MainActor.run {
                guard token == self.callasInfoToken else { return }
                self.callasSelectedLoading = false
                self.callasSelectedVariables = all.filter(\.editable)
                self.callasSelectedValues = values
                self.callasSelectedComputed = all.filter(\.computed).count
            }
        }
    }

    /// Re-selects the profile chosen last time (once per window, when nothing is selected yet).
    func restoreLastCallasProfile() {
        guard callasSelected == nil, let path = LoupePrefs.string(LoupePrefs.Key.callasLastProfile) else { return }
        if let hit = callasLibrary.first(where: { $0.url.standardizedFileURL.path == path }) { callasSelected = hit.url; return }
        let u = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path), let p = try? KfpxMetadata.load(url: u) {
            callasLibrary.append(p)
            callasSelected = p.url
        }
    }

    /// Up/down in the profile list (keyboard).
    func moveCallasSelection(by d: Int, in order: [CallasProfile]) {
        guard !order.isEmpty else { return }
        let i = order.firstIndex { $0.url == callasSelected } ?? (d > 0 ? -1 : order.count)
        callasSelected = order[max(0, min(order.count - 1, i + d))].url
    }

    /// Profiles are only ever read, from wherever they are. Nothing is copied or modified.
    func addProfiles(_ urls: [URL]) {
        var failed: [String] = []
        for u in urls {
            let std = u.standardizedFileURL
            guard std.pathExtension.lowercased() == "kfpx" else { failed.append(std.lastPathComponent); continue }
            let scoped = std.startAccessingSecurityScopedResource()
            defer { if scoped { std.stopAccessingSecurityScopedResource() } }
            if let p = try? KfpxMetadata.load(url: std) {
                if !callasLibrary.contains(where: { $0.url == std }) { callasLibrary.append(p) }
                callasSelected = std
            } else { failed.append(std.lastPathComponent) }
        }
        callasError = failed.isEmpty ? nil : "Could not read: \(failed.joined(separator: ", "))"
        callasLibrary.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func addLibraryFolders(_ urls: [URL]) {
        for u in urls {
            let p = u.standardizedFileURL.path
            if !callasSettings.libraryFolders.contains(p) { callasSettings.libraryFolders.append(p) }
        }
        saveCallasSettings()
        refreshCallasLibrary()
    }

    func removeLibraryFolder(_ path: String) {
        callasSettings.libraryFolders.removeAll { $0 == path }
        saveCallasSettings()
        callasLibrary.removeAll { $0.url.path.hasPrefix(path + "/") }
        refreshCallasLibrary()
    }

    func importDroppedKFPx(_ providers: [NSItemProvider]) -> Bool {
        var any = false
        for p in providers where p.canLoadObject(ofClass: URL.self) {
            any = true
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async {
                    var isDir: ObjCBool = false
                    FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                    if isDir.boolValue { self.addLibraryFolders([url]) }
                    else { self.addProfiles([url]) }
                }
            }
        }
        return any
    }

    func autoDetectCLI() {
        if let u = CallasLocate.autoDetect() {
            callasSettings.cliPath = u.path
            callasError = nil
        } else {
            callasError = "No pdfToolbox CLI found in /Applications/callas pdfToolbox*. Install it first, then try Auto-detect again, or choose the binary."
        }
        saveCallasSettings()
    }

    /// One real, tiny `--quickpdfinfo` job (see CallasLicenseTest). Never alongside a profile run.
    func testLicenseServer() {
        guard !licenseTestRunning, !callasRunning else { return }
        licenseTestRunning = true
        licenseTest = nil
        let settings = callasSettings
        Task.detached(priority: .userInitiated) {
            let result = CallasLicenseTest.run(settings: settings)
            await MainActor.run {
                self.licenseTest = result
                self.licenseTestRunning = false
            }
        }
    }

    func chooseCLI() {
        let p = NSOpenPanel()
        p.canChooseDirectories = false
        p.canChooseFiles = true
        p.allowsMultipleSelection = false
        p.treatsFilePackagesAsDirectories = true
        p.message = "Choose the pdfToolbox command-line binary"
        p.prompt = "Choose"
        if p.runModal() == .OK, let u = p.url { callasSettings.cliPath = u.path; callasError = nil; saveCallasSettings() }
    }

    func chooseOutputFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Choose"
        if p.runModal() == .OK, let u = p.url { callasSettings.outputFolder = u.path; saveCallasSettings() }
    }

    /// The Run button and automation both come through here. A profile with editable variables first asks for their
    /// values (a sheet; remembered per profile). Automation skips the sheet and uses remembered/overridden values.
    func runCallas() { startCallasRun(prompt: false) }

    func startCallasRun(prompt: Bool) {
        guard !licenseTestRunning, !callasRunning, callasVariablePrompt == nil else { return }
        guard let profile = callasSelected else { callasError = "Choose a profile first."; return }
        callasError = nil
        let overrides = LaunchOptions.shared.callasVars
        let store = callasVariableStore
        let showSheet = prompt || LaunchOptions.shared.callasVariablesSheet
        Task.detached(priority: .userInitiated) {
            let all = CallasVariables.load(url: profile)
            let editable = all.filter(\.editable)
            await MainActor.run {
                guard !editable.isEmpty else { self.performCallasRun(variableArgs: []); return }
                var values = store.values(for: profile, variables: all)
                for (k, v) in overrides where editable.contains(where: { $0.key == k }) { values[k] = v }
                let name = self.callasLibrary.first { $0.url == profile }?.name ?? profile.deletingPathExtension().lastPathComponent
                let p = CallasVariablePrompt(profile: profile, title: name, variables: editable, values: values,
                                             computedCount: all.filter(\.computed).count)
                if showSheet { self.callasVariablePrompt = p }
                else { self.confirmCallasVariables(p) }
            }
        }
    }

    func confirmCallasVariables(_ p: CallasVariablePrompt) {
        let missing = CallasVariables.missing(values: p.values, variables: p.variables)
        guard missing.isEmpty else {
            callasVariablePrompt = nil
            callasError = "This profile needs a value for: \(missing.map(\.label).joined(separator: ", ")). Run it again and choose one."
            return
        }
        callasVariableStore.remember(p.values, for: p.profile)
        callasVariableStore.save()
        if p.profile == callasSelected { callasSelectedValues = p.values }
        callasVariablePrompt = nil
        performCallasRun(variableArgs: CallasVariables.arguments(values: p.values, variables: p.variables))
    }

    private func performCallasRun(variableArgs: [String]) {
        guard !licenseTestRunning, !callasRunning else { return }
        guard let profile = callasSelected else { callasError = "Choose a profile first."; return }
        refreshCallasStatus()
        let settings = callasSettings
        let engine: any CallasEngine
        do { engine = try CallasEnvironment.makeEngine(settings) }
        catch { callasError = "\(error)"; return }
        callasError = nil
        callasRunning = true
        callasReport = nil
        callasOpenedResult = nil
        callasFocus = nil
        let input = url
        let outDir = CallasOutput.directory(for: input, settings: settings)
        let autoCompare = LaunchOptions.shared.callasCompare
        Task.detached(priority: .userInitiated) {
            let result = Result { try engine.run(profile: profile, input: input, outputDir: outDir, settings: settings, variables: variableArgs) }
            await MainActor.run {
                self.callasRunning = false
                switch result {
                case .success(let r):
                    self.callasReport = r
                    self.callasEngineName = engine.displayName
                    if autoCompare, r.outputPDF != nil { self.showCallasCompare = true }
                    self.presentCallasResult(r, openInNewWindow: settings.openResultInNewWindow)
                case .failure(let e):
                    self.callasError = "\(e)"
                }
            }
        }
    }

    func toggleArranging() {
        if arrangement.active { arrangement.end() }
        else if pageCount > 0 { setInlineEdit(false); arrangement.begin(url: url, pageCount: pageCount); sidebarVisibility = .all }
    }

    /// Asks where to save, writes the arranged pages as a new PDF, then opens it in its own window.
    func saveArrangement(to forced: URL? = nil) {
        guard let out = forced ?? arrangement.chooseSaveLocation() else { return }
        arrangement.save(to: out) { [weak self] saved in
            guard let self, let saved else { return }
            self.openInNewLoupeWindow(saved)
        }
    }

    func focusCallas(_ f: CallasFinding) {
        callasFocus = (callasFocus == f.id) ? nil : f.id
        if let p = f.hits.compactMap(\.page).first { currentPage = max(0, p - 1); request(.scrollToPage(max(0, p - 1))) }
    }

    /// A run that made a PDF opens it in its own Loupe window (the original stays where it is).
    /// A run that made none (a report-only check) leaves the report showing in this window's Callas tab.
    private func presentCallasResult(_ r: CallasReport, openInNewWindow: Bool) {
        guard let out = r.outputPDF, FileManager.default.fileExists(atPath: out.path) else {
            showInspector = true
            tab = .callas
            return
        }
        guard openInNewWindow else { return }
        openInNewLoupeWindow(out)
    }

    /// Opens `url` as its own document window. If an earlier run's output is already open at that path it is closed
    /// first, so the window shows the new file rather than the stale one.
    func openInNewLoupeWindow(_ out: URL) {
        let dc = NSDocumentController.shared
        let fresh = out.standardizedFileURL
        if let existing = dc.document(for: fresh) { existing.close() }
        dc.openDocument(withContentsOf: fresh, display: true) { [weak self] _, _, err in
            Task { @MainActor in
                if let err { self?.callasError = "Couldn't open the result: \(err.localizedDescription)" }
                else { self?.callasOpenedResult = fresh }
            }
        }
    }

    func openProcessed() {
        guard let u = callasReport?.outputPDF else { return }
        openInNewLoupeWindow(u)
    }

    func revealInFinder(_ u: URL?) {
        guard let u else { return }
        NSWorkspace.shared.activateFileViewerSelecting([u])
    }
}

struct CallasVariablePrompt: Identifiable {
    let id = UUID()
    var profile: URL
    var title: String
    var variables: [CallasVariable]
    var values: [String: String]
    var computedCount: Int
    static let empty = CallasVariablePrompt(profile: URL(fileURLWithPath: "/"), title: "", variables: [], values: [:], computedCount: 0)
    var changed: Int { variables.filter { values[$0.key] != $0.defaultValue }.count }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
