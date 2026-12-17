#!/usr/bin/env bash
# Run a SWF in the Windows Flash Player projector under Wine.
#
# Usage: scripts/flash/run.sh [--headless] [--timeout SECS] [--shot FILE.png] SWF
#
# Without --headless the player opens on your desktop and stays open.
# With --headless it runs on a private Xvfb display and exits on the SWF's
# __DONE__ marker (status 0 = OK, 1 = FAIL, 2 = timeout). The trace log is
# printed to stdout.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOLS="$ROOT/.tools"
# Playing uses the release projector, which is much faster. Tests need the debug
# one for its trace log.
PLAYER="$TOOLS/flash-win/flashplayer_32_sa.exe"
DEBUG_PLAYER="${DEBUG_PLAYER:-$TOOLS/flash-win/flashplayer_32_sa_debug.exe}"

headless=0
limit=60
shot=""
while [[ $# -gt 1 ]]; do
	case "$1" in
		--headless) headless=1 ;;
		--timeout) limit="$2"; shift ;;
		--shot) shot="$2"; shift ;;
		*) echo "unknown option: $1" >&2; exit 2 ;;
	esac
	shift
done
swf="$(realpath "${1:?usage: run.sh [--headless] SWF}")"

# Tests get their own prefix: a shared wineserver would tie a game being played
# to the hidden X display, and stopping a test would take the game down with it.
export WINEPREFIX="$TOOLS/wine" WINEDEBUG=-all WINEDLLOVERRIDES="mscoree,mshtml="
[[ $headless -eq 0 ]] || WINEPREFIX="$TOOLS/wine-test"
[[ -d "$WINEPREFIX" ]] || wineboot -i >/dev/null 2>&1
user_dir="$WINEPREFIX/drive_c/users/$USER"
logs="$user_dir/AppData/Roaming/Macromedia/Flash Player/Logs"
mkdir -p "$logs"
printf 'TraceOutputFileEnable=1\nErrorReportingEnable=1\n' >"$user_dir/mm.cfg"
log="$logs/flashlog.txt"
rm -f "$log"

# Local SWFs may only read files that sit in a trusted directory.
trust="$user_dir/AppData/Roaming/Macromedia/Flash Player/#Security/FlashPlayerTrust"
mkdir -p "$trust"
printf 'Z:%s\n' "${ROOT//\//\\}" >"$trust/isle.cfg"

if [[ $headless -eq 0 ]]; then
	exec wine "$PLAYER" "$(winepath -w "$swf")"
fi

disp=""
for n in $(seq 90 180); do
	[[ -e /tmp/.X11-unix/X$n || -e /tmp/.X$n-lock ]] || { disp=$n; break; }
done
xvfb="$TOOLS/xvfb/usr/bin/Xvfb"
[[ -x $xvfb ]] || xvfb=Xvfb
"$xvfb" ":$disp" -screen 0 1024x768x24 -nolisten tcp >/dev/null 2>&1 &
xvfb=$!
player=""
cleanup() {
	[[ -n "$player" ]] && kill "$player" 2>/dev/null
	wineserver -k 2>/dev/null
	kill "$xvfb" 2>/dev/null
	wait 2>/dev/null
}
trap 'cleanup || true' EXIT
sleep 1

DISPLAY=":$disp" wine "$DEBUG_PLAYER" "$(winepath -w "$swf")" >/dev/null 2>&1 &
player=$!

status=2
end=$((SECONDS + limit))
while ((SECONDS < end)); do
	if grep -q '__DONE__ OK' "$log" 2>/dev/null; then status=0; break; fi
	if grep -qE '__DONE__ FAIL|__TRAP__|^(Error|[A-Za-z]+Error):' "$log" 2>/dev/null; then status=1; break; fi
	sleep 0.2
done
[[ -n "$shot" ]] && { sleep 0.5; DISPLAY=":$disp" import -window root "$shot"; }
cat "$log" 2>/dev/null || echo "(no flashlog)"
exit $status
