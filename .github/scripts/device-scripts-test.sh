#!/bin/bash
#
# Checks the scripts the Mac Simulator uses to send an app to a device and to show its output, with stand-ins for
# devicectl, xcrun, defaults, adb and aapt.  It needs no device, no Xcode and no Android SDK.
# usage: device-scripts-test.sh [folder with the scripts]

RES="$(cd "${1:-$(dirname "$0")/../../platform/resources}" && pwd)" || exit 1
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/xcode" "$TMP/My App.app"
export CALLS="$TMP/calls" DEVICES="$TMP/devices.json"
unset ANDROID_HOME

stand_in() { mkdir -p "$(dirname "$1")"; cat > "$1"; chmod +x "$1"; }

stand_in "$TMP/bin/xcrun" <<'EOF'
#!/bin/bash
[ -n "$DEVICECTL_STAND_IN" ] && echo "$DEVICECTL_STAND_IN"
EOF
stand_in "$TMP/bin/defaults" <<'EOF'
#!/bin/bash
[ "$3" == sendToAllDevices ] && echo "${ALL_DEVICES:-0}" || exit 1
EOF
stand_in "$TMP/xcode/devicectl" <<'EOF'
#!/bin/bash
echo "devicectl $*" >> "$CALLS"
while [ $# -gt 0 ]; do [ "$1" == --json-output ] && JSON="$2"; [ "$1" == launch ] && LAUNCH=1; [ "$1" == install ] && INSTALL=1; [ "$1" == lockState ] && LOCK=1; shift; done
if [ -n "$LOCK" ]; then echo '{"result":{"passcodeRequired":false}}' > "$JSON"
elif [ -n "$INSTALL" ]; then [ -z "$INSTALL_FAILS" ] || { echo "ERROR: The operation couldn't be completed."; exit 1; }
elif [ -n "$LAUNCH" ]; then echo "hello from the app"
elif [ -f "$DEVICES" ]; then cp "$DEVICES" "$JSON"; fi
EOF
for SDK in "$TMP/home/Library/Application Support/Corona/Android Build/sdk" "$TMP/other-sdk"; do
	stand_in "$SDK/platform-tools/adb" <<'EOF'
#!/bin/bash
echo "$0 $*" >> "$CALLS"
case "$*" in
	devices) printf 'List of devices attached\nSERIAL1\tdevice\n' ;;
	*version.sdk) echo 34 ;;
	*product.model) echo Phone ;;
	*" install "*) echo Success ;;
	*logcat\ -v*) echo "hello from the app" ;;
esac
EOF
	stand_in "$SDK/build-tools/35.0.0/aapt" <<'EOF'
#!/bin/bash
printf "package: name='com.example.app' versionCode='1' versionName='1.0' platformBuildVersionName='16' platformBuildVersionCode='36' compileSdkVersion='36' compileSdkVersionCodename='16'\napplication-label:'My App'\n"
EOF
done
echo '{"CFBundleName": "My App", "CFBundleIdentifier": "com.example.app"}' | plutil -convert xml1 -o "$TMP/My App.app/Info.plist" -
echo apk > "$TMP/app.apk"

# device <id> <name> <platform> <transport> <tunnel state> <pairing state> <only MobileDevice supports it> <reality>
device() {
	printf '{"identifier":"%s","deviceProperties":{"name":"%s"},"hardwareProperties":{"platform":"%s","reality":"%s"},"connectionProperties":{"transportType":"%s","tunnelState":"%s","pairingState":"%s","isMobileDeviceOnly":%s}}' \
		"$1" "$2" "$3" "${8:-physical}" "$4" "$5" "$6" "${7:-false}"
}
devices() { local IFS=,; echo "{\"result\":{\"devices\":[$*]}}" > "$DEVICES"; }

# run <script> <args>: sets OUT and STATUS.  The log scripts end by stopping their process group so each gets its own
run() {
	: > "$CALLS"
	OUT="$(HOME="$RUN_HOME" PATH="$TMP/bin:$PATH" perl -e 'setpgrp; alarm 30; exec { $ARGV[0] } @ARGV' "$RES/$1" "${@:2}" 2>&1)"
	STATUS=$?
}
FAILED=0 COUNT=0
check() { # check <name> <condition...>
	COUNT=$((COUNT + 1))
	if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; printf '%s\n' "  exit $STATUS: $OUT"; FAILED=1; fi
}
says() { [[ "$OUT" == *"$1"* ]]; }
called() { grep -qF -- "$1" "$CALLS"; }
NO_DEVICES="ERROR: no devices detected.  Xcode 15 or later and a device on iOS or tvOS 17 or later are needed (connect the device with a USB cable, or pair it in Xcode's Devices and Simulators window to use it over the network)"
refused() { [ "$STATUS" == 1 ] && [ "$OUT" == "$NO_DEVICES" ] && ! called " install " && ! called " launch "; }
RUN_HOME="$TMP/home"

# iOS and tvOS
IPHONE="$(device ID1 'Ana’s iPhone' iOS wired connected paired)"
NETWORK="$(device ID2 'Second' iOS localNetwork disconnected paired)"
TV="$(device ID3 'Living room' tvOS localNetwork disconnected paired)"
for SCRIPT in ios_sendapp.sh ios_syslog.sh; do
	unset DEVICECTL_STAND_IN; devices "$IPHONE"
	run $SCRIPT "$TMP/My App.app" "iPhone OS"; check "$SCRIPT: Xcode without devicectl" refused
	export DEVICECTL_STAND_IN="$TMP/xcode/devicectl"
	devices; run $SCRIPT "$TMP/My App.app" "iPhone OS"; check "$SCRIPT: no device" refused
	devices "$(device A Old iOS wired unavailable paired)" "$(device B Older iOS wired connected paired true)" \
		"$(device C New iOS localNetwork disconnected unpaired)" "$(device D Sim iOS sameMachine connected paired false virtual)" "$TV"
	run $SCRIPT "$TMP/My App.app" "iPhone OS"; check "$SCRIPT: only devices it cannot use" refused
	rm "$DEVICES"; run $SCRIPT "$TMP/My App.app" "iPhone OS"; check "$SCRIPT: devicectl gives no list" refused
	devices "$IPHONE"; run $SCRIPT "$TMP/My App.app" "Apple TVOS"; check "$SCRIPT: tvOS app, only an iPhone" refused
done
installed() { [ "$STATUS" == 0 ] && says "Installing 'My App.app' on $1" && called "install app --quiet --timeout 300 --device $2 "; }
devices "$NETWORK" "$IPHONE"; run ios_sendapp.sh "$TMP/My App.app" "iPhone OS"; check "iPhone: the wired one is used" installed 'Ana’s iPhone' ID1
check "iPhone: only one device is used" eval '! called "--device ID2 "'
ALL_DEVICES=1 run ios_sendapp.sh "$TMP/My App.app" "iPhone OS"; check "iPhone: all devices" installed Second ID2
devices "$IPHONE" "$TV"; run ios_sendapp.sh "$TMP/My App.app" "Apple TVOS"; check "Apple TV" installed 'Living room' ID3
INSTALL_FAILS=1 run ios_sendapp.sh "$TMP/My App.app" "Apple TVOS"; check "a failed install shows devicectl's error" eval '[ $STATUS == 1 ] && says "ERROR: The operation" && ! says "Xcode 15"'
run ios_syslog.sh "$TMP/My App.app" "iPhone OS"; check "iPhone: the app's output is shown" says "[Device] hello from the app"

# Android
OWN="$TMP/home/Library/Application Support/Corona/Android Build/sdk"
sent() { [ "$STATUS" == 0 ] && says successfull && called "$1/platform-tools/adb -s SERIAL1 install -r "; }
run android_sendapp.sh -r "$TMP/app.apk"; check "Android: the Simulator's SDK" sent "$OWN"
check "Android: the app is started" called "am start -n com.example.app/com.ansca.corona.CoronaActivity"
export ANDROID_HOME="$TMP/other-sdk"
run android_sendapp.sh -r "$TMP/app.apk"; check "Android: the Simulator's SDK goes before ANDROID_HOME" sent "$OWN"
run android_syslog.sh; check "Android: output, the Simulator's SDK goes before ANDROID_HOME" called "$OWN/platform-tools/adb -s SERIAL1 logcat "
RUN_HOME="$TMP/empty"
run android_sendapp.sh -r "$TMP/app.apk"; check "Android: ANDROID_HOME" sent "$TMP/other-sdk"
run android_syslog.sh; check "Android: output with ANDROID_HOME" says "Phone: hello from the app"
rm -r "$TMP/other-sdk/build-tools"
run android_sendapp.sh -r "$TMP/app.apk"; check "Android: no aapt, installed but not started" eval 'sent "$TMP/other-sdk" && says "launched manually" && says "Installing the APK on Phone" && ! says "and running" && ! called "am start"'
rm -r "$TMP/other-sdk/platform-tools"
no_adb() { [ "$STATUS" == 1 ] && [ "$OUT" == "ERROR: cannot run '$1/platform-tools/adb' (the Android SDK Platform-Tools have to be installed there)" ]; }
run android_sendapp.sh -r "$TMP/app.apk"; check "Android: no adb in ANDROID_HOME" no_adb "$TMP/other-sdk"
unset ANDROID_HOME
run android_sendapp.sh -r "$TMP/app.apk"; check "Android: no SDK" no_adb "$TMP/empty/Library/Application Support/Corona/Android Build/sdk"
run android_syslog.sh; check "Android: output, no SDK" no_adb "$TMP/empty/Library/Application Support/Corona/Android Build/sdk"
RUN_HOME="$TMP/home"
run android_syslog.sh; check "Android: output" says "Phone: hello from the app"

echo "$COUNT checks"
exit $FAILED
