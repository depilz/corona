#!/usr/bin/env bash
# bundle-jdk: merge the two pinned Temurin JDK archives for macOS (arm64 and x64) into one universal home and pack it
# as the Simulator's bundled Java.
#
# Usage:
#
#     bundle-jdk.sh <output.tgz>
#                    fetch both archives with fetch-pinned.sh, start from the arm64 home, merge every Mach-O file
#                    with its x64 twin through `lipo -create`, remove jmods, lib/src.zip, man and lib/server/*.jsa
#                    (keeping legal), and write <output.tgz> holding jre/jdk/Contents/Home. On any failure
#                    <output.tgz> is left as it was.
#     bundle-jdk.sh selftest
#                    run every case against small archives made from /usr/bin/true's two halves (no network).
#
# PINS_MANIFEST is passed on to fetch-pinned.sh.
#
# Exit: 0 written (or every selftest case passed), 1 the two homes cannot be merged as they are (a file in one home
# only, an entry that is not a regular file, a Mach-O file whose twin is not one, a non-Mach-O file that differs
# outside the expected ones) or a hash did not match (or a selftest case failed), 2 cannot bundle: bad usage, a
# missing tool (lipo among them), an archive that does not unpack or is without one Contents/Home, a row
# fetch-pinned.sh cannot fetch; 3 a download failed.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
FETCH="$SCRIPT_DIR/fetch-pinned.sh"
ROWS="temurin-jdk-mac-aarch64 temurin-jdk-mac-x64"
REMOVED="jmods lib/src.zip man"
# These differ only in the build's architecture name and constants; the arm64 copy runs under both.
SAME_FOR_BOTH="release lib/modules"

die() {
	echo "bundle-jdk: $2" >&2
	exit "$1"
}

need_tools() {
	local tool
	for tool in lipo file tar cmp; do
		command -v "$tool" >/dev/null 2>&1 || die 2 "missing tool: $tool"
	done
}

# Print the one */Contents/Home folder under $1; exit 2 unless there is exactly one.
find_home() {
	local homes count
	homes="$(find "$1" -mindepth 3 -maxdepth 3 -type d -path '*/Contents/Home')"
	count="$(printf '%s' "$homes" | grep -c '' || true)"
	[ "$count" = 1 ] || die 2 "$(basename "$1"): expected one Contents/Home in the archive, found $count"
	printf '%s\n' "$homes"
}

# Fetch row $1 into $work and unpack it into its own empty folder $work/$1; print the folder's Contents/Home.
unpack() {
	local code=0
	bash "$FETCH" "$1" "$work/$1.tar.gz" >&2 || code=$?
	[ "$code" = 0 ] || exit "$code"
	# set -e is off inside the $(...) this runs in.
	mkdir "$work/$1" && tar -xzf "$work/$1.tar.gz" -C "$work/$1" || die 2 "$1: cannot unpack"
	rm -f "$work/$1.tar.gz"
	find_home "$work/$1"
}

slim() {
	local part
	for part in $REMOVED; do
		rm -rf "${1:?}/$part"
	done
	rm -f "$1"/lib/server/*.jsa
}

# Print every entry but folders under $1, relative and sorted.
entries() {
	(cd "$1" && find . ! -type d | sed 's|^\./||' | LC_ALL=C sort)
}

is_macho() {
	case "$(file -b "$1")" in
		Mach-O*) return 0 ;;
	esac
	return 1
}

same_for_both() {
	case " $SAME_FOR_BOTH " in
		*" $1 "*) return 0 ;;
	esac
	return 1
}

# Merge home $2 (x64) into home $1 (arm64) in place.
merge() {
	local arm="$1" x64="$2" only path merged
	only="$(LC_ALL=C comm -3 <(entries "$arm") <(entries "$x64"))"
	[ -z "$only" ] || die 1 "in one archive only:
$only"
	while IFS= read -r path; do
		[ -f "$arm/$path" ] && [ ! -L "$arm/$path" ] && [ -f "$x64/$path" ] && [ ! -L "$x64/$path" ] ||
			die 1 "$path: not a regular file"
		if is_macho "$arm/$path"; then
			is_macho "$x64/$path" || die 1 "$path: Mach-O in the arm64 archive only"
			merged="$arm/$path.lipo"
			lipo -create "$arm/$path" "$x64/$path" -output "$merged" || die 1 "$path: lipo cannot merge it"
			chmod "$(stat -f %Lp "$arm/$path")" "$merged"
			mv -f "$merged" "$arm/$path"
		elif is_macho "$x64/$path"; then
			die 1 "$path: Mach-O in the x64 archive only"
		elif ! cmp -s "$arm/$path" "$x64/$path" && ! same_for_both "$path"; then
			die 1 "$path: differs between the two archives"
		fi
	done <<<"$(entries "$arm")"
}

work=""
out_tmp=""

cleanup() {
	[ -z "$out_tmp" ] || rm -f "$out_tmp"
	[ -z "$work" ] || rm -rf "$work"
}

bundle() {
	local out="$1" arm x64 row homes=""
	need_tools
	[ -d "$(dirname "$out")" ] || die 2 "no output folder: $(dirname "$out")"
	work="$(mktemp -d)"
	trap cleanup EXIT
	trap 'exit 130' INT TERM HUP
	for row in $ROWS; do
		homes="$homes$(unpack "$row")
"
	done
	arm="$(sed -n 1p <<<"$homes")"
	x64="$(sed -n 2p <<<"$homes")"
	slim "$arm"
	slim "$x64"
	merge "$arm" "$x64"
	mkdir -p "$work/out/jre/jdk/Contents"
	mv "$arm" "$work/out/jre/jdk/Contents/Home"
	out_tmp="$(mktemp "$out.partial.XXXXXX")"
	tar -czf "$out_tmp" --no-mac-metadata -C "$work/out" jre
	mv -f "$out_tmp" "$out"
	out_tmp=""
	echo "bundle-jdk: wrote $out"
}

# ---------------------------------------------------------------- selftest

FAILED=""

result() {
	if [ "$2" = 0 ]; then
		echo "bundle-jdk selftest: ok: $1"
	else
		echo "bundle-jdk selftest: FAIL: $1"
		FAILED="$FAILED, $1"
	fi
}

# Make $1/jdk/Contents/Home for architecture $3, with Mach-O file $2 twice and every part the bundle removes or keeps.
make_home() {
	local home="$1/jdk/Contents/Home"
	mkdir -p "$home/bin" "$home/lib/server" "$home/jmods" "$home/man/man1" "$home/legal/java.base"
	cp "$2" "$home/bin/java"
	cp "$2" "$home/lib/libjli.dylib"
	printf 'OS_ARCH="%s"\n' "$3" >"$home/release"
	printf 'modules %s\n' "$3" >"$home/lib/modules"
	printf -- '-server KNOWN\n' >"$home/lib/jvm.cfg"
	printf 'cds\n' >"$home/lib/server/classes.jsa"
	printf 'src\n' >"$home/lib/src.zip"
	printf 'jmod\n' >"$home/jmods/java.base.jmod"
	printf 'man\n' >"$home/man/man1/java.1"
	printf 'licence\n' >"$home/legal/java.base/LICENSE"
	printf 'plist\n' >"$1/jdk/Contents/Info.plist"
}

# Pack homes $work/arm and $work/x64 and write a manifest of file:// rows for them, with hash $1 when given; with $2
# "cut", each archive ends inside a last file outside the home, so the homes themselves still unpack whole.
pack() {
	local side name
	for side in arm x64; do
		name="temurin-jdk-mac-aarch64"
		[ "$side" = arm ] || name="temurin-jdk-mac-x64"
		tar -czf "$work/$side.tar.gz" -C "$work/$side" .
		if [ "${2:-}" = cut ]; then
			head -c 65536 /dev/urandom >"$work/last"
			tar -czf "$work/$side.tar.gz" -C "$work/$side" . -C "$work" last
			head -c "$(($(stat -f %z "$work/$side.tar.gz") - 32768))" "$work/$side.tar.gz" >"$work/cut"
			mv -f "$work/cut" "$work/$side.tar.gz"
		fi
		echo "$name file sha256 ${1:-$(shasum -a 256 <"$work/$side.tar.gz" | cut -d' ' -f1)} file://$work/$side.tar.gz 1"
	done >"$work/manifest.txt"
}

# Rebuild both homes, apply the shell edit $1 to them, pack them (hash $2 and "cut" $4 as in pack), and run the bundle
# with PATH $3 when given; leave its exit code in $code.
run_case() {
	rm -rf "$work/arm" "$work/x64" "$work/out.tgz" "$work/list"
	make_home "$work/arm" "$work/half-arm64" aarch64
	make_home "$work/x64" "$work/half-x86_64" x86_64
	(cd "$work" && eval "$1")
	pack "${2:-}" "${4:-}"
	code=0
	PINS_MANIFEST="$work/manifest.txt" PATH="${3:-$PATH}" "$BASH" "$SCRIPT" "$work/out.tgz" >/dev/null 2>"$work/err" ||
		code=$?
	err="$(cat "$work/err")"
}

has() {
	grep -qx "$1" "$work/list"
}

selftest() {
	set +e
	need_tools
	work="$(mktemp -d)"
	trap 'rm -rf "$work"' EXIT
	lipo /usr/bin/true -thin arm64e -output "$work/half-arm64" || die 2 "cannot take arm64e from /usr/bin/true"
	lipo /usr/bin/true -thin x86_64 -output "$work/half-x86_64" || die 2 "cannot take x86_64 from /usr/bin/true"
	local h=jdk/Contents/Home

	run_case ":"
	tar -tzf "$work/out.tgz" >"$work/list" 2>/dev/null
	mkdir "$work/x" && tar -xzf "$work/out.tgz" -C "$work/x"
	local home="$work/x/jre/jdk/Contents/Home"
	[ "$code" = 0 ] && has "jre/jdk/Contents/Home/bin/java" && has "jre/jdk/Contents/Home/legal/java.base/LICENSE" &&
		! grep -qE '/(jmods|man)/|src\.zip|\.jsa|Info\.plist|/\._' "$work/list" &&
		[ "$(lipo -archs "$home/bin/java")" = "x86_64 arm64e" ] &&
		[ "$(lipo -archs "$home/lib/libjli.dylib")" = "x86_64 arm64e" ] && [ -x "$home/bin/java" ] &&
		grep -q aarch64 "$home/release" && [ -z "$(find "$work" -name 'out.tgz.partial.*')" ]
	result "two good archives give one universal home without jmods, src.zip, man and CDS files" $?

	run_case "rm x64/$h/lib/libjli.dylib"
	[ "$code" = 1 ] && [[ "$err" == *"lib/libjli.dylib"* ]] && [ ! -e "$work/out.tgz" ]
	result "a Mach-O file in one archive only exits 1 naming it" $?

	run_case "printf 'x\n' >x64/$h/lib/libjli.dylib"
	[ "$code" = 1 ] && [[ "$err" == *"lib/libjli.dylib: Mach-O in the arm64 archive only"* ]]
	result "a Mach-O file whose twin is not Mach-O exits 1" $?

	run_case "printf -- '-server IGNORE\n' >x64/$h/lib/jvm.cfg"
	[ "$code" = 1 ] && [[ "$err" == *"lib/jvm.cfg: differs"* ]]
	result "a non-Mach-O file that differs outside release and lib/modules exits 1" $?

	run_case "printf 'extra\n' >x64/$h/lib/extra.txt"
	[ "$code" = 1 ] && [[ "$err" == *"lib/extra.txt"* ]]
	result "a non-Mach-O file in one archive only exits 1" $?

	printf -- '-server KNOWN\n' >"$work/outside"
	run_case "rm arm/$h/lib/jvm.cfg x64/$h/lib/jvm.cfg; ln -s '$work/arm/../outside' arm/$h/lib/jvm.cfg; ln -s '$work/arm/../outside' x64/$h/lib/jvm.cfg"
	[ "$code" = 1 ] && [[ "$err" == *"lib/jvm.cfg: not a regular file"* ]] && [ ! -e "$work/out.tgz" ]
	result "a symlink that leaves the home exits 1" $?

	run_case "mkdir -p arm/jdk2/Contents/Home"
	[ "$code" = 2 ] && [[ "$err" == *"found 2"* ]]
	result "an archive with two Contents/Home folders exits 2" $?

	printf 'old\n' >"$work/old"
	run_case "cp old out.tgz" "$(printf '%064d' 0)"
	[ "$code" = 1 ] && [[ "$err" == *"does not match"* ]] && cmp -s "$work/old" "$work/out.tgz"
	result "a wrong hash exits 1 and leaves the output as it was" $?

	run_case "cp old out.tgz" "" "" cut
	[ "$code" = 2 ] && [[ "$err" == *"temurin-jdk-mac-aarch64: cannot unpack"* ]] && cmp -s "$work/old" "$work/out.tgz"
	result "archives cut short exit 2 and leave the output as it was, although their hashes match" $?

	mkdir "$work/bin"
	local tool
	for tool in file tar cmp dirname basename; do
		ln -s "$(command -v "$tool")" "$work/bin/$tool"
	done
	run_case ":" "" "$work/bin"
	[ "$code" = 2 ] && [[ "$err" == *"missing tool: lipo"* ]] && [ ! -e "$work/out.tgz" ]
	result "lipo missing exits 2 before fetching" $?

	if [ -n "$FAILED" ]; then
		echo "bundle-jdk selftest: FAIL:${FAILED#,}"
		return 1
	fi
	echo "bundle-jdk selftest: ok: every case passed"
}

case "${1:-}" in
	selftest)
		[ $# -eq 1 ] || die 2 "usage: bundle-jdk.sh selftest"
		selftest
		;;
	*)
		[ $# -eq 1 ] && [ -n "$1" ] || die 2 "usage: bundle-jdk.sh <output.tgz> | selftest"
		bundle "$1"
		;;
esac
