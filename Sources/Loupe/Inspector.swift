// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import SwiftUI
import AppKit
import PrintCore

struct InspectorView: View {
    let model: ViewerModel
    private func scrollIfAsked(_ proxy: ScrollViewProxy) {
        guard let target = LaunchOptions.shared.inspectorScroll else { return }
        let id = (target == "bottom" && model.tab == .callas) ? "callas-library-end" : "inspector-bottom"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { proxy.scrollTo(id, anchor: .bottom) }
    }
    var body: some View {
        @Bindable var m = model
        VStack(spacing: 0) {
            Picker("Inspector", selection: $m.tab) {
                ForEach(InspectorTab.allCases) { t in Label(t.label, systemImage: t.symbol).tag(t) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12).padding(.vertical, 10)
            Divider()
            if model.tab == .callas {
                CallasRunHeader(model: model)
                Divider()
            }
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // The Callas tab has its own pinned header with the selected profile, so no big title there.
                    if model.tab != .callas { Text(model.tab.label).font(.title2.weight(.semibold)) }
                    if let e = model.analysisError { Label(e, systemImage: "exclamationmark.octagon.fill").foregroundStyle(.red) }
                    switch model.tab {
                    case .separations: SeparationsTab(model: model)
                    case .boxes: BoxesTab(model: model)
                    case .fonts: FontsTab(model: model)
                    case .preflight: PreflightTab(model: model)
                    case .callas: CallasTab(model: model)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(height: 1).id("inspector-bottom")
            }
            .onChange(of: model.callasLibrary.count) { _, _ in scrollIfAsked(proxy) }
            .onAppear { scrollIfAsked(proxy) }
            }
        }
    }
}

/// Rounded card used for inspector sections.
struct Card<Content: View>: View {
    var title: String?
    var symbol: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Label(title, systemImage: symbol ?? "circle").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.6)))
    }
}

struct Chip: View {
    var text: String
    var color: Color = .secondary
    var body: some View {
        Text(text).font(.caption2.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2.5)
            .foregroundStyle(color).background(color.opacity(0.14), in: Capsule())
    }
}

// MARK: - Separations

struct SeparationsTab: View {
    let model: ViewerModel
    var body: some View {
        @Bindable var m = model
        Card(title: "Output preview", symbol: "circle.lefthalf.striped.horizontal") {
            Toggle(isOn: $m.outputPreview) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Simulate separations & overprint")
                    Text("MuPDF \(MuDocument.mupdfVersion) · CMYK + spot channels").font(.caption).foregroundStyle(.secondary)
                }
            }.toggleStyle(.switch)
        }
        Card(title: "Plates · page \(model.currentPage + 1)", symbol: "square.3.layers.3d") {
            if model.plateRows.isEmpty { ProgressView().frame(maxWidth: .infinity) }
            ForEach(model.plateRows) { row in PlateChip(model: model, row: row) }
            HStack {
                Button("All") { model.showOnly(process: nil) }
                Button("Process") { model.showOnly(process: true) }
                Button("Spots") { model.showOnly(process: false) }
            }.controlSize(.small).buttonStyle(.bordered)
        }
        Card(title: "Total area coverage", symbol: "drop.halffull") {
            if let p = model.pageAnalysis {
                let over = p.tacMax > model.settings.tacLimit + 0.5
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int(p.tacMax.rounded()))%").font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(over ? .orange : .primary)
                    Text("page max").foregroundStyle(.secondary)
                    Spacer()
                    if over { Label("Over limit", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout.weight(.semibold)) }
                    else { Label("Within limit", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout) }
                }
                Gauge(value: min(p.tacMax, 400), in: 0...400) { EmptyView() }
                    .gaugeStyle(.accessoryLinear).tint(Gradient(colors: [.green, .yellow, .orange, .red]))
                if over {
                    let pct = model.tacStats(page: model.currentPage)?.overPct ?? p.tacOverPct
                    Text("\(fmt(pct, 1)) % of the page area exceeds \(Int(model.settings.tacLimit)) %\(model.tacOverlay ? " (tinted green)" : "").").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("Limit")
                TextField("Limit", value: $m.settings.tacLimit, format: .number.precision(.fractionLength(0))).frame(width: 54).multilineTextAlignment(.trailing)
                Text("%")
                Stepper("", value: $m.settings.tacLimit, in: 100...400, step: 10).labelsHidden()
                Spacer()
                Toggle("Highlight", isOn: Binding(get: { model.tacOverlay }, set: { model.tacOverlay = $0; if $0 { model.outputPreview = true } })).toggleStyle(.switch).controlSize(.small)
            }
        }
        Card(title: "Under cursor", symbol: "scope") {
            if let r = model.readout {
                Text("Page \(r.page + 1) · x \(fmt(r.mmFromTopLeft.x, 2)) mm, y \(fmt(r.mmFromTopLeft.y, 2)) mm from top-left").font(.caption).foregroundStyle(.secondary)
                let inked = r.values.filter { $0.value >= 0.05 }
                if inked.isEmpty { Text("No ink (paper white)").font(.callout).foregroundStyle(.secondary) }
                ForEach(inked, id: \.name) { v in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(model.swatch(for: v.name)).frame(width: 12, height: 12)
                        Text(v.name).frame(width: 96, alignment: .leading).lineLimit(1)
                        ProgressView(value: min(v.value, 100), total: 100).tint(model.swatch(for: v.name))
                        Text("\(fmt(v.value, 1))%").monospacedDigit().frame(width: 52, alignment: .trailing)
                    }.font(.callout)
                }
                let zero = r.values.filter { $0.value < 0.05 }.map(\.name)
                if !zero.isEmpty { Text("0 %: \(zero.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary) }
                Divider()
                HStack { Text("Total ink (TAC)").fontWeight(.semibold); Spacer(); Text("\(fmt(r.tac, 1))%").monospacedDigit().fontWeight(.semibold).foregroundStyle(r.tac > model.settings.tacLimit ? .orange : .primary) }
            } else {
                Text("Move the pointer over the page to read ink percentages.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct PlateChip: View {
    let model: ViewerModel
    let row: PlateRow
    var body: some View {
        let on = model.isEnabled(row.name)
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(row.color.gradient)
                .frame(width: 26, height: 26)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 1))
                .overlay { if !on { Image(systemName: "eye.slash").font(.caption.weight(.bold)).foregroundStyle(.white) } }
                .shadow(color: row.color.opacity(0.35), radius: 3, y: 1)
                .opacity(on ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(row.name).fontWeight(.medium).lineLimit(1)
                    Chip(text: row.isProcess ? "Process" : "Spot", color: row.isProcess ? .secondary : .purple)
                }
                Text(row.isProcess ? "Coverage \(fmt(row.coverage ?? 0, 2)) %" : row.detail.replacingOccurrences(of: "Spot · ", with: "") + " · \(fmt(row.coverage ?? 0, 2)) %")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if let r = model.readout, let v = r.values.first(where: { $0.name == row.name }) {
                Text("\(Int(v.value.rounded()))%").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Toggle("", isOn: Binding(get: { on }, set: { model.setEnabled(row.name, $0) })).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(on ? 0.6 : 0.25)))
    }
}

// MARK: - Boxes

struct BoxesTab: View {
    let model: ViewerModel
    @PState private var bleedMM: Double = 3
    @PState private var confirmOverwrite = false
    var body: some View {
        @Bindable var m = model
        Card(title: "Editing", symbol: "crop") {
            Toggle("Show boxes on canvas", isOn: $m.showBoxes).toggleStyle(.switch)
            Toggle("Show measurements", isOn: $m.showBoxMeasurements).toggleStyle(.switch)
            Toggle("Drag edges on canvas", isOn: $m.editBoxes).toggleStyle(.switch)
            HStack {
                Text("Drag")
                Picker("Drag", selection: $m.dragBox) { ForEach(BoxKind.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden()
            }
            Picker("Apply to", selection: $m.scopeAll) { Text("This page").tag(false); Text("All pages").tag(true) }.pickerStyle(.segmented)
            Text("Values in millimetres from the PDF origin (bottom-left). Shift-drag snaps to 0.5 mm.").font(.caption).foregroundStyle(.secondary)
        }
        ForEach([BoxKind.media, .crop, .bleed, .trim, .art], id: \.self) { k in BoxCard(model: model, kind: k) }
        Card(title: "Quick fixes", symbol: "wand.and.stars") {
            HStack {
                Text("Bleed = Trim +")
                TextField("mm", value: $bleedMM, format: .number.precision(.fractionLength(1))).frame(width: 44).multilineTextAlignment(.trailing)
                Text("mm")
                Spacer()
                Button("Apply") { model.bleedFromTrim(mm: bleedMM) }
            }
            Button("Copy page \(model.currentPage + 1) boxes to all pages") { model.copyBoxesToAllPages() }
        }
        Card(title: "Save", symbol: "square.and.arrow.down") {
            HStack {
                Image(systemName: model.editCount > 0 ? "pencil.circle.fill" : "checkmark.circle").foregroundStyle(model.editCount > 0 ? .orange : .secondary)
                Text(model.editCount > 0 ? "\(model.editCount) unsaved box edit\(model.editCount == 1 ? "" : "s")" : "No unsaved edits")
                Spacer()
                Button("Revert") { model.revertBoxes() }.disabled(model.editCount == 0)
            }
            HStack {
                Button { model.saveCopy() } label: { Label("Save Copy", systemImage: "doc.on.doc") }.buttonStyle(.borderedProminent)
                Menu("More") {
                    Button("Save Copy As…") { model.saveCopyAs() }
                }.fixedSize()
                Spacer()
                Button(role: .destructive) {
                    if confirmOverwrite { model.overwrite(); confirmOverwrite = false }
                    else { confirmOverwrite = true; DispatchQueue.main.asyncAfter(deadline: .now() + 4) { confirmOverwrite = false } }
                } label: { Text(confirmOverwrite ? "Click again to overwrite" : "Overwrite + backup") }
            }.disabled(model.editCount == 0)
            Text("Saves as an incremental update: the original bytes are kept and only the page dictionaries change.").font(.caption).foregroundStyle(.secondary)
            if let msg = model.boxMessage {
                HStack(alignment: .top) {
                    Text(msg).font(.caption).textSelection(.enabled)
                    if model.lastSavedURL != nil { Button("Reveal") { model.reveal(model.lastSavedURL) }.controlSize(.mini) }
                }
            }
        }
    }
}

struct BoxCard: View {
    let model: ViewerModel
    let kind: BoxKind
    var body: some View {
        let p = model.currentPage
        let r = model.box(page: p, kind)
        let (cr, cg, cb) = kind.rgb
        let color = Color(red: cr, green: cg, blue: cb)
        let edited = model.overrides[p]?[kind] != nil
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(color, style: StrokeStyle(lineWidth: 2.5, dash: kind == .crop || kind == .art ? [4, 2] : []))
                    .frame(width: 18, height: 14)
                Text(kind.rawValue).fontWeight(.semibold)
                if !model.isExplicit(page: p, kind) { Chip(text: "inherited", color: .secondary) }
                if edited { Chip(text: "edited", color: .orange) }
                Spacer()
                Text("\(mm(r.width)) × \(mm(r.height)) mm").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Toggle("", isOn: Binding(get: { model.visibleBoxes.contains(kind) }, set: { if $0 { model.visibleBoxes.insert(kind) } else { model.visibleBoxes.remove(kind) } }))
                    .labelsHidden().toggleStyle(.checkbox).help("Show on canvas")
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    field("Left", r.minX) { v in CGRect(x: v, y: r.minY, width: r.maxX - v, height: r.height) }
                    field("Bottom", r.minY) { v in CGRect(x: r.minX, y: v, width: r.width, height: r.maxY - v) }
                }
                GridRow {
                    field("Right", r.maxX) { v in CGRect(x: r.minX, y: r.minY, width: v - r.minX, height: r.height) }
                    field("Top", r.maxY) { v in CGRect(x: r.minX, y: r.minY, width: r.width, height: v - r.minY) }
                }
            }
            if kind == .bleed || kind == .trim, kind == .bleed {
                let t = model.box(page: p, .trim)
                Text("Bleed beyond trim: L \(mm(t.minX - r.minX)) · B \(mm(t.minY - r.minY)) · R \(mm(r.maxX - t.maxX)) · T \(mm(r.maxY - t.maxY)) mm").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.background.secondary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(edited ? color.opacity(0.7) : Color(nsColor: .separatorColor).opacity(0.6)))
    }

    @ViewBuilder func field(_ label: String, _ pt: CGFloat, make: @escaping (CGFloat) -> CGRect) -> some View {
        Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
        TextField(label, value: Binding(get: { Double(pt) * ptToMM }, set: { v in model.setBox(page: model.currentPage, kind, make(CGFloat(v / ptToMM))) }),
                  format: .number.precision(.fractionLength(2)))
            .textFieldStyle(.roundedBorder).monospacedDigit().multilineTextAlignment(.trailing).frame(width: 84)
    }
}

// MARK: - Fonts

struct FontsTab: View {
    let model: ViewerModel
    var body: some View {
        @Bindable var m = model
        Picker("Scope", selection: $m.fontsDocumentScope) { Text("Page \(model.currentPage + 1)").tag(false); Text("Whole document").tag(true) }
            .pickerStyle(.segmented).labelsHidden()
        if let a = model.analysis {
            let fonts: [(PrintCore.FontInfo, [Int])] = model.fontsDocumentScope
                ? a.uniqueFonts.map { f in (f, a.pages.filter { $0.fonts.contains { $0.object == f.object && $0.name == f.name } }.map(\.page)) }
                : (a.pages[safe: model.currentPage]?.fonts ?? []).map { ($0, [model.currentPage + 1]) }
            let missing = fonts.filter { !$0.0.embedded }.count
            HStack(spacing: 6) {
                Chip(text: "\(fonts.count) fonts", color: .primary)
                Chip(text: "\(fonts.filter { $0.0.embedded }.count) embedded", color: .green)
                Chip(text: "\(fonts.filter { $0.0.subset }.count) subset", color: .blue)
                Chip(text: "\(missing) missing", color: missing > 0 ? .red : .secondary)
            }
            ForEach(Array(fonts.enumerated()), id: \.offset) { _, item in FontRow(info: item.0, pages: item.1, showPages: model.fontsDocumentScope) }
            if fonts.isEmpty { Text("No fonts on this page.").foregroundStyle(.secondary) }
        } else { ProgressView() }
    }
}

struct FontRow: View {
    let info: PrintCore.FontInfo
    let pages: [Int]
    let showPages: Bool
    var body: some View {
        let ok = info.embedded
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: ok ? "checkmark.seal.fill" : "xmark.octagon.fill").font(.title3).foregroundStyle(ok ? .green : .red)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 0) {
                    if info.subset, let plus = info.name.firstIndex(of: "+") {
                        Text(info.name[...plus]).foregroundStyle(.secondary)
                        Text(info.name[info.name.index(after: plus)...]).fontWeight(.semibold)
                    } else { Text(info.name).fontWeight(.semibold) }
                }.lineLimit(1).truncationMode(.middle)
                HStack(spacing: 5) {
                    Chip(text: info.type, color: .indigo)
                    Chip(text: info.embedded ? "Embedded" : "Not embedded", color: info.embedded ? .green : .red)
                    if info.subset { Chip(text: "Subset", color: .blue) }
                }
                Text("\(info.encoding) · obj \(info.object) · \(info.resource)\(showPages ? " · pages \(Preflight.pageList(pages))" : "")").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.5)))
    }
}

// MARK: - Preflight

struct PreflightTab: View {
    let model: ViewerModel
    var body: some View {
        @Bindable var m = model
        if let a = model.analysis {
            let f = model.findings
            HStack(spacing: 8) {
                summary(f.filter { $0.severity == .error }.count, "Errors", "xmark.octagon.fill", .red)
                summary(f.filter { $0.severity == .warning }.count, "Warnings", "exclamationmark.triangle.fill", .orange)
                summary(f.filter { $0.severity == .info }.count, "Info", "info.circle.fill", .blue)
            }
            Card(title: "Document", symbol: "doc.text") {
                kv("PDF version", a.pdfVersion)
                kv("PDF/X", a.pdfx.version.isEmpty ? "None declared" : "\(a.pdfx.version) \(a.pdfx.conformance)")
                kv("Output intent", a.outputIntents.first.map { "\($0.identifier)\($0.info.isEmpty ? "" : " – \($0.info)")\($0.hasProfile ? " (ICC)" : "")" } ?? "None")
                kv("Creator", a.creator)
            }
            Card(title: "Images", symbol: "photo") {
                let imgs = a.pages.flatMap { p in p.images.map { (p.page, $0) } }
                if imgs.isEmpty { Text("No images.").foregroundStyle(.secondary) }
                ForEach(Array(imgs.enumerated()), id: \.offset) { _, it in
                    let (pg, im) = it
                    let low = im.effectivePPI < model.settings.minImagePPI
                    HStack {
                        Image(systemName: low ? "exclamationmark.triangle.fill" : "photo").foregroundStyle(low ? .orange : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("p\(pg) · #\(im.index) · \(im.width)×\(im.height) px").font(.callout.monospacedDigit())
                            Text("\(im.colorSpace) · \(im.bpc)-bit · \(mm(im.widthPt))×\(mm(im.heightPt)) mm").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(Int(im.effectivePPI.rounded())) ppi").font(.callout.monospacedDigit().weight(.semibold)).foregroundStyle(low ? .orange : .primary)
                    }
                }
            }
            Card(title: "Spot colours", symbol: "paintpalette") {
                if a.spots.isEmpty { Text("No spot colours.").foregroundStyle(.secondary) }
                ForEach(a.spots, id: \.name) { s in
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(model.swatch(for: s.name).gradient).frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.name).fontWeight(.medium)
                            Text("\(s.colorSpace) · alt \(s.alternate) · C \(fmt(s.cmyk[0])) M \(fmt(s.cmyk[1])) Y \(fmt(s.cmyk[2])) K \(fmt(s.cmyk[3]))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("p. \(Preflight.pageList(s.pages))").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Card(title: "Overprint", symbol: "square.on.square.intersection.dashed") {
                let n = a.pages.reduce(0) { $0 + $1.overprintFill + $1.overprintStroke }
                Text(n == 0 ? "No objects set to overprint." : "\(n) object(s) overprint on pages \(Preflight.pageList(a.pages.filter { $0.overprintFill + $0.overprintStroke > 0 }.map(\.page))).")
                Toggle("Overprint preview", isOn: $m.outputPreview).toggleStyle(.switch)
            }
            Card(title: "Findings", symbol: "list.bullet.rectangle") {
                ForEach(Array(f.enumerated()), id: \.offset) { _, x in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: icon(x.severity)).foregroundStyle(color(x.severity))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(x.category)\(x.page == nil ? "" : " · p\(x.pageLabel)")").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(x.message).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Card(title: "Settings", symbol: "slider.horizontal.3") {
                setting("TAC limit (%)", $m.settings.tacLimit, 0)
                setting("Hairline below (pt)", $m.settings.hairlinePt, 2)
                setting("Min image ppi", $m.settings.minImagePPI, 0)
                setting("Min bleed (mm)", $m.settings.minBleedMM, 1)
                Button("Re-run analysis") { model.runAnalysis() }.controlSize(.small)
            }
            Card(title: "Export report", symbol: "square.and.arrow.up") {
                Button { model.exportReports() } label: { Label("Export HTML + PDF + JSON", systemImage: "doc.richtext") }.buttonStyle(.borderedProminent)
                if let msg = model.reportMessage {
                    HStack { Text(msg).font(.caption); if model.lastReportURL != nil { Button("Reveal") { model.reveal(model.lastReportURL) }.controlSize(.mini) } }
                }
            }
        } else { ProgressView("Analysing…") }
    }

    func summary(_ n: Int, _ label: String, _ sym: String, _ c: Color) -> some View {
        VStack(spacing: 2) {
            Image(systemName: sym).foregroundStyle(c).font(.title3)
            Text("\(n)").font(.title2.weight(.semibold)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
        .background(c.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
    func kv(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) { Text(k).foregroundStyle(.secondary).frame(width: 96, alignment: .leading); Text(v).textSelection(.enabled); Spacer(minLength: 0) }.font(.callout)
    }
    func setting(_ label: String, _ b: Binding<Double>, _ digits: Int) -> some View {
        HStack { Text(label).font(.callout); Spacer(); TextField(label, value: b, format: .number.precision(.fractionLength(digits))).frame(width: 70).multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder) }
    }
    func icon(_ s: Severity) -> String { switch s { case .error: "xmark.octagon.fill"; case .warning: "exclamationmark.triangle.fill"; case .info: "info.circle.fill"; case .ok: "checkmark.circle.fill" } }
    func color(_ s: Severity) -> Color { switch s { case .error: .red; case .warning: .orange; case .info: .blue; case .ok: .green } }
}
