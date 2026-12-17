#!/usr/bin/env bash
# Start straight on the open island, skipping the menus.
#
# Usage: scripts/flash/island.sh            play
#        scripts/flash/island.sh --bench    walk a fixed route headlessly and
#                                           print the frame rate
#        scripts/flash/island.sh --profile  walk the route and print which
#                                           functions take the time
#
# SETTINGS adds isle.ini lines, e.g. SETTINGS='Max LOD = 1.0'
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$ROOT/build/flash/out"
trap 'rm -f "$OUT/harness.txt"' EXIT

if [[ ${1:-} == --bench ]]; then
	printf 'drive\n%s\n' "${SETTINGS:-}" >"$OUT/harness.txt"
	"$ROOT/scripts/flash/run.sh" --headless --timeout "${TIMEOUT:-90}" --shot "$OUT/island.png" "$OUT/isle.swf" |
		grep '^ISLE\|__DONE__' || true
elif [[ ${1:-} == --profile ]]; then
	printf 'drive\nprofile\n%s\n' "${SETTINGS:-}" >"$OUT/harness.txt"
	"$ROOT/scripts/flash/run.sh" --headless --timeout "${TIMEOUT:-90}" "$OUT/isle.swf" |
		grep '^PROF\|__DONE__' || true
else
	printf '%s\n' "${SETTINGS:-}" >"$OUT/harness.txt"
	"$ROOT/scripts/flash/run.sh" "$OUT/isle.swf"
fi
