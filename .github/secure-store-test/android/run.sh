#!/bin/bash
# Runs SecureStore against failures of the Android Keystore, on a device or emulator with API 26 or newer.
# usage: ANDROID_HOME=<sdk> run.sh <adb serial>
# Needs the SDK's newest build-tools and platform, and a JDK. Builds a small app from SecureStore.java alone, without the
# engine, installs it as com.example.securestorekeys, runs it and uninstalls it.
# Exit 0: passed. Exit 1: failed. Exit 2: could not run.
set -euo pipefail
trap 'echo "run.sh: could not run" >&2; exit 2' ERR
serial=$1
case_dir=$(cd "$(dirname "$0")" && pwd)
source_file=$case_dir/../../../platform/android/sdk/src/com/ansca/corona/storage/SecureStore.java
tools=$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)
platform=$(ls "$ANDROID_HOME"/platforms/android-*/android.jar | sort -V | tail -1)
adb=$ANDROID_HOME/platform-tools/adb
package=com.example.securestorekeys
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir "$work/classes"
javac -nowarn --release 8 -classpath "$platform" -d "$work/classes" "$case_dir/KeyErrors.java" "$source_file" 2> "$work/javac.txt" ||
	{ cat "$work/javac.txt" >&2; false; }
(cd "$work" && "$tools/d8" --min-api 23 --lib "$platform" --output . $(find classes -name '*.class'))
"$tools/aapt2" link -o "$work/app.apk" -I "$platform" --manifest "$case_dir/AndroidManifest.xml"
(cd "$work" && zip -q app.apk classes.dex)
"$tools/zipalign" 4 "$work/app.apk" "$work/aligned.apk"
keytool -genkeypair -keystore "$work/test.jks" -storepass android -alias test -dname CN=test -keyalg RSA 2> /dev/null
"$tools/apksigner" sign --ks "$work/test.jks" --ks-pass pass:android "$work/aligned.apk"

"$adb" -s "$serial" install -r "$work/aligned.apk" > /dev/null
"$adb" -s "$serial" shell am instrument -w $package/.KeyErrors | tr -d '\r' > "$work/output.txt"
"$adb" -s "$serial" uninstall $package > /dev/null
cat "$work/output.txt"
grep -q '^secure-store-keys: PASS$' "$work/output.txt" || exit 1
