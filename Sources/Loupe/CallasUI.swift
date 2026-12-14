// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import SwiftUI
import AppKit
import PDFKit
import PrintCore
import UniformTypeIdentifiers


struct CallasTab: View {
    let model: ViewerModel
    @PState private var dropTargeted = false
    @PState private var showLog = false
    @FocusState private var listFocused: Bool
    @PState private var showSettings = LaunchOptions.shared.callasShowSettings
    @PState private var showNewGroup = false
    @PState private var newGroupName = ""
    @PState private var groupTarget: CallasProfile?
    @PState private var renameTarget: CallasGroup?
    @PState private var renameText = ""

    var body: some View {
        @Bindable var m = model
        VStack(alignment: .leading, spacing: 14) {
            if !model.callasStatus.isReady { SetupCard(model: model) }
            library
            Color.clear.frame(height: 1).id("callas-library-end")
            results
            settingsCard
        }
        .onAppear { model.ensureCallasLibrary() }
        .alert("New group", isPresented: $showNewGroup) {
            TextField("Group name", text: $newGroupName)
            Button("Create") { model.newGroup(newGroupName, adding: groupTarget); newGroupName = ""; groupTarget = nil }
            Button("Cancel", role: .cancel) { newGroupName = ""; groupTarget = nil }
        } message: { Text("Groups only list profiles. The .kfpx files are never moved or changed.") }
        .alert("Rename group", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("Group name", text: $renameText)
            Button("Rename") { if let g = renameTarget { model.renameGroup(g.id, to: renameText) }; renameTarget = nil }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            model.importDroppedKFPx(providers)
        }
        .fileImporter(isPresented: $m.callasImporter, allowedContentTypes: [UTType(filenameExtension: "kfpx") ?? .data], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.addProfiles(urls) }
        }
        // A view can carry only one fileImporter, so the folder picker hangs off a background view.
        .background {
            Color.clear.fileImporter(isPresented: $m.callasFolderImporter, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { model.addLibraryFolders(urls) }
            }
        }
        .background {
            Color.clear.fileExporter(isPresented: $m.callasExport, document: CallasExportDoc(report: model.callasReport),
                                     contentType: .json, defaultFilename: "callas-report") { _ in }
        }
        .sheet(isPresented: Binding(get: { model.callasVariablePrompt != nil },
                                    set: { if !$0 { model.callasVariablePrompt = nil } })) {
            CallasVariablesSheet(prompt: Binding(get: { model.callasVariablePrompt ?? .empty },
                                                 set: { model.callasVariablePrompt = $0 }),
                                 onRun: { model.confirmCallasVariables($0) },
                                 onCancel: { model.callasVariablePrompt = nil })
        }
        .sheet(isPresented: $m.showCallasCompare) {
            if let p = model.callasReport?.outputPDF {
                CompareSheet(original: model.url, processed: p, onOpen: { model.openProcessed() })
            }
        }
    }

    // MARK: Library

    private var library: some View {
        @Bindable var m = model
        return VStack(alignment: .leading, spacing: 10) {
            // One toolbar row: how the list is organised, plus everything that adds or arranges profiles.
            HStack(spacing: 8) {
                Picker("Group by", selection: $m.libraryGrouping) {
                    ForEach(ViewerModel.LibraryGrouping.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                if model.callasLibraryLoading { ProgressView().controlSize(.small).help("Reading profiles in your library folders…") }
                Menu {
                    Button { model.callasImporter = true } label: { Label("Add Profiles…", systemImage: "doc.badge.plus") }
                    Button { model.callasFolderImporter = true } label: { Label("Add Folder…", systemImage: "folder.badge.plus") }
                    Divider()
                    Button { groupTarget = nil; newGroupName = ""; showNewGroup = true } label: { Label("New Group…", systemImage: "rectangle.stack.badge.plus") }
                    Divider()
                    Button("Expand All Sections") { model.collapsedSections = [] }
                    Button("Collapse All Sections") { model.collapsedSections = Set(librarySections.map(\.key)) }
                    if model.bundledLibraryFolder != nil {
                        Divider()
                        Toggle("Include pdfToolbox's Own Profiles", isOn: Binding(get: { model.callasSettings.includeBundledLibrary }, set: { model.setIncludeBundled($0) }))
                    }
                } label: { Image(systemName: "plus") }
                .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                .help("Add profiles or a folder, make a group, expand or collapse sections. You can also drop .kfpx files or folders here.")
            }
            if model.callasLibrary.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down").font(.title2).foregroundStyle(.secondary)
                    Text(model.callasLibraryLoading ? "Reading your profile folders…" : "No profiles yet")
                        .font(.callout.weight(.medium))
                    if !model.callasLibraryLoading {
                        Text("Drop .kfpx files or a folder here, or add them with +. Files are only read, never copied or changed.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        HStack {
                            Button("Add Profiles…") { model.callasImporter = true }
                            Button("Add Folder…") { model.callasFolderImporter = true }
                        }.controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 18)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary).font(.caption)
                    TextField("Filter profiles", text: $m.librarySearch).textFieldStyle(.plain).font(.callout)
                    if !model.librarySearch.isEmpty {
                        Text("\(filteredLibrary.count) of \(model.callasLibrary.count)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        Button { model.librarySearch = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).help("Clear the filter")
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(librarySections, id: \.key) { sec in section(sec) }
                    if librarySections.isEmpty {
                        Text("No profiles match “\(model.librarySearch)”.").font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
                    }
                }
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onKeyPress(.return) { model.startCallasRun(prompt: true); return .handled }
                .onKeyPress(.upArrow) { model.moveCallasSelection(by: -1, in: visibleOrder); return .handled }
                .onKeyPress(.downArrow) { model.moveCallasSelection(by: 1, in: visibleOrder); return .handled }
                Text("Click to load · double-click or Return to run")
                    .font(.caption2).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .center)
            }
            if !model.callasSettings.libraryFolders.isEmpty {
                DisclosureGroup {
                    ForEach(model.callasSettings.libraryFolders, id: \.self) { f in
                        HStack(spacing: 6) {
                            Image(systemName: "folder").font(.caption2).foregroundStyle(.secondary)
                            Text(f).font(.caption2).lineLimit(1).truncationMode(.head)
                            Spacer()
                            Button { model.removeLibraryFolder(f) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain).help("Stop scanning this folder")
                        }
                    }
                } label: {
                    Text("Watched folders (\(model.callasSettings.libraryFolders.count))").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(.background.secondary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.6)))
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            }
        }
    }

    // MARK: Library organisation

    private struct LibSection { var key: String; var title: String; var items: [CallasProfile]; var group: CallasGroup? }

    private var filteredLibrary: [CallasProfile] {
        let q = model.librarySearch.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return model.callasLibrary }
        return model.callasLibrary.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.comment.localizedCaseInsensitiveContains(q) || $0.url.lastPathComponent.localizedCaseInsensitiveContains(q)
        }
    }

    private var librarySections: [LibSection] {
        let lib = filteredLibrary
        switch model.libraryGrouping {
        case .type:
            return CallasKind.allCases.compactMap { k in
                let items = lib.filter { $0.kind == k }
                return items.isEmpty ? nil : LibSection(key: "type:\(k.rawValue)", title: "\(k.label)s", items: items, group: nil)
            }
        case .folder:
            let d = Dictionary(grouping: lib, by: { model.folderGroup(for: $0) })
            return d.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.map {
                LibSection(key: "folder:\($0)", title: $0, items: d[$0]!, group: nil)
            }
        case .mine:
            var out = model.callasGroups.groups.map { g in
                LibSection(key: "group:\(g.id)", title: g.name, items: lib.filter { g.members.contains($0.url.path) }, group: g)
            }
            let rest = lib.filter { !model.callasGroups.isGrouped($0.url.path) }
            if !rest.isEmpty { out.append(LibSection(key: "group:none", title: "Ungrouped", items: rest, group: nil)) }
            return out
        }
    }

    @ViewBuilder private func section(_ sec: LibSection) -> some View {
        let collapsed = model.collapsedSections.contains(sec.key) && model.librarySearch.isEmpty
        VStack(alignment: .leading, spacing: 1) {
            Button { model.toggleCollapsed(sec.key) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(collapsed ? 0 : 90)).frame(width: 10)
                    Image(systemName: sectionSymbol(sec)).font(.caption2)
                    Text(sec.title.uppercased()).font(.caption2.weight(.semibold)).tracking(0.4).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(sec.items.count)").font(.caption2.monospacedDigit().weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.quaternary.opacity(0.7), in: Capsule())
                }
                .foregroundStyle(.secondary)
                .padding(.vertical, 4).padding(.horizontal, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                if let g = sec.group {
                    Button("Rename Group…") { renameText = g.name; renameTarget = g }
                    Button("Delete Group", role: .destructive) { model.deleteGroup(g.id) }
                }
            }
            if !collapsed {
                if sec.items.isEmpty {
                    Text(sec.group != nil ? "Empty. Right-click a profile and choose Add to Group." : "Nothing here.")
                        .font(.caption2).foregroundStyle(.tertiary).padding(.leading, 17).padding(.vertical, 3)
                }
                ForEach(sec.items) { p in profileRow(p, in: sec.group) }
            }
        }
    }

    private func sectionSymbol(_ sec: LibSection) -> String {
        if sec.key.hasPrefix("folder:") { return "folder" }
        if sec.key == "group:none" { return "tray" }
        if sec.key.hasPrefix("group:") { return "rectangle.stack" }
        if let k = sec.items.first?.kind { return CallasStyle.icon(k) }
        return "doc"
    }

    /// Profiles in the order they're listed (open sections only), for the arrow keys.
    private var visibleOrder: [CallasProfile] {
        librarySections.filter { !model.collapsedSections.contains($0.key) || !model.librarySearch.isEmpty }.flatMap(\.items)
    }

    private func profileRow(_ p: CallasProfile, in group: CallasGroup? = nil) -> some View {
        let selected = model.callasSelected == p.url
        return Button { model.callasSelected = p.url; listFocused = true } label: {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: CallasStyle.icon(p.kind)).font(.callout)
                    .foregroundStyle(selected ? Color.white : CallasStyle.color(p.kind)).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                    let sub = p.comment.isEmpty ? p.url.deletingPathExtension().lastPathComponent : p.comment
                    if sub != p.name {
                        Text(sub).font(.caption2).lineLimit(1)
                            .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.callasSelected = p.url; model.startCallasRun(prompt: true) })
        .help("\(p.url.path)\nDouble-click to run")
        .contextMenu {
            Button("Run") { model.callasSelected = p.url; model.startCallasRun(prompt: true) }
            Divider()
            Menu("Add to Group") {
                ForEach(model.callasGroups.groups) { g in
                    Button(g.name) { model.addToGroup(p, g.id) }.disabled(g.members.contains(p.url.path))
                }
                if !model.callasGroups.groups.isEmpty { Divider() }
                Button("New Group…") { groupTarget = p; newGroupName = ""; showNewGroup = true }
            }
            if let group { Button("Remove from \(group.name)") { model.removeFromGroup(p, group.id) } }
            Divider()
            Button("Reveal in Finder") { model.revealInFinder(p.url) }
        }
    }

    // MARK: Results

    @ViewBuilder private var results: some View {
        if let r = model.callasReport {
            Card(title: "Results", symbol: "list.clipboard") {
                HStack(spacing: 10) {
                    pill("Errors", r.errorCount, .red)
                    pill("Warnings", r.warningCount, .orange)
                    pill("Info", r.infoCount, .blue)
                }
                if r.fixesApplied + r.fixesFailed > 0 {
                    HStack(spacing: 10) {
                        pill("Fixes applied", r.fixesApplied, .green)
                        if r.fixesFailed > 0 { pill("Fixes failed", r.fixesFailed, .red) }
                    }
                }
                if r.findings.isEmpty && CallasExit.isSuccess(r.exitCode) {
                    Label(r.fixesApplied > 0 ? "No findings reported. \(r.fixesApplied) fixes applied." : "No findings reported.",
                          systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                }
                if r.exitCode != 0 && CallasExit.isSuccess(r.exitCode) {
                    Text("pdfToolbox exit \(r.exitCode): \(CallasExit.describe(r.exitCode))").font(.caption2).foregroundStyle(.secondary)
                }
                if r.outputPDF != nil, model.callasOpenedResult != nil {
                    Label("Opened the result in a new window.", systemImage: "macwindow.badge.plus").font(.caption).foregroundStyle(.secondary)
                } else if let o = model.callasOutcome(for: r) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(o.headline, systemImage: o.reportOnly ? "doc.text.magnifyingglass" : "info.circle.fill").font(.caption.weight(.semibold))
                            .foregroundStyle(o.reportOnly ? Color.secondary : Color.orange)
                        ForEach(o.lines, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                if !r.engineNote.isEmpty {
                    Label(r.engineNote, systemImage: "info.circle").font(.caption).foregroundStyle(.orange)
                }
                Text([r.profileName.isEmpty ? nil : r.profileName, r.generator.isEmpty ? nil : r.generator, model.callasEngineName.isEmpty ? nil : model.callasEngineName]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary)
                Toggle("Highlight hits on the page", isOn: Bindable(model).showCallasHits).font(.caption)
                ForEach(r.findings.sorted { $0.severity < $1.severity }) { f in findingRow(f) }
                let acted = r.fixups.filter { $0.succeeded + $0.failed > 0 }
                if !acted.isEmpty {
                    Text("Fixes").font(.caption.weight(.semibold)).padding(.top, 4)
                    ForEach(acted) { fx in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: fx.failed > 0 ? "xmark.circle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(fx.failed > 0 ? Color.red : Color.green)
                            Text(fx.name).font(.caption).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Text(fx.failed > 0 ? "\(fx.succeeded) ok · \(fx.failed) failed" : "\(fx.succeeded)")
                                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }

                Divider()
                HStack {
                    if r.outputPDF != nil {
                        Button { model.showCallasCompare = true } label: { Label("Before / after", systemImage: "rectangle.split.2x1") }
                        Button("Open processed") { model.openProcessed() }
                    }
                    Spacer()
                }
                HStack {
                    Button { model.callasExport = true } label: { Label("Export report…", systemImage: "square.and.arrow.up") }
                    Button("Reveal in Finder") { model.revealInFinder(r.outputPDF ?? r.xmlURL ?? r.jsonURL) }
                    Spacer()
                }
                if !r.commandLine.isEmpty || !r.log.isEmpty {
                    DisclosureGroup("CLI command and log", isExpanded: $showLog) {
                        Text(([r.commandLine, r.log].filter { !$0.isEmpty }).joined(separator: "\n\n"))
                            .font(.system(size: 10, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                }
            }
        }
    }

    private func findingRow(_ f: CallasFinding) -> some View {
        let focused = model.callasFocus == f.id
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Chip(text: f.severity.rawValue.capitalized, color: color(f.severity))
                Text(f.name).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            if !f.message.isEmpty { Text(f.message).font(.caption).foregroundStyle(.secondary) }
            if !f.hits.isEmpty {
                Text(hitSummary(f)).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(focused ? color(f.severity).opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture { model.focusCallas(f) }
        .help(f.hits.isEmpty ? "" : "Click to show on the page")
    }

    private func hitSummary(_ f: CallasFinding) -> String {
        let nums = Array(Set(f.hits.compactMap(\.page))).sorted()
        let pages = nums.isEmpty ? "" : Preflight.pageList(nums)
        return "\(f.hits.count) hit\(f.hits.count == 1 ? "" : "s")" + (pages.isEmpty ? "" : " · page \(pages)")
    }

    private func pill(_ t: String, _ n: Int, _ c: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(n)").font(.title3.monospacedDigit().weight(.semibold))
            Text(t).font(.caption2)
        }
        .foregroundStyle(c)
        .frame(maxWidth: .infinity)
        .padding(8)
        .background(c.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func color(_ s: CallasSeverity) -> Color {
        switch s { case .error: .red; case .warning: .orange; case .info: .blue; case .ok: .green }
    }

    // MARK: Settings

    private var settingsCard: some View {
        @Bindable var m = model
        return Card(title: "Settings", symbol: "gear") {
            DisclosureGroup("Engine, licence and output", isExpanded: $showSettings) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Engine", selection: $m.callasSettings.engine) {
                        ForEach(CallasEngineKind.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(m.callasSettings.engine == .local
                         ? "Uses the licence activated on this Mac (pdfToolbox --activate)."
                         : "On-prem licence server: Loupe adds --licenseserver=host[:port] (or --licenseserver --servers=host:port if that is what the installed CLI documents). No Wallet ID and no callas web account are required.")
                        .font(.caption2).foregroundStyle(.secondary)

                    Text("pdfToolbox CLI").font(.caption.weight(.semibold))
                    HStack {
                        TextField("Path (empty = auto-detect)", text: $m.callasSettings.cliPath)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.caption, design: .monospaced))
                        Button("Choose…") { model.chooseCLI() }
                        Button("Auto-detect") { model.autoDetectCLI() }
                    }

                    if m.callasSettings.engine == .licenseServer {
                        Text("Licence server").font(.caption.weight(.semibold))
                        TextField("host or IP[:port] (default port 1400)", text: $m.callasSettings.licenseServer)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.caption, design: .monospaced))
                        if case .failure(let e) = CallasLicenseServer.parse(m.callasSettings.licenseServer), !m.callasSettings.licenseServer.isEmpty {
                            Label("\(e)", systemImage: "exclamationmark.triangle").font(.caption2).foregroundStyle(.orange)
                        }
                        TextField("Wallet ID (optional — only for callas SaaS)", text: $m.callasSettings.licenseMessage)
                            .textFieldStyle(.roundedBorder)
                        Toggle("Developer cartridge (--lsdev)", isOn: $m.callasSettings.useDevCartridge).font(.caption)
                        Text("On-prem default is \(CallasLicenseServer.onPremDefault). Leave the Wallet ID blank. A callas web account is not needed. SaaS only: host \(CallasLicenseServer.saasHost) plus a Wallet ID.")
                            .font(.caption2).foregroundStyle(.secondary)
                        HStack {
                            Button("Test licence server") { model.testLicenseServer() }
                                .disabled(m.licenseTestRunning || m.callasRunning)
                            if m.licenseTestRunning {
                                ProgressView().controlSize(.small)
                                Text("Running a tiny real pdfToolbox job…").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        if let r = m.licenseTest { LicenseTestResultView(result: r) }
                        Text("Runs one real, tiny pdfToolbox --quickpdfinfo job on a PDF Loupe generates (it may use a licence for a moment).")
                            .font(.caption2).foregroundStyle(.secondary)
                    }

                    Text("Output").font(.caption.weight(.semibold))
                    Toggle("Open the result PDF in a new window after a run", isOn: $m.callasSettings.openResultInNewWindow).font(.caption)
                    HStack {
                        TextField("Folder (empty = next to the PDF)", text: $m.callasSettings.outputFolder)
                            .textFieldStyle(.roundedBorder)
                        Button("Choose…") { model.chooseOutputFolder() }
                    }
                }
                .padding(.top, 6)
            }
            .font(.caption)
        }
        .onChange(of: model.callasSettings) { _, _ in model.refreshCallasStatus() }
    }
}

// MARK: - Setup prompt

/// Shown whenever pdfToolbox cannot run. Explains what is missing and how to fix it; nothing is installed from here.
/// Outcome of **Test licence server**: summary, the command that ran, its output, and a link to the
/// server's status web page (port 1401 on the default on-prem server; licensing itself uses 1400).
struct LicenseTestResultView: View {
    let result: CallasLicenseTestResult
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(result.summary, systemImage: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(result.ok ? Color.green : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
            if !result.command.isEmpty {
                Text(result.command)
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if !result.output.isEmpty {
                Text(result.output)
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(result.ok ? 4 : 8).textSelection(.enabled)
            }
            if let u = result.statusPageURL {
                Link(destination: u) { Label("Server status page (port \(u.port ?? 0))", systemImage: "safari") }.font(.caption2)
            }
        }
    }
}

struct SetupCard: View {
    let model: ViewerModel
    @PState private var copied = false

    var body: some View {
        let st = model.callasStatus
        Card {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "wrench.and.screwdriver.fill").font(.title2).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text(st.headline).font(.headline)
                    Text(st.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            if case .licenseServerInvalid = st {
                Button("Open licence settings") { model.callasSettings.engine = .licenseServer }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(CallasSetup.shortSteps.enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(i + 1)").font(.caption2.weight(.bold)).frame(width: 16, height: 16)
                                .background(Circle().fill(.orange.opacity(0.25)))
                            Text(step).font(.caption).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                HStack {
                    Button("Auto-detect") { model.autoDetectCLI() }
                    Button("Choose CLI…") { model.chooseCLI() }
                    Button("Test licence server") { model.testLicenseServer() }
                        .disabled(model.licenseTestRunning || model.callasRunning)
                    if model.licenseTestRunning { ProgressView().controlSize(.small) }
                    Spacer()
                }
                if let r = model.licenseTest { LicenseTestResultView(result: r) }
                HStack {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(CallasSetup.copyableText, forType: .string)
                        copied = true
                    } label: { Label(copied ? "Copied" : "Copy setup steps", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    Link(destination: CallasSetup.helpURL) { Label("callas guide", systemImage: "safari") }
                        .font(.caption)
                    Spacer()
                }
            }
            Text("Loupe never installs pdfToolbox for you. Viewing, separations, boxes, fonts and Loupe's own preflight keep working without it.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.orange.opacity(0.5)))
    }
}

// MARK: - Before / after

struct CompareSheet: View {
    let original: URL
    let processed: URL
    var onOpen: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Before / after").font(.title3.weight(.semibold))
                Spacer()
                Button("Open processed") { onOpen() }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            HStack(spacing: 1) {
                PDFPane(url: original, title: "Original")
                PDFPane(url: processed, title: "Processed")
            }
        }
        .frame(minWidth: 960, minHeight: 640)
    }
}

private struct PDFPane: View {
    let url: URL
    let title: String
    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 2) {
                Text(title + "  ·  " + url.lastPathComponent).font(.caption.weight(.semibold))
                Text(summary).font(.caption2).foregroundStyle(.secondary)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(.bar)
            PDFKitView(url: url)
        }
    }

    /// Page count, first-page crop size and file size, so a before/after difference is readable
    /// as well as visible.
    private var summary: String {
        guard let d = PDFDocument(url: url), let p = d.page(at: 0) else { return "unreadable" }
        let b = p.bounds(for: .cropBox)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
        return String(format: "%d page(s) · CropBox %.1f × %.1f pt (%.1f × %.1f mm) · %@",
                      d.pageCount, b.width, b.height, b.width * 25.4 / 72, b.height * 25.4 / 72,
                      ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
    }
}

struct PDFKitView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePage
        v.displayBox = .cropBox
        v.document = PDFDocument(url: url)
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {
        if v.document?.documentURL != url { v.document = PDFDocument(url: url) }
    }
}

struct CallasExportDoc: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .xml] }
    var report: CallasReport?
    init(report: CallasReport?) { self.report = report }
    init(configuration: ReadConfiguration) throws { report = nil }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        if let json = report?.jsonURL, let d = try? Data(contentsOf: json) { return .init(regularFileWithContents: d) }
        if let xml = report?.xmlURL, let d = try? Data(contentsOf: xml) { return .init(regularFileWithContents: d) }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        struct Row: Codable { var severity, name, message: String; var page: Int? }
        let rows = report?.findings.map { f in Row(severity: f.severity.rawValue, name: f.name, message: f.message, page: f.hits.first?.page) } ?? []
        return .init(regularFileWithContents: (try? enc.encode(rows)) ?? Data())
    }
}


// MARK: - Variables sheet

/// Values for a dynamic profile's variables, asked for just before a run.
struct CallasVariablesSheet: View {
    @Binding var prompt: CallasVariablePrompt
    var onRun: (CallasVariablePrompt) -> Void
    var onCancel: () -> Void

    private var missing: [CallasVariable] { CallasVariables.missing(values: prompt.values, variables: prompt.variables) }
    private var invalid: Bool { prompt.variables.contains { $0.kind == .number && !numberOK(prompt.values[$0.key] ?? "") } }
    private func numberOK(_ s: String) -> Bool { s.isEmpty || Double(s.trimmingCharacters(in: .whitespaces)) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3").font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Values for this run").font(.headline)
                    Text(prompt.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(prompt.variables) { v in field(v) }
                }
                .padding(.trailing, 6)
            }
            .frame(maxHeight: 360)
            if prompt.computedCount > 0 {
                Text("\(prompt.computedCount) more value\(prompt.computedCount == 1 ? " is" : "s are") worked out by the profile's own scripts.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Reset to profile defaults") {
                    for v in prompt.variables { prompt.values[v.key] = v.defaultValue }
                }
                .disabled(prompt.changed == 0)
                Spacer()
                if !missing.isEmpty {
                    Text("Choose \(missing.map(\.label).joined(separator: ", "))").font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button("Run") { onRun(prompt) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!missing.isEmpty || invalid)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func binding(_ v: CallasVariable) -> Binding<String> {
        Binding(get: { prompt.values[v.key] ?? v.defaultValue }, set: { prompt.values[v.key] = $0 })
    }

    @ViewBuilder private func field(_ v: CallasVariable) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(v.label).font(.subheadline.weight(.medium))
                if v.isRequired, (prompt.values[v.key] ?? "").isEmpty { Text("required").font(.caption2).foregroundStyle(.orange) }
                Spacer()
                if prompt.values[v.key] != v.defaultValue {
                    Button { prompt.values[v.key] = v.defaultValue } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless).help("Back to the profile's default (\(v.defaultValue.isEmpty ? "empty" : v.defaultValue))")
                }
            }
            switch v.kind {
            case .choice where v.closedList:
                Picker("", selection: binding(v)) {
                    if (prompt.values[v.key] ?? "").isEmpty { Text("Choose…").tag("") }
                    ForEach(v.choices, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: 220, alignment: .leading)
            case .choice:
                HStack {
                    TextField(v.defaultValue.isEmpty ? "value" : v.defaultValue, text: binding(v)).textFieldStyle(.roundedBorder)
                    Menu {
                        ForEach(v.choices, id: \.self) { c in Button(c) { prompt.values[v.key] = c } }
                    } label: { Image(systemName: "chevron.down.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                }
            case .boolean:
                let style = v.booleanStyle
                Toggle(isOn: Binding(get: { let x = (prompt.values[v.key] ?? v.defaultValue).lowercased(); return x == "1" || x == "true" },
                                     set: { prompt.values[v.key] = $0 ? style.on : style.off })) { Text("On") }
                    .toggleStyle(.switch)
            case .number:
                TextField(v.defaultValue.isEmpty ? "number" : v.defaultValue, text: binding(v))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 140)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(numberOK(prompt.values[v.key] ?? "") ? .clear : .red, lineWidth: 1.5))
                if !numberOK(prompt.values[v.key] ?? "") { Text("Enter a number").font(.caption2).foregroundStyle(.red) }
            case .text:
                TextField(v.defaultValue.isEmpty ? "text" : v.defaultValue, text: binding(v)).textFieldStyle(.roundedBorder)
            }
            if !v.comment.isEmpty { Text(v.comment).font(.caption).foregroundStyle(.secondary) }
        }
    }
}


/// Pinned above the Callas tab's scrolling list: the selected profile, loaded as soon as it's chosen, with Run.
/// Kind icons and colours shared by the library list and the selected-profile header.
enum CallasStyle {
    static func icon(_ k: CallasKind) -> String {
        switch k { case .processPlan: "arrow.triangle.branch"; case .fixup: "wrench.and.screwdriver"; case .profile: "checkmark.seal" }
    }
    static func color(_ k: CallasKind) -> Color {
        switch k { case .processPlan: .purple; case .fixup: .orange; case .profile: .blue }
    }
}

struct CallasRunHeader: View {
    let model: ViewerModel
    @AppStorage(LoupePrefs.Key.callasPlanStepsOpen) private var planStepsOpen = false

    private var profile: CallasProfile? { model.callasLibrary.first { $0.url == model.callasSelected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let p = profile {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: CallasStyle.icon(p.kind)).font(.title3).foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(CallasStyle.color(p.kind).gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.name).font(.headline).lineLimit(2)
                        HStack(spacing: 6) {
                            Chip(text: kindLabel(p.kind), color: CallasStyle.color(p.kind))
                            if p.kind == .processPlan, !p.steps.isEmpty { Chip(text: "\(p.steps.count) steps") }
                            if !model.callasSelectedVariables.isEmpty { Chip(text: "\(model.callasSelectedVariables.count) variable\(model.callasSelectedVariables.count == 1 ? "" : "s")", color: .orange) }
                        }
                        if !p.comment.isEmpty {
                            Text(p.comment).font(.caption).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                if model.callasSelectedLoading {
                    ProgressView().controlSize(.mini)
                } else if !model.callasSelectedVariables.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(model.callasSelectedVariables.prefix(4)) { v in
                            HStack(spacing: 4) {
                                Text(v.label + ":").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                Text((model.callasSelectedValues[v.key] ?? v.defaultValue).isEmpty ? "—" : (model.callasSelectedValues[v.key] ?? v.defaultValue))
                                    .font(.caption2.weight(.medium)).lineLimit(1)
                            }
                        }
                        if model.callasSelectedVariables.count > 4 { Text("+ \(model.callasSelectedVariables.count - 4) more").font(.caption2).foregroundStyle(.secondary) }
                    }
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
                if p.kind == .processPlan, !p.steps.isEmpty {
                    DisclosureGroup("Plan steps", isExpanded: $planStepsOpen) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(p.steps) { st in
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text("\(st.index + 1)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 16, alignment: .trailing)
                                        Image(systemName: st.type == "check" ? "checkmark.seal" : st.type == "fixup" ? "wrench.and.screwdriver" : "doc.badge.gearshape").font(.caption2).foregroundStyle(.secondary)
                                        Text(st.name + (st.endsWhenNothingFound ? "  (plan ends if nothing found)" : "")).font(.caption).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 110)
                    }.font(.caption)
                }
            } else {
                Label(model.callasLibrary.isEmpty ? "Add profiles below, then choose one to run." : "Choose a profile below to load it.",
                      systemImage: "hand.point.down").font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button { model.startCallasRun(prompt: true) } label: {
                    HStack(spacing: 6) {
                        if model.callasRunning { ProgressView().controlSize(.small) } else { Image(systemName: "play.fill") }
                        Text(model.callasRunning ? "Running…" : "Run")
                    }.frame(minWidth: 70)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(model.callasSelected == nil || model.callasRunning || model.licenseTestRunning || !model.callasStatus.isReady)
                .help("Run the selected profile (⌥⌘R, double-click or Return in the list)")
                if !model.callasSelectedVariables.isEmpty {
                    Text("asks for values first").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if !model.callasStatus.isReady { Label("Set up pdfToolbox below", systemImage: "exclamationmark.circle").font(.caption2).foregroundStyle(.orange) }
            }
            if model.callasRunning {
                ProgressView().progressViewStyle(.linear)
                Text("pdfToolbox is processing \(model.fileName)…").font(.caption2).foregroundStyle(.secondary)
            }
            if let err = model.callasError {
                Label(err, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary.opacity(0.5))
    }

    private func icon(_ k: CallasKind) -> String {
        switch k { case .processPlan: "arrow.triangle.branch"; case .fixup: "wrench.and.screwdriver"; case .profile: "checkmark.seal" }
    }
    private func kindLabel(_ k: CallasKind) -> String {
        switch k { case .processPlan: "Process plan"; case .fixup: "Fixup"; case .profile: "Profile" }
    }
}
