#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Liam Baldwin
# Callas screenshots, driven by the app's own launch flags, using the fake pdfToolbox test double.
#   scripts/shots-callas.sh "<path to Loupe binary>" <fixtures dir> <out dir> [real-kfpx-folder]
# Path-valued flags use --flag=value so AppKit does not try to open them as documents.
set -eo pipefail
BIN="$1"; FX="$2"; OUT="$3"; REAL="$4"; mkdir -p "$OUT"
S="$FX/sample-business-cards.pdf"; FAKE="$FX/callas/fake-pdftoolbox"
WORK=$(mktemp -d); cp "$S" "$WORK/sample-business-cards.pdf"; JOB="$WORK/sample-business-cards.pdf"
run() {   # runs the app with a 45 s watchdog (macOS has no `timeout`)
  "$BIN" -ApplePersistenceIgnoreState YES --window 1600x1000 --delay 4 "$@" > "$WORK/run.log" 2>&1 &
  local pid=$!
  for _ in $(seq 1 45); do kill -0 $pid 2>/dev/null || break; sleep 1; done
  if kill -0 $pid 2>/dev/null; then kill $pid; sleep 1; kill -9 $pid 2>/dev/null || true; echo "KILLED hung run"; fi
  grep -E "snapshot|error|failed" "$WORK/run.log" || true
}
# CLI missing → setup prompt (point HOME-independent: no --callas-cli and nothing auto-detectable)
run --open "$JOB" --appearance light --mode single --page 1 --tab callas --snapshot "$OUT/callas-setup-prompt-light.png"
# Licence-server settings
run --open "$JOB" --appearance light --mode single --page 1 --tab callas --callas-show-settings --callas-license=licenses.example.com:1400 --snapshot "$OUT/callas-settings-licence-server-light.png"
# Profile library + run + parsed results + hits on the page
for ap in light dark; do
  run --open "$JOB" --appearance $ap --mode single --page 1 --tab callas --callas-cli="$FAKE" --callas-folder="$FX/callas" --callas-profile="Sample Check" --callas-run --snapshot "$OUT/callas-results-$ap.png"
done
# Fixup → before/after sheet
LOUPE_FAKE_PPVCLI="${PPVCLI:-}" run --open "$JOB" --appearance light --mode single --page 1 --tab callas --callas-cli="$FAKE" --callas-folder="$FX/callas" --callas-profile="Sample Fixup" --callas-run --callas-compare --snapshot "$OUT/callas-fixup-light.png" --snapshot-sheet "$OUT/callas-before-after-light.png"
# Real library (read-only scan of Liam's folder). Private: names are not committed.
if [ -n "$REAL" ]; then
  run --open "$JOB" --appearance light --mode single --page 1 --tab callas --callas-folder="$REAL" --snapshot "$OUT/callas-library-real-light.png"
fi
rm -rf "$WORK"
ls -la "$OUT"
