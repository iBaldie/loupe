// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

import Foundation
import CoreGraphics

// MARK: - Models

public enum CallasKind: String, Codable, Sendable, CaseIterable {
    case profile, fixup, processPlan
    public var label: String {
        switch self { case .profile: "Profile"; case .fixup: "Fixup"; case .processPlan: "Process plan" }
    }
}

/// One step of a process plan, read from the kfpx (`<metaprof><sequence><step>`).
public struct CallasPlanStep: Codable, Sendable, Hashable, Identifiable {
    public var id: Int { index }
    public var index: Int                 // 0-based position in the plan
    public var type: String               // "check", "fixup", "profile" or "step"
    public var name: String
    public var enabled: Bool = true
    /// Spot colour names a check looks for (from its conditions), e.g. ["Cyan Spot", "Magenta Spot"].
    public var spots: [String] = []
    /// Where the plan goes next when this check finds nothing / something: a step number, -2 = the plan ends, nil = not set.
    public var nextOnNoHit: Int?
    public var nextOnHit: Int?
    public init(index: Int, type: String, name: String, enabled: Bool = true, spots: [String] = [], nextOnNoHit: Int? = nil, nextOnHit: Int? = nil) {
        self.index = index; self.type = type; self.name = name; self.enabled = enabled; self.spots = spots
        self.nextOnNoHit = nextOnNoHit; self.nextOnHit = nextOnHit
    }
    public var endsWhenNothingFound: Bool { type == "check" && nextOnNoHit == -2 }
    public var endsWhenFound: Bool { type == "check" && nextOnHit == -2 }
}

public struct CallasProfile: Identifiable, Sendable, Hashable {
    public var id: URL { url }
    public var url: URL
    public var name: String
    public var kind: CallasKind
    public var comment: String
    public var packageVersion: String
    /// Process plans: the steps in order. Empty for profiles and fixups.
    public var steps: [CallasPlanStep]
    /// A profile (or a plan's profiles) that carries fixups: running it can produce a changed PDF.
    public var hasFixups: Bool
    public init(url: URL, name: String, kind: CallasKind, comment: String = "", packageVersion: String = "", steps: [CallasPlanStep] = [], hasFixups: Bool = false) {
        self.url = url; self.name = name; self.kind = kind; self.comment = comment; self.packageVersion = packageVersion
        self.steps = steps; self.hasFixups = hasFixups || kind != .profile
    }
}

public enum CallasSeverity: String, Codable, Sendable, Comparable {
    case error, warning, info, ok
    public static func < (l: Self, r: Self) -> Bool { rank(l) < rank(r) }
    private static func rank(_ s: Self) -> Int { switch s { case .error: 0; case .warning: 1; case .info: 2; case .ok: 3 } }
    /// pdfToolbox JSON reports use 1 = info, 2 = warning, 3 = error (same numbering as the return codes).
    public init(code: Int) {
        switch code { case 3...: self = .error; case 2: self = .warning; case 1: self = .info; default: self = .ok }
    }
    public init(parsing s: String) {
        if let n = Int(s.trimmingCharacters(in: .whitespaces)) { self.init(code: n); return }
        switch s.lowercased() {
        case "error", "err", "errors": self = .error
        case "warning", "warn", "warnings": self = .warning
        case "info", "information", "hint": self = .info
        default: self = .ok
        }
    }
}

public struct CallasHit: Sendable, Hashable, Identifiable {
    public var id: String
    public var page: Int?                  // 1-based
    public var rect: CGRect?               // PDF space, pts, origin at MediaBox lower-left
    public var type: String
    public init(id: String, page: Int?, rect: CGRect?, type: String = "") {
        self.id = id; self.page = page; self.rect = rect; self.type = type
    }
}

public struct CallasFinding: Sendable, Hashable, Identifiable {
    public var id: String
    public var severity: CallasSeverity
    public var name: String
    public var message: String
    public var hits: [CallasHit]
    public init(id: String, severity: CallasSeverity, name: String, message: String = "", hits: [CallasHit] = []) {
        self.id = id; self.severity = severity; self.name = name; self.message = message; self.hits = hits
    }
}

public struct CallasStepResult: Sendable, Hashable {
    public var name: String
    public var type: String
    public var retCode: Int
    public init(name: String, type: String, retCode: Int) { self.name = name; self.type = type; self.retCode = retCode }
}

/// A fixup that ran (pdfToolbox reports how many times it succeeded / failed).
public struct CallasFixup: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var succeeded: Int
    public var failed: Int
    public init(id: String, name: String, succeeded: Int, failed: Int = 0) {
        self.id = id; self.name = name; self.succeeded = succeeded; self.failed = failed
    }
}

/// pdfToolbox CLI return codes (https://help.callassoftware.com/m/pdftoolbox/l/658832-results-return-codes-error-codes-and-reason-codes):
/// everything below 100 is a successful run. For a profile, the code says what was found and whether fixups ran.
public enum CallasExit {
    public static func isSuccess(_ code: Int32) -> Bool { code >= 0 && code < 100 }
    public static func describe(_ code: Int32) -> String {
        switch code {
        case 0: "no hits, no fixups executed"
        case 1: "info hits, no fixups executed"
        case 2: "warning hits, no fixups executed"
        case 3: "error hits, no fixups executed"
        case 5: "no hits, fixups executed"
        case 6: "info hits, fixups executed"
        case 7: "warning hits, fixups executed"
        case 8: "error hits, fixups executed"
        case 100: "not licensed (no valid serialization)"
        case 101: "command-line parameter error"
        case 102: "command-line syntax error"
        case 103: "internal error"
        case 104: "file could not be opened"
        case 105: "file is encrypted and could not be opened for writing"
        case 106: "file could not be saved"
        case 107: "file is damaged and needs repair"
        case 130: "cancelled"
        case 142: "cancelled after timeout"
        default: isSuccess(code) ? "finished" : "failed"
        }
    }
}

public struct CallasReport: Sendable {
    public var generator: String
    public var profileName: String
    public var processPlan: String = ""
    /// Steps pdfToolbox says it ran (process plans): name, type (check/fixup/profile…) and return code.
    public var steps: [CallasStepResult] = []
    public var fixups: [CallasFixup] = []
    public var fixesApplied: Int { fixups.reduce(0) { $0 + $1.succeeded } }
    public var fixesFailed: Int { fixups.reduce(0) { $0 + $1.failed } }
    public var succeeded: Bool { CallasExit.isSuccess(exitCode) }
    public var findings: [CallasFinding]
    public var xmlURL: URL?
    public var jsonURL: URL?
    public var outputPDF: URL?
    public var exitCode: Int32
    public var log: String
    public var engineNote: String
    public var commandLine: String = ""
    public var errorCount: Int { findings.filter { $0.severity == .error }.count }
    public var warningCount: Int { findings.filter { $0.severity == .warning }.count }
    public var infoCount: Int { findings.filter { $0.severity == .info }.count }
    public var allHits: [CallasHit] { findings.flatMap(\.hits) }
    public init(generator: String = "", profileName: String = "", findings: [CallasFinding] = [],
                xmlURL: URL? = nil, jsonURL: URL? = nil, outputPDF: URL? = nil,
                exitCode: Int32 = 0, log: String = "", engineNote: String = "") {
        self.generator = generator; self.profileName = profileName; self.findings = findings
        self.xmlURL = xmlURL; self.jsonURL = jsonURL; self.outputPDF = outputPDF
        self.exitCode = exitCode; self.log = log; self.engineNote = engineNote
    }
}

// MARK: - kfpx metadata
// Liam's packages are XML documents with root <pdfpreflight><package>… (not zip).
// A named <profile> with rulesets is a Profile; fixups and no rulesets is a Fixup;
// a named <action> without a profile is a Process plan.

public enum KfpxMetadata {
    public static func load(url: URL) throws -> CallasProfile {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        // Skip any leading junk; require the callas package root.
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw PPVError("not a readable .kfpx: \(url.lastPathComponent)")
        }
        return parse(xml: text, url: url)
    }

    public static func parse(xml: String, url: URL) -> CallasProfile {
        let stem = url.deletingPathExtension().lastPathComponent
        // Structural parse: only direct children of <package> count. (The old text scan matched `<rule` inside
        // `<rulesets>` and rules anywhere in the file, so a process plan or a profile with fixups was taken for a check.)
        guard let root = KNode.parse(xml), let pk = root.child("package") ?? (root.tag == "package" ? root : nil) else {
            return legacyParse(xml: xml, url: url)
        }
        let version = first(xml, pattern: #"<pdfpreflight\b[^>]*version="([^"]+)""#) ?? ""
        let profiles = (pk.child("profiles")?.kids ?? []).filter { $0.tag == "profile" }
        let fixups = (pk.child("fixups")?.kids ?? []).filter { $0.tag == "fixup" }
        let plans = ((pk.child("metaprofs")?.kids ?? []).filter { $0.tag == "metaprof" } + (pk.child("actions")?.kids ?? []).filter { $0.tag == "action" })
            .filter { !$0.childText("name").isEmpty }

        if let plan = plans.first {
            // A process plan chains profiles, checks and fixups: it is the entry point, whatever else the package holds.
            let steps = planSteps(plan, package: pk)
            let usesFixups = steps.contains { $0.type == "fixup" } || steps.contains { $0.type == "profile" && profileHasFixups(pk, named: $0.name) }
            return CallasProfile(url: url, name: plan.childText("name"), kind: .processPlan, comment: plan.childText("comment"),
                                 packageVersion: version, steps: steps, hasFixups: usesFixups || !fixups.isEmpty)
        }
        if let p = profiles.first {
            let hasFix = !(p.child("fixupsets")?.kids.isEmpty ?? true)
            let name = p.childText("name")
            // fixups present → a Fixup (it writes a PDF); checks only → a Profile (a report)
            return CallasProfile(url: url, name: name.isEmpty ? stem : name, kind: hasFix ? .fixup : .profile, comment: p.childText("comment"), packageVersion: version, hasFixups: hasFix)
        }
        if let f = fixups.first {
            return CallasProfile(url: url, name: displayFixupName(f.childText("name")), kind: .fixup, comment: f.childText("comment"), packageVersion: version)
        }
        return CallasProfile(url: url, name: stem, kind: .profile, packageVersion: version)
    }

    private static func profileHasFixups(_ pk: KNode, named name: String) -> Bool {
        (pk.child("profiles")?.kids ?? []).contains { $0.childText("name") == name && !($0.child("fixupsets")?.kids.isEmpty ?? true) }
    }

    /// Steps of a plan with the names of what they point at (checks → rule name, fixups → fixup name, profiles → profile name).
    static func planSteps(_ plan: KNode, package pk: KNode) -> [CallasPlanStep] {
        func byID(_ section: String, _ tag: String) -> [String: KNode] {
            var m: [String: KNode] = [:]
            for k in (pk.child(section)?.kids ?? []) where k.tag == tag { m[k.childText("id1")] = k }
            return m
        }
        let rules = byID("rules", "rule"), fixups = byID("fixups", "fixup"), profs = byID("profiles", "profile"), conds = byID("conditions", "condition")
        var out: [CallasPlanStep] = []
        for (i, st) in (plan.child("sequence")?.kids ?? []).filter({ $0.tag == "step" }).enumerated() {
            var type = "step", name = "Step \(i + 1)", spots: [String] = []
            if let r = st.child("rule"), let rule = rules[r.text.trimmed] {
                type = "check"; name = rule.childText("name")
                for c in (rule.child("conditions")?.kids ?? []) where c.tag == "condition" {
                    for atom in (conds[c.text.trimmed]?.kids ?? []) where atom.tag == "atom" && atom.childText("token").hasSuffix("SpotColorName") {
                        spots.append(contentsOf: atom.child("data")?.child("list")?.kids.map { $0.text.trimmed } ?? [])
                    }
                }
            } else if let f = st.child("fixup"), let fx = fixups[f.text.trimmed] { type = "fixup"; name = displayFixupName(fx.childText("name")) }
            else if let p = st.child("profile"), let pr = profs[p.text.trimmed] { type = "profile"; name = pr.childText("name") }
            var noHit: Int?, hit: Int?
            for o in (st.child("ppoptions")?.kids ?? []) where o.tag == "ppoption" {
                if o.attrs["ret"] == "0" { noHit = o.attrs["next"].flatMap(Int.init) }
                if o.attrs["ret"] == "1" { hit = o.attrs["next"].flatMap(Int.init) }
            }
            out.append(CallasPlanStep(index: i, type: type, name: name, enabled: st.childText("enabled") != "0", spots: spots, nextOnNoHit: noHit, nextOnHit: hit))
        }
        return out
    }

    /// Name-only scan, used only when the file is not well-formed XML.
    static func legacyParse(xml: String, url: URL) -> CallasProfile {
        let stem = url.deletingPathExtension().lastPathComponent
        let version = first(xml, pattern: #"<pdfpreflight\b[^>]*version="([^"]+)""#) ?? ""
        let name = first(xml, pattern: #"<name>([^<]+)</name>"#)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? stem
        return CallasProfile(url: url, name: name.isEmpty ? stem : name, kind: .profile, packageVersion: version)
    }

    /// Fixup names are sometimes stored as "FCODE:Human name".
    private static func displayFixupName(_ raw: String) -> String {
        if let i = raw.firstIndex(of: ":"), raw[..<i].allSatisfy({ $0.isUppercase || $0.isNumber || $0 == "_" }) {
            return String(raw[raw.index(after: i)...])
        }
        return raw
    }

    private static func first(_ s: String, pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return nil }
        let r = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: r), m.numberOfRanges > 1, let rr = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[rr])
    }
}

/// Minimal XML tree for kfpx files.
final class KNode: NSObject, XMLParserDelegate {
    let tag: String
    var attrs: [String: String]
    var text = ""
    var kids: [KNode] = []
    private weak var parent: KNode?
    private var current: KNode?
    private var top: KNode?

    init(tag: String, attrs: [String: String] = [:]) { self.tag = tag; self.attrs = attrs }

    func child(_ t: String) -> KNode? { kids.first { $0.tag == t } }
    func childText(_ t: String) -> String { child(t)?.text.trimmed ?? "" }

    static func parse(_ xml: String) -> KNode? {
        guard let data = xml.data(using: .utf8) else { return nil }
        let b = KNode(tag: "#builder")
        let p = XMLParser(data: data)
        p.delegate = b
        guard p.parse() else { return nil }
        return b.top
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        let n = KNode(tag: name, attrs: attributes)
        n.parent = current
        current?.kids.append(n)
        if top == nil { top = n }
        current = n
    }
    func parser(_ parser: XMLParser, foundCharacters s: String) { current?.text += s }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { current = current?.parent }
}

extension String { var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }

// MARK: - Dynamic-profile variables
// kfpx variables (<variables><variable> with <varkey>, <varvalue>, <varlistvalues varval_type=…>, <varscript>) are
// listed in the pdfToolbox v16 CLI docs ("Using dynamic profiles": --listvariables, --setvariable=<Key>:<Value>,
// --setvariable=<JSON file>, --setvariablepath, --novariables).
// VERIFIED against the real Duplo and Digital printing kfpx files: the element names above, flags edit/visible,
// varval_type 0 (free value) and 2 (closed list: only the listed values are valid), and that variables with a
// <varscript> are computed by JavaScript (no default of their own).
// UNVERIFIED: any other varval_type, whether --listvariables needs a licence, and whether pdfToolbox itself wants the
// characters ! ? * $ [ ] \ ( ) | / backslash-escaped (the docs list them next to the shell-quoting note; Loupe passes each
// argument straight to the process, with no shell, so it adds no escaping).

public struct CallasVariable: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case text, number, boolean, choice }
    public var id: String { key }
    public var key: String
    public var name: String
    public var comment: String
    public var defaultValue: String
    public var choices: [String]
    public var closedList: Bool
    public var kind: Kind
    public var computed: Bool      // has a <varscript>: set by the profile's own JavaScript
    public var editable: Bool      // flags edit="1" and visible="1", and not computed

    public init(key: String, name: String, comment: String, defaultValue: String, choices: [String], closedList: Bool,
                kind: Kind, computed: Bool, editable: Bool) {
        self.key = key; self.name = name; self.comment = comment; self.defaultValue = defaultValue; self.choices = choices
        self.closedList = closedList; self.kind = kind; self.computed = computed; self.editable = editable
    }

    /// A closed list whose default is empty needs a choice before a run is worth a licence.
    public var isRequired: Bool { closedList && defaultValue.isEmpty }
    public var label: String { name.trimmingCharacters(in: CharacterSet(charactersIn: " :")).isEmpty ? key : name.trimmingCharacters(in: CharacterSet(charactersIn: " :")) }

    /// The text shown for a boolean's two states, in the style the default uses.
    public var booleanStyle: (on: String, off: String) {
        let d = defaultValue.lowercased()
        if d == "true" || d == "false" { return ("true", "false") }
        return ("1", "0")
    }
}

public enum CallasVariables {
    public static func load(url: URL) -> [CallasVariable] {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]), data.count > 0 else { return [] }
        // Cheap guard first: most files have no variables at all.
        guard data.range(of: Data("<varkey>".utf8)) != nil else { return [] }
        return parse(data: data)
    }

    public static func parse(data: Data) -> [CallasVariable] {
        let sink = VarSink()
        let p = XMLParser(data: data)
        p.delegate = sink
        p.shouldProcessNamespaces = false
        p.parse()
        return sink.out
    }

    public static func parse(xml: String) -> [CallasVariable] { parse(data: Data(xml.utf8)) }

    static func inferKind(key: String, name: String, value: String, choices: [String], closed: Bool) -> CallasVariable.Kind {
        if closed || (!choices.isEmpty) { return .choice }
        let v = value.lowercased()
        if v == "true" || v == "false" { return .boolean }
        if v == "0" || v == "1" {
            // A bare 0/1 is only a switch when the name reads like one (a rotation of 0 is a number).
            let hint = (key + " " + name).lowercased()
            let words = ["tag_", "enable", "use_", "show", "include", "is_", "has_", "flag", "side", "bottom", "top", "yes", "active", "keep", "allow"]
            if words.contains(where: { hint.contains($0) }) && !hint.contains("rotat") && !hint.contains("angle") { return .boolean }
        }
        if !value.isEmpty, Double(value) != nil { return .number }
        return .text
    }

    private final class VarSink: NSObject, XMLParserDelegate {
        var out: [CallasVariable] = []
        private var path: [String] = []
        private var text = ""
        private var cur: [String: String]? = nil
        private var curList: [String] = []
        private var curType = "0"
        private var curFlags: [String: String] = [:]
        private var seen = Set<String>()

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            path.append(name); text = ""
            if name == "variable", path.dropLast().last == "variables" { cur = [:]; curList = []; curType = "0"; curFlags = [:] }
            else if cur != nil {
                if name == "flags" { curFlags = a }
                if name == "varlistvalues" { curType = a["varval_type"] ?? "0" }
            }
        }
        func parser(_ parser: XMLParser, foundCharacters s: String) { if cur != nil { text += s } }
        func parser(_ parser: XMLParser, foundCDATA b: Data) { if cur != nil, let s = String(data: b, encoding: .utf8) { text += s } }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { _ = path.popLast() }
            guard cur != nil else { return }
            switch name {
            case "name", "comment", "varkey", "varvalue", "varscript":
                if path.count >= 2, path[path.count - 2] == "variable" { cur?[name] = text }
            case "varlistvalue": curList.append(text)
            case "variable":
                defer { cur = nil }
                guard let c = cur, let key = c["varkey"]?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty, !seen.contains(key) else { return }
                seen.insert(key)
                let script = (c["varscript"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let computed = !script.isEmpty
                let visible = (curFlags["visible"] ?? "1") != "0"
                let edit = (curFlags["edit"] ?? "1") != "0"
                let closed = curType == "2"
                let value = c["varvalue"] ?? ""
                let nm = (c["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(CallasVariable(
                    key: key, name: nm, comment: (c["comment"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    defaultValue: value, choices: curList, closedList: closed,
                    kind: CallasVariables.inferKind(key: key, name: nm, value: value, choices: curList, closed: closed),
                    computed: computed, editable: edit && visible && !computed))
            default: break
            }
        }
    }

    /// `--setvariable=KEY:VALUE` for every value that differs from the profile's own default. One argv element each, so
    /// spaces and quotes in a value need no escaping.
    public static func arguments(values: [String: String], variables: [CallasVariable]) -> [String] {
        var a: [String] = []
        for v in variables where v.editable {
            guard let val = values[v.key], val != v.defaultValue else { continue }
            a.append("--setvariable=\(v.key):\(val)")
        }
        return a
    }

    /// Same, for keys the caller knows nothing else about (the command line tool): passes them all, sorted.
    public static func arguments(raw: [String: String]) -> [String] {
        raw.keys.sorted().map { "--setvariable=\($0):\(raw[$0]!)" }
    }

    /// Values still missing before a run (required closed lists).
    public static func missing(values: [String: String], variables: [CallasVariable]) -> [CallasVariable] {
        variables.filter { $0.editable && $0.isRequired && (values[$0.key] ?? "").isEmpty }
    }
}

/// Last values used per profile (a small JSON file in the support folder; never touches the kfpx).
public struct CallasVariableStore: Codable, Equatable, Sendable {
    public var byProfile: [String: [String: String]] = [:]
    public init() {}
    public static var defaultURL: URL { supportFolder.appendingPathComponent("callas-variables.json") }
    public static func load(from url: URL = defaultURL) -> CallasVariableStore {
        (try? JSONDecoder().decode(CallasVariableStore.self, from: Data(contentsOf: url))) ?? CallasVariableStore()
    }
    public func save(to url: URL = CallasVariableStore.defaultURL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: url, options: .atomic) }
    }
    /// Remembered values, kept only for keys the profile still has (and, for closed lists, still offers).
    public func values(for profile: URL, variables: [CallasVariable]) -> [String: String] {
        var out: [String: String] = [:]
        let saved = byProfile[profile.standardizedFileURL.path] ?? [:]
        for v in variables where v.editable {
            if let s = saved[v.key], !v.closedList || v.choices.contains(s) { out[v.key] = s } else { out[v.key] = v.defaultValue }
        }
        return out
    }
    public mutating func remember(_ values: [String: String], for profile: URL) {
        byProfile[profile.standardizedFileURL.path] = values
    }
}

// MARK: - Report parser
// XML namespace documented at
// https://help.callassoftware.com/m/pdftoolbox/l/660535-extracting-information-from-an-xml-report-file-via-xpath
//   xmlns="http://www.callassoftware.com/namespace/pi4"
// JSON (pdfToolbox 13+, `--report=JSON`) follows the JS object `app.doc.result.checks[i].hits`
// with llx/lly/urx/ury in points:
// https://help.callassoftware.com/m/pdftoolbox/l/1312392-using-object-coordinates-from-a-hit-in-a-process-plan
// JSONV2 (pdfToolbox 15+, `--report=JSONV2`) mirrors the XML report:
// https://help.callassoftware.com/m/pdftoolbox/l/1799213-json-report-similar-to-xml-report

public enum CallasReportParser {
    public static let xmlNamespace = "http://www.callassoftware.com/namespace/pi4"

    public static func parse(xml url: URL) throws -> CallasReport {
        let data = try Data(contentsOf: url)
        return try parse(xml: data, source: url)
    }

    public static func parse(json url: URL) throws -> CallasReport {
        let data = try Data(contentsOf: url)
        return try parse(json: data, source: url)
    }

    public static func parse(xml data: Data, source: URL? = nil) throws -> CallasReport {
        let p = XMLParser(data: data)
        let d = XMLSink()
        p.delegate = d
        p.shouldProcessNamespaces = true
        guard p.parse() else { throw PPVError("XML report parse failed: \(p.parserError?.localizedDescription ?? "unknown")") }
        var r = d.report
        r.xmlURL = source
        return r
    }

    public static func parse(json data: Data, source: URL? = nil) throws -> CallasReport {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PPVError("JSON report is not an object")
        }
        var report = CallasReport(jsonURL: source)
        // Real pdfToolbox 16/17 JSON: env{product,version}, result{profile,processplan,retCode,checks[],fixups[]}
        if let info = root["information"] as? [String: Any] ?? (root["env"] as? [String: Any]) {
            let name = (info["product_name"] as? String) ?? (info["product"] as? String) ?? ""
            let ver = (info["product_version"] as? String) ?? (info["version"] as? String) ?? ""
            report.generator = [name, ver].filter { !$0.isEmpty }.joined(separator: " ")
        }
        let result = (root["result"] as? [String: Any]) ?? root
        if let name = result["profile_name"] as? String ?? result["profileName"] as? String ?? result["profile"] as? String { report.profileName = name }
        if let pp = result["processplan"] as? String { report.processPlan = pp }
        if let st = (root["steps"] as? [[String: Any]]) ?? (result["steps"] as? [[String: Any]]) {
            report.steps = st.compactMap { d in
                guard let n = d["name"] as? String else { return nil }
                return CallasStepResult(name: n, type: (d["type"] as? String) ?? "", retCode: intValue(d["retCode"]) ?? 0)
            }
        }
        var checks: [[String: Any]] = []
        if let c = result["checks"] as? [[String: Any]] { checks = c }
        else if let steps = result["steps"] as? [[String: Any]] {
            for st in steps { if let c = st["checks"] as? [[String: Any]] { checks.append(contentsOf: c) } }
        }
        report.findings = checks.enumerated().map { i, c in finding(fromJSON: c, index: i) }
        if let fx = result["fixups"] as? [[String: Any]] {
            report.fixups = fx.enumerated().map { i, f in
                CallasFixup(id: (f["id"] as? String) ?? "FIX\(i + 1)", name: (f["name"] as? String) ?? "Fixup \(i + 1)",
                            succeeded: intValue(f["numSucceeded"]) ?? 0, failed: intValue(f["numFailed"]) ?? 0)
            }.filter { $0.succeeded + $0.failed > 0 }
        }
        report.jsonURL = source
        return report
    }

    /// Prefer JSON (documented hit coordinates) and fall back to XML.
    public static func load(xml: URL?, json: URL?) throws -> CallasReport {
        var report = CallasReport()
        if let json, FileManager.default.fileExists(atPath: json.path) {
            report = try parse(json: json)
        }
        if report.findings.isEmpty, let xml, FileManager.default.fileExists(atPath: xml.path) {
            let x = try parse(xml: xml)
            if report.generator.isEmpty { report.generator = x.generator }
            if report.profileName.isEmpty { report.profileName = x.profileName }
            report.findings = x.findings
            report.xmlURL = xml
        }
        if report.fixups.isEmpty, let xml, FileManager.default.fileExists(atPath: xml.path), let x = try? parse(xml: xml) {
            report.fixups = x.fixups
            if report.profileName.isEmpty { report.profileName = x.profileName }
        }
        report.xmlURL = report.xmlURL ?? xml
        report.jsonURL = report.jsonURL ?? json
        return report
    }

    private static func finding(fromJSON c: [String: Any], index: Int) -> CallasFinding {
        let name = (c["name"] as? String) ?? (c["display_name"] as? String) ?? (c["displayName"] as? String) ?? "Check \(index + 1)"
        let sevRaw = c["severity"] ?? c["type"]
        let sev: CallasSeverity
        if let n = sevRaw as? Int { sev = CallasSeverity(code: n) }
        else if let d = sevRaw as? Double { sev = CallasSeverity(code: Int(d)) }
        else { sev = CallasSeverity(parsing: (sevRaw as? String) ?? "info") }
        let msg = (c["message"] as? String) ?? (c["comment"] as? String) ?? ""
        let id = (c["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "CHK\(index + 1)"
        let hitsRaw = (c["hits"] as? [[String: Any]]) ?? []
        let pageNumbers = (c["pageNumbers"] as? [Any])?.compactMap { intValue($0) } ?? []
        let hits = hitsRaw.enumerated().map { j, h -> CallasHit in
            var hit = hit(fromJSON: h, id: "\(id)-\(j)")
            // Hits without their own page take it from the check's pageNumbers when it is unambiguous.
            if hit.page == nil { hit.page = pageNumbers.count == hitsRaw.count ? pageNumbers[j] : (pageNumbers.count == 1 ? pageNumbers[0] : nil) }
            return hit
        }
        return CallasFinding(id: id, severity: sev, name: name, message: msg, hits: hits)
    }

    private static func hit(fromJSON h: [String: Any], id: String) -> CallasHit {
        let page = intValue(h["page"] ?? h["pageNr"] ?? h["pagenr"] ?? h["nr"])
        let type = (h["type"] as? String) ?? ""
        let rect: CGRect?
        if let llx = doubleValue(h["llx"]), let lly = doubleValue(h["lly"]),
           let urx = doubleValue(h["urx"]), let ury = doubleValue(h["ury"]) {
            rect = CGRect(x: min(llx, urx), y: min(lly, ury), width: abs(urx - llx), height: abs(ury - lly))
        } else { rect = parseBox(h["box"] ?? h["bbox"] ?? h["area"]) }
        return CallasHit(id: id, page: page, rect: rect, type: type)
    }

    private static func flattenChecks(_ root: [String: Any]) -> [CallasFinding]? { nil }

    public static func intValue(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s) }
        return nil
    }
    public static func doubleValue(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        return nil
    }
    /// Accepts "x/y/w/h", "x y w h", "llx lly urx ury", or [x,y,w,h].
    public static func parseBox(_ v: Any?) -> CGRect? {
        if let arr = v as? [Any], arr.count >= 4,
           let a = doubleValue(arr[0]), let b = doubleValue(arr[1]), let c = doubleValue(arr[2]), let d = doubleValue(arr[3]) {
            return rect(a, b, c, d)
        }
        if let s = v as? String {
            let parts = s.split { $0 == "/" || $0 == " " || $0 == "," }.compactMap { Double($0) }
            if parts.count >= 4 { return rect(parts[0], parts[1], parts[2], parts[3]) }
        }
        return nil
    }
    /// A bare four-number box is ambiguous. Page boxes in callas XML are x/y/w/h
    /// (https://help.callassoftware.com/m/pdftoolbox/l/1431565-xml-report-convert-pt-to-mm) while
    /// JS hit objects are llx/lly/urx/ury. Hits with explicit llx/lly/urx/ury attributes never reach
    /// this function; for a bare tuple we read two corners when the second pair is greater than
    /// the first (also true for an x/y/w/h box that starts at the origin), otherwise origin + size.
    private static func rect(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> CGRect {
        if c >= a && d >= b { return CGRect(x: a, y: b, width: c - a, height: d - b) }
        return CGRect(x: a, y: b, width: c, height: d)
    }
}

/// Streaming XML sink. Tags are matched by local name so the pi4 namespace is optional.
/// Handles the real pdfToolbox report (`<results><hits rule_id severity><hit/></hits><fixup fixup_id count/></results>`,
/// names looked up in `<profile_info>`) and the older `<check>` layout.
private final class XMLSink: NSObject, XMLParserDelegate {
    var report = CallasReport()
    private var path: [String] = []
    private var text = ""
    private var check = CallasFinding(id: "", severity: .info, name: "")
    private var checkIdx = 0
    private var hitAttrs: [String: String] = [:]
    private var hitIdx = 0
    private var inCheck = false
    // real layout
    private var ruleNames: [String: String] = [:]
    private var fixupNames: [String: String] = [:]
    private var curRuleID: String?
    private var curFixupID: String?
    private var inResults = false
    private var resultFinding: CallasFinding?
    private var rawFixups: [(id: String, count: Int, severity: String)] = []

    private func under(_ n: String) -> Bool { path.contains(n) }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        let parent = path.last ?? ""
        path.append(name)
        text = ""
        let l = name.lowercased()
        if l == "results" { inResults = true }
        if l == "rule", parent == "rules", path.count >= 2, under("profile_info"), let id = attributes["id"], !under("conditions"), !under("rulesets") { curRuleID = id }
        if l == "fixup", under("profile_info"), let id = attributes["fixup_id"] { curFixupID = id }
        if inResults && l == "hits", let rid = attributes["rule_id"] {
            hitIdx = 0
            resultFinding = CallasFinding(id: rid, severity: CallasSeverity(parsing: attributes["severity"] ?? "info"), name: "", hits: [])
        } else if inResults && l == "fixup", let fid = attributes["fixup_id"] {
            rawFixups.append((fid, Int(attributes["count"] ?? "") ?? 0, attributes["severity"] ?? ""))
        } else if l == "check" {
            inCheck = true
            checkIdx += 1
            let id = attributes["id"] ?? attributes["ID"] ?? "CHK\(checkIdx)"
            let n = attributes["display_name"] ?? attributes["displayname"] ?? attributes["name"] ?? ""
            let sev = CallasSeverity(parsing: attributes["severity"] ?? attributes["type"] ?? attributes["error_type"] ?? "info")
            check = CallasFinding(id: id, severity: sev, name: n, hits: [])
        } else if l == "hit" && (inCheck || resultFinding != nil) {
            hitIdx += 1
            hitAttrs = attributes
        }
        _ = namespaceURI; _ = qualifiedName
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    private func makeHit(idPrefix: String, text t: String) -> CallasHit {
        let page = CallasReportParser.intValue(hitAttrs["page"] ?? hitAttrs["pagenr"] ?? hitAttrs["page_nr"] ?? hitAttrs["nr"])
            ?? CallasReportParser.intValue(t.isEmpty ? nil : t)
        var rect = CallasReportParser.parseBox(hitAttrs["box"] ?? hitAttrs["bbox"] ?? hitAttrs["area"] ?? hitAttrs["boxed"])
        if rect == nil,
           let llx = CallasReportParser.doubleValue(hitAttrs["llx"]),
           let lly = CallasReportParser.doubleValue(hitAttrs["lly"]),
           let urx = CallasReportParser.doubleValue(hitAttrs["urx"]),
           let ury = CallasReportParser.doubleValue(hitAttrs["ury"]) {
            rect = CGRect(x: min(llx, urx), y: min(lly, ury), width: abs(urx - llx), height: abs(ury - lly))
        }
        let typ = hitAttrs["type"] ?? hitAttrs["snippet"] ?? ""
        return CallasHit(id: "\(idPrefix)-\(hitIdx)", page: page, rect: rect, type: typ)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let l = name.lowercased()
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = path.count >= 2 ? path[path.count - 2] : ""
        if l == "product_name" || l == "productname" { report.generator = [report.generator, t].filter { !$0.isEmpty }.joined(separator: " ") }
        if l == "product_version" || l == "productversion" { report.generator = [report.generator, t].filter { !$0.isEmpty }.joined(separator: " ") }
        if (l == "profile_name" || l == "profilename") && report.profileName.isEmpty { report.profileName = t }
        if l == "display_name", !t.isEmpty {
            if parent == "rule", let id = curRuleID, ruleNames[id] == nil { ruleNames[id] = t }
            if parent == "fixup", let id = curFixupID, fixupNames[id] == nil { fixupNames[id] = t }
        }
        if l == "rule" && parent == "rules" { curRuleID = nil }
        if l == "fixup" { curFixupID = nil }
        if inCheck {
            if (l == "name" || l == "display_name" || l == "displayname") && check.name.isEmpty { check.name = t }
            if l == "severity" || (l == "type" && check.severity == .info) { check.severity = CallasSeverity(parsing: t) }
            if l == "message" || l == "comment" || l == "description" { if check.message.isEmpty { check.message = t } }
        }
        if l == "hit" && inCheck {
            check.hits.append(makeHit(idPrefix: check.id, text: t))
            hitAttrs = [:]
        } else if l == "hit", resultFinding != nil {
            let h = makeHit(idPrefix: resultFinding!.id, text: "")
            resultFinding!.hits.append(h)
            hitAttrs = [:]
        }
        if l == "hits", let f = resultFinding {
            // one finding per rule, even if the CLI repeats the <hits> element
            if let i = report.findings.firstIndex(where: { $0.id == f.id }) { report.findings[i].hits += f.hits }
            else { report.findings.append(f) }
            resultFinding = nil
        }
        if l == "results" { inResults = false }
        if l == "check" && inCheck {
            if check.name.isEmpty { check.name = "Check \(checkIdx)" }
            report.findings.append(check)
            inCheck = false
        }
        if !path.isEmpty { path.removeLast() }
        text = ""
    }

    func parserDidEndDocument(_ parser: XMLParser) {
        for i in report.findings.indices where report.findings[i].name.isEmpty {
            report.findings[i].name = ruleNames[report.findings[i].id] ?? "Check \(i + 1)"
        }
        for f in rawFixups {
            let failed = f.severity.uppercased() == "SUCCESS" ? 0 : 0
            report.fixups.append(CallasFixup(id: f.id, name: fixupNames[f.id] ?? f.id, succeeded: f.count, failed: failed))
        }
    }
}

// MARK: - Settings

public enum CallasEngineKind: String, Codable, Sendable, CaseIterable {
    /// pdfToolbox CLI on this Mac, using the licence activated on this Mac (`--activate`).
    case local
    /// Same CLI, but licensed from a callas licence server (`--licenseserver=`).
    case licenseServer
    public var label: String { self == .local ? "Local CLI" : "Licence server" }
}

public struct CallasSettings: Equatable, Sendable {
    public var cliPath: String = ""
    public var engine: CallasEngineKind = .licenseServer
    public var licenseServer: String = CallasLicenseServer.onPremDefault
    public var licenseMessage: String = ""         // optional Wallet ID; only for callas SaaS (--lsmessage=)
    public var useDevCartridge: Bool = false       // --lsdev
    public var outputFolder: String = ""           // empty = next to the input PDF
    public var libraryFolders: [String] = []
    /// After a run that produced an output PDF, open it in a new Loupe window (default on).
    public var openResultInNewWindow: Bool = true
    /// Also list the profiles shipped with the pdfToolbox CLI (`<cli>/var/Profiles`, grouped in folders by callas).
    public var includeBundledLibrary: Bool = false
    public init() {}
}

public enum CallasSettingsStore {
    private static let key = "loupe.callas.settings.v2"
    public static func load(defaults: UserDefaults = .standard) -> CallasSettings {
        guard let data = defaults.data(forKey: key),
              let obj = try? JSONDecoder().decode(Box.self, from: data) else { return CallasSettings() }
        var s = CallasSettings()
        s.cliPath = obj.cliPath; s.engine = obj.engine; s.licenseServer = obj.licenseServer
        s.licenseMessage = obj.licenseMessage; s.useDevCartridge = obj.useDevCartridge
        s.outputFolder = obj.outputFolder; s.libraryFolders = obj.libraryFolders
        s.openResultInNewWindow = obj.openResultInNewWindow ?? true
        s.includeBundledLibrary = obj.includeBundledLibrary ?? false
        // Prefill the on-prem server when nothing was stored. If the saved record is the old
        // baked-in default (Local CLI, empty server, no CLI path), switch to Licence server.
        let savedServer = obj.licenseServer.trimmingCharacters(in: .whitespaces)
        // 1401 is only the status page; licences are served on 1400.
        if savedServer.lowercased() == "\(CallasLicenseServer.onPremHost):\(CallasLicenseServer.onPremStatusPort)" {
            s.licenseServer = CallasLicenseServer.onPremDefault
        }
        if savedServer.isEmpty {
            s.licenseServer = CallasLicenseServer.onPremDefault
            if obj.cliPath.trimmingCharacters(in: .whitespaces).isEmpty {
                s.engine = .licenseServer
            }
        }
        return s
    }
    public static func save(_ s: CallasSettings, defaults: UserDefaults = .standard) {
        let obj = Box(cliPath: s.cliPath, engine: s.engine, licenseServer: s.licenseServer,
                      licenseMessage: s.licenseMessage, outputFolder: s.outputFolder,
                      useDevCartridge: s.useDevCartridge, libraryFolders: s.libraryFolders,
                      openResultInNewWindow: s.openResultInNewWindow, includeBundledLibrary: s.includeBundledLibrary)
        defaults.set(try? JSONEncoder().encode(obj), forKey: key)
    }
    private struct Box: Codable {
        var cliPath: String
        var engine: CallasEngineKind
        var licenseServer, licenseMessage, outputFolder: String
        var useDevCartridge: Bool
        var libraryFolders: [String]
        var openResultInNewWindow: Bool?
        var includeBundledLibrary: Bool?
    }
}

// MARK: - Licence server

/// `--licenseserver=<host-or-IP>[:port]`, default port 1400. Syntax per
///   https://help.callassoftware.com/m/licenseserver/l/921378-using-the-license-server-on-premise
///   https://help.callassoftware.com/m/licenseserver/l/1113917-using-a-license-from-the-license-server
/// SaaS wallet: `--licenseserver=licenseserver.callassoftware.com --lsmessage=<Wallet ID>`
///   https://help.callassoftware.com/m/pdftoolbox/l/1599413-using-the-license-server
/// Default on-prem server (licence TCP port 1400; no Wallet ID, no callas web account):
///   licence:     licence-server.example.com:1400   (--licenseserver=)
///   status/REST: http://licence-server.example.com:1401/status/index.html  (a web page only, not for licensing)
public struct CallasLicenseServer: Equatable, Sendable {
    public static let defaultPort = 1400
    public static let saasHost = "licenseserver.callassoftware.com"
    public static let onPremHost = "licence-server.example.com"
    public static let onPremPort = 1400
    public static let onPremStatusPort = 1401
    public static let onPremDefault = "\(onPremHost):\(onPremPort)"
    public static let onPremStatusURL = URL(string: "http://\(onPremHost):\(onPremStatusPort)/status/index.html")!
    public var host: String
    public var port: Int?
    public var flagValue: String { port.map { "\(host):\($0)" } ?? host }
    public var effectivePort: Int { port ?? Self.defaultPort }
    /// Status/REST page of the on-prem server, shown as a link only (licensing uses the TCP port).
    /// Only known for the default on-prem host.
    public var statusPageURL: URL? { host.lowercased() == Self.onPremHost ? Self.onPremStatusURL : nil }

    public static func parse(_ raw: String) -> Result<CallasLicenseServer, PPVError> {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return .failure(PPVError("Enter the licence server as host or IP, optionally :port (default \(defaultPort)).")) }
        if s.contains("://") || s.contains("/") || s.contains(" ") {
            return .failure(PPVError("Enter just the host name or IP address, optionally followed by :port – no http:// or path."))
        }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2, let host = parts.first, !host.isEmpty else {
            return .failure(PPVError("Use host or host:port."))
        }
        let ok = host.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }
        guard ok, !host.hasPrefix("."), !host.hasSuffix(".") else {
            return .failure(PPVError("“\(host)” is not a valid host name or IP address."))
        }
        var port: Int?
        if parts.count == 2 {
            guard let p = Int(parts[1]), (1...65535).contains(p) else {
                return .failure(PPVError("The port must be a number between 1 and 65535."))
            }
            port = p
        }
        return .success(CallasLicenseServer(host: host, port: port))
    }
}

// MARK: - Licence-server flag style

/// Official pdfToolbox CLI syntax (10.2 through current 17.x) is `--licenseserver=<host>[:port]`.
/// A few CLIs document a split form `--licenseserver --servers=<host>[:port]`. Loupe probes
/// `--help` / `--version` on the installed binary and emits whichever form that CLI documents.
public enum CallasLicenseFlagStyle: Equatable, Sendable {
    case equalsValue                  // --licenseserver=host:port
    case licenseserverThenServers     // --licenseserver --servers=host:port

    public func arguments(address: String) -> [String] {
        switch self {
        case .equalsValue: return ["--licenseserver=\(address)"]
        case .licenseserverThenServers: return ["--licenseserver", "--servers=\(address)"]
        }
    }

    public static func detect(helpText: String, version: String? = nil) -> CallasLicenseFlagStyle {
        let lines = helpText.split(whereSeparator: \.isNewline).map(String.init)
        let syntax = lines.filter { $0.lowercased().contains("syntax") && $0.lowercased().contains("licenseserver") }
        let blob = (syntax.isEmpty ? helpText : syntax.joined(separator: "\n"))
        if blob.contains("--servers=") || blob.contains("--servers <") {
            // Only prefer the split form when --licenseserver= is not the documented syntax.
            if !blob.contains("--licenseserver=") { return .licenseserverThenServers }
        }
        // Explicit “--licenseserver --servers=” with no equals on licenseserver itself.
        if helpText.contains("--licenseserver --servers=") || helpText.contains("--licenseserver  --servers=") {
            return .licenseserverThenServers
        }
        _ = version
        return .equalsValue
    }
}

public struct CallasCLIInfo: Equatable, Sendable {
    public var version: String?
    public var flagStyle: CallasLicenseFlagStyle
    public var helpText: String

    /// Pull a dotted version like 17.1.692 out of `pdfToolbox --version` / `--help` output.
    public static func parseVersion(from text: String) -> String? {
        let pattern = try? NSRegularExpression(pattern: #"\b(\d+\.\d+(?:\.\d+)?)\b"#)
        let ns = text as NSString
        guard let m = pattern?.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        let v = ns.substring(with: m.range(at: 1))
        // Ignore things like "10.2" if we also have a 17.x later? Prefer the first that looks like a product version (>= 10).
        if let major = Int(v.split(separator: ".").first ?? ""), major >= 10 { return v }
        return v
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: CallasCLIInfo] = [:]

    /// `--version` and `--help` do not need a licence. The result is cached per binary + modification
    /// date, so a run does not pay the (slow) `--help` every time. A custom `run` bypasses the cache.
    public static func probe(_ binary: URL,
                             run: ((URL, [String]) throws -> String)? = nil) -> CallasCLIInfo? {
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { return nil }
        let mtime = ((try? FileManager.default.attributesOfItem(atPath: binary.path)[.modificationDate]) as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(binary.path)|\(mtime)"
        let useCache = run == nil
        if useCache {
            cacheLock.lock(); let hit = cache[key]; cacheLock.unlock()
            if let hit { return hit }
        }
        let run = run ?? CallasCLIInfo.runCLI
        let versionOut = (try? run(binary, ["--version"])) ?? ""
        let helpOut = (try? run(binary, ["--help"])) ?? ""
        let text = helpOut.isEmpty ? versionOut : helpOut
        let version = parseVersion(from: versionOut) ?? parseVersion(from: helpOut)
        let info = CallasCLIInfo(version: version, flagStyle: .detect(helpText: text, version: version), helpText: text)
        if useCache { cacheLock.lock(); cache[key] = info; cacheLock.unlock() }
        return info
    }

    public static func runCLI(_ binary: URL, arguments: [String]) throws -> String {
        try CallasProcess.run(binary, arguments: arguments, timeout: 8).output
    }
}

// MARK: - Run gate

/// The licence pool is small (a CLI run checks out one licence), so Loupe never runs two licensed
/// pdfToolbox processes at once. Profile runs and the licence test all go through this gate.
public enum CallasRunGate {
    private static let lock = NSLock()
    public static func exclusive<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }
}

// MARK: - Test licence server (real run)

/// Result of **Test licence server**: one real, tiny `pdfToolbox [licence flags] --quickpdfinfo test.pdf`
/// run on a one-page PDF generated by Loupe. It really checks out a licence (and returns it), so it
/// proves the CLI, the licence server and the flags work together. It does not touch any user file.
public struct CallasLicenseTestResult: Equatable, Sendable {
    public var ok: Bool
    public var cliInstalled: Bool
    public var cliPath: String?
    public var cliVersion: String?
    public var exitCode: Int32?
    public var command: String
    public var output: String
    public var seconds: Double
    public var summary: String
    public var statusPageURL: URL?
}

public enum CallasLicenseTest {
    /// A valid one-page 200 × 100 pt PDF with correct xref offsets.
    public static func tinyPDF() -> Data {
        let objs = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Contents 4 0 R /Resources << >> >>",
            "<< /Length 0 >>\nstream\n\nendstream",
        ]
        var out = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (i, o) in objs.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(i + 1) 0 obj\n\(o)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objs.count + 1)\n0000000000 65535 f \n"
        for o in offsets { out += String(format: "%010d 00000 n \n", o) }
        out += "trailer\n<< /Size \(objs.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(out.utf8)
    }

    public static func run(
        settings: CallasSettings,
        autoDetect: () -> URL? = CallasLocate.autoDetect,
        runner: ((URL, [String]) throws -> CallasProcess.Result)? = nil,
        version: ((URL) -> String?)? = nil
    ) -> CallasLicenseTestResult {
        let statusLink = (try? CallasLicenseServer.parse(settings.licenseServer).get())?.statusPageURL
        func fail(_ msg: String, installed: Bool = true, bin: URL? = nil, cmd: String = "") -> CallasLicenseTestResult {
            CallasLicenseTestResult(ok: false, cliInstalled: installed, cliPath: bin?.path, cliVersion: nil, exitCode: nil,
                                    command: cmd, output: "", seconds: 0, summary: msg,
                                    statusPageURL: statusLink)
        }
        if settings.engine == .licenseServer, case .failure(let e) = CallasLicenseServer.parse(settings.licenseServer) {
            return fail("Cannot test: \(e)")
        }
        let bin: URL
        switch CallasEnvironment.status(settings, autoDetect: autoDetect) {
        case .ready(let u): bin = u
        case .cliMissing:
            return fail("pdfToolbox CLI is not installed yet, so there is nothing to test. After installing it, click Auto-detect (Loupe looks in /Applications/callas pdfToolbox*) and test again.", installed: false)
        case let other:
            return fail("\(other.headline). \(other.detail)", installed: false)
        }
        var flags: [String]
        do { flags = try CallasCommand.licenseArguments(settings, binary: bin) }
        catch { return fail("\(error)", bin: bin) }
        if settings.engine == .licenseServer, let srv = try? CallasLicenseServer.parse(settings.licenseServer).get(),
           let problem = CallasNetwork.licenseServerProblem(srv) {
            return fail(problem, bin: bin)
        }
        let ver = (version ?? { CallasCLIInfo.probe($0)?.version })(bin)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loupe-ls-test-\(UUID().uuidString)")
        let pdf = dir.appendingPathComponent("loupe-licence-test.pdf")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try tinyPDF().write(to: pdf)
        } catch { return fail("Could not create the test PDF: \(error)", bin: bin) }
        defer { try? FileManager.default.removeItem(at: dir) }

        let args = flags + ["--quickpdfinfo", pdf.path]
        let cmd = ([bin.path] + args).joined(separator: " ")
        let started = Date()
        let result: CallasProcess.Result
        do {
            result = try CallasRunGate.exclusive {
                try (runner ?? { try CallasProcess.run($0, arguments: $1, timeout: 90) })(bin, args)
            }
        } catch {
            return fail("pdfToolbox could not be run: \(error)", bin: bin, cmd: cmd)
        }
        let secs = Date().timeIntervalSince(started)
        let out = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let where_ = settings.engine == .licenseServer ? "licence server \(settings.licenseServer)" : "the licence on this Mac"
        let summary: String
        if result.exit == 0 {
            summary = "pdfToolbox\(ver.map { " \($0)" } ?? "") ran a real test job using \(where_) and exited 0 (\(String(format: "%.1f", secs)) s)."
        } else {
            let low = out.lowercased()
            let hint = low.contains("licen") || low.contains("activat")
                ? " It looks like a licence problem: check that \(settings.engine == .licenseServer ? settings.licenseServer : "the activation") is reachable and has a free licence."
                : ""
            summary = "pdfToolbox exited with code \(result.exit) when testing \(where_).\(hint)"
        }
        return CallasLicenseTestResult(ok: result.exit == 0, cliInstalled: true, cliPath: bin.path, cliVersion: ver,
                                       exitCode: result.exit, command: cmd, output: String(out.suffix(1200)),
                                       seconds: secs, summary: summary,
                                       statusPageURL: statusLink)
    }
}

// MARK: - Command line

/// Builds the pdfToolbox CLI argument list. Only documented flags are used:
///   run profile:  `pdfToolbox [options] <profile> <input.pdf>`
///   https://help.callassoftware.com/m/pdftoolbox/l/660026-using-profiles
///   reports:      `--report=<type>,<trigger>,[options,]PATH=<path>`
///   https://help.callassoftware.com/m/pdftoolbox/l/660095-creating-a-report-using-profiles
///   output:       `--outputfile=<path>`
public enum CallasCommand {
    public static func licenseArguments(_ settings: CallasSettings,
                                        style: CallasLicenseFlagStyle = .equalsValue) throws -> [String] {
        guard settings.engine == .licenseServer else { return [] }
        let addr = try CallasLicenseServer.parse(settings.licenseServer).get()
        var a = style.arguments(address: addr.flagValue)
        let msg = settings.licenseMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !msg.isEmpty { a.append("--lsmessage=\(msg)") }
        if settings.useDevCartridge { a.append("--lsdev") }
        return a
    }

    /// Same as `licenseArguments(_:style:)`, but pick the flag form the installed CLI documents
    /// in `--help` / `--version` (official v17 syntax is `--licenseserver=host:port`).
    public static func licenseArguments(_ settings: CallasSettings, binary: URL) throws -> [String] {
        let style = CallasCLIInfo.probe(binary)?.flagStyle ?? .equalsValue
        return try licenseArguments(settings, style: style)
    }

    public static func arguments(profile: URL, input: URL, outputPDF: URL, xml: URL, json: URL,
                                 license: [String], variables: [String] = []) -> [String] {
        var a = license
        a.append(contentsOf: variables)
        // XML (universal) + JSON (JS-style hit coordinates, pdfToolbox 13+).
        a.append("--report=XML,ALWAYS,PATH=\(xml.path)")
        a.append("--report=JSON,ALWAYS,PATH=\(json.path)")
        a.append("--outputfile=\(outputPDF.path)")
        a.append(profile.path)
        a.append(input.path)
        return a
    }
}

// MARK: - Environment / setup

public enum CallasStatus: Equatable, Sendable {
    case ready(URL)
    case cliMissing                       // nothing configured and nothing auto-detected
    case cliNotFound(String)              // configured path does not exist
    case cliNotExecutable(String)
    case licenseServerInvalid(String)

    public var isReady: Bool { if case .ready = self { return true } else { return false } }
    public var headline: String {
        switch self {
        case .ready: "pdfToolbox is ready"
        case .cliMissing: "pdfToolbox CLI is not set up"
        case .cliNotFound(let p): "No pdfToolbox at \(p)"
        case .cliNotExecutable(let p): "\(p) is not executable"
        case .licenseServerInvalid: "Licence server needs attention"
        }
    }
    public var detail: String {
        switch self {
        case .ready(let u): u.path
        case .cliMissing: "The official pdfToolbox command-line tool is not installed on this Mac yet. After it is installed, click Auto-detect (Loupe looks in /Applications/callas pdfToolbox*). The licence server is already set to \(CallasLicenseServer.onPremDefault); no callas web account or Wallet ID is needed."
        case .cliNotFound: "The saved path no longer exists. Auto-detect again, choose the CLI, or reinstall it."
        case .cliNotExecutable: "Choose the pdfToolbox command-line binary itself, not a folder or the Desktop app."
        case .licenseServerInvalid(let m): m
        }
    }
}

public enum CallasEnvironment {
    public static func status(_ s: CallasSettings, autoDetect: () -> URL? = CallasLocate.autoDetect) -> CallasStatus {
        let fm = FileManager.default
        let path = s.cliPath.trimmingCharacters(in: .whitespaces)
        var bin: URL?
        if path.isEmpty {
            guard let found = autoDetect() else { return .cliMissing }
            bin = found
        } else {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return .cliNotFound(path) }
            guard !isDir.boolValue, fm.isExecutableFile(atPath: path) else { return .cliNotExecutable(path) }
            bin = URL(fileURLWithPath: path)
        }
        if s.engine == .licenseServer, case .failure(let e) = CallasLicenseServer.parse(s.licenseServer) {
            return .licenseServerInvalid("\(e)")
        }
        return .ready(bin!)
    }

    public static func makeEngine(_ s: CallasSettings, autoDetect: () -> URL? = CallasLocate.autoDetect) throws -> any CallasEngine {
        switch status(s, autoDetect: autoDetect) {
        case .ready(let bin):
            switch s.engine {
            case .local: return LocalCLIEngine(binary: bin)
            case .licenseServer:
                let addr = try CallasLicenseServer.parse(s.licenseServer).get()
                return ServerEngine(binary: bin, server: addr)
            }
        case let other:
            throw PPVError("\(other.headline). \(other.detail)")
        }
    }
}

/// Official installation and activation steps, shown in the setup prompt and written to
/// docs/callas-install-steps.md. Nothing here is executed by Loupe.
public enum CallasSetup {
    public static let helpURL = URL(string: "https://help.callassoftware.com/a/657637-installation-and-activation-of-pdftoolbox-server-cli")!
    public static let licenseServerHelpURL = URL(string: "https://help.callassoftware.com/m/pdftoolbox/l/1599413-using-the-license-server")!
    public static let versionHistoryURL = URL(string: "https://callassoftware.com/version-history/")!

    public static let onPremiseHelpURL = URL(string: "https://help.callassoftware.com/m/licenseserver/l/921378-using-the-license-server-on-premise")!

    public static let shortSteps: [String] = [
        "Install pdfToolbox (Server or Desktop) for macOS; the installer includes the command-line tool. A callas web account is not needed for licensing here.",
        "Loupe uses the on-prem licence server at \(CallasLicenseServer.onPremDefault). No Wallet ID and no activation on this Mac.",
        "Back here: click Auto-detect (it looks in /Applications/callas pdfToolbox*), or Choose CLI… and pick the pdfToolbox binary. Use Test licence server to run one real test job.",
    ]

    public static var copyableText: String {
        """
        pdfToolbox CLI setup for Loupe
        (on-prem licence server: \(onPremiseHelpURL.absoluteString))

        1. Install pdfToolbox (Server or Desktop) for macOS. The installer includes the CLI.
           A callas web account is not required for licensing on this Mac.
        2. Test the binary:  pdfToolbox --help
           (or pdfToolbox --version)
        3. Licensing: Loupe defaults to the on-prem licence server
              \(CallasLicenseServer.onPremDefault)
           (Port 1401 is only the status web page: \(CallasLicenseServer.onPremStatusURL.absoluteString))
           No Wallet ID is needed. Loupe passes the official flag:
              --licenseserver=\(CallasLicenseServer.onPremDefault)
           If a given CLI documents `--licenseserver --servers=host:port` in --help, that form is used instead.
           (SaaS only: --licenseserver=\(CallasLicenseServer.saasHost) --lsmessage=<Wallet ID>.)
        4. In Loupe: Callas tab → Auto-detect (looks in /Applications/callas pdfToolbox*), or Choose CLI….
           Use Test licence server: it runs one real, tiny pdfToolbox --quickpdfinfo job on a generated one-page PDF.
        """
    }
}

// MARK: - Engine

public protocol CallasEngine: Sendable {
    var displayName: String { get }
    /// `variables`: ready-made `--setvariable=KEY:VALUE` arguments (see CallasVariables.arguments).
    func run(profile: URL, input: URL, outputDir: URL, settings: CallasSettings, variables: [String]) throws -> CallasReport
}

extension CallasEngine {
    public func run(profile: URL, input: URL, outputDir: URL, settings: CallasSettings) throws -> CallasReport {
        try run(profile: profile, input: input, outputDir: outputDir, settings: settings, variables: [])
    }
}

/// Local engine: official pdfToolbox CLI, licensed by whatever is activated on this Mac.
public struct LocalCLIEngine: CallasEngine {
    public var binary: URL
    public var displayName: String { "Local CLI (\(binary.lastPathComponent))" }
    public init(binary: URL) { self.binary = binary }

    public func run(profile: URL, input: URL, outputDir: URL, settings: CallasSettings, variables: [String]) throws -> CallasReport {
        try CLIRunner.run(binary: binary, profile: profile, input: input, outputDir: outputDir, license: [], variables: variables)
    }
}

/// Licence-server engine: the same CLI, but licensed from a callas licence server.
/// Remote execution of the profile on a server is deliberately not implemented: callas documents
/// the licence-server flags for the CLI, so that is what is wired up (`--licenseserver=`,
/// `--lsmessage=` for the SaaS wallet, `--lsdev`).
/// A quick TCP connect check, so an unreachable licence server fails in seconds with a clear message
/// instead of after pdfToolbox's own ~2 minute "No License server found" wait.
public enum CallasNetwork {
    nonisolated(unsafe) public static var preflightEnabled = ProcessInfo.processInfo.environment["LOUPE_NO_LICENCE_PREFLIGHT"] == nil   // env var: for test doubles only

    public static func canConnect(host: String, port: Int, timeout: TimeInterval = 5) -> Bool {
        var hints = addrinfo(); hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else { return false }
        defer { freeaddrinfo(res) }
        let deadline = Date().addingTimeInterval(timeout)
        var ai: UnsafeMutablePointer<addrinfo>? = first
        while let a = ai {
            let fd = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
            if fd >= 0 {
                defer { close(fd) }
                let flags = fcntl(fd, F_GETFL); _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
                let r = connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen)
                if r == 0 { return true }
                if errno == EINPROGRESS {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let ms = Int32(max(0.05, deadline.timeIntervalSinceNow) * 1000)
                    if poll(&pfd, 1, ms) > 0 {
                        var err: Int32 = 0; var len = socklen_t(MemoryLayout<Int32>.size)
                        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
                        if err == 0 { return true }
                    }
                }
            }
            ai = a.pointee.ai_next
        }
        return false
    }

    /// nil when fine (or when the check is switched off); otherwise the message to show.
    public static func licenseServerProblem(_ s: CallasLicenseServer) -> String? {
        guard preflightEnabled, !canConnect(host: s.host, port: s.effectivePort) else { return nil }
        var msg = "Can't reach the licence server \(s.flagValue): no connection within 5 s."
        if let page = s.statusPageURL, let host = page.host, let port = page.port, canConnect(host: host, port: port, timeout: 3) {
            msg += " Its status page (port \(port)) does answer, so this is probably the server's firewall: port \(s.effectivePort) may only be open to your office network or VPN."
        } else {
            msg += " Check your network or VPN, and the host and port."
        }
        return msg
    }
}

public struct ServerEngine: CallasEngine {
    public var binary: URL
    public var server: CallasLicenseServer
    public var displayName: String { "Licence server \(server.flagValue) (\(binary.lastPathComponent))" }
    public init(binary: URL, server: CallasLicenseServer) { self.binary = binary; self.server = server }

    public func run(profile: URL, input: URL, outputDir: URL, settings: CallasSettings, variables: [String]) throws -> CallasReport {
        var s = settings
        s.engine = .licenseServer
        s.licenseServer = server.flagValue
        let flags = try CallasCommand.licenseArguments(s, binary: binary)
        if let problem = CallasNetwork.licenseServerProblem(server) { throw PPVError(problem) }
        var r = try CLIRunner.run(binary: binary, profile: profile, input: input, outputDir: outputDir, license: flags, variables: variables)
        if !CallasExit.isSuccess(r.exitCode) && r.findings.isEmpty {
            r.engineNote = "pdfToolbox returned \(r.exitCode) (\(CallasExit.describe(r.exitCode))). Check that \(server.host) is reachable on port \(server.effectivePort) and holds a licence for this product."
        }
        return r
    }
}

enum CLIRunner {
    static func run(binary: URL, profile: URL, input: URL, outputDir: URL, license: [String], variables: [String] = []) throws -> CallasReport {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: binary.path) else { throw PPVError("pdfToolbox CLI is not executable: \(binary.path)") }
        guard fm.fileExists(atPath: input.path) else { throw PPVError("PDF not found: \(input.path)") }
        try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let stem = input.deletingPathExtension().lastPathComponent
        let outPDF = unique(outputDir.appendingPathComponent("\(stem).callas.pdf"))
        let xml = unique(outputDir.appendingPathComponent("\(stem).callas-report.xml"))
        let json = unique(outputDir.appendingPathComponent("\(stem).callas-report.json"))
        // The original is never a destination.
        precondition(outPDF.standardizedFileURL != input.standardizedFileURL)
        let args = CallasCommand.arguments(profile: profile, input: input, outputPDF: outPDF, xml: xml, json: json, license: license, variables: variables)
        let result = try CallasRunGate.exclusive { try CallasProcess.run(binary, arguments: args) }
        var report: CallasReport
        do { report = try CallasReportParser.load(xml: xml, json: json) }
        catch {
            report = CallasReport()
            report.engineNote = "The CLI finished but its report could not be parsed: \(error)"
        }
        report.xmlURL = fm.fileExists(atPath: xml.path) ? xml : nil
        report.jsonURL = fm.fileExists(atPath: json.path) ? json : nil
        report.outputPDF = fm.fileExists(atPath: outPDF.path) ? outPDF : nil
        report.exitCode = result.exit
        report.log = result.output
        report.commandLine = ([binary.path] + args).joined(separator: " ")
        if report.generator.isEmpty { report.generator = "pdfToolbox CLI" }
        if !CallasExit.isSuccess(result.exit) && report.findings.isEmpty && report.engineNote.isEmpty {
            let low = result.output.lowercased()
            report.engineNote = low.contains("licen") || low.contains("activat")
                ? "pdfToolbox returned \(result.exit) and no report. It looks like a licence problem: activate it (pdfToolbox --activate) or set a licence server."
                : "pdfToolbox returned \(result.exit) and wrote no findings. See the log below."
        }
        return report
    }

    static func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { return url }
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let dir = url.deletingLastPathComponent()
        for i in 2..<1000 {
            let c = dir.appendingPathComponent("\(stem)-\(i).\(ext)")
            if !fm.fileExists(atPath: c.path) { return c }
        }
        return dir.appendingPathComponent("\(stem)-\(UUID().uuidString).\(ext)")
    }
}


public enum CallasProcess {
    public struct Result {
        public var exit: Int32; public var output: String
        public init(exit: Int32, output: String) { self.exit = exit; self.output = output }
    }

    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock(); private var data = Data()
        func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
        var text: String {
            lock.lock(); defer { lock.unlock() }
            return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        }
    }

    public static func run(_ bin: URL, arguments: [String], timeout: TimeInterval = 900) throws -> Result {
        guard FileManager.default.isExecutableFile(atPath: bin.path) else {
            throw PPVError("pdfToolbox CLI is not executable: \(bin.path)")
        }
        let p = Process()
        p.executableURL = bin
        p.arguments = arguments
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        // Drain continuously so a chatty CLI cannot fill the pipe and stall.
        let buf = Buffer()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { buf.append(d) }
        }
        try p.run()
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning {
            p.terminate()
            pipe.fileHandleForReading.readabilityHandler = nil
            throw PPVError("pdfToolbox timed out after \(Int(timeout)) s")
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        buf.append(pipe.fileHandleForReading.readDataToEndOfFile())
        return Result(exit: p.terminationStatus, output: buf.text)
    }
}

public enum CallasLocate {
    /// The licence on this Mac's licence server covers pdfToolbox 16, so v16 is preferred over a
    /// newer install that could not get a licence. Set to nil to simply prefer the newest.
    nonisolated(unsafe) public static var preferredMajor: Int? = 16

    /// Likely install locations for the macOS pdfToolbox CLI. The exact folder name depends on the
    /// product and version (Desktop, Server, CLI), so every `/Applications/callas pdfToolbox*`
    /// folder is searched for an executable named `pdfToolbox`, preferring `cli/pdfToolbox`.
    /// Real files only: pdfToolbox finds its `etc/` folder from argv[0], so a symlink would break it.
    public static func autoDetect() -> URL? {
        detect(applications: "/Applications",
               extras: ["/opt/homebrew/bin/pdfToolbox", "/usr/local/bin/pdfToolbox"])
    }

    /// Testable entry: search a stand-in Applications folder plus any exact extra paths.
    public static func detect(applications: String, extras: [String] = []) -> URL? {
        var hits: [URL] = []
        hits += searchApplications(applications)
        for p in extras where FileManager.default.isExecutableFile(atPath: p) {
            hits.append(URL(fileURLWithPath: p))
        }
        return pick(hits.filter { !isSymlink($0) }, applications: applications)
    }

    private static func isSymlink(_ u: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: u.path)) != nil
    }

    private static func searchApplications(_ root: String) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        var out: [URL] = []
        for name in items where name.lowercased().hasPrefix("callas pdftoolbox") {
            let base = (root as NSString).appendingPathComponent(name)
            out += findBinary(under: base, depth: 0, maxDepth: 5)
        }
        return out
    }

    private static func findBinary(under dir: String, depth: Int, maxDepth: Int) -> [URL] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let direct = (dir as NSString).appendingPathComponent("pdfToolbox")
        var out: [URL] = []
        if fm.isExecutableFile(atPath: direct) { out.append(URL(fileURLWithPath: direct)) }
        guard depth < maxDepth, fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { return out }
        guard let items = try? fm.contentsOfDirectory(atPath: dir) else { return out }
        for name in items {
            if name.hasPrefix(".") { continue }
            let next = (dir as NSString).appendingPathComponent(name)
            out += findBinary(under: next, depth: depth + 1, maxDepth: maxDepth)
        }
        return out
    }

    private static func pick(_ urls: [URL], applications: String) -> URL? {
        var seen = Set<String>()
        let unique = urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
        func score(_ u: URL) -> [Int] {
            let p = u.path
            let inApps = p.hasPrefix(applications + "/") ? 1 : 0
            let major = majorVersion(p)
            let preferred = (preferredMajor != nil && major == preferredMajor) ? 1 : 0
            let inCli = p.contains("/cli/pdfToolbox") ? 1 : 0
            return [inApps, preferred, inCli, versionScore(p)]
        }
        return unique.max { a, b in
            let sa = score(a), sb = score(b)
            for (x, y) in zip(sa, sb) where x != y { return x < y }
            return a.path < b.path
        }
    }

    static func majorVersion(_ path: String) -> Int? {
        let v = versionScore(path)
        return v == 0 ? nil : v / 10_000
    }

    /// Pull a product version out of a path like ".../callas pdfToolbox Server 17.1/cli/pdfToolbox".
    static func versionScore(_ path: String) -> Int {
        // Only the "callas pdfToolbox <…> 16" folder name carries the product version.
        guard let comp = path.split(separator: "/").first(where: { $0.lowercased().hasPrefix("callas pdftoolbox") }) else { return 0 }
        let parts = comp.split(whereSeparator: { !($0.isNumber || $0 == ".") })
        var best = 0
        for p in parts {
            let bits = p.split(separator: ".").compactMap { Int($0) }
            guard let major = bits.first, major >= 10, major < 100 else { continue }
            let padded = Array(bits.prefix(3)) + [0, 0, 0]
            let n = padded[0] * 10_000 + padded[1] * 100 + padded[2]
            if n > best { best = n }
        }
        return best
    }
}


/// Loupe's own data folder (`~/Library/Application Support/Loupe`; `LOUPE_SUPPORT_DIR` overrides it for tests and screenshots).
public var supportFolder: URL {
    if let o = ProcessInfo.processInfo.environment["LOUPE_SUPPORT_DIR"], !o.isEmpty { return URL(fileURLWithPath: o, isDirectory: true) }
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("Loupe", isDirectory: true)
}

/// Remembers what each .kfpx contains (name, kind, comment) keyed by path + size + modification date, so
/// reopening Loupe never re-reads profiles that have not changed. Stat-ing a OneDrive/iCloud placeholder
/// does not download it; reading it does, so unchanged files are never read twice.
public struct CallasLibraryCache: Codable {
    public struct Entry: Codable, Sendable {
        public var path: String, size: Int, mtime: Double
        public var name: String, kind: String, comment: String, version: String
        public var steps: [CallasPlanStep]?
        public var hasFixups: Bool?
    }
    /// Bump when the kfpx parser changes what it reports, so remembered entries are read again.
    public static let parserVersion = 2
    public var parser: Int? = CallasLibraryCache.parserVersion
    public var entries: [String: Entry] = [:]
    public init() {}

    public static var defaultURL: URL {
        supportFolder.appendingPathComponent("callas-library-cache.json")
    }
    public static func load(from url: URL = defaultURL) -> CallasLibraryCache {
        guard let d = try? Data(contentsOf: url), let c = try? JSONDecoder().decode(CallasLibraryCache.self, from: d), c.parser == parserVersion else { return CallasLibraryCache() }
        return c
    }
    public func save(to url: URL = CallasLibraryCache.defaultURL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: url, options: .atomic) }
    }
    /// Everything remembered under `folders`, without touching the file system (instant).
    public func profiles(under folders: [URL]) -> [CallasProfile] {
        let roots = folders.map { $0.standardizedFileURL.path + "/" }
        return entries.values.filter { e in roots.contains { e.path.hasPrefix($0) } }.map { e in
            CallasProfile(url: URL(fileURLWithPath: e.path), name: e.name, kind: CallasKind(rawValue: e.kind) ?? .profile,
                          comment: e.comment, packageVersion: e.version, steps: e.steps ?? [], hasFixups: e.hasFixups ?? false)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Your own groups of profiles. Only file paths are stored (in Loupe's own support folder);
/// the .kfpx files themselves are never moved, renamed, copied or edited.
public struct CallasGroup: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var members: [String]
}

public struct CallasGroupStore: Codable, Equatable, Sendable {
    public var groups: [CallasGroup] = []
    public init() {}

    public static var defaultURL: URL {
        supportFolder.appendingPathComponent("callas-groups.json")
    }
    public static func load(from url: URL = defaultURL) -> CallasGroupStore {
        guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(CallasGroupStore.self, from: d) else { return CallasGroupStore() }
        return s
    }
    public func save(to url: URL = CallasGroupStore.defaultURL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(self) { try? d.write(to: url, options: .atomic) }
    }

    @discardableResult public mutating func add(group name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !groups.contains(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) else { return nil }
        let g = CallasGroup(id: UUID().uuidString, name: n, members: [])
        groups.append(g)
        return g.id
    }
    public mutating func rename(_ id: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let i = groups.firstIndex(where: { $0.id == id }),
              !groups.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(n) == .orderedSame }) else { return }
        groups[i].name = n
    }
    public mutating func delete(_ id: String) { groups.removeAll { $0.id == id } }
    public mutating func add(path: String, to id: String) {
        guard let i = groups.firstIndex(where: { $0.id == id }), !groups[i].members.contains(path) else { return }
        groups[i].members.append(path)
    }
    public mutating func remove(path: String, from id: String) {
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[i].members.removeAll { $0 == path }
    }
    public func groups(containing path: String) -> [CallasGroup] { groups.filter { $0.members.contains(path) } }
    public func isGrouped(_ path: String) -> Bool { groups.contains { $0.members.contains(path) } }
}

public enum CallasLibrary {
    /// The profile library that ships with the CLI: `<cli folder>/var/Profiles`, in callas' own logical groups
    /// (one sub-folder per group). Documented in pdfToolbox help, "Using Profiles"
    /// (https://help.callassoftware.com/m/pdftoolbox/l/660026-using-profiles).
    public static func bundledFolder(cli: URL) -> URL? {
        let u = cli.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("var/Profiles", isDirectory: true)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) && isDir.boolValue ? u : nil
    }

    /// Scans `folders` for .kfpx files. With a cache, files whose size and date are unchanged are not opened.
    public static func scan(folders: [URL], cache: inout CallasLibraryCache?) -> [CallasProfile] {
        var seen = Set<URL>()
        var out: [CallasProfile] = []
        var fresh: [String: CallasLibraryCache.Entry] = [:]
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        for folder in folders {
            guard let items = fm.enumerator(at: folder, includingPropertiesForKeys: keys) else { continue }
            for case let url as URL in items where url.pathExtension.lowercased() == "kfpx" {
                let std = url.standardizedFileURL
                guard seen.insert(std).inserted else { continue }
                let rv = try? std.resourceValues(forKeys: Set(keys))
                let size = rv?.fileSize ?? -1
                let mtime = rv?.contentModificationDate?.timeIntervalSince1970 ?? 0
                if let e = cache?.entries[std.path], e.size == size, e.mtime == mtime {
                    out.append(CallasProfile(url: std, name: e.name, kind: CallasKind(rawValue: e.kind) ?? .profile, comment: e.comment, packageVersion: e.version, steps: e.steps ?? [], hasFixups: e.hasFixups ?? false))
                    fresh[std.path] = e
                    continue
                }
                let prof = (try? KfpxMetadata.load(url: std)) ?? CallasProfile(url: std, name: std.deletingPathExtension().lastPathComponent, kind: .profile)
                out.append(prof)
                fresh[std.path] = .init(path: std.path, size: size, mtime: mtime, name: prof.name, kind: prof.kind.rawValue, comment: prof.comment, version: prof.packageVersion, steps: prof.steps, hasFixups: prof.hasFixups)
            }
        }
        if cache != nil {
            // keep entries for other folders; replace the ones we just saw
            let roots = folders.map { $0.standardizedFileURL.path + "/" }
            cache!.entries = cache!.entries.filter { k, _ in !roots.contains { k.hasPrefix($0) } }.merging(fresh) { $1 }
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func scan(folders: [URL]) -> [CallasProfile] {
        var none: CallasLibraryCache?
        return scan(folders: folders, cache: &none)
    }
}

public enum CallasOutput {
    /// Destination folder: the chosen folder, or the input PDF's directory. Never the input itself.
    public static func directory(for input: URL, settings: CallasSettings) -> URL {
        let s = settings.outputFolder.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty { return URL(fileURLWithPath: s, isDirectory: true) }
        return input.deletingLastPathComponent()
    }
}
