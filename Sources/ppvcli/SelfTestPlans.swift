// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import PrintCore

extension SelfTest {
    /// Process plans, profiles with fixups, and the "no PDF" explanations. Uses a generated, neutral
    /// process plan package (tests/make_plan_fixture.py: 1 plan, 3 profiles, 2 checks, 5 fixups).
    static func testCallasPlans(fixtures: URL) {
        print("== callas process plans and fixups (kfpx structure)")
        let dir = fixtures.appendingPathComponent("callas-plans")
        let plan = try? KfpxMetadata.load(url: dir.appendingPathComponent("Sample Spot Preflight Plan.kfpx"))
        check("sample plan kfpx: listed as ONE process plan named 'Sample Spot Preflight Plan' (not its first profile)", plan?.kind == .processPlan && plan?.name == "Sample Spot Preflight Plan", "\(String(describing: plan?.kind)) \(plan?.name ?? "-")")
        let steps = plan?.steps ?? []
        check("sample plan kfpx: 7 steps in order check, profile, fixup, profile, check, fixup, profile",
              steps.map(\.type) == ["check", "profile", "fixup", "profile", "check", "fixup", "profile"], steps.map(\.type).joined(separator: ","))
        check("sample plan kfpx: step names resolved (first is the spot-colour check, second the mark-spot-areas profile)",
              steps.first?.name == "Object uses spot colour Cyan Spot or Magenta Spot" && steps[safe: 1]?.name == "Sample 1 - Mark spot areas" && steps[safe: 2]?.name == "Add crop marks", steps.prefix(3).map(\.name).joined(separator: " | "))
        check("sample plan kfpx: first check looks for spots Cyan Spot, Magenta Spot and ends the plan when it finds nothing",
              steps.first?.spots == ["Cyan Spot", "Magenta Spot"] && steps.first?.endsWhenNothingFound == true && steps.first?.endsWhenFound == false, "\(String(describing: steps.first))")
        check("sample plan kfpx: the plan has fixups (so it runs as a fixup and its output opens in the before/after view)", plan?.hasFixups == true)

        // kind rules on small packages shaped like the real ones
        func kind(_ xml: String) -> CallasKind { KfpxMetadata.parse(xml: xml, url: URL(fileURLWithPath: "/tmp/x.kfpx")).kind }
        func pkg(_ body: String) -> String { "<?xml version=\"1.0\"?><pdfpreflight version=\"22.0\"><package>\(body)</package></pdfpreflight>" }
        let rule = "<rules><rule><id1>R1</id1><name>A rule</name></rule></rules>"
        let fix = "<fixups><fixup><id1>F1</id1><name>FCROP:Crop</name></fixup></fixups>"
        let checkOnly = pkg("\(rule)<rulesets><ruleset><name>RS</name></ruleset></rulesets>\(fix)<profiles><profile><name>Checks</name><rulesets><ruleset>S1</ruleset></rulesets><fixupsets></fixupsets></profile></profiles>")
        check("profile with checks only (package also lists rules and fixups) → Profile", kind(checkOnly) == .profile)
        let checkAndFix = pkg("\(rule)\(fix)<profiles><profile><name>Both</name><rulesets><ruleset>S1</ruleset></rulesets><fixupsets><fixupset>U1</fixupset></fixupsets></profile></profiles>")
        check("profile with checks AND fixups → Fixup", kind(checkAndFix) == .fixup)
        let fixOnly = pkg("\(fix)<profiles><profile><name>Fix</name><rulesets></rulesets><fixupsets><fixupset>U1</fixupset></fixupsets></profile></profiles>")
        check("profile with fixups only, empty <rulesets/> wrapper → Fixup (an empty <rulesets> is not a check)", kind(fixOnly) == .fixup)
        let planOnly = pkg("\(fix)<metaprofs><metaprof><name>Just a plan</name><sequence></sequence></metaprof></metaprofs>")
        check("package with a metaprof and no profiles → Process plan (was shown as a Fixup)", kind(planOnly) == .processPlan)
        let planPlusProfile = pkg("<profiles><profile><name>Step profile</name><rulesets><ruleset>S</ruleset></rulesets></profile></profiles><metaprofs><metaprof><name>The plan</name></metaprof></metaprofs>")
        check("package with a plan and profiles → Process plan, named after the plan", KfpxMetadata.parse(xml: planPlusProfile, url: URL(fileURLWithPath: "/tmp/x.kfpx")).name == "The plan")
        let fixupOnlyPkg = pkg(fix)
        check("package with only a fixup → Fixup, name without its code", kind(fixupOnlyPkg) == .fixup && KfpxMetadata.parse(xml: fixupOnlyPkg, url: URL(fileURLWithPath: "/tmp/x.kfpx")).name == "Crop")
        check("unreadable XML falls back to a Profile named after the file", kind("<pdfpreflight><package><profiles><profile><name>Broken") == .profile)

        // listing: one entry for the plan, remembered with its steps; an old cache is not trusted
        let scanned = CallasLibrary.scan(folders: [dir])
        check("library scan lists the sample plan file as one process plan with 7 steps", scanned.count == 1 && scanned[0].kind == .processPlan && scanned[0].steps.count == 7, "\(scanned.map { "\($0.name)/\($0.kind)/\($0.steps.count)" })")
        var cache: CallasLibraryCache? = CallasLibraryCache()
        _ = CallasLibrary.scan(folders: [dir], cache: &cache)
        let cached = cache?.profiles(under: [dir]) ?? []
        check("remembered library entry keeps kind and steps", cached.first?.kind == .processPlan && cached.first?.steps.count == 7)
        let stale = Data("{\"entries\":{\"/x\":{\"path\":\"/x\",\"size\":1,\"mtime\":1,\"name\":\"n\",\"kind\":\"profile\",\"comment\":\"\",\"version\":\"\"}}}".utf8)
        let staleURL = FileManager.default.temporaryDirectory.appendingPathComponent("stale-cache-\(UUID().uuidString).json")
        try? stale.write(to: staleURL); defer { try? FileManager.default.removeItem(at: staleURL) }
        check("a library cache written by the old parser is discarded", CallasLibraryCache.load(from: staleURL).entries.isEmpty)

        // the report: steps pdfToolbox ran
        let json = Data("""
        {"env":{"product":"callas pdfToolbox Server","version":"16.2 (672)"},
         "result":{"profile":"Sample Spot Preflight Plan","processplan":"Sample Spot Preflight Plan","retCode":0,"checks":[],"fixups":[]},
         "steps":[{"name":"Object uses spot colour Cyan Spot or Magenta Spot","type":"check","retCode":0,"duration":0.1}]}
        """.utf8)
        let rep = try? CallasReportParser.parse(json: json)
        check("JSON report: steps list is read", rep?.steps == [CallasStepResult(name: "Object uses spot colour Cyan Spot or Magenta Spot", type: "check", retCode: 0)], "\(String(describing: rep?.steps))")

        // explanations when no PDF came out
        var r = rep ?? CallasReport()
        r.exitCode = 0; r.outputPDF = nil
        let o = plan.flatMap { CallasOutcomeExplainer.explain(profile: $0, report: r, inputSpots: ["foil"]) }
        let text = ([o?.headline ?? ""] + (o?.lines ?? [])).joined(separator: " ")
        check("plan, no PDF: says it stopped at step 1, which check, and why", text.contains("stopped at step 1") && text.contains("Object uses spot colour Cyan Spot or Magenta Spot") && text.contains("that is what happened"), text)
        check("plan, no PDF: names the spots it wants and the one in the file ('foil')", text.contains("“Cyan Spot” or “Magenta Spot”") && text.contains("“foil”") && text.contains("names don't match"), text)
        check("plan, no PDF: never calls it a report", o?.reportOnly == false && !text.lowercased().contains("report only"))
        var noSteps = CallasReport(); noSteps.exitCode = 0
        let o2 = plan.flatMap { CallasOutcomeExplainer.explain(profile: $0, report: noSteps, inputSpots: []) }
        check("plan, no step info in the report: still explains the likely stop and that the file has no spots", (o2?.lines.joined(separator: " ").contains("most likely") ?? false) && (o2?.lines.joined(separator: " ").contains("no spot colours") ?? false), o2?.lines.joined(separator: " ") ?? "nil")
        let fixProfile = CallasProfile(url: URL(fileURLWithPath: "/tmp/f.kfpx"), name: "Crop fixes", kind: .fixup)
        let o3 = CallasOutcomeExplainer.explain(profile: fixProfile, report: noSteps, inputSpots: nil)
        check("fixup, no PDF: 'nothing to fix', not 'report only'", o3?.headline.contains("Nothing to fix") == true && o3?.reportOnly == false)
        let checkProfile = CallasProfile(url: URL(fileURLWithPath: "/tmp/c.kfpx"), name: "Checks", kind: .profile)
        check("check profile, no PDF: genuinely a report", CallasOutcomeExplainer.explain(profile: checkProfile, report: noSteps, inputSpots: nil)?.reportOnly == true)
        var madePDF = noSteps; madePDF.outputPDF = URL(fileURLWithPath: "/tmp/out.pdf")
        check("a run that made a PDF needs no explanation", CallasOutcomeExplainer.explain(profile: plan, report: madePDF, inputSpots: nil) == nil)
        var failed = noSteps; failed.exitCode = 103
        check("a failed run is not explained as 'no changes'", CallasOutcomeExplainer.explain(profile: plan, report: failed, inputSpots: nil) == nil)

        // a generated report of a run of this plan (input with a Cyan Spot object), kept as a fixture
        let real = try? CallasReportParser.parse(json: dir.appendingPathComponent("sample-plan-run-report.json"))
        check("plan run report: first step entry is the plan itself, then 7 steps with check/fixup/profile types", real?.steps.count == 8 && real?.steps.first?.type == "processplan" && real?.steps.dropFirst().map(\.type) == ["check", "profile", "fixup", "profile", "check", "fixup", "profile"], "\(real?.steps.map(\.type) ?? [])")
        var realNoPDF = real ?? CallasReport(); realNoPDF.exitCode = 5; realNoPDF.outputPDF = nil
        let o4 = plan.flatMap { CallasOutcomeExplainer.explain(profile: $0, report: realNoPDF, inputSpots: ["Cyan Spot"]) }
        check("plan run report, hypothetical no PDF: does not claim a stop (the plan ran all its steps)", !((o4?.lines ?? []).joined(separator: " ").contains("stopped at step")) && !(o4?.headline.contains("stopped at step") ?? false), (o4?.lines ?? []).joined(separator: " "))
        // the same report cut to what pdfToolbox writes when the first check finds nothing
        var cut = real ?? CallasReport(); cut.exitCode = 0; cut.outputPDF = nil
        if cut.steps.count > 2 { cut.steps = [cut.steps[0], CallasStepResult(name: cut.steps[1].name, type: "check", retCode: 0)] }
        let o5 = plan.flatMap { CallasOutcomeExplainer.explain(profile: $0, report: cut, inputSpots: ["foil"]) }
        let t5 = ([o5?.headline ?? ""] + (o5?.lines ?? [])).joined(separator: " ")
        check("real-style stop (plan entry + check with exit 0): stopped at step 1, certain", t5.contains("stopped at step 1") && t5.contains("that is what happened"), t5)
        // cumulative exit codes: a check ending 5 (nothing found, fixups ran earlier) also counts as 'found nothing'
        var five = CallasReport(); five.exitCode = 0
        five.steps = [CallasStepResult(name: "Object uses spot colour Cyan Spot or Magenta Spot", type: "check", retCode: 5)]
        let o6 = plan.flatMap { CallasOutcomeExplainer.explain(profile: $0, report: five, inputSpots: ["foil"]) }
        check("check exit 5 counts as found nothing", ([o6?.headline ?? ""] + (o6?.lines ?? [])).joined(separator: " ").contains("that is what happened"))
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
