#!/bin/bash
# Screenshot every screen of the native app in the dark and light themes.
#
#   scripts/macos/screenshot-tour.sh [port] [out-dir]
#
# port     a running backend with auth off (default 7900, the shared test
#          backend). The app attaches to it and never stops it.
# out-dir  where the PNGs and index.html go (default: a dated folder under
#          $TMPDIR/odysseus-tour). The path is printed at the end.
#
# The tour switches the synced theme; the server's theme pref is put back after.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PORT="${1:-7900}"
OUT="${2:-${TMPDIR:-/tmp}/odysseus-tour/$(date +%Y%m%d-%H%M%S)}"
API="http://127.0.0.1:$PORT/api/prefs/theme"
mkdir -p "$OUT"

curl -sf "$API" >/dev/null || { echo "No backend answering on port $PORT." >&2; exit 1; }
SAVED_THEME="$(curl -sf "$API" | python3 -c 'import json,sys; print(json.dumps({"value": json.load(sys.stdin).get("value")}))')"

cd "$REPO/macos"
swift build -j 4
ODYSSEUS_PORT="$PORT" ODYSSEUS_TOUR_DIR="$OUT" "$(swift build -j 4 --show-bin-path)/Odysseus" &
PID=$!
# The app quits itself when the tour is done; stop it if it hangs or we're interrupted.
trap 'kill -TERM "$PID" 2>/dev/null || true' EXIT INT TERM
for _ in $(seq 300); do kill -0 "$PID" 2>/dev/null || break; sleep 1; done
if kill -0 "$PID" 2>/dev/null; then
  echo "Tour timed out; stopping app $PID." >&2
  kill -TERM "$PID"; wait "$PID" 2>/dev/null || true
fi

curl -sf -X PUT -H 'Content-Type: application/json' -d "$SAVED_THEME" "$API" >/dev/null
echo "$(ls "$OUT"/*.png | wc -l | tr -d ' ') screenshots: $OUT/index.html"
