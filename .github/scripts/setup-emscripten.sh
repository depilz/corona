#!/usr/bin/env bash
# setup-emscripten: install the pinned Emscripten toolchain for the HTML5 build, with the Node and Python it runs on,
# from three archives of .github/pins/downloads.txt and nothing else (no emsdk script, npm or pip).
#
# Usage:
#
#     setup-emscripten.sh <folder>
#                    fetch the three rows with fetch-pinned.sh, unpack them into <folder>/toolchain, <folder>/node and
#                    <folder>/python, write the compiler's config file (toolchain/emscripten/.emscripten) and then
#                    <folder>/env.sh, and print the path of env.sh on stdout: source it to put emcc, node and python3
#                    first in the PATH. <folder> must be empty or missing; its parent must exist. The rows are macOS
#                    arm64 builds. On any failure env.sh is not written and <folder> holds none of the three parts.
#     setup-emscripten.sh selftest
#                    run every case against small archives and a scratch manifest of file:// URLs (no network).
#
# PINS_MANIFEST is passed on to fetch-pinned.sh.
#
# Exit: 0 installed (or every selftest case passed), 1 a hash did not match (or a selftest case failed), 2 cannot
# install: bad usage, a folder that is not empty or whose path holds a quote or backslash, an archive that does not
# unpack into one top folder or lacks the file it must hold, a row fetch-pinned.sh cannot fetch; 3 a download failed.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
FETCH="$SCRIPT_DIR/fetch-pinned.sh"
ROWS="emscripten-mac-arm64 emscripten-node-mac-arm64 emscripten-python-mac-arm64"
PARTS="toolchain node python"

die() {
	echo "setup-emscripten: $2" >&2
	exit "$1"
}

# Fetch row $1 into $work and unpack it; move its one top folder to $work/$2, checking that it holds file $3.
unpack() {
	local code=0 top count
	bash "$FETCH" "$1" "$work/$1.archive" >&2 || code=$?
	[ "$code" = 0 ] || exit "$code"
	mkdir "$work/$1"
	tar -xf "$work/$1.archive" -C "$work/$1" || die 2 "$1: cannot unpack"
	rm -f "$work/$1.archive"
	top="$(find "$work/$1" -mindepth 1 -maxdepth 1)"
	count="$(printf '%s' "$top" | grep -c '' || true)"
	[ "$count" = 1 ] && [ -d "$top" ] && [ ! -L "$top" ] ||
		die 2 "$1: expected one top folder in the archive, found $count entries"
	mv "$top" "$work/$2"
	rmdir "$work/$1"
	[ -f "$work/$2/$3" ] || die 2 "$1: the archive has no $3"
}

work=""

setup() {
	local folder="$1" part toolchain node python
	case "$folder" in
		*\'* | *\\*) die 2 "the folder's path holds a quote or a backslash: $folder" ;;
	esac
	[ -d "$(dirname "$folder")" ] || die 2 "no parent folder: $(dirname "$folder")"
	if [ -e "$folder" ]; then
		[ -d "$folder" ] && [ -z "$(ls -A "$folder")" ] || die 2 "not an empty folder: $folder"
	else
		mkdir "$folder"
	fi
	folder="$(cd "$folder" && pwd -P)"
	work="$(mktemp -d "$folder/.setup.XXXXXX")"
	trap 'rm -rf "$work"' EXIT
	trap 'exit 130' INT TERM HUP

	read -r toolchain node python <<<"$ROWS"
	unpack "$toolchain" toolchain emscripten/emcc
	unpack "$node" node bin/node
	unpack "$python" python bin/python3

	cat >"$work/toolchain/emscripten/.emscripten" <<-EOF
		LLVM_ROOT = '$folder/toolchain/bin'
		BINARYEN_ROOT = '$folder/toolchain'
		NODE_JS = '$folder/node/bin/node'
	EOF
	for part in $PARTS; do
		mv "$work/$part" "$folder/$part"
	done
	cat >"$work/env.sh" <<-EOF
		# Written by setup-emscripten.sh: source it to use this folder's Emscripten.
		export EMSDK_PYTHON='$folder/python/bin/python3'
		export EM_CONFIG='$folder/toolchain/emscripten/.emscripten'
		export PATH='$folder/toolchain/emscripten:$folder/node/bin:$folder/python/bin':"\$PATH"
	EOF
	mv "$work/env.sh" "$folder/env.sh"
	echo "$folder/env.sh"
}

# ---------------------------------------------------------------- selftest

FAILED=""

result() {
	if [ "$2" = 0 ]; then
		echo "setup-emscripten selftest: ok: $1"
	else
		echo "setup-emscripten selftest: FAIL: $1"
		FAILED="$FAILED, $1"
	fi
}

# Make the three archives' folders under $work/src: each prints its own name when run.
make_parts() {
	rm -rf "$work/src"
	mkdir -p "$work/src/emscripten-mac-arm64/install/emscripten" "$work/src/emscripten-mac-arm64/install/bin" \
		"$work/src/emscripten-node-mac-arm64/node-v0/bin" "$work/src/emscripten-python-mac-arm64/python-0/bin"
	local file
	for file in emscripten-mac-arm64/install/emscripten/emcc emscripten-node-mac-arm64/node-v0/bin/node \
		emscripten-python-mac-arm64/python-0/bin/python3; do
		printf '#!/bin/sh\necho %s\n' "${file##*/}" >"$work/src/$file"
		chmod +x "$work/src/$file"
	done
}

# Pack each row's folder (the toolchain as .tar.xz) and write a manifest of file:// rows for them; with $1 "cut", each
# archive ends inside a last file outside its top folder, so the folders themselves still unpack whole.
pack() {
	local row archive
	for row in $ROWS; do
		archive="$work/$row.tar.gz"
		[ "$row" != emscripten-mac-arm64 ] || archive="$work/$row.tar.xz"
		tar -caf "$archive" -C "$work/src/$row" .
		if [ "${1:-}" = cut ]; then
			head -c 65536 /dev/urandom >"$work/last"
			tar -caf "$archive" -C "$work/src/$row" . -C "$work" last
			head -c "$(($(stat -f %z "$archive") - 32768))" "$archive" >"$work/cut"
			mv -f "$work/cut" "$archive"
		fi
		echo "$row file sha256 $(shasum -a 256 <"$archive" | cut -d' ' -f1) file://$archive 1"
	done >"$work/manifest.txt"
}

# Repack row $1's archive with one more file, stored under the name $2, and write its new hash in the manifest.
add_entry() {
	local archive
	archive="$(ls "$work/$1".tar.*)"
	printf 'x\n' >"$work/extra"
	tar -caf "$archive" -s ",^extra\$,$2," -C "$work/src/$1" . -C "$work" extra
	sed -i '' "/^$1 /s/sha256 [0-9a-f]*/sha256 $(shasum -a 256 <"$archive" | cut -d' ' -f1)/" "$work/manifest.txt"
}

# Rebuild the parts, apply the shell edit $1 to them, pack them ("cut" $2 as in pack), apply the shell edit $3 to the
# packed archives and manifest, and install into an empty $dest; leave the exit code in $code, stdout in $out and
# stderr in $err.
run_case() {
	rm -rf "$dest"
	make_parts
	(cd "$work/src" && eval "$1")
	pack "${2:-}"
	(cd "$work" && eval "${3:-:}")
	code=0
	out="$(PINS_MANIFEST="$work/manifest.txt" bash "$SCRIPT" "$dest" 2>"$work/err")" || code=$?
	err="$(cat "$work/err")"
}

# True when $dest holds none of the three parts, no env.sh and no work folder.
nothing_installed() {
	[ -z "$(find "$dest" -mindepth 1 -maxdepth 1 2>/dev/null)" ]
}

selftest() {
	set +e
	# The installed paths are physical (pwd -P), so the expected ones must be too.
	work="$(cd "$(mktemp -d)" && pwd -P)"
	trap 'rm -rf "$work"' EXIT
	dest="$work/dest with spaces"

	run_case ":"
	local found
	found="$(env -i PATH=/usr/bin:/bin bash -c '. "$1" && command -v emcc node python3 && emcc && node && python3 &&
		cat "$EM_CONFIG"' _ "$out" 2>&1)"
	[ "$code" = 0 ] && [ "$out" = "$dest/env.sh" ] &&
		[ "$found" = "$dest/toolchain/emscripten/emcc
$dest/node/bin/node
$dest/python/bin/python3
emcc
node
python3
LLVM_ROOT = '$dest/toolchain/bin'
BINARYEN_ROOT = '$dest/toolchain'
NODE_JS = '$dest/node/bin/node'" ] &&
		[ "$(ls -A "$dest" | tr '\n' ' ')" = "env.sh node python toolchain " ]
	result "three good archives install into a folder with spaces, and env.sh puts their programs first" $?

	code=0
	PINS_MANIFEST="$work/manifest.txt" bash "$SCRIPT" "$dest" >/dev/null 2>"$work/err" || code=$?
	[ "$code" = 2 ] && grep -q "not an empty folder" "$work/err" && [ -f "$dest/env.sh" ]
	result "a folder that is not empty exits 2 and is left as it was" $?

	run_case ":" "" \
		"sed -i '' '/^emscripten-python-mac-arm64 /s/sha256 [0-9a-f]*/sha256 $(printf '%064d' 0)/' manifest.txt"
	[ "$code" = 1 ] && [[ "$err" == *"emscripten-python-mac-arm64: sha256 does not match"* ]] && nothing_installed
	result "a wrong hash on the last row exits 1 and installs nothing" $?

	run_case ":" "" "rm emscripten-node-mac-arm64.tar.gz"
	[ "$code" = 3 ] && nothing_installed
	result "a failed download exits 3 and installs nothing" $?

	run_case ":" cut
	[ "$code" = 2 ] && [[ "$err" == *"emscripten-mac-arm64: cannot unpack"* ]] && nothing_installed
	result "an archive cut short exits 2 and installs nothing, although its hash matches" $?

	run_case "mkdir emscripten-node-mac-arm64/second"
	[ "$code" = 2 ] && [[ "$err" == *"emscripten-node-mac-arm64: expected one top folder"* ]] && nothing_installed
	result "an archive with two top folders exits 2" $?

	run_case "rm emscripten-mac-arm64/install/emscripten/emcc"
	[ "$code" = 2 ] && [[ "$err" == *"emscripten-mac-arm64: the archive has no emscripten/emcc"* ]] && nothing_installed
	result "a toolchain archive without emscripten/emcc exits 2" $?

	run_case ":" "" "add_entry emscripten-python-mac-arm64 ../../../escape"
	[ "$code" = 2 ] && [[ "$err" == *"emscripten-python-mac-arm64: cannot unpack"* ]] && [ ! -e "$work/escape" ] &&
		[ ! -e "$dest/escape" ] && nothing_installed
	result "an archive entry with .. writes nothing outside and exits 2" $?

	run_case "ln -s ../../.. emscripten-node-mac-arm64/node-v0/up" "" \
		"add_entry emscripten-node-mac-arm64 ./node-v0/up/escape"
	[ "$code" = 2 ] && [[ "$err" == *"emscripten-node-mac-arm64: cannot unpack"* ]] && [ ! -e "$dest/escape" ] &&
		nothing_installed
	result "an archive entry through a symlink to .. writes nothing outside and exits 2" $?

	code=0
	bash "$SCRIPT" "$work/it's here" >/dev/null 2>"$work/err" || code=$?
	[ "$code" = 2 ] && [ ! -e "$work/it's here" ]
	result "a folder path with a quote exits 2 and creates nothing" $?

	code=0
	bash "$SCRIPT" "$work/no such folder/dest" >/dev/null 2>&1 || code=$?
	[ "$code" = 2 ] && [ ! -e "$work/no such folder" ]
	result "a missing parent folder exits 2 and creates nothing" $?

	code=0
	bash "$SCRIPT" >/dev/null 2>&1 || code=$?
	[ "$code" = 2 ]
	result "a missing argument exits 2" $?

	if [ -n "$FAILED" ]; then
		echo "setup-emscripten selftest: FAIL:${FAILED#,}"
		return 1
	fi
	echo "setup-emscripten selftest: ok: every case passed"
}

case "${1:-}" in
	selftest)
		[ $# -eq 1 ] || die 2 "usage: setup-emscripten.sh selftest"
		selftest
		;;
	*)
		[ $# -eq 1 ] && [ -n "$1" ] || die 2 "usage: setup-emscripten.sh <folder> | selftest"
		setup "$1"
		;;
esac
