#!/bin/bash
# Test app for network.request, network.download, network.upload and network.cancel on Android.
# No CI job runs it: it needs an Android emulator where `adb root` works, and an APK packed with the engine under test.
#
#   run.sh prepare          makes a throwaway test certificate authority and a copy of this app that trusts it, in
#                           $NET_TEST_DIR (default $TMPDIR/network-android). Pack $NET_TEST_DIR/app with the engine
#                           under test as com.example.networktest.
#   run.sh <serial> <apk>   installs the APK on that emulator, starts server.js and runs every case. Prints one line
#                           per case, "<case> <fields>", so that the lines of two engines compare row by row.
#
# Started by hand, with no computer, the app runs its phone mode instead: GETs to a public HTTP/3 host and two
# failures, each with its status line or error and the client's gate, on the screen.
#
# Needs node, openssl 3.4 or later and adb. Device ports reach server.js through adb reverse (port 443 needs adb root); the
# pinned origin is the emulator's 10.0.2.2. The certificates stay in $NET_TEST_DIR and are never committed.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
DIR=${NET_TEST_DIR:-${TMPDIR:-/tmp}/network-android}
PKG=com.example.networktest
ACT=$PKG/com.ansca.corona.CoronaActivity
REVERSE="443:19443 9446:19446 9444:19444 9447:19447 9080:19080"

die() { echo "run.sh: $*" >&2; exit 1; }

prepare() {
	local c=$DIR/certs res=$DIR/app/AndroidResources/res
	openssl version 2>/dev/null | awk '{ split($2, v, "."); ok = $1 == "OpenSSL" && (v[1] > 3 || v[1] == 3 && v[2] >= 4) }
		END { exit !ok }' || die "openssl 3.4 or later needed for the expired certificate, found: $(openssl version 2>&1)"
	rm -rf "$DIR/certs" "$DIR/app"; mkdir -p "$c" "$res/xml" "$res/raw"
	for ca in test other pin; do
		openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=network test $ca" -keyout "$c/$ca-ca.key" \
			-out "$c/$ca-ca.crt" -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign 2>/dev/null
	done
	printf 'subjectAltName=DNS:localhost,IP:127.0.0.1,IP:10.0.2.2\nbasicConstraints=CA:FALSE\n' > "$c/leaf.ext"
	printf 'subjectAltName=DNS:other.example\nbasicConstraints=CA:FALSE\n' > "$c/otherhost.ext"
	# <ca>:<leaf>:<extensions>[:<validity>]; the pin authority is trusted but not pinned, the expired leaf ended in 2020.
	for row in test:leaf:leaf other:untrusted:leaf pin:pinned:leaf test:otherhost:otherhost \
		"test:expired:leaf:-not_before 20200101000000Z -not_after 20200102000000Z"; do
		local ca leaf ext dates
		IFS=: read -r ca leaf ext dates <<< "$row"
		openssl req -newkey rsa:2048 -nodes -subj /CN=localhost -keyout "$c/$leaf.key" -out "$c/$leaf.csr" 2>/dev/null
		openssl x509 -req ${dates:--days 30} -in "$c/$leaf.csr" -CA "$c/$ca-ca.crt" -CAkey "$c/$ca-ca.key" -CAcreateserial \
			-extfile "$c/$ext.ext" -out "$c/$leaf.crt" 2>/dev/null
	done
	local pin
	pin=$(openssl x509 -in "$c/test-ca.crt" -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64)
	cp "$HERE/main.lua" "$HERE/build.settings" "$DIR/app/"
	cp "$c/test-ca.crt" "$res/raw/test_ca.crt"
	cp "$c/pin-ca.crt" "$res/raw/pin_ca.crt"
	# Replaces the engine's file: test and pin authorities trusted, localhost pinned to the test one, 10.0.2.2 to no key.
	sed "s|@PIN@|$pin|" > "$res/xml/network_security_config.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<network-security-config>
    <base-config>
        <trust-anchors>
            <certificates src="@raw/test_ca"/>
            <certificates src="@raw/pin_ca"/>
            <certificates src="system"/>
        </trust-anchors>
    </base-config>
    <domain-config cleartextTrafficPermitted="true">
        <domain includeSubdomains="false">127.0.0.1</domain>
    </domain-config>
    <domain-config>
        <domain includeSubdomains="false">localhost</domain>
        <pin-set>
            <pin digest="SHA-256">@PIN@</pin>
        </pin-set>
    </domain-config>
    <domain-config>
        <domain includeSubdomains="false">10.0.2.2</domain>
        <pin-set>
            <pin digest="SHA-256">AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=</pin>
        </pin-set>
    </domain-config>
</network-security-config>
XML
	echo "pack $DIR/app as $PKG"
}

if [ "${1:-}" = prepare ]; then prepare; exit 0; fi
[ $# -eq 2 ] || die "usage: run.sh prepare | run.sh <serial> <apk>"
SERIAL=$1 APK=$2
[ -f "$DIR/certs/leaf.crt" ] || die "no certificates in $DIR: run.sh prepare, then pack that app"
[ -f "$APK" ] || die "no APK $APK"
command -v node >/dev/null || die "node not found"

a() { adb -s "$SERIAL" "$@"; }
W=$DIR/run-$SERIAL; rm -rf "$W"; mkdir -p "$W"
PIDS=""

# While port 443 is muted (-I), the device does not hear that the server closed a connection; -D ends it.
mute443() { local x; for x in iptables ip6tables; do a shell $x "$1" INPUT -i lo -p tcp --sport 443 -j DROP >/dev/null 2>&1 || true; done; }

cleanup() {
	for p in $PIDS; do kill "$p" 2>/dev/null || true; done
	mute443 -D
	for r in $REVERSE; do a reverse --remove "tcp:${r%%:*}" >/dev/null 2>&1 || true; done
}
trap cleanup EXIT

for p in 19443 19444 19445 19446 19447 19080; do
	! lsof -nP -iTCP:$p -sTCP:LISTEN >/dev/null || die "port $p is in use on this computer"
done
a root >/dev/null; sleep 2; a wait-for-device
[ "$(a shell id -u | tr -d '\r')" = 0 ] || die "adb root does not work on $SERIAL"
for r in $REVERSE; do a reverse "tcp:${r%%:*}" "tcp:${r##*:}" >/dev/null; done

node "$HERE/server.js" "$DIR/certs" > "$W/server.log" 2>&1 & PIDS="$PIDS $!"
for _ in $(seq 50); do grep -q ready "$W/server.log" && break; sleep 0.2; done
grep -q ready "$W/server.log" || die "server.js did not start: $W/server.log"

a install -r "$APK" >/dev/null
a shell am force-stop $PKG; a shell pm clear $PKG >/dev/null
since=$(a shell date "'+%m-%d %H:%M:%S.000'" | tr -d '\r')
# Not through a(): killing its subshell would leave adb running.
adb -s "$SERIAL" logcat -v raw -s Corona:I -T "$since" > "$W/app.log" 2>/dev/null & PIDS="$PIDS $!"
adb -s "$SERIAL" logcat -b crash -v brief -T "$since" > "$W/crash.log" 2>/dev/null & PIDS="$PIDS $!"

start() { a shell am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -f 0x10200000 -n $ACT --es exit 1 "$@" >/dev/null; }
resume() { a shell am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -f 0x10200000 -n $ACT >/dev/null 2>&1; }
count() { tr -d '\r' < "$W/app.log" | grep -c "^$1" || true; }
home() { a shell input keyevent KEYCODE_HOME; }

# kill -3 makes the runtime write its JNI reference count into a new trace in /data/anr.
globals() {
	local pid old new
	pid=$(a shell pidof $PKG | tr -d '\r')
	old=$(a shell ls -t /data/anr | head -1 | tr -d '\r')
	a shell kill -3 "$pid"
	for _ in $(seq 20); do
		sleep 0.5; new=$(a shell ls -t /data/anr | head -1 | tr -d '\r')
		[ -n "$new" ] && [ "$new" != "$old" ] && a shell grep -q globals= "/data/anr/$new" && break
	done
	a shell grep -m1 -o 'globals=[0-9]*' "/data/anr/$new" | tr -d '\r' | cut -d= -f2
}

frozen() {
	home; sleep 1
	if a shell am freeze --sticky $PKG >/dev/null 2>&1; then sleep 3; a shell am unfreeze --sticky $PKG >/dev/null; echo yes
	else echo unsupported; fi
}

act() {
	case $1 in
		*.before|*.after) echo "$1 $(globals)" >> "$W/sync.txt" ;;
		t14.mute) mute443 -I ;;
		t14.unmute) mute443 -D ;;
		t10.away-2s) home; sleep 2; resume ;;
		t10.away-past-timeout) home; sleep 5; resume ;;
		t10.frozen) echo "$1 $(frozen)" >> "$W/sync.txt"; resume ;;
	esac
}

# Runs until the app prints NETDONE n times, acting on each sync point once.
SEEN=0
follow() {
	local done=$1 t=0 line first="" now
	while [ "$(count NETDONE)" -lt "$done" ]; do
		sleep 0.5; t=$((t + 1))
		[ $t -lt 2400 ] || die "no NETDONE after 20 minutes: $W/app.log"
		now=$(pid); [ -n "$now" ] || die "the app is gone: $W/crash.log"
		first=${first:-$now}
		[ "$now" = "$first" ] || die "the system ended the app and it started again (am_kill in logcat -b events): $W/app.log"
		while [ "$(count NETSYNC)" -gt "$SEEN" ]; do
			SEEN=$((SEEN + 1))
			line=$(tr -d '\r' < "$W/app.log" | grep '^NETSYNC ' | sed -n "${SEEN}p")
			act "${line#NETSYNC }"
		done
	done
}

pid() { a shell pidof $PKG | tr -d '\r'; }
waitgone() { for _ in $(seq 20); do a shell dumpsys activity activities | grep -q "$ACT" || return 0; sleep 0.5; done; }

start; follow 1; pids=$(pid); waitgone

# Relaunch three times in the same process, each runtime exiting while its request runs, then once more for the last case.
for k in 1 2 3; do
	start --es mode relaunch
	for _ in $(seq 40); do [ "$(count 'NETSYNC t10.relaunch$')" -ge $k ] && break; sleep 0.5; done
	pids="$pids $(pid)"; waitgone
done
relaunches=$(count 'NETSYNC t10.relaunch$')
start --es mode relaunch-end; follow 2; pids="$pids $(pid)"
sleep 4

{
	echo "relaunches $relaunches"
	echo "late-events $(count 'NETSYNC t10.relaunch.event')"
	echo "crashes $(grep -c "$PKG" "$W/crash.log" || true)"
	echo "processes $(echo $pids | tr ' ' '\n' | sort -u | grep -c .)"
} >> "$W/sync.txt"
tr -d '\r' < "$W/app.log" | grep '^NETCASE ' | sed 's/^NETCASE //' | awk -v f="$W/sync.txt" '
	BEGIN { while ((getline l < f) > 0) { split(l, x, " "); v[x[1]] = x[2] } }
	$1 ~ /^t7\./ { $0 = $0 " refs=" (v[$1 ".after"] - v[$1 ".before"]) }
	$1 == "t10.frozen" { $0 = $0 " freeze=" v["t10.frozen"] }
	$1 == "t10.relaunch-3" { $0 = $0 " relaunches=" v["relaunches"] " late-events=" v["late-events"] " crashes=" v["crashes"] " processes=" v["processes"] }
	{ print }'
