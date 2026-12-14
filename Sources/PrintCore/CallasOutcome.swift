// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation

/// Plain-words explanation of a pdfToolbox run that finished without writing a PDF.
public struct CallasOutcome: Sendable, Equatable {
    public var headline: String
    public var lines: [String]
    /// true when the run was genuinely a check (no fixups anywhere): the old "report only" wording is right.
    public var reportOnly: Bool
}

public enum CallasOutcomeExplainer {
    /// - Parameters:
    ///   - profile: what was run (from the kfpx), if known
    ///   - report: the parsed CLI report
    ///   - inputSpots: spot colour names in the PDF that was processed, if known
    /// Returns nil when a PDF was produced or the run failed (other messages cover those).
    public static func explain(profile: CallasProfile?, report: CallasReport, inputSpots: [String]?) -> CallasOutcome? {
        guard report.outputPDF == nil, CallasExit.isSuccess(report.exitCode) else { return nil }
        let unchanged = "Your PDF was left as it was, so there is no result file and nothing to compare."
        guard let profile else {
            return CallasOutcome(headline: "pdfToolbox finished but wrote no PDF.", lines: [unchanged], reportOnly: false)
        }

        switch profile.kind {
        case .processPlan:
            return explainPlan(profile, report: report, inputSpots: inputSpots, unchanged: unchanged)
        case .fixup:
            var lines = ["“\(profile.name)” has fixups, but none of them needed to change anything in this PDF, so pdfToolbox wrote no new file."]
            if report.exitCode >= 5 { lines.append("pdfToolbox exit \(report.exitCode) (\(CallasExit.describe(report.exitCode))) says fixups ran but no file was written; see the log below.") }
            lines.append(unchanged)
            return CallasOutcome(headline: "Nothing to fix: no PDF was written.", lines: lines, reportOnly: false)
        case .profile:
            return CallasOutcome(headline: "This profile only checks the file, so it makes no PDF. The findings are below.", lines: [], reportOnly: true)
        }
    }

    static func explainPlan(_ plan: CallasProfile, report: CallasReport, inputSpots: [String]?, unchanged: String) -> CallasOutcome {
        var lines: [String] = []
        let steps = plan.steps.filter(\.enabled)
        let ran = report.steps.filter { $0.type != "processplan" }   // the first entry of a real report is the plan itself
        // exit codes are cumulative: 0 and 5 mean the check found nothing (5 = nothing found, fixups ran earlier); 1-3 and 6-8 mean it found something
        let foundNothing = { (c: Int) in c == 0 || c == 5 }
        // the step where the plan stopped: a check that found nothing and is set to end the plan in that case
        var stopped: CallasPlanStep?
        var certain = false
        if !ran.isEmpty {
            // last step pdfToolbox reports, matched to the plan by name
            if let last = ran.last, let st = steps.last(where: { $0.name == last.name }), st.type == "check", foundNothing(last.retCode), st.endsWhenNothingFound { stopped = st; certain = true }
            else if let last = ran.last, let st = steps.last(where: { $0.name == last.name }), st.type == "check", !foundNothing(last.retCode), st.endsWhenFound { stopped = st; certain = true }
            if stopped == nil, ran.count < steps.count { lines.append("pdfToolbox ran \(ran.count) of the plan's \(steps.count) steps (\(ran.map(\.name).joined(separator: ", "))).") }
        } else if let first = steps.first, first.endsWhenNothingFound, report.fixesApplied == 0 {
            stopped = first      // the report lists no steps: the first check ending the plan on no hit is the likely reason
        }
        let spotWord = { (n: [String]) in n.count == 1 ? "the spot colour “\(n[0])”" : "the spot colours " + n.map { "“\($0)”" }.joined(separator: " or ") }
        if let st = stopped {
            let num = st.index + 1
            var why = "Step \(num) of “\(plan.name)” is a check: “\(st.name)”."
            if st.endsWhenNothingFound {
                why += " When it finds nothing, the plan ends there and changes nothing"
                why += certain ? ", and that is what happened." : ". That is most likely what happened here."
            } else {
                why += " When it finds something, the plan ends there."
            }
            lines.append(why)
            if !st.spots.isEmpty {
                var l = "It looks for \(spotWord(st.spots))."
                if let spots = inputSpots {
                    l += spots.isEmpty ? " This PDF has no spot colours." : " This PDF has \(spots.count == 1 ? "the spot colour" : "the spot colours") " + spots.map { "“\($0)”" }.joined(separator: ", ") + "."
                    if !spots.isEmpty, !st.spots.contains(where: { s in spots.contains { $0.caseInsensitiveCompare(s) == .orderedSame } }) {
                        l += " The names don't match, so the plan had nothing to do. To make it apply, the spot in the file has to be named \(st.spots.joined(separator: " or "))."
                    }
                }
                lines.append(l)
            }
            lines.append(unchanged)
            return CallasOutcome(headline: "The plan stopped at step \(num) and changed nothing.", lines: lines, reportOnly: false)
        }
        if lines.isEmpty { lines.append("None of the plan's steps changed this PDF, so pdfToolbox wrote no new file.") }
        if report.exitCode >= 5 { lines.append("pdfToolbox exit \(report.exitCode) (\(CallasExit.describe(report.exitCode))) says fixups ran but no file was written; see the log below.") }
        lines.append(unchanged)
        return CallasOutcome(headline: "The plan made no PDF.", lines: lines, reportOnly: false)
    }
}
