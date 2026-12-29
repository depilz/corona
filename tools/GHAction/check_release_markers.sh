#!/usr/bin/env bash
# Usage: check_release_markers.sh [--expect-present] <artifact>...
#
# Counts the Lua debugger's markers in built artifacts: every libcorona.so of an .aar or .apk, a bare .so or .a, every
# file of a .framework, .xcframework or template archive (.zip, .tar.bz, .tar.bz2, .tbz, .tar.gz, .tgz), and the
# loader symbol in every static library. Release builds and shipped templates must hold none of them.
#
# Exit 0: every artifact holds no marker (default) or at least one (--expect-present, for a debug build).
# Exit 1: the expectation failed; each hit, or each artifact without one, is named. Exit 2: an artifact could not
# be read.
set -uo pipefail

MARKERS=(
	"Mobile Remote Debugger for the Lua programming language"
	"solar2d-device-debugger"
)
SYMBOL='luaload_(luasocket_)?mobdebug'

expect_present=0
if [ "${1:-}" = "--expect-present" ]; then
	expect_present=1
	shift
fi
if [ $# -eq 0 ]; then
	echo "usage: $0 [--expect-present] <artifact>..." >&2
	exit 2
fi

work=$(mktemp -d) || exit 2
trap 'rm -rf "$work"' EXIT

fail() {
	echo "error: $*" >&2
	exit 2
}

# Prints the files of one artifact to scan, one per line.
artifact_files() {
	local artifact=$1 dir
	[ -r "$artifact" ] || fail "cannot read $artifact"
	case $artifact in
	*.aar | *.apk | *.zip | *.tar.bz | *.tar.bz2 | *.tbz | *.tar.gz | *.tgz)
		dir=$(mktemp -d "$work/x.XXXXXX") || fail "cannot make a folder to unpack $artifact"
		case $artifact in
		*.aar | *.apk | *.zip) unzip -qq "$artifact" -d "$dir" ;;
		*) tar -xf "$artifact" -C "$dir" ;;
		esac || fail "cannot unpack $artifact"
		case $artifact in
		*.aar | *.apk) find "$dir" -type f -name libcorona.so ;;
		*) find "$dir" -type f ;;
		esac
		;;
	*.so | *.a)
		echo "$artifact"
		;;
	*.framework | *.xcframework)
		find "$artifact" -type f
		;;
	*)
		fail "unknown kind of artifact: $artifact"
		;;
	esac
}

# Prints "<count> <marker>" for each marker found in one file.
scan_file() {
	local file=$1 text count marker
	text=$(strings -a "$file") || fail "strings cannot read $file"
	for marker in "${MARKERS[@]}"; do
		count=$(grep -c -F -- "$marker" <<<"$text")
		if [ "$count" -gt 0 ]; then echo "$count $marker"; fi
	done
	if [[ $file == *.a ]]; then
		text=$(nm -gU "$file" 2>/dev/null) || fail "nm cannot read $file"
		count=$(grep -c -E -- "$SYMBOL" <<<"$text")
		if [ "$count" -gt 0 ]; then echo "$count symbol $SYMBOL"; fi
	fi
	return 0
}

hits=0
status=0
for artifact in "$@"; do
	files=$(artifact_files "$artifact") || exit 2
	[ -n "$files" ] || fail "nothing to scan in $artifact"
	found=0
	while IFS= read -r file; do
		found_in_file=$(scan_file "$file") || exit 2
		[ -n "$found_in_file" ] || continue
		name=${file#"$work"/*/}
		name=${name#"$artifact"/}
		[ "$file" = "$artifact" ] && where=$artifact || where="$artifact: $name"
		while IFS= read -r hit; do
			echo "HIT $where: ${hit#* } (${hit%% *})"
			found=$((found + ${hit%% *}))
		done <<<"$found_in_file"
	done <<<"$files"
	hits=$((hits + found))
	if [ $expect_present -eq 1 ] && [ $found -eq 0 ]; then
		echo "MISSING $artifact: no debugger marker"
		status=1
	elif [ $expect_present -eq 0 ] && [ $found -gt 0 ]; then
		status=1
	fi
done
echo "$# artifact(s) checked, $hits hit(s)"
exit $status
