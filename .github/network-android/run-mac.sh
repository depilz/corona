#!/bin/bash
# Test app for network.request, network.download, network.upload and network.cancel in the Corona Simulator on a Mac.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
DIR=${NET_TEST_DIR:-${TMPDIR:-/tmp}/network-android}
OFFSET=10000

die() { echo "run-mac.sh: $*" >&2; exit 1; }

[ $# -eq 1 ] || die "usage: run-mac.sh <Corona Simulator.app>
  Runs every case in that Simulator against server.js and prints one line per case, \"<case> <fields>\", as run.sh does.
  Give it a copy of the Simulator: the copy is started in the background and closed at the end, and the project's
  sandbox it made is removed. The https cases need that copy to trust \$NET_TEST_DIR/certs/test-ca.crt, which run.sh
  prepare makes; NET_TEST_INSERT may name a library the Simulator loads for that, as this folder holds no certificate.
  Leaving the app, JNI references and the muted port are run.sh's own: here those cases run without them. Needs node."
BIN="$1/Contents/MacOS/Corona Simulator"
[ -x "$BIN" ] || die "no Simulator at $1"
[ -f "$DIR/certs/leaf.crt" ] || die "no certificates in $DIR: run.sh prepare"
command -v node >/dev/null || die "node not found"
for p in 29443 29444 29445 29446 29447 29080 29543 29546 29180; do
	! lsof -nP -iTCP:$p -sTCP:LISTEN >/dev/null || die "port $p is in use on this computer"
done

W=$DIR/run-mac; rm -rf "$W"; mkdir -p "$W/app"
cp "$HERE/main.lua" "$HERE/build.settings" "$W/app/"
printf 'application={content={fps=60}}\n' > "$W/app/config.lua"
cat > "$W/app/options.lua" <<LUA
return { exit = "running", main = "https://localhost:29443", other = "https://127.0.0.1:29443", h1 = "https://localhost:29446",
	untrusted = "https://localhost:29444", pinned = "https://127.0.0.1:29445", hold = "https://localhost:29447",
	clear = "http://127.0.0.1:29080",
	unheard = { h2 = "https://localhost:29543", h1 = "https://localhost:29546", http = "http://127.0.0.1:29180" } }
LUA

PIDS=""
cleanup() { for p in $PIDS; do kill "$p" 2>/dev/null || true; done; }
trap cleanup EXIT

NET_TEST_PORT_OFFSET=$OFFSET node "$HERE/server.js" "$DIR/certs" > "$W/server.log" 2>&1 & PIDS="$PIDS $!"
for _ in $(seq 50); do grep -q ready "$W/server.log" && break; sleep 0.2; done
grep -q ready "$W/server.log" || die "server.js did not start: $W/server.log"

# With allowLuaExit off, os.exit() closes the project as the Simulator's menu does, so the network library is unloaded.
env ${NET_TEST_INSERT:+"DYLD_INSERT_LIBRARIES=$NET_TEST_INSERT"} LC_ALL=C TZ=UTC "$BIN" -ApplePersistenceIgnoreState YES \
	-no-console YES -allowLuaExit NO -project "$W/app/main.lua" < /dev/null > "$W/app.log" 2>&1 & SIM=$!
PIDS="$PIDS $SIM"

t=0
until grep -q '^NETSYNC t16.exit-running ' "$W/app.log"; do
	sleep 0.5; t=$((t + 1))
	[ $t -lt 3600 ] || die "no NETSYNC t16.exit-running after 30 minutes: $W/app.log"
	kill -0 $SIM 2>/dev/null || die "the Simulator is gone: $W/app.log"
done
sleep 3
alive=$(kill -0 $SIM 2>/dev/null && echo true || echo false)
closed=$(grep -q 'Simulation Terminated' "$W/app.log" && echo true || echo false)
line=$(grep -m1 '^NETSYNC t16.exit-running ' "$W/app.log")
read -r _ _ running tmpdir <<< "$line"
left=$(find "$tmpdir" -maxdepth 1 -name 'download-*' | wc -l | tr -d ' ')
kill $SIM 2>/dev/null || true

# The sandbox of this run's project only: ~/Library/Application Support/Corona Simulator/app-<32 hex digits>.
box=${tmpdir%/tmp}
[[ $box =~ ^$HOME/Library/Application\ Support/Corona\ Simulator/app-[0-9A-F]{32}$ ]] && rm -rf "$box"

grep '^NETCASE ' "$W/app.log" | sed 's/^NETCASE //'
echo "t16.exit-running closed=$closed alive=$alive running=$running tmp=$left"
