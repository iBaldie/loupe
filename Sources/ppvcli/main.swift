// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics
import PrintCore

// ppvcli – command line front end to the Loupe analysis engine.
setvbuf(stdout, nil, _IOLBF, 0)

func usage() -> Never {
    print("""
    ppvcli \(AppInfo.version) (MuPDF \(MuDocument.mupdfVersion))
    usage:
      ppvcli analyze <file.pdf> [--tac 300] [--hairline 0.25] [--dpi 72]     JSON analysis + findings
      ppvcli report  <file.pdf> --html out.html --json out.json [--tac 300]  preflight report export
      ppvcli inks    <file.pdf> <page> <x_pt> <y_pt> [--dpi 150]             ink % at a point (pt from MediaBox top-left)
      ppvcli set-box <in.pdf> <out.pdf|--overwrite> <page|all> <MediaBox|CropBox|BleedBox|TrimBox|ArtBox> x0 y0 x1 y1 [--mm]
      ppvcli selftest <groundtruth.json> <fixtures-dir>
      ppvcli callas-test [--cli <pdfToolbox>] [--license host:port]          real --quickpdfinfo licence test (uses 1 licence)
      ppvcli callas-run <profile.kfpx> <in.pdf> <out-dir> [--cli ..] [--license ..] [--var KEY=VALUE]...   run a profile through Loupe's engine (uses 1 licence)
      ppvcli arrange <in.pdf> <out.pdf> <pages> [--extra other.pdf]...   reorder/rotate/delete/insert pages into a NEW file; pages like 3,1r90,2:1 (k: picks the k-th --extra, rDEG turns clockwise)
      ppvcli edit <in.pdf> <out.pdf> [--page N] [--swap FROM TO] [--convert-cmyk [--convert-spots] [--no-images]] [--replace FIND REPL [--flow]] [--recolour PAGE:INDEX:fill|stroke COLOUR] [--diff]
           colours: cmyk:0,0,0,100  rgb:255,0,0  gray:40  spot:NAME[@tint][=c,m,y,k]   (writes a NEW file only)
      ppvcli objects <in.pdf> <page>   painted objects (index, kind, bbox, colours) for click-to-pick
      ppvcli kfpx-info <profile.kfpx>...   how Loupe classes each kfpx (profile / fixup / process plan) and a plan's steps
      ppvcli callas-vars <profile.kfpx>   list the variables Loupe would ask for (no licence needed)
    """)
    exit(2)
}

var args = Array(CommandLine.arguments.dropFirst())
func opt(_ name: String, _ def: Double) -> Double {
    if let i = args.firstIndex(of: name), i + 1 < args.count, let v = Double(args[i + 1]) { args.removeSubrange(i...i + 1); return v }
    return def
}
func optS(_ name: String) -> String? {
    if let i = args.firstIndex(of: name), i + 1 < args.count { let v = args[i + 1]; args.removeSubrange(i...i + 1); return v }
    return nil
}
func flag(_ name: String) -> Bool { if let i = args.firstIndex(of: name) { args.remove(at: i); return true }; return false }

guard let cmd = args.first else { usage() }
args.removeFirst()

do {
    switch cmd {
    case "analyze":
        let tac = opt("--tac", 300), hair = opt("--hairline", 0.25), dpi = opt("--dpi", 72)
        guard let f = args.first else { usage() }
        var s = PreflightSettings(); s.tacLimit = tac; s.hairlinePt = hair
        let url = URL(fileURLWithPath: f)
        let a = try MuDocument(url: url).analyze(hairlinePt: hair, tacLimit: tac, coverageDPI: dpi)
        let r = PreflightReport(file: url, analysis: a, settings: s)
        FileHandle.standardOutput.write(try r.jsonData()); print("")
    case "report":
        let tac = opt("--tac", 300)
        let html = optS("--html"), json = optS("--json")
        guard let f = args.first else { usage() }
        var s = PreflightSettings(); s.tacLimit = tac
        let url = URL(fileURLWithPath: f)
        let a = try MuDocument(url: url).analyze(hairlinePt: s.hairlinePt, tacLimit: tac)
        let r = PreflightReport(file: url, analysis: a, settings: s)
        if let h = html { try r.html().write(toFile: h, atomically: true, encoding: .utf8); print("wrote \(h)") }
        if let j = json { try r.jsonData().write(to: URL(fileURLWithPath: j)); print("wrote \(j)") }
        for x in r.findings { print("\(x.severity.symbol) [\(x.category)]\(x.page == nil ? "" : " p\(x.pageLabel)") \(x.message)") }
    case "inks":
        let dpi = opt("--dpi", 150)
        guard args.count >= 4, let page = Int(args[1]), let x = Double(args[2]), let y = Double(args[3]) else { usage() }
        let r = try MuDocument(url: URL(fileURLWithPath: args[0])).renderSeparations(page: page - 1, dpi: dpi)
        guard let inks = r.inks(atPointFromTopLeft: CGPoint(x: x, y: y)) else { throw PPVError("point outside page") }
        for (p, v) in zip(r.plates, inks) { print("\(p.name)\t\(fmt(v, 1)) %") }
        print("TAC\t\(fmt(inks.reduce(0, +), 1)) %")
    case "set-box":
        let inMM = flag("--mm")
        let overwrite = args.count > 1 && args[1] == "--overwrite"
        guard args.count >= 8, let box = BoxKind(rawValue: args[3]) else { usage() }
        let nums = args[4...7].compactMap(Double.init).map { inMM ? $0 / ptToMM : $0 }
        guard nums.count == 4 else { usage() }
        let page: Int? = args[2] == "all" ? nil : Int(args[2]).map { $0 - 1 }
        if args[2] != "all" && page == nil { usage() }
        let rect = CGRect(x: nums[0], y: nums[1], width: nums[2] - nums[0], height: nums[3] - nums[1])
        let backup = try BoxSaver.save(source: URL(fileURLWithPath: args[0]), edits: [BoxEdit(page: page, box: box, rect: rect)],
                                       destination: overwrite ? nil : URL(fileURLWithPath: args[1]), overwrite: overwrite)
        print("saved \(overwrite ? args[0] : args[1])\(backup.map { " (backup: \($0.path))" } ?? "")")
    case "selftest":
        guard args.count >= 2 else { usage() }
        exit(SelfTest.run(groundTruth: URL(fileURLWithPath: args[0]), fixtures: URL(fileURLWithPath: args[1])))
    case "callas-test":
        var st = CallasSettings()
        if let c = optS("--cli") { st.cliPath = c }
        if let l = optS("--license") { st.licenseServer = l }
        let r = CallasLicenseTest.run(settings: st)
        print("ok=\(r.ok) cli=\(r.cliPath ?? "-") version=\(r.cliVersion ?? "-") exit=\(r.exitCode.map(String.init) ?? "-") seconds=\(String(format: "%.1f", r.seconds))")
        print("command: \(r.command)"); print("summary: \(r.summary)"); print("output:\n\(r.output)")
        exit(r.ok ? 0 : 1)
    case "callas-run":
        var st = CallasSettings()
        if let c = optS("--cli") { st.cliPath = c }
        if let l = optS("--license") { st.licenseServer = l }
        var rawVars: [String: String] = [:]
        while let kv = optS("--var") { if let eq = kv.firstIndex(of: "=") { rawVars[String(kv[..<eq])] = String(kv[kv.index(after: eq)...]) } }
        guard args.count >= 3 else { usage() }
        let engine = try CallasEnvironment.makeEngine(st)
        print("engine: \(engine.displayName)")
        let r = try engine.run(profile: URL(fileURLWithPath: args[0]), input: URL(fileURLWithPath: args[1]),
                               outputDir: URL(fileURLWithPath: args[2], isDirectory: true), settings: st,
                               variables: CallasVariables.arguments(raw: rawVars))
        print("command: \(r.commandLine)")
        print("exit=\(r.exitCode) generator=\(r.generator) profile=\(r.profileName)")
        print("findings: \(r.findings.count) (errors \(r.errorCount), warnings \(r.warningCount), info \(r.infoCount)), hits \(r.allHits.count)")
        for f in r.findings.prefix(12) { print("  [\(f.severity.rawValue)] \(f.name) – \(f.hits.count) hit(s)") }
        print("xml: \(r.xmlURL?.path ?? "-")"); print("json: \(r.jsonURL?.path ?? "-")"); print("output pdf: \(r.outputPDF?.path ?? "-")")
        if !r.engineNote.isEmpty { print("note: \(r.engineNote)") }
        print("log:\n\(String(r.log.suffix(1500)))")
        exit(CallasExit.isSuccess(r.exitCode) ? 0 : 1)
    case "arrange":
        var extras: [URL] = []
        while let e = optS("--extra") { extras.append(URL(fileURLWithPath: e)) }
        guard args.count >= 3 else { usage() }
        let items = try PageArranger.parse(spec: args[2], extrasCount: extras.count)
        try PageArranger.write(main: URL(fileURLWithPath: args[0]), extras: extras, items: items, to: URL(fileURLWithPath: args[1]))
        let d = try MuDocument(url: URL(fileURLWithPath: args[1]))
        print("wrote \(args[1]): \(d.pageCount) page(s)")
    case "edit":
        let page = optS("--page").flatMap(Int.init).map { $0 - 1 }
        var ops: [EditOp] = []
        while let i = args.firstIndex(of: "--swap"), i + 2 < args.count {
            ops.append(.swapColour(from: try ColourSpec.parse(args[i + 1]), to: try ColourSpec.parse(args[i + 2]), page: page, tolerance: 0.5)); args.removeSubrange(i...i + 2)
        }
        let flow = flag("--flow")
        while let i = args.firstIndex(of: "--replace"), i + 2 < args.count {
            ops.append(.replaceText(find: args[i + 1], replace: args[i + 2], page: page, keepInPlace: !flow)); args.removeSubrange(i...i + 2)
        }
        while let i = args.firstIndex(of: "--recolour"), i + 2 < args.count {
            let bits = args[i + 1].split(separator: ":")
            guard bits.count == 3, let pg = Int(bits[0]), let ix = Int(bits[1]) else { usage() }
            ops.append(.recolourObject(page: pg - 1, index: ix, stroke: bits[2] == "stroke", to: try ColourSpec.parse(args[i + 2]), label: "object #\(ix)")); args.removeSubrange(i...i + 2)
        }
        let spotsToo = flag("--convert-spots"), noImages = flag("--no-images")
        if flag("--convert-cmyk") { ops.append(.convertToCMYK(page: page, keepSpots: !spotsToo, neutralToK: true, images: !noImages)) }
        let diff = flag("--diff")
        guard args.count >= 2 else { usage() }
        let input = URL(fileURLWithPath: args[0]), output = URL(fileURLWithPath: args[1])
        let outcomes = try EditSession.apply(original: input, ops: ops, to: output)
        for o in outcomes {
            print("\(o.op.summary): \(o.message)")
            for f in o.fontsAdded { print("  font added: \(f)") }
            for w in o.warnings { print("  note: \(w)") }
        }
        print("wrote \(output.path)")
        if diff { for l in try EditDiff.compute(before: input, after: output).summaryLines { print("diff: \(l)") } }
    case "objects":
        guard args.count >= 2, let pg = Int(args[1]) else { usage() }
        for o in try PageObjects.list(url: URL(fileURLWithPath: args[0]), page: pg - 1) {
            print("#\(o.i)\t\(o.kind)\t[\(o.bbox.map { String(format: "%.1f", $0) }.joined(separator: " "))]\tfill=\(o.fill)\tstroke=\(o.stroke)" + (o.text.map { "\ttext=\($0)" } ?? ""))
        }
    case "kfpx-info":
        for a in args {
            let p = try KfpxMetadata.load(url: URL(fileURLWithPath: a))
            print("\(p.kind.label)\t\(p.name)\t\(URL(fileURLWithPath: a).lastPathComponent)")
            for st in p.steps { print("   \(st.index + 1). [\(st.type)] \(st.name)" + (st.spots.isEmpty ? "" : "  spots: \(st.spots.joined(separator: ", "))") + (st.endsWhenNothingFound ? "  (plan ends if nothing found)" : "")) }
        }
    case "callas-vars":
        guard let f = args.first else { usage() }
        let vs = CallasVariables.load(url: URL(fileURLWithPath: f))
        for v in vs {
            let tag = v.computed ? "computed" : (v.editable ? v.kind.rawValue + (v.isRequired ? ", required" : "") : "read-only")
            print("\(v.key)\t[\(tag)]\tname=\"\(v.name)\"\tdefault=\"\(v.defaultValue)\"" + (v.choices.isEmpty ? "" : "\tchoices=\(v.choices.count)"))
        }
        print("\(vs.count) variable(s), \(vs.filter(\.editable).count) editable")
    default:
        usage()
    }
} catch {
    FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
    exit(1)
}
