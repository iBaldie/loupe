// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics
import PrintCore


/// callas pdfToolbox integration tests. pdfToolbox itself is not installed, so the CLI is a test
/// double (tests/fixtures/callas/fake-pdftoolbox) that speaks the documented flag syntax and writes
/// reports in the documented XML (pi4) and JSON formats. Live pdfToolbox execution is NOT covered.
extension SelfTest {
    static func testCallas(fixtures: URL, ppvcliPath: String) {
        print("== callas pdfToolbox integration (test double; live CLI untested)")
        // Licence-server reachability pre-check: an unreachable server fails fast with a clear message.
        if let closed = try? CallasLicenseServer.parse("127.0.0.1:1").get() {
            let t0 = Date()
            let msg = CallasNetwork.licenseServerProblem(closed)
            check("unreachable licence server → quick, clear message (no 2-minute wait)", msg?.contains("Can't reach the licence server 127.0.0.1:1") == true && Date().timeIntervalSince(t0) < 6, msg ?? "nil")
        }
        CallasNetwork.preflightEnabled = false     // the test double's host (lic.example.com) is deliberately fake
        let dir = fixtures.appendingPathComponent("callas")
        let fake = dir.appendingPathComponent("fake-pdftoolbox")
        let fm = FileManager.default
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let sample = fixtures.appendingPathComponent("sample-business-cards.pdf")

        // kfpx metadata
        let expect: [(String, String, CallasKind)] = [
            ("Sample Check.kfpx", "Sample Check", .profile),
            ("Sample Fixup.kfpx", "Sample Fixup", .fixup),
            ("Sample Plan.kfpx", "Sample Process Plan", .processPlan),
        ]
        for (file, name, kind) in expect {
            let p = try? KfpxMetadata.load(url: dir.appendingPathComponent(file))
            check("kfpx \(file): name '\(name)', kind \(kind.label)", p?.name == name && p?.kind == kind, "\(String(describing: p?.name)) \(String(describing: p?.kind))")
        }
        let scanned = CallasLibrary.scan(folders: [dir, dir])
        check("library scan finds 3 profiles, no duplicates", scanned.count == 3, "\(scanned.count)")

        // Reports
        if let r = try? CallasReportParser.parse(xml: dir.appendingPathComponent("sample-report.xml")) {
            reportChecks("XML", r)
        } else { check("XML report parses", false) }
        if let r = try? CallasReportParser.parse(json: dir.appendingPathComponent("sample-report.json")) {
            reportChecks("JSON", r)
        } else { check("JSON report parses", false) }
        // Real pdfToolbox 16 reports (sanitised copies of CLI output)
        if let r = try? CallasReportParser.parse(json: dir.appendingPathComponent("real-fixup-error-report.json")) {
            check("real JSON: profile 'Check Duplo Template', plan 'Duplo 648 Tagger', 1 error", r.profileName == "Check Duplo Template" && r.processPlan == "Duplo 648 Tagger" && r.errorCount == 1 && r.findings.count == 1, "\(r.profileName)/\(r.processPlan)/e\(r.errorCount)")
            check("real JSON: generator names pdfToolbox 16.2", r.generator.contains("16.2"), r.generator)
        } else { check("real JSON (error) parses", false) }
        if let r = try? CallasReportParser.parse(xml: dir.appendingPathComponent("real-fixup-error-report.xml")) {
            check("real XML: profile name, rule name 'Check Duplo Template' as 1 error", r.profileName == "Check Duplo Template" && r.errorCount == 1 && r.findings.first?.name == "Check Duplo Template", "\(r.profileName) e\(r.errorCount) \(r.findings.first?.name ?? "-")")
        } else { check("real XML (error) parses", false) }
        if let r = try? CallasReportParser.parse(json: dir.appendingPathComponent("real-fixes-only-report.json")) {
            check("real JSON fixes-only: 498 fixes applied (2 fixups acted), 0 failed, no findings", r.fixesApplied == 498 && r.fixesFailed == 0 && r.findings.isEmpty, "a\(r.fixesApplied) f\(r.fixesFailed) n\(r.findings.count)")
            check("real JSON fixes-only: only fixups that did something are listed",
                  r.fixups.filter { $0.succeeded + $0.failed > 0 }.count == 2 && r.fixups.contains { $0.name == "Convert color to 4c for digital printing" && $0.succeeded == 494 })
        } else { check("real JSON (fixes only) parses", false) }
        check("garbage XML is rejected", (try? CallasReportParser.parse(xml: Data("<a><b></a>".utf8))) == nil)

        // Licence server syntax
        func ls(_ s: String) -> CallasLicenseServer? { try? CallasLicenseServer.parse(s).get() }
        check("licence server 'lic.example.com' → default port 1400", ls("lic.example.com")?.effectivePort == 1400 && ls("lic.example.com")?.flagValue == "lic.example.com")
        check("licence server '10.0.0.5:1500'", ls("10.0.0.5:1500")?.flagValue == "10.0.0.5:1500" && ls("10.0.0.5:1500")?.port == 1500)
        check("licence server rejects URL, path, empty, bad port",
              ls("http://lic.example.com") == nil && ls("lic.example.com/x") == nil && ls("") == nil && ls("h:0") == nil && ls("h:99999") == nil && ls("h:abc") == nil && ls("a:1:2") == nil)

        // Defaults: on-prem licence server, no Wallet ID
        let defaults = CallasSettings()
        check("default engine is Licence server at licence-server.example.com:1400, wallet blank",
              defaults.engine == .licenseServer && defaults.licenseServer == CallasLicenseServer.onPremDefault && defaults.licenseMessage.isEmpty)
        if let addr = try? CallasLicenseServer.parse(CallasLicenseServer.onPremDefault).get() {
            check("on-prem licence port is 1400; the 1401 status page is only a link",
                  addr.effectivePort == 1400 && addr.statusPageURL?.absoluteString == "http://licence-server.example.com:1401/status/index.html")
        } else { check("on-prem default parses", false) }
        check("no status link for a host that is not the default on-prem server",
              (try? CallasLicenseServer.parse("lic.example.com:1400").get())?.statusPageURL == nil)

        // Command line (official flags only)
        var s = CallasSettings()
        s.engine = .local
        check("local engine adds no licence flags", (try? CallasCommand.licenseArguments(s)) == [])
        s.engine = .licenseServer; s.licenseServer = "lic.example.com:1400"; s.licenseMessage = "WALLET-123"; s.useDevCartridge = true
        check("licence-server flags: --licenseserver= --lsmessage= --lsdev",
              (try? CallasCommand.licenseArguments(s)) == ["--licenseserver=lic.example.com:1400", "--lsmessage=WALLET-123", "--lsdev"])
        // on-prem: no wallet flag
        let onPrem = CallasSettings()
        check("on-prem default flags are --licenseserver=licence-server.example.com:1400 only",
              (try? CallasCommand.licenseArguments(onPrem)) == ["--licenseserver=licence-server.example.com:1400"])
        check("split --servers= form when the CLI documents it",
              (try? CallasCommand.licenseArguments(onPrem, style: .licenseserverThenServers))
                == ["--licenseserver", "--servers=licence-server.example.com:1400"])
        let officialHelp = """
              --licenseserver             Use a callas license server instead of local license
                                          Syntax: --licenseserver=<IP Adress>:<PORT>
        """
        check("detect official --help as --licenseserver=host:port",
              CallasLicenseFlagStyle.detect(helpText: officialHelp, version: "17.1.692") == .equalsValue)
        let altHelp = """
              --licenseserver             Use a callas license server
                                          Syntax: --licenseserver --servers=<IP Address>:<PORT>
        """
        check("detect --licenseserver --servers= form from --help",
              CallasLicenseFlagStyle.detect(helpText: altHelp, version: "16.0") == .licenseserverThenServers)
        check("parse --version 'pdfToolbox 17.1.692'", CallasCLIInfo.parseVersion(from: "pdfToolbox 17.1.692") == "17.1.692")
        s.licenseServer = "http://nope"
        check("invalid licence server throws", (try? CallasCommand.licenseArguments(s)) == nil)
        let args = CallasCommand.arguments(profile: URL(fileURLWithPath: "/p/a.kfpx"), input: URL(fileURLWithPath: "/i/in.pdf"),
                                           outputPDF: URL(fileURLWithPath: "/o/out.pdf"), xml: URL(fileURLWithPath: "/o/r.xml"),
                                           json: URL(fileURLWithPath: "/o/r.json"), license: ["--licenseserver=h"])
        check("argument order", args == ["--licenseserver=h", "--report=XML,ALWAYS,PATH=/o/r.xml", "--report=JSON,ALWAYS,PATH=/o/r.json",
                                         "--outputfile=/o/out.pdf", "/p/a.kfpx", "/i/in.pdf"], args.joined(separator: " "))

        // Environment status / missing CLI
        var cfg = CallasSettings()
        check("missing CLI → setup prompt state", CallasEnvironment.status(cfg, autoDetect: { nil }) == .cliMissing)
        check("auto-detected CLI → ready", CallasEnvironment.status(cfg, autoDetect: { fake }) == .ready(fake))
        cfg.cliPath = "/nonexistent/pdfToolbox"
        check("bad path → cliNotFound", CallasEnvironment.status(cfg, autoDetect: { nil }) == .cliNotFound("/nonexistent/pdfToolbox"))
        cfg.cliPath = dir.path
        check("folder instead of binary → cliNotExecutable", CallasEnvironment.status(cfg, autoDetect: { nil }) == .cliNotExecutable(dir.path))
        cfg.cliPath = fake.path
        check("configured CLI → ready", CallasEnvironment.status(cfg).isReady)
        cfg.engine = .licenseServer; cfg.licenseServer = ""
        if case .licenseServerInvalid = CallasEnvironment.status(cfg) { check("licence-server mode without a server → warning", true) }
        else { check("licence-server mode without a server → warning", false) }
        var missingThrows = false
        do { _ = try CallasEnvironment.makeEngine(CallasSettings(), autoDetect: { nil }) } catch { missingThrows = "\(error)".contains("not set up") }
        check("running without a CLI fails with a clear message", missingThrows)

        // Settings store: old default (Local CLI, empty server) migrates to on-prem licence server
        let suite = testDefaults()
        let oldJSON = """
        {"cliPath":"","engine":"local","licenseServer":"","licenseMessage":"","outputFolder":"","useDevCartridge":false,"libraryFolders":[]}
        """.data(using: .utf8)!
        suite.set(oldJSON, forKey: "loupe.callas.settings.v2")
        let migrated = CallasSettingsStore.load(defaults: suite)
        check("stored empty settings migrate to licence server + on-prem host",
              migrated.engine == .licenseServer && migrated.licenseServer == CallasLicenseServer.onPremDefault && migrated.licenseMessage.isEmpty)
        // A saved Local CLI that already chose a binary keeps Local CLI, but the host is filled in.
        let suite2 = testDefaults()
        // write a local-CLI record that already chose a binary and left the server blank
        let localJSON = """
        {"cliPath":"/tmp/pdfToolbox","engine":"local","licenseServer":"","licenseMessage":"","outputFolder":"","useDevCartridge":false,"libraryFolders":[]}
        """.data(using: .utf8)!
        suite2.set(localJSON, forKey: "loupe.callas.settings.v2")
        let migratedLocal = CallasSettingsStore.load(defaults: suite2)
        check("stored Local CLI with a path keeps Local CLI but prefills the on-prem host",
              migratedLocal.engine == .local && migratedLocal.cliPath == "/tmp/pdfToolbox" && migratedLocal.licenseServer == CallasLicenseServer.onPremDefault)

        // Flag-style probe against the test double (--help documents --licenseserver=)
        if let info = CallasCLIInfo.probe(fake) {
            check("fake CLI --version is 17.1.692 and flag style is --licenseserver=",
                  info.version == "17.1.692" && info.flagStyle == .equalsValue, "\(String(describing: info.version)) \(info.flagStyle)")
        } else { check("fake CLI probe", false) }

        // Auto-detect: any /Applications/callas pdfToolbox* tree; the licensed major (16) wins over a newer 17
        let apps = fm.temporaryDirectory.appendingPathComponent("loupe-apps-\(UUID().uuidString)")
        func plant(_ rel: String) -> URL {
            let u = apps.appendingPathComponent(rel)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.copyItem(at: fake, to: u)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
            return u
        }
        let v16 = plant("callas pdfToolbox Server 16/cli/pdfToolbox")
        let wrapperDir = apps.appendingPathComponent("bin"); _ = plant("bin/pdfToolbox")
        let only = CallasLocate.detect(applications: apps.path, extras: [wrapperDir.appendingPathComponent("pdfToolbox").path])
        check("auto-detect finds /Applications/callas pdfToolbox Server 16/cli/pdfToolbox before a wrapper on PATH",
              only?.standardizedFileURL.path == v16.standardizedFileURL.path, "\(String(describing: only?.path))")
        let v17 = plant("callas pdfToolbox Server 17/cli/pdfToolbox")
        let both = CallasLocate.detect(applications: apps.path)
        check("auto-detect prefers v16 (the licensed major) over a newer v17",
              both?.standardizedFileURL.path == v16.standardizedFileURL.path, "\(String(describing: both?.path))")
        try? fm.removeItem(at: v16.deletingLastPathComponent().deletingLastPathComponent())
        let just17 = CallasLocate.detect(applications: apps.path)
        check("with only v17 installed, auto-detect still finds it",
              just17?.standardizedFileURL.path == v17.standardizedFileURL.path, "\(String(describing: just17?.path))")
        // symlinks are never returned: pdfToolbox finds etc/ from argv[0]
        try? fm.removeItem(at: apps)
        let linkApps = fm.temporaryDirectory.appendingPathComponent("loupe-apps-\(UUID().uuidString)")
        let realDir = linkApps.appendingPathComponent("real")
        try? fm.createDirectory(at: realDir, withIntermediateDirectories: true)
        try? fm.copyItem(at: fake, to: realDir.appendingPathComponent("pdfToolbox"))
        let linkDir = linkApps.appendingPathComponent("callas pdfToolbox Server 16/cli")
        try? fm.createDirectory(at: linkDir, withIntermediateDirectories: true)
        try? fm.createSymbolicLink(at: linkDir.appendingPathComponent("pdfToolbox"), withDestinationURL: realDir.appendingPathComponent("pdfToolbox"))
        check("auto-detect ignores symlinks", CallasLocate.detect(applications: linkApps.path) == nil)
        try? fm.removeItem(at: linkApps)

        // Test licence server = one real --quickpdfinfo job (injected runner here; the real CLI is covered on the Mac)
        let tiny = CallasLicenseTest.tinyPDF()
        let tinyURL = fm.temporaryDirectory.appendingPathComponent("loupe-tiny-\(UUID().uuidString).pdf")
        try? tiny.write(to: tinyURL)
        let tinyDoc = try? MuDocument(url: tinyURL)
        check("generated test PDF is a valid 1-page PDF", tinyDoc?.pageCount == 1 && tiny.count < 1000, "\(String(describing: tinyDoc?.pageCount)) \(tiny.count) B")
        try? fm.removeItem(at: tinyURL)

        let noCLI = CallasLicenseTest.run(settings: CallasSettings(), autoDetect: { nil })
        check("licence test: CLI not installed → clear message, no run",
              !noCLI.ok && !noCLI.cliInstalled && noCLI.summary.contains("not installed yet") && noCLI.exitCode == nil, noCLI.summary)
        var seen: [String] = []
        let fakeRun: (URL, [String]) throws -> CallasProcess.Result = { _, a in seen = a; return .init(exit: 0, output: "Pages: 1") }
        var tcfg = CallasSettings(); tcfg.cliPath = fake.path
        let good = CallasLicenseTest.run(settings: tcfg, runner: fakeRun, version: { _ in "16.2.672" })
        check("licence test: runs --licenseserver=…:1400 --quickpdfinfo <tiny.pdf>, exit 0 → ok",
              good.ok && seen.count == 3 && seen[0] == "--licenseserver=licence-server.example.com:1400" && seen[1] == "--quickpdfinfo"
              && seen[2].hasSuffix("loupe-licence-test.pdf") && good.cliVersion == "16.2.672" && good.statusPageURL?.port == 1401, "\(seen)")
        let bad = CallasLicenseTest.run(settings: tcfg, runner: { _, _ in .init(exit: 3, output: "no valid license found") }, version: { _ in nil })
        check("licence test: non-zero exit → failure with a licence hint",
              !bad.ok && bad.exitCode == 3 && bad.summary.contains("licence problem"), bad.summary)
        let realFake = CallasLicenseTest.run(settings: tcfg)
        check("licence test through the test double CLI (real process) → ok", realFake.ok && realFake.output.contains("Pages: 1"), realFake.summary)
        var localOnly = tcfg; localOnly.engine = .local
        setenv("LOUPE_FAKE_NOLICENSE", "1", 1)
        let unlic = CallasLicenseTest.run(settings: localOnly)
        unsetenv("LOUPE_FAKE_NOLICENSE")
        check("licence test: unlicensed local CLI fails clearly", !unlic.ok && unlic.exitCode == 100 && unlic.summary.contains("licence problem"), unlic.summary)

        // 1401 (status page) in a stored setting is migrated to the licence port 1400
        let suite3 = testDefaults()
        suite3.set("{\"cliPath\":\"\",\"engine\":\"licenseServer\",\"licenseServer\":\"licence-server.example.com:1401\",\"licenseMessage\":\"\",\"outputFolder\":\"\",\"useDevCartridge\":false,\"libraryFolders\":[]}".data(using: .utf8)!, forKey: "loupe.callas.settings.v2")
        check("stored :1401 is migrated to :1400", CallasSettingsStore.load(defaults: suite3).licenseServer == "licence-server.example.com:1400")

        // "Open result in a new window" is on by default, survives old stored settings, and can be turned off
        check("open-result-in-new-window defaults to on", CallasSettings().openResultInNewWindow && CallasSettingsStore.load(defaults: suite3).openResultInNewWindow)
        let suite4 = testDefaults()
        var off = CallasSettings(); off.openResultInNewWindow = false
        CallasSettingsStore.save(off, defaults: suite4)
        check("open-result-in-new-window off is saved and reloaded", CallasSettingsStore.load(defaults: suite4).openResultInNewWindow == false)

        // User-defined groups: paths only, persisted, originals untouched
        do {
            let gdir = fm.temporaryDirectory.appendingPathComponent("loupe-groups-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: gdir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: gdir) }
            let gfile = gdir.appendingPathComponent("groups.json")
            let kf = dir.appendingPathComponent("Sample Check.kfpx")
            let kfBefore = try? Data(contentsOf: kf)
            var gs = CallasGroupStore()
            let g1 = gs.add(group: "Digital"), dup = gs.add(group: " digital "), blank = gs.add(group: "  ")
            check("groups: create, no duplicates (case-insensitive), no blank names", g1 != nil && dup == nil && blank == nil && gs.groups.count == 1)
            if let g1 { gs.add(path: kf.path, to: g1); gs.add(path: kf.path, to: g1) }
            check("groups: a profile is added once", gs.groups.first?.members == [kf.path] && gs.isGrouped(kf.path))
            gs.save(to: gfile)
            var back = CallasGroupStore.load(from: gfile)
            check("groups: persisted and reloaded", back == gs)
            if let g1 { back.rename(g1, to: "Digital printing"); back.remove(path: kf.path, from: g1) }
            check("groups: rename and remove member", back.groups.first?.name == "Digital printing" && back.groups.first?.members.isEmpty == true)
            if let g1 { back.delete(g1) }
            check("groups: delete", back.groups.isEmpty)
            check("groups never modify the .kfpx files", (try? Data(contentsOf: kf)) == kfBefore)

            // library scan cache: unchanged files are not re-read
            let lib = gdir.appendingPathComponent("lib", isDirectory: true)
            try? fm.createDirectory(at: lib, withIntermediateDirectories: true)
            try? fm.copyItem(at: kf, to: lib.appendingPathComponent("A.kfpx"))
            var cache: CallasLibraryCache? = CallasLibraryCache()
            let first = CallasLibrary.scan(folders: [lib], cache: &cache)
            check("library cache: first scan reads the profile", first.count == 1 && cache?.entries.count == 1)
            let cfile = gdir.appendingPathComponent("cache.json")
            cache?.save(to: cfile)
            var reloaded: CallasLibraryCache? = CallasLibraryCache.load(from: cfile)
            check("library cache: instant list from cache without the file system", reloaded?.profiles(under: [lib]).first?.name == first.first?.name)
            // corrupt the entry name: an unchanged file must be served from the cache, not re-read
            if var e = reloaded?.entries.values.first { e.name = "FROM CACHE"; reloaded?.entries[e.path] = e }
            let second = CallasLibrary.scan(folders: [lib], cache: &reloaded)
            check("library cache: unchanged file served from cache", second.first?.name == "FROM CACHE", second.first?.name ?? "nil")
            // bundled library folder: <cli dir>/var/Profiles
            let cli = gdir.appendingPathComponent("cli", isDirectory: true)
            try? fm.createDirectory(at: cli.appendingPathComponent("var/Profiles/PDF fixups", isDirectory: true), withIntermediateDirectories: true)
            check("bundled library folder is <cli>/var/Profiles", CallasLibrary.bundledFolder(cli: cli.appendingPathComponent("pdfToolbox"))?.lastPathComponent == "Profiles")
            check("no bundled library when var/Profiles is missing", CallasLibrary.bundledFolder(cli: gdir.appendingPathComponent("nope/pdfToolbox")) == nil)
        }

        // Dynamic-profile variables (structure of a real v16 kfpx)
        do {
            let vfile = fixtures.appendingPathComponent("callas-dynamic/Dynamic Variables.kfpx")
            let vars = CallasVariables.load(url: vfile)
            check("variables: 8 distinct keys parsed, duplicates and key-less references skipped", vars.count == 8, "\(vars.map(\.key))")
            let byKey = Dictionary(uniqueKeysWithValues: vars.map { ($0.key, $0) })
            check("variables: closed list is a required choice with 3 values", byKey["tpl"]?.kind == .choice && byKey["tpl"]?.closedList == true && byKey["tpl"]?.choices == ["100", "101", "102"] && byKey["tpl"]?.isRequired == true)
            check("variables: 270 is a number, a text default stays text", byKey["rot_odd"]?.kind == .number && byKey["overlay"]?.kind == .text)
            check("variables: 1 on a switch-like name and true are booleans", byKey["tag_side"]?.kind == .boolean && byKey["on"]?.kind == .boolean && byKey["on"]?.booleanStyle.on == "true" && byKey["tag_side"]?.booleanStyle.on == "1")
            check("variables: script, hidden and locked ones are not editable", byKey["computed_one"]?.computed == true && byKey["computed_one"]?.editable == false && byKey["hidden_one"]?.editable == false && byKey["locked_one"]?.editable == false)
            check("variables: label drops the trailing colon, falls back to the key", byKey["rot_odd"]?.label == "Rotate Odd Pages" && CallasVariable(key: "k", name: " ", comment: "", defaultValue: "", choices: [], closedList: false, kind: .text, computed: false, editable: true).label == "k")
            var vals = vars.filter(\.editable).reduce(into: [String: String]()) { $0[$1.key] = $1.defaultValue }
            check("variables: nothing to pass while every value is the default (a required choice is still missing)", CallasVariables.arguments(values: vals, variables: vars).isEmpty && CallasVariables.missing(values: vals, variables: vars).map(\.key) == ["tpl"])
            vals["tpl"] = "101"; vals["rot_odd"] = "90"; vals["overlay"] = "my overlay: 'v2'.pdf"; vals["hidden_one"] = "zzz"
            let args = CallasVariables.arguments(values: vals, variables: vars)
            check("variables: only changed, editable values become --setvariable=KEY:VALUE (spaces and colons untouched)",
                  Set(args) == ["--setvariable=tpl:101", "--setvariable=rot_odd:90", "--setvariable=overlay:my overlay: 'v2'.pdf"], "\(args)")
            check("variables: raw key/value pairs from the command line", CallasVariables.arguments(raw: ["b": "2", "a": "1"]) == ["--setvariable=a:1", "--setvariable=b:2"])
            check("variables: a file with no variables gives none", CallasVariables.load(url: dir.appendingPathComponent("Sample Check.kfpx")).isEmpty)
            // Remembered values
            let sfile = fm.temporaryDirectory.appendingPathComponent("loupe-vars-\(UUID().uuidString).json")
            defer { try? fm.removeItem(at: sfile) }
            var store = CallasVariableStore()
            store.remember(vals, for: vfile)
            store.save(to: sfile)
            let back = CallasVariableStore.load(from: sfile).values(for: vfile, variables: vars)
            check("variables: last values are remembered per profile and read back", back["tpl"] == "101" && back["rot_odd"] == "90" && back["hidden_one"] == nil && back["tag_side"] == "1")
            var stale = CallasVariableStore(); stale.remember(["tpl": "999", "gone": "q"], for: vfile)
            let fixed = stale.values(for: vfile, variables: vars)
            check("variables: a remembered choice the list no longer offers falls back to the default; unknown keys drop", fixed["tpl"] == "" && fixed["gone"] == nil)
            check("variables: other profiles have their own memory", CallasVariableStore.load(from: sfile).values(for: dir.appendingPathComponent("other.kfpx"), variables: vars)["tpl"] == "")
        }

        // Runs through the test double
        let tmp = fm.temporaryDirectory.appendingPathComponent("loupe-callas-\(UUID().uuidString)")
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let input = tmp.appendingPathComponent("job.pdf")
        try? fm.copyItem(at: sample, to: input)
        let before = (try? Data(contentsOf: input)) ?? Data()
        let log = tmp.appendingPathComponent("args.log")
        setenv("LOUPE_FAKE_LOG", log.path, 1)
        let check1 = dir.appendingPathComponent("Sample Check.kfpx")
        let local = LocalCLIEngine(binary: fake)
        let out = tmp.appendingPathComponent("out", isDirectory: true)
        let run1 = try? local.run(profile: check1, input: input, outputDir: out, settings: CallasSettings())
        check("local run: exit 0, 3 findings, hits parsed", run1?.exitCode == 0 && run1?.findings.count == 3 && run1?.allHits.count == 3, "\(String(describing: run1?.findings.count))")
        check("local run: writes XML + JSON + processed PDF into the output folder",
              run1?.xmlURL?.deletingLastPathComponent().path == out.path && run1?.jsonURL != nil && run1?.outputPDF != nil)
        check("original PDF untouched (byte-identical)", (try? Data(contentsOf: input)) == before)
        let run2 = try? local.run(profile: check1, input: input, outputDir: out, settings: CallasSettings())
        check("second run never overwrites the first result", run2?.outputPDF != nil && run2?.outputPDF != run1?.outputPDF && fm.fileExists(atPath: run1?.outputPDF?.path ?? ""),
              "\(String(describing: run1?.outputPDF?.lastPathComponent)) / \(String(describing: run2?.outputPDF?.lastPathComponent))")
        let logged = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        check("local run passes no --licenseserver", !logged.contains("--licenseserver"), logged)

        _ = try? local.run(profile: check1, input: input, outputDir: out, settings: CallasSettings(), variables: ["--setvariable=tpl:101", "--setvariable=overlay:a b.pdf"])
        let loggedV = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").last.map(String.init) ?? ""
        check("run passes --setvariable arguments before the profile and input, one argv element each",
              loggedV.contains("--setvariable=tpl:101 --setvariable=overlay:a b.pdf ") && (loggedV.range(of: "--setvariable=tpl:101").map { $0.lowerBound < (loggedV.range(of: check1.path)?.lowerBound ?? loggedV.startIndex) } ?? false), loggedV)
        check("original still untouched after a run with variables", (try? Data(contentsOf: input)) == before)

        var lsSettings = CallasSettings()
        lsSettings.engine = .licenseServer; lsSettings.licenseServer = "lic.example.com"; lsSettings.licenseMessage = "W1"
        let server = ServerEngine(binary: fake, server: (try? CallasLicenseServer.parse("lic.example.com:1400").get())!)
        let run3 = try? server.run(profile: check1, input: input, outputDir: out, settings: lsSettings)
        let logged2 = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        check("server engine passes --licenseserver=lic.example.com:1400 and --lsmessage=W1",
              run3?.findings.count == 3 && logged2.contains("--licenseserver=lic.example.com:1400") && logged2.contains("--lsmessage=W1"), logged2)

        setenv("LOUPE_FAKE_NOLICENSE", "1", 1)
        let unlicensed = try? local.run(profile: check1, input: input, outputDir: out, settings: CallasSettings())
        check("unlicensed CLI: non-zero exit becomes a licence hint, not a crash",
              unlicensed?.exitCode == 100 && unlicensed?.findings.isEmpty == true && (unlicensed?.engineNote.lowercased().contains("licence") ?? false), unlicensed?.engineNote ?? "nil")
        let viaServer = try? server.run(profile: check1, input: input, outputDir: out, settings: lsSettings)
        check("same CLI works via licence server", viaServer?.exitCode == 0 && viaServer?.findings.count == 3)
        unsetenv("LOUPE_FAKE_NOLICENSE")
        setenv("LOUPE_FAKE_NOOUT", "1", 1)
        let reportOnly = try? local.run(profile: check1, input: input, outputDir: out.appendingPathComponent("report-only"), settings: CallasSettings())
        unsetenv("LOUPE_FAKE_NOOUT")
        check("report-only run: findings parsed, no output PDF", reportOnly?.outputPDF == nil && reportOnly?.findings.count == 3 && reportOnly?.xmlURL != nil, "pdf=\(String(describing: reportOnly?.outputPDF)) n=\(String(describing: reportOnly?.findings.count))")

        // Fixup: processed PDF really differs (CropBox → TrimBox), original untouched
        setenv("LOUPE_FAKE_PPVCLI", ppvcliPath, 1)
        let fixup = dir.appendingPathComponent("Sample Fixup.kfpx")
        let run4 = try? local.run(profile: fixup, input: input, outputDir: out, settings: CallasSettings())
        if let o = run4?.outputPDF, let a = try? MuDocument(url: o).analyze(hairlinePt: 0.25, tacLimit: 300, coverageDPI: 36),
           let crop = a.pages.first?.box(.crop)?.rect {
            check("fixup run: processed CropBox == TrimBox (4.25 4.25 256.53 148.82)",
                  zip(crop, [4.25, 4.25, 256.53, 148.82]).allSatisfy { abs($0 - $1) < 0.01 }, "\(crop)")
        } else { check("fixup run: processed PDF analysable", false) }
        check("original still untouched after fixup run", (try? Data(contentsOf: input)) == before)
        unsetenv("LOUPE_FAKE_PPVCLI"); unsetenv("LOUPE_FAKE_LOG")

        // Optional: parse every real profile in a read-only folder (nothing is copied or printed by name)
        if let real = ProcessInfo.processInfo.environment["LOUPE_REAL_KFPX_DIR"], fm.fileExists(atPath: real) {
            let all = CallasLibrary.scan(folders: [URL(fileURLWithPath: real, isDirectory: true)])
            let files = (fm.enumerator(atPath: real)?.compactMap { $0 as? String }.filter { $0.lowercased().hasSuffix(".kfpx") }.count) ?? 0
            let counts = CallasKind.allCases.map { k in "\(k.label.lowercased()) \(all.filter { $0.kind == k }.count)" }.joined(separator: ", ")
            check("real library: all \(files) .kfpx files read with a name (\(counts))", files > 0 && all.count == files && all.allSatisfy { !$0.name.isEmpty }, "\(all.count) of \(files)")
        }
    }

    private static func reportChecks(_ label: String, _ r: CallasReport) {
        check("\(label) report: 3 findings (1 error, 1 warning, 1 info)", r.findings.count == 3 && r.errorCount == 1 && r.warningCount == 1 && r.infoCount == 1,
              "\(r.findings.count) e\(r.errorCount) w\(r.warningCount) i\(r.infoCount)")
        let hairline = r.findings.first { $0.severity == .error }
        let hit = hairline?.hits.first
        check("\(label) report: hairline hit page 1, rect 40,60 → 120,90 pt",
              hit?.page == 1 && hit?.rect == CGRect(x: 40, y: 60, width: 80, height: 30), "\(String(describing: hit?.rect)) p\(String(describing: hit?.page))")
        check("\(label) report: profile 'Sample Check', 12 fixes applied, 0 failed",
              r.profileName == "Sample Check" && r.fixesApplied == 12 && r.fixesFailed == 0, "\(r.profileName) a\(r.fixesApplied) f\(r.fixesFailed)")
        check("\(label) report: findings are named", r.findings.allSatisfy { !$0.name.isEmpty && !$0.name.hasPrefix("Check ") }, r.findings.map(\.name).joined(separator: "|"))
    }
}
