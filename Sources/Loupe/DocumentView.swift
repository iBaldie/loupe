// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import SwiftUI
import AppKit
import PrintCore

struct DocumentView: View {
    @PState private var model: ViewerModel

    init(url: URL) { _model = State(initialValue: ViewerModel(url: url)) }

    var body: some View {
        @Bindable var m = model
        NavigationSplitView(columnVisibility: $m.sidebarVisibility) {
            Group {
                if model.arrangement.active { ArrangeSidebar(model: model) } else { ThumbnailSidebar(model: model) }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 280)
        } detail: {
            CanvasView(model: model)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .bottom) { StatusPill(model: model).padding(.bottom, 14) }
                .overlay {
                    if model.isLoading {
                        VStack(spacing: 10) {
                            ProgressView().controlSize(.large)
                            Text(model.loadMessage).font(.callout).foregroundStyle(.secondary)
                        }
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    } else if let e = model.analysisError, model.pageCount == 0 {
                        ContentUnavailableView("Can't open this PDF", systemImage: "doc.badge.ellipsis", description: Text(e))
                    }
                }
                .overlay(alignment: .top) {
                    if model.edit.inline { EditModeBar(model: model).padding(.top, 10).padding(.horizontal, 12) }
                    else if model.analyzing { ProgressView("Analysing inks, fonts and boxes…").controlSize(.small).padding(8).background(.regularMaterial, in: Capsule()).padding(.top, 10) }
                }
                .overlay(alignment: .topLeading) { if model.edit.inline { SelectionBarLayer(model: model) } }
        }
        .sheet(item: Binding(get: { model.edit.tool }, set: { model.edit.tool = $0 })) { t in EditToolSheet(model: model, tool: t) }
        .sheet(isPresented: Binding(get: { model.edit.showCompare }, set: { model.edit.showCompare = $0 })) { EditCompareSheet(model: model) }
        .inspector(isPresented: $m.showInspector) {
            InspectorView(model: model)
                .inspectorColumnWidth(min: 330, ideal: 370, max: 520)
        }
        .navigationTitle(model.fileName)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .focusedSceneValue(\.viewer, model)
        .onAppear { Automation.start(model: model) }
        .background(WindowReader { model.attachWindow($0) })
    }

    private var subtitle: String {
        guard let a = model.analysis else { return "\(model.pageCount) pages" }
        let spots = a.spots.count
        return "\(a.pageCount) pages · PDF \(a.pdfVersion)\(a.pdfx.version.isEmpty ? "" : " · \(a.pdfx.version)") · CMYK\(spots > 0 ? " + \(spots) spot\(spots == 1 ? "" : "s")" : "")"
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var m = model
        ToolbarItemGroup(placement: .navigation) {
            ControlGroup {
                Button { model.go(-1) } label: { Label("Previous Page", systemImage: "chevron.up") }.disabled(model.currentPage == 0)
                Button { model.go(1) } label: { Label("Next Page", systemImage: "chevron.down") }.disabled(model.currentPage >= model.pageCount - 1)
            }
            Text("\(model.currentPage + 1) / \(model.pageCount)").monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 54)
        }
        ToolbarItemGroup(placement: .principal) {
            Picker("Layout", selection: $m.displayMode) {
                ForEach(DisplayMode.allCases) { d in Label(d.label, systemImage: d.symbol).tag(d) }
            }
            .pickerStyle(.segmented)
            .help("Page layout")
            ControlGroup {
                Button { model.zoom(by: 0.8) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                Menu {
                    Button("Fit Page  ⌘9") { model.request(.fitPage) }
                    Button("Fit Width  ⌘8") { model.request(.fitWidth) }
                    Button("Actual Size  ⌘0") { model.request(.actual) }
                    Divider()
                    ForEach([0.5, 1, 2, 4, 8], id: \.self) { z in Button("\(Int(z * 100)) %") { model.request(.magnify(z)) } }
                } label: { Text("\(Int((model.magnification * 100).rounded())) %").monospacedDigit().frame(minWidth: 46) }
                Button { model.zoom(by: 1.25) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
            }
            Button { model.request(.fitPage) } label: { Label("Fit Page", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }.help("Fit page (⌘9)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: Binding(get: { model.arrangement.active }, set: { _ in model.toggleArranging() })) { Label("Arrange Pages", systemImage: "square.grid.2x2") }
                .help("Arrange pages: drag to reorder, turn, delete, insert from another PDF. Saves to a new file.")
            Toggle(isOn: $m.outputPreview) { Label("Output Preview", systemImage: "circle.lefthalf.striped.horizontal") }
                .help("Output preview: separations + overprint simulation (MuPDF)")
            Toggle(isOn: $m.showBoxes) { Label("Page Boxes", systemImage: "rectangle.dashed") }.help("Show page boxes")
            Toggle(isOn: $m.showBoxMeasurements) { Label("Measurements", systemImage: "ruler") }.help("Show page box measurements")
            Toggle(isOn: $m.editBoxes) { Label("Edit Boxes", systemImage: "crop") }.help("Drag box edges on the canvas")
                .onChange(of: model.editBoxes) { _, on in if on { model.setInlineEdit(false) } }
            Toggle(isOn: Binding(get: { model.edit.inline }, set: { model.setInlineEdit($0) })) {
                Label("Edit Content", systemImage: model.edit.inline ? "pencil.circle.fill" : "pencil")
            }
            .help(model.edit.inline ? "Stop editing (Esc)" : "Edit page content: click to select, drag to move, double-click text to change it (⌥⌘E)")
            Button { model.showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
        }
    }
}

struct ThumbnailSidebar: View {
    let model: ViewerModel
    var body: some View {
        ScrollViewReader { proxy in
            List(selection: Binding(get: { model.currentPage }, set: { if let v = $0 { model.goTo(v) } })) {
                ForEach(0..<model.pageCount, id: \.self) { i in
                    VStack(spacing: 5) {
                        Group {
                            if let img = model.thumbnails[i] {
                                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                            } else {
                                RoundedRectangle(cornerRadius: 2).fill(.quaternary).aspectRatio(1.7, contentMode: .fit)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 2))
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(model.currentPage == i ? Color.accentColor : .clear, lineWidth: 2.5).padding(-3))
                        Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(model.currentPage == i ? .primary : .secondary)
                    }
                    .padding(.vertical, 6).padding(.horizontal, 8)
                    .tag(i)
                    .id(i)
                    .onAppear { model.requestThumbnail(i) }
                }
            }
            .listStyle(.sidebar)
            .onChange(of: model.currentPage) { _, p in withAnimation { proxy.scrollTo(p) } }
        }
    }
}

struct StatusPill: View {
    let model: ViewerModel
    var body: some View {
        HStack(spacing: 12) {
            Label("Page \(model.currentPage + 1) of \(model.pageCount)", systemImage: "doc").labelStyle(.titleAndIcon)
            if let pa = model.pageAnalysis, let _ = pa.box(.trim) {
                let t = model.box(page: model.currentPage, .trim)
                Text("Trim \(mm(t.width)) × \(mm(t.height)) mm")
            }
            if let r = model.readout {
                Divider().frame(height: 12)
                Text("x \(fmt(r.mmFromTopLeft.x, 1))  y \(fmt(r.mmFromTopLeft.y, 1)) mm").foregroundStyle(.secondary)
                ForEach(r.values.filter { $0.value > 0.05 }, id: \.name) { v in
                    HStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 2.5).fill(model.swatch(for: v.name)).frame(width: 9, height: 9)
                        Text("\(abbrev(v.name)) \(Int(v.value.rounded()))%")
                    }
                }
                Text("TAC \(Int(r.tac.rounded()))%").fontWeight(.semibold)
                    .foregroundStyle(r.tac > model.settings.tacLimit ? Color.orange : Color.primary)
            }
            if model.outputPreview { Label("Output preview", systemImage: "circle.lefthalf.striped.horizontal").foregroundStyle(.tint) }
        }
        .font(.callout.monospacedDigit())
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator.opacity(0.5)))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
    }
    func abbrev(_ n: String) -> String { ["Cyan": "C", "Magenta": "M", "Yellow": "Y", "Black": "K"][n] ?? n }
}
