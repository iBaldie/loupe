#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
"""Write two neutral callas pdfToolbox test fixtures into tests/fixtures/callas-plans/:

  Sample Spot Preflight Plan.kfpx       a generated process plan package (pdfpreflight 22)
  sample-plan-run-report.json           a generated JSON report of a run of that plan

Both are written from scratch by this script. The plan is a made-up example with its own
steps and spot names (Cyan Spot, Magenta Spot):

   1 check    Object uses spot colour Cyan Spot or Magenta Spot   (ends the plan if nothing is found)
   2 profile  Sample 1 - Mark spot areas                         (has fixups)
   3 fixup    Add crop marks
   4 profile  Sample 2 - Convert spots to CMYK                   (has fixups)
   5 check    Page uses RGB colour
   6 fixup    Convert RGB objects to CMYK
   7 profile  Sample 3 - Embed output intent                     (has fixups)

Run: python3 tests/make_plan_fixture.py
"""
import hashlib, json, os

here = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(here, "fixtures", "callas-plans")
PLAN = "Sample Spot Preflight Plan"
COMMENT = "Generated Loupe test fixture: checks for the spot colours Cyan Spot and Magenta Spot, marks and converts them, then embeds an output intent."
DATE = "D:20261214000000+00'00'"

def ident(prefix, key):
    return prefix + hashlib.md5(("loupe-fixture:" + key).encode()).hexdigest()

def ids(prefix, key):
    a, b = ident(prefix, key), ident(prefix, key + "#2")
    return f"<id1>{a}</id1><id2>{b}</id2><id3>{hashlib.md5(key.encode()).hexdigest()}</id3>"

def condition(key, spots):
    items = "".join(f"<item>{s}</item>" for s in spots)
    return f"""\t\t\t<condition>
\t\t\t\t{ids('C', key)}
\t\t\t\t<name />
\t\t\t\t<comment />
\t\t\t\t<flags user_units="1" edit="1" visible="1" />
\t\t\t\t<atom>
\t\t\t\t\t<group>Group::CSCOLOR</group>
\t\t\t\t\t<token>CSCOLOR::SpotColorName</token>
\t\t\t\t\t<operator>OP::is_contained_in</operator>
\t\t\t\t\t<data>
\t\t\t\t\t\t<list>
\t\t\t\t\t\t\t{items}
\t\t\t\t\t\t</list>
\t\t\t\t\t</data>
\t\t\t\t</atom>
\t\t\t</condition>"""

def rule(key, name, cond_key):
    return f"""\t\t\t<rule>
\t\t\t\t{ids('R', key)}
\t\t\t\t<name>{name}</name>
\t\t\t\t<comment>{name}</comment>
\t\t\t\t<flags analysis="17" condition_logic="0" ignore_objects="0" edit="1" visible="1" />
\t\t\t\t<creation>{DATE}</creation>
\t\t\t\t<modification>{DATE}</modification>
\t\t\t\t<report_no_match />
\t\t\t\t<proc_steps_options>0</proc_steps_options>
\t\t\t\t<conditions>
\t\t\t\t\t<condition>{ident('C', cond_key)}</condition>
\t\t\t\t</conditions>
\t\t\t</rule>"""

def fixup(key, name, comment, feat):
    return f"""\t\t\t<fixup>
\t\t\t\t{ids('F', key)}
\t\t\t\t<name>{name}</name>
\t\t\t\t<comment>{comment}</comment>
\t\t\t\t<flags user_units="1" scope="16" edit="1" visible="1"></flags>
\t\t\t\t<creation>{DATE}</creation>
\t\t\t\t<modification>{DATE}</modification>
\t\t\t\t<fcfgs><fcfg><ffeat>{feat}</ffeat><fparams></fparams></fcfg></fcfgs>
\t\t\t\t<reportFailed></reportFailed>
\t\t\t\t<proc_steps_options>0</proc_steps_options>
\t\t\t</fixup>"""

def fixupset(key, name, fix_keys):
    refs = "".join(f"<fixup>{ident('F', k)}</fixup>" for k in fix_keys)
    return f"""\t\t\t<fixupset>
\t\t\t\t{ids('U', key)}
\t\t\t\t<name>{name}</name>
\t\t\t\t<fixups>{refs}</fixups>
\t\t\t</fixupset>"""

def profile(key, name, set_key):
    return f"""\t\t\t<profile>
\t\t\t\t{ids('P', key)}
\t\t\t\t<name>{name}</name>
\t\t\t\t<comment>{name}</comment>
\t\t\t\t<flags edit="1" visible="1" />
\t\t\t\t<creation>{DATE}</creation>
\t\t\t\t<modification>{DATE}</modification>
\t\t\t\t<rulesets>
\t\t\t\t</rulesets>
\t\t\t\t<fixupsets>
\t\t\t\t\t<fixupset>{ident('U', set_key)}</fixupset>
\t\t\t\t</fixupsets>
\t\t\t</profile>"""

def step_check(rule_key, no_hit, hit):
    return f"""\t\t\t\t<step type="1">
\t\t\t\t\t<enabled disablednext="{no_hit}">1</enabled>
\t\t\t\t\t<pageselector>all</pageselector>
\t\t\t\t\t<severity>3</severity>
\t\t\t\t\t<rule check_severity="3" check_timing="2">{ident('R', rule_key)}</rule>
\t\t\t\t\t<ppoptions>
\t\t\t\t\t\t<ppoption ret="0" next="{no_hit}" />
\t\t\t\t\t\t<ppoption ret="1" next="{hit}" />
\t\t\t\t\t</ppoptions>
\t\t\t\t</step>"""

def step_fixup(fix_key, nxt):
    return f"""\t\t\t\t<step type="2">
\t\t\t\t\t<enabled disablednext="{nxt}">1</enabled>
\t\t\t\t\t<pageselector>all</pageselector>
\t\t\t\t\t<fixup>{ident('F', fix_key)}</fixup>
\t\t\t\t\t<ppoptions>
\t\t\t\t\t\t<ppoption ret="0" next="{nxt}" />
\t\t\t\t\t\t<ppoption ret="1" next="{nxt}" />
\t\t\t\t\t</ppoptions>
\t\t\t\t</step>"""

def step_profile(prof_key, nxt):
    opts = "\n".join(f'\t\t\t\t\t\t<ppoption ret="{r}" next="{nxt}" certify="0" />' for r in range(4))
    return f"""\t\t\t\t<step type="0">
\t\t\t\t\t<enabled disablednext="{nxt}">1</enabled>
\t\t\t\t\t<omitfixups>0</omitfixups>
\t\t\t\t\t<pageselector>all</pageselector>
\t\t\t\t\t<profile>{ident('P', prof_key)}</profile>
\t\t\t\t\t<ppoptions>
{opts}
\t\t\t\t\t</ppoptions>
\t\t\t\t</step>"""

def kfpx():
    conds = [condition("spots-any", ["Cyan Spot", "Magenta Spot"]), condition("rgb", ["RGB"])]
    # second condition: objects in an RGB colour space
    conds[1] = conds[1].replace("<token>CSCOLOR::SpotColorName</token>", "<token>CSCOLOR::ColorSpaceType</token>") \
        .replace("<operator>OP::is_contained_in</operator>", "<operator>OP::is</operator>")
        
    rules = [rule("r-spots", "Object uses spot colour Cyan Spot or Magenta Spot", "spots-any"),
             rule("r-rgb", "Page uses RGB colour", "rgb")]
    fixups = [fixup("f-mark", "Mark spot areas with a hairline box", "Draws a hairline box around objects in Cyan Spot or Magenta Spot", "WBShape"),
              fixup("f-crop", "Add crop marks", "Adds crop marks outside the TrimBox", "CropMarks"),
              fixup("f-conv", "Convert Cyan Spot and Magenta Spot to CMYK", "Turns the two sample spots into process colour", "ConvertColors"),
              fixup("f-rgb", "Convert RGB objects to CMYK", "Turns RGB objects into process colour", "ConvertColors"),
              fixup("f-oi", "Embed an output intent", "Embeds the output intent of the chosen print condition", "OutputIntent")]
    sets = [fixupset("u1", "Sample 1 fixups", ["f-mark"]), fixupset("u2", "Sample 2 fixups", ["f-conv"]), fixupset("u3", "Sample 3 fixups", ["f-oi"])]
    profs = [profile("p1", "Sample 1 - Mark spot areas", "u1"), profile("p2", "Sample 2 - Convert spots to CMYK", "u2"), profile("p3", "Sample 3 - Embed output intent", "u3")]
    steps = [step_check("r-spots", -2, 1), step_profile("p1", 2), step_fixup("f-crop", 3), step_profile("p2", 4),
             step_check("r-rgb", 6, 5), step_fixup("f-rgb", 6), step_profile("p3", -1)]
    nl = "\n"
    return f"""<?xml version="1.0" encoding="UTF-8" ?>
<pdfpreflight version="22.0">
\t<package>
\t\t<id3>{hashlib.md5(b'loupe-fixture-package').hexdigest()}</id3>
\t\t<pdfxoutintentlist>
\t\t</pdfxoutintentlist>
\t\t<iccprofilelist>
\t\t</iccprofilelist>
\t\t<variables>
\t\t</variables>
\t\t<conditions>
{nl.join(conds)}
\t\t</conditions>
\t\t<rules>
{nl.join(rules)}
\t\t</rules>
\t\t<rulesets>
\t\t</rulesets>
\t\t<fixups>
{nl.join(fixups)}
\t\t</fixups>
\t\t<fixupsets>
{nl.join(sets)}
\t\t</fixupsets>
\t\t<profiles>
{nl.join(profs)}
\t\t</profiles>
\t\t<metaprofs>
\t\t\t<metaprof>
\t\t\t\t{ids('M', 'plan')}
\t\t\t\t<name>{PLAN}</name>
\t\t\t\t<comment>{COMMENT}</comment>
\t\t\t\t<flags edit="1" visible="1" />
\t\t\t\t<creation>{DATE}</creation>
\t\t\t\t<modification>{DATE}</modification>
\t\t\t\t<sequence>
{nl.join(steps)}
\t\t\t\t</sequence>
\t\t\t</metaprof>
\t\t</metaprofs>
\t</package>
</pdfpreflight>
"""

def report():
    ran = [("processplan", PLAN, 0), ("check", "Object uses spot colour Cyan Spot or Magenta Spot", 3),
           ("profile", "Sample 1 - Mark spot areas", 5), ("fixup", "Add crop marks", 0),
           ("profile", "Sample 2 - Convert spots to CMYK", 5), ("check", "Page uses RGB colour", 5),
           ("fixup", "Convert RGB objects to CMYK", 0), ("profile", "Sample 3 - Embed output intent", 5)]
    return {
        "doc": {"documentFileName": "sample-spot-input.pdf", "numPages": 1, "currPage": 1},
        "env": {"product": "callas pdfToolbox Server", "version": "16.2 (672)", "platform": "Macintosh",
                "os": "macOS", "user": "test", "homedir": "/Users/test", "language": "en"},
        "settings": {"allchecks": False, "compact": False},
        "result": {"profile": PLAN, "processplan": PLAN, "comment": COMMENT, "retCode": 5,
                   "checks": [], "fixups": [{"name": "Convert Cyan Spot and Magenta Spot to CMYK", "numSucceeded": 2, "numFailed": 0}],
                   "numErrors": 0, "numWarnings": 0, "numInfos": 0, "reports": [], "resultFiles": []},
        "steps": [{"type": t, "name": n, "comment": n, "retCode": r, "duration": 0.01} for t, n, r in ran],
    }

def main():
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, PLAN + ".kfpx"), "w", encoding="utf-8") as f:
        f.write(kfpx())
    with open(os.path.join(OUT, "sample-plan-run-report.json"), "w", encoding="utf-8") as f:
        json.dump(report(), f, indent=2, sort_keys=True); f.write("\n")
    print("wrote", PLAN + ".kfpx and sample-plan-run-report.json")

if __name__ == "__main__":
    main()
