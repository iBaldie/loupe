#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
# Drives the built app with launch flags and captures its own window (see Automation.swift).
#   scripts/shots.sh "<path to .app>" <fixtures dir> <out dir>
set -eo pipefail
APP="$1"; FX="$2"; OUT="$3"; mkdir -p "$OUT"
BIN="$APP/Contents/MacOS/Loupe"
S="$FX/sample-business-cards.pdf"; Y="$FX/synthetic-preflight.pdf"
run() { "$BIN" -ApplePersistenceIgnoreState YES --window 1600x1000 --delay 4 "$@" 2>&1 | grep -E "snapshot|box save|error" || true; }
for ap in light dark; do
  run --open "$S" --appearance $ap --mode spreads --page 1 --tab separations --output-preview --plate-off Violet --hover 20,40 --snapshot "$OUT/separations-violet-off-$ap.png"
done
run --open "$S" --appearance light --mode spreads --page 7 --tab separations --output-preview --plate-off Orange --hover 20,40 --snapshot "$OUT/separations-orange-off-light.png"
run --open "$S" --appearance light --mode single --page 1 --tab separations --tac-limit 160 --tac-overlay --hover 70,45 --snapshot "$OUT/ink-readout-tac-light.png"
run --open "$S" --appearance light --mode single --page 1 --tab boxes --edit-boxes --drag-box BleedBox --box "BleedBox=0.5,0.5,91.5,53.5" --snapshot "$OUT/boxes-edit-light.png"
run --open "$S" --appearance dark --mode single --page 2 --tab boxes --edit-boxes --drag-box TrimBox --snapshot "$OUT/boxes-dark.png"
run --open "$S" --appearance light --mode single --page 2 --tab fonts --fonts-scope document --snapshot "$OUT/fonts-document-light.png"
run --open "$S" --appearance dark --mode single --page 2 --tab fonts --snapshot "$OUT/fonts-page2-dark.png"
run --open "$S" --appearance light --mode single --page 1 --tab preflight --snapshot "$OUT/preflight-sample-light.png"
run --open "$Y" --appearance light --mode single --page 1 --tab preflight --output-preview --snapshot "$OUT/preflight-images-synthetic-light.png"
run --open "$Y" --appearance dark --mode single --page 1 --tab separations --output-preview --hover 38.8,102.3 --snapshot "$OUT/overprint-preview-synthetic-dark.png"
# box save through the UI code path (BoxSaver), page 3 only and all pages
BT="$OUT/../boxtest"; mkdir -p "$BT"; rm -f "$BT"/app-*.pdf
run --open "$S" --appearance light --mode single --page 3 --tab boxes --box "BleedBox=0.75,0.75,91.25,53.25" --save-copy "$BT/app-bleed-page3.pdf" --snapshot "$OUT/boxes-saved-page3-light.png"
run --open "$S" --appearance light --mode single --page 1 --tab boxes --scope-all --box "BleedBox=1,1,91,53" --save-copy "$BT/app-bleed-all.pdf" --quit
ls -la "$OUT" "$BT"
