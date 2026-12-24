#!/bin/bash
#
# Checks how the Mac Simulator is signed, notarized and packaged: build_dmg.sh, notarize.sh and signing.sh of bin/mac,
# platform/mac/build.sh, and build_dmg.sh and build_native.sh of tools/GHAction.
# Run it by hand on a Mac with Xcode's command line tools: .github/scripts/mac-signing-test.sh
#
# It needs no certificate, network or keychain: the scripts run on a copy in a temporary folder, with a tiny app and
# stand-ins for codesign, security, xcodebuild, xcrun and appdmg. It stops with exit 1 at the first wrong result.

CHECKOUT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)" && WORK="$(cd "$WORK" && pwd -P)" || exit 1
trap 'hdiutil detach -quiet "$WORK/volume" 2>/dev/null; rm -rf "${WORK:?}"' EXIT
trap 'exit 1' INT TERM HUP

TOOLS="$WORK/tools" TEMPLATE="$WORK/template" TREE="$WORK/tree" OPENED="$WORK/opened"
DMG="$TREE/output/Corona-2026.9999.dmg"
export WORK CALLS="$WORK/calls" PATH="$TOOLS:/usr/bin:/bin:/usr/sbin:/sbin"

CORONA_LABS="Developer ID Application: Corona Labs Inc"
OTHER="Developer ID Application: Someone Else (ABCDE12345)"
AD_HOC="WARNING: SIGNED AD HOC. This build is not for distribution: it cannot be notarized."

tool() { { echo '#!/bin/bash'; cat; } > "$TOOLS/$1"; chmod +x "$TOOLS/$1"; }

make_tools() {
	mkdir "$TOOLS"
	tool java < /dev/null
	tool cdhash <<-'END'
		codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'
	END
	tool security <<-'END'
		echo "security $*" >> "$CALLS"
		[ "$1" != find-identity ] || echo "  1) 0123456789 \"$CERTIFICATE\""
	END
	# Signs ad hoc in place of the certificate, which has to be the one in $CERTIFICATE
	tool codesign <<-'END'
		call=codesign real=() files=()
		while [ $# -gt 0 ]
		do
			case "$1" in
				--sign) identity="$2"; call+=" --sign [$2]"; real+=(--sign -); shift 2; continue ;;
				--timestamp) call+=" $1"; shift; continue ;;
				./*|*.dmg) files+=("${1##*/}") ;;
				*) call+=" ${1##*/}" ;;
			esac
			real+=("$1")
			shift
		done
		[ -z "$identity" ] || echo "$call $(printf '%s\n' "${files[@]}" | sort | paste -sd , -)" >> "$CALLS"
		[ "${identity:--}" = - ] || [[ "$CERTIFICATE" == "$identity"* ]] || { echo "$identity: no identity found"; exit 1; }
		exec /usr/bin/codesign "${real[@]}"
	END
	tool xcodebuild <<-'END'
		[ "$1" != -version ] || exit 0
		echo "xcodebuild [${S2D_SIGN_IDENTITY-unset}] [${XCODE_XCCONFIG_FILE-unset}]" $(env | grep ^APPLE_) >> "$CALLS"
		[ -z "$BUILD_FAILS" ] || { echo "** BUILD FAILED **"; exit 65; }
		echo "** BUILD SUCCEEDED **"
	END
	# A ticket is the hash of the signature that was submitted; stapler needs the one of the signature it finds
	tool xcrun <<-'END'
		file="${*: -1}"
		[ "$1" = SetFile ] || echo "$1 ${file##*/}" >> "$CALLS"
		case "$1" in
			notarytool)
				[ -z "$APPLE_REFUSES" ] && [ "$(cat "$4")" == $'secret-key\nsecret-end' ] || exit 1
				[[ "$file" != *.zip ]] || { ditto -x -k "$file" "$WORK/submitted"; file="$(echo "$WORK"/submitted/*.app)"; }
				cdhash "$file" >> "$WORK/tickets" ;;
			stapler)
				grep -qx "$(cdhash "$file")" "$WORK/tickets" || { echo "no ticket for the signature of $file"; exit 65; }
				[ ! -d "$file" ] || cdhash "$file" > "$file/Contents/CodeResources" ;;
		esac
	END
	tool appdmg <<-'END'
		echo appdmg $(env | grep ^APPLE_) >> "$CALLS"
		folder="$(sed -n 's/.*"type": "file", "path": "\(.*\)".*/\1/p' "$1")"
		hdiutil makehybrid -quiet -hfs -o "$2" "$(dirname "$1")/$folder"
	END
}

make_app() { # path
	local name="$(basename "$1" .app)"
	mkdir -p "$1/Contents/"{MacOS,Frameworks,Resources}
	cp "$WORK/program" "$1/Contents/MacOS/$name"
	cp "$WORK/library" "$1/Contents/Frameworks/$name.dylib"
	echo "<plist><dict><key>CFBundleExecutable</key><string>$name</string></dict></plist>" > "$1/Contents/Info.plist"
}

# The scripts under test, plus the smallest version of each file they package
make_template() {
	local release=platform/mac/build/Release
	local libs=platform/android/sdk/build/intermediates/merged_native_libs/release/mergeReleaseNativeLibs/out/lib
	echo 'int main(void) { return 0; }' | cc -x c - -o "$WORK/program" || exit 1
	cc -dynamiclib -x c /dev/null -o "$WORK/library" || exit 1

	mkdir "$TEMPLATE" && cd "$TEMPLATE" || exit 1
	mkdir -p bin/mac docs/SampleCode Native sdk/dmg subrepos/enterprise tools/GHAction CoronaEnterprise "$libs" "$release"
	mkdir -p platform/{iphone/Images.xcassets,tvos,android/resources,resources/icons}
	cp -p "$CHECKOUT"/bin/mac/{build_dmg.sh,notarize.sh,signing.sh,signing.xcconfig} bin/mac/ || exit 1
	cp -p "$CHECKOUT"/platform/mac/{build.sh,CoronaSimulator.entitlements} platform/mac/ || exit 1
	cp -p "$CHECKOUT"/tools/GHAction/{build_dmg.sh,build_native.sh} tools/GHAction/ || exit 1
	cp -p "$CHECKOUT"/sdk/dmg/appdmg.json sdk/dmg/ || exit 1

	touch "bin/mac/Corona Terminal" CoronaEnterprise/README docs/SampleCode/main.lua "$libs/test.so"
	touch sdk/dmg/{BG.png,BG@2x.png,"Setup Corona.icns"} platform/resources/icons/{CoronaSDK-DMG-DS_Store,Documentation.html}
	touch platform/{iphone,tvos}/test.mobileprovision platform/android/resources/debug.keystore
	tar -czf Native/CoronaNative.tar.gz CoronaEnterprise
	printf '#!/bin/bash\nxcodebuild\nmkdir build\ntouch build/CoronaEnterprise.tgz\n' > subrepos/enterprise/build.sh
	printf '#!/bin/bash\n' > bin/mac/seticon
	chmod +x subrepos/enterprise/build.sh bin/mac/seticon

	make_app "sdk/dmg/Setup Corona Native.app"
	make_app "sdk/dmg/Setup Corona Enterprise.app"
	make_app "$WORK/zipped/template.app"
	make_app "$release/Corona Simulator.app"
	ditto -c -k "$WORK/zipped" "$release/Corona Simulator.app/Contents/Resources/OSXAppTemplate.zip"
	cp "$WORK/program" "$release/debugger"
	ln -s "../../$release/Corona Simulator.app" "../../$release/debugger" bin/mac/
}

fail() { # what, expected, came
	printf 'FAIL: %s: %s: expected "%s", came "%s"\nLast lines of its output:\n' "$CASE" "$1" "$2" "$3"
	tail -5 "$WORK/output"
	exit 1
}

expect() { [ "$2" == "$3" ] || fail "$@"; } # what, expected, came
expect_output() { grep -qF -- "$1" "$WORK/output" || fail "output" "$1" "no such line"; }
expect_call() { grep -qxF -- "$1" "$CALLS" || fail "calls" "$1" "$(cat "$CALLS")"; }
expect_no_call() { expect "calls to $1" "" "$(grep "^$1" "$CALLS")"; }

run() { # expected exit code, name of the case, [VARIABLE=value ...] command
	local expected="$1"; CASE="$2"; shift 2
	echo "$CASE"
	rm -rf "${WORK:?}"/{tree,opened,submitted,tickets,github_output}
	: > "$CALLS"
	cp -Rc "$TEMPLATE" "$TREE" && cd "$TREE" || exit 1
	env -i PATH="$PATH" HOME="$WORK/home" WORK="$WORK" CALLS="$CALLS" "$@" > "$WORK/output" 2>&1
	expect "exit code" "$expected" $?
	expect "places that show Apple's key" "" "$(grep -h secret- "$CALLS" "$WORK/output")"
}

open_dmg() {
	mkdir -p "$WORK/volume"
	hdiutil attach -quiet -nobrowse -readonly -mountpoint "$WORK/volume" "$DMG" || fail "DMG" "one that opens" "an error"
	ditto --norsrc --noextattr "$WORK/volume" "$OPENED"
	hdiutil detach -quiet "$WORK/volume" || hdiutil detach -quiet -force "$WORK/volume"
}

app_state() { # path
	local ticket="$1/Contents/CodeResources"
	codesign --verify --deep --strict "$1" || { echo "a broken signature"; return; }
	[ -f "$ticket" ] || { echo signed; return; }
	[ "$(cat "$ticket")" == "$(cdhash "$1")" ] && echo stapled || echo "the ticket of another signature"
}

expect_dmg() { # none, signed or stapled
	local came=none
	[ ! -f "$DMG" ] || { open_dmg; came="$(app_state "$OPENED/Corona Simulator.app")"; }
	expect "app in the DMG" "$1" "$came"
}

expect_ad_hoc() {
	expect "ad hoc warnings" 2 "$(grep -cxF "$AD_HOC" "$WORK/output")"
	expect_call "xcodebuild [-] [$TREE/bin/mac/signing.xcconfig]"
	expect_no_call notarytool
	expect_dmg signed
}

refused() { # name of the case, message, [VARIABLE=value ...] command
	local name="$1" message="$2"; shift 2
	run 1 "$name" "$@"
	expect_output "$message"
	expect_no_call xcodebuild
	expect_dmg none
}

checksum() { tar -cf - -C "$1" . | shasum; }

make_tools
make_template

BUILD=(bin/mac/build_dmg.sh -d -b 2026.9999 -e Native/CoronaNative.tar.gz "$TREE" "$TREE/docs")
RELEASE=(bin/mac/build_dmg.sh -r "${BUILD[@]:1}")
PACKAGE=(bin/mac/build_dmg.sh -d -b 2026.9999 -a)
APPLE=(APPLE_ISSUER=secret-issuer APPLE_KEY_ID=secret-id APPLE_KEY=$'secret-key\nsecret-end')
WORKFLOW=(YEAR=2026 BUILD_NUMBER=9999 GITHUB_OUTPUT="$WORK/github_output")
WITH_CERTIFICATE=(CERTIFICATE="$CORONA_LABS" CERT_PASSWORD=x)

run 0 "nothing set, no certificate" RELEASE=x "${BUILD[@]}"
expect_call "security find-identity -p codesigning"
expect_ad_hoc
expect "last line" "$AD_HOC" "$(tail -1 "$WORK/output")"
mv "$OPENED" "$WORK/folder"

run 0 "nothing set, Corona Labs' certificate" CERTIFICATE="$CORONA_LABS" S2D_SIGN_IDENTITY= "${BUILD[@]}"
expect_call "security find-identity -p codesigning"
expect_call "xcodebuild [] [unset]"
expect_output "Signing as '$CORONA_LABS'"
expect_output "WARNING: NOT NOTARIZED"
expect_dmg signed

run 0 "a chosen certificate, Apple's key" CERTIFICATE="$OTHER" S2D_SIGN_IDENTITY="$OTHER" "${APPLE[@]}" "${BUILD[@]}"
expect_no_call security
expect_call "xcodebuild [$OTHER] [$TREE/bin/mac/signing.xcconfig]"
expect_output "Signing as '$OTHER'"
expect_dmg stapled

run 0 "ad hoc by choice" CERTIFICATE="$CORONA_LABS" S2D_SIGN_IDENTITY=- "${APPLE[@]}" "${BUILD[@]}"
expect_no_call security
expect_ad_hoc

run 0 "release, Corona Labs' certificate" CERTIFICATE="$CORONA_LABS" "${RELEASE[@]}"
expect_no_call security
expect_dmg signed

MISSING="ERROR: cannot sign as"
refused "a chosen certificate this Mac does not have" "$MISSING '$OTHER'" CERTIFICATE="$CORONA_LABS" S2D_SIGN_IDENTITY="$OTHER" "${BUILD[@]}"
refused "release, no certificate" "$MISSING '$CORONA_LABS'" "${RELEASE[@]}"
expect_no_call security
refused "release, ad hoc by choice" "ERROR: a release cannot be signed ad hoc" S2D_SIGN_IDENTITY=- "${RELEASE[@]}"

run 0 "the caller's own Xcode settings" S2D_SIGN_IDENTITY=- XCODE_XCCONFIG_FILE=/mine.xcconfig "${BUILD[@]}"
expect_call "xcodebuild [-] [/mine.xcconfig]"

run 22 "a failed Xcode build, with an older app in place" S2D_SIGN_IDENTITY=- BUILD_FAILS=1 "${BUILD[@]}"
expect_dmg none

run 1 "Apple refuses the app" CERTIFICATE="$CORONA_LABS" APPLE_REFUSES=1 "${APPLE[@]}" "${BUILD[@]}"
expect_dmg none

# What the workflow's build runs with Corona Labs' certificate
SIGN="codesign --timestamp --deep --force --options runtime --strict --sign [$CORONA_LABS]"
SIGN_PROGRAMS="$SIGN --entitlements CoronaSimulator.entitlements"
SETUP="Setup Corona Enterprise,Setup Corona Enterprise.app,Setup Corona Native,Setup Corona Native.app"
WORKFLOW_CALLS="security delete-keychain build.keychain
security create-keychain -p Password123 build.keychain
security default-keychain -s build.keychain
security import $TREE/tools/GHAction/Certificates.p12 -A -P x
security unlock-keychain -p Password123 build.keychain
security set-keychain-settings build.keychain
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k Password123 build.keychain
xcodebuild [unset] [unset]
$SIGN template.dylib
$SIGN_PROGRAMS template,template.app
$SIGN Corona Simulator.dylib,Setup Corona Enterprise.dylib,Setup Corona Native.dylib
$SIGN_PROGRAMS Corona Simulator,Corona Simulator.app,$SETUP,debugger
appdmg
$SIGN Corona-2026.9999.dmg
security default-keychain -s login.keychain
security delete-keychain build.keychain"

run 0 "workflow, certificate" "${WORKFLOW[@]}" "${WITH_CERTIFICATE[@]}" tools/GHAction/build_dmg.sh
expect "calls, without the early try" "$WORKFLOW_CALLS" "$(grep -v '^codesign --force --sign .* tmp\.' "$CALLS")"
expect_dmg signed

run 0 "workflow, certificate, Apple's key" "${WORKFLOW[@]}" "${WITH_CERTIFICATE[@]}" "${APPLE[@]}" tools/GHAction/build_dmg.sh
expect_dmg stapled

run 0 "workflow, Apple refuses the app" "${WORKFLOW[@]}" "${WITH_CERTIFICATE[@]}" "${APPLE[@]}" APPLE_REFUSES=1 tools/GHAction/build_dmg.sh
expect "step output" "NOTARIZATION_FAILED=true" "$(cat "$WORK/github_output")"
expect_dmg signed

run 0 "workflow, no certificate" "${WORKFLOW[@]}" tools/GHAction/build_dmg.sh
expect_ad_hoc

refused "workflow, tag, no certificate" "$MISSING '$CORONA_LABS'" "${WORKFLOW[@]}" GITHUB_REF=refs/tags/9999 tools/GHAction/build_dmg.sh

BEFORE="$(checksum "$WORK/folder")"
run 0 "sign a built folder, with Apple's key" CERTIFICATE="$OTHER" S2D_SIGN_IDENTITY="$OTHER" "${APPLE[@]}" "${PACKAGE[@]}" "$WORK/folder" "$TREE"
expect_no_call xcodebuild
expect_dmg stapled
expect "folder given" "$BEFORE" "$(checksum "$WORK/folder")"
cp "$DMG" "$WORK/finished.dmg"

run 0 "notarize a finished DMG" "${APPLE[@]}" bin/mac/notarize.sh "$WORK/finished.dmg"
expect "calls" "notarytool finished.dmg stapler finished.dmg" "$(paste -sd ' ' "$CALLS")"

refused "a built folder without the app" "USAGE:" S2D_SIGN_IDENTITY=- "${PACKAGE[@]}" "$WORK" "$TREE"

DELETED="$(date +Corona.%Y.%m.%d)"
mkdir "$TEMPLATE/$DELETED" && cp -R "$WORK/folder" "$TEMPLATE/$DELETED/folder" && ln -s "$TREE/$DELETED/folder" "$WORK/link"
cp -R "$WORK/folder/Corona Simulator.app" "$TEMPLATE/"
mkdir -p "$TEMPLATE/$DELETED/other" "$WORK/links/folder" && ln -s "$TREE/$DELETED/other" "$WORK/links/link"
for folder in "$TREE/$DELETED/folder" "$TREE/$(echo "$DELETED" | tr C c)/folder" "$WORK/link" "$WORK/links/link/../folder" "$TREE"
do
	run 1 "a built folder inside the deleted one, or around it: ${folder#$WORK/}" S2D_SIGN_IDENTITY=- "${PACKAGE[@]}" "$folder" "$TREE"
	expect "folder to delete" "folder other" "$(ls "$TREE/$DELETED" | paste -sd " " -)"
	expect_dmg none
done
expect_output "is inside the folder this script deletes, or holds it"

if [ -d "$WORK/TEMPLATE" ] # not on a case-sensitive disk
then
	mv "$TEMPLATE/$DELETED" "$TEMPLATE/x" && mv "$TEMPLATE/x" "$TEMPLATE/$(echo "$DELETED" | tr C c)"
	run 1 "a built folder inside the deleted one, whose name on disk is in lower case" S2D_SIGN_IDENTITY=- "${PACKAGE[@]}" "$TREE/$DELETED/folder" "$TREE"
	expect "folder to delete" "folder other" "$(ls "$TREE/$DELETED" | paste -sd " " -)"
fi

rm -r "${TEMPLATE:?}/$DELETED" && ln -s "$WORK" "$TEMPLATE/$DELETED"
run 0 "a built folder given through a link with the deleted folder's name" S2D_SIGN_IDENTITY=- "${PACKAGE[@]}" "$TREE/$DELETED/folder" "$TREE"
expect "folder given" "$BEFORE" "$(checksum "$WORK/folder")"
rm "$TEMPLATE/$DELETED"

mkdir "$WORK/linked" "$WORK/holds" && cp -R "$WORK/folder/" "$WORK/holds"
ln -s "$WORK/folder/Corona Simulator.app" "$WORK/linked/" && ln -s "$WORK/folder/Corona Simulator.app" "$WORK/holds/Other.app"
refused "a built folder whose app is a link" "USAGE:" S2D_SIGN_IDENTITY=- "${PACKAGE[@]}" "$WORK/linked" "$TREE"
run 0 "a built folder that holds a link to another app" CERTIFICATE="$OTHER" S2D_SIGN_IDENTITY="$OTHER" "${PACKAGE[@]}" "$WORK/holds" "$TREE"
expect "the app the link names" "$BEFORE" "$(checksum "$WORK/folder")"

run 0 "native build, certificate" "${WITH_CERTIFICATE[@]}" tools/GHAction/build_native.sh
expect_output "Signing as '$CORONA_LABS'"
expect_call "xcodebuild [unset] [unset]"

run 0 "native build, no certificate" RELEASE=x tools/GHAction/build_native.sh
expect_output "$AD_HOC"
expect_call "xcodebuild [-] [$TREE/bin/mac/signing.xcconfig]"

refused "native build, a certificate that cannot sign" "$MISSING '$CORONA_LABS'" CERTIFICATE="$OTHER" CERT_PASSWORD=x tools/GHAction/build_native.sh
expect "last calls" "security default-keychain -s login.keychain,security delete-keychain build.keychain" "$(tail -2 "$CALLS" | paste -sd , -)"

refused "native build, tag, no certificate" "$MISSING '$CORONA_LABS'" GITHUB_REF=refs/tags/9999 tools/GHAction/build_native.sh

echo "All cases passed"
