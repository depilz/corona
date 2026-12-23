#!/usr/bin/env bash
# fetch-pinned: download one file listed in .github/pins/downloads.txt and check it against its pinned hash.
#
# Usage:
#
#     fetch-pinned.sh <name> <destination>
#                    download the `file` row <name> with curl to a temporary file beside <destination>, check its
#                    hash, and only then move it onto <destination>. On any failure the temporary file is removed and
#                    <destination> is left as it was.
#     fetch-pinned.sh selftest
#                    run every case against a scratch manifest of file:// URLs (no network), then check the rows of
#                    the real manifest.
#
# PINS_MANIFEST overrides the manifest path (default: ../pins/downloads.txt beside this script).
#
# Exit: 0 fetched and checked (or every selftest case passed), 1 the hash does not match (or a selftest case failed),
# 2 cannot fetch: bad usage, a name missing from the manifest or listed twice, a row the helper does not fetch, a
# malformed row, no hash tool, no destination folder; 3 the download failed.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
REAL_MANIFEST="$SCRIPT_DIR/../pins/downloads.txt"
MANIFEST="${PINS_MANIFEST:-$REAL_MANIFEST}"
FIELDS="name kind algorithm hash url version"

die() {
	echo "fetch-pinned: $2" >&2
	exit "$1"
}

lower() {
	printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

# Print the manifest's data rows, one per line, with comments, blank lines and a trailing CR dropped.
manifest_rows() {
	[ -r "$MANIFEST" ] || die 2 "cannot read the manifest: $MANIFEST"
	local line
	while IFS= read -r line || [ -n "$line" ]; do
		line="${line%$'\r'}"
		case "$line" in
			'' | '#'*) continue ;;
		esac
		printf '%s\n' "$line"
	done <"$MANIFEST"
}

# Print the one row named $1; exit 2 when it is missing or listed more than once.
find_row() {
	local rows row name rest found="" count=0
	rows="$(manifest_rows)"
	while IFS= read -r row; do
		read -r name rest <<<"$row"
		if [ "$name" = "$1" ]; then
			found="$row"
			count=$((count + 1))
		fi
	done <<<"$rows"
	[ "$count" -gt 0 ] || die 2 "$1: not in $MANIFEST"
	[ "$count" -eq 1 ] || die 2 "$1: listed $count times in $MANIFEST"
	printf '%s\n' "$found"
}

# Print the hex digest of file $2 under algorithm $1 (sha256 or sha512). The file goes on stdin, so no tool
# escapes its name in the output.
digest() {
	local bits="${1#sha}" out
	if command -v "sha${bits}sum" >/dev/null 2>&1; then
		out="$("sha${bits}sum" <"$2")"
	elif command -v shasum >/dev/null 2>&1; then
		out="$(shasum -a "$bits" <"$2")"
	else
		die 2 "no hash tool: need sha${bits}sum or shasum"
	fi
	lower "${out%% *}"
}

# Exit 2 unless row $2 (named $1) has the six fields, a known kind and algorithm, and a hash of the right length.
check_row() {
	local name kind algorithm hash url version extra
	read -r name kind algorithm hash url version extra <<<"$2"
	[ -n "$version" ] && [ -z "$extra" ] || die 2 "$1: a row needs the six fields: $FIELDS"
	case "$kind" in
		file)
			case "$algorithm:${#hash}" in
				sha256:64 | sha512:128) ;;
				*) die 2 "$1: a file row needs sha256 with 64 or sha512 with 128 hex digits" ;;
			esac
			case "$hash" in
				*[!0-9a-fA-F]*) die 2 "$1: the hash is not hex" ;;
			esac
			[ "$url" != "-" ] || die 2 "$1: a file row needs a URL"
			;;
		record) ;;
		*) die 2 "$1: unknown kind '$kind' (file or record)" ;;
	esac
}

tmp=""

fetch() {
	local name="$1" dest="$2" row kind algorithm hash url dir actual
	row="$(find_row "$name")"
	check_row "$name" "$row"
	read -r _ kind algorithm hash url _ <<<"$row"
	[ "$kind" = file ] || die 2 "$name: a $kind row only records a version; this helper fetches file rows"
	dir="$(dirname "$dest")"
	[ -d "$dir" ] || die 2 "$name: no destination folder: $dir"
	# Fail now rather than after a long download.
	digest "$algorithm" "$MANIFEST" >/dev/null

	tmp="$(mktemp "$dest.partial.XXXXXX")" || die 2 "$name: cannot create a temporary file beside $dest"
	trap 'rm -f "$tmp"' EXIT
	trap 'exit 130' INT TERM HUP

	echo "fetch-pinned: $name: $url"
	curl -fL -sS --retry 3 --retry-connrefused --retry-delay 2 -o "$tmp" "$url" ||
		die 3 "$name: download failed (curl exit $?)"

	actual="$(digest "$algorithm" "$tmp")"
	if [ "$actual" != "$(lower "$hash")" ]; then
		{
			echo "fetch-pinned: $name: $algorithm does not match"
			echo "  expected $(lower "$hash")"
			echo "  actual   $actual"
		} >&2
		exit 1
	fi
	mv -f "$tmp" "$dest"
	echo "fetch-pinned: $name: ok ($algorithm $actual)"
}

# ---------------------------------------------------------------- selftest

FAILED=""

result() {
	if [ "$2" = 0 ]; then
		echo "fetch-pinned selftest: ok: $1"
	else
		echo "fetch-pinned selftest: FAIL: $1"
		FAILED="$FAILED, $1"
	fi
}

# Run the helper with the manifest $manifest; leave its exit code in $code and its stderr in $err.
run() {
	code=0
	PINS_MANIFEST="$manifest" bash "$SCRIPT" "$@" >"$work/out" 2>"$work/err" || code=$?
	err="$(cat "$work/err")"
}

no_temp_left() {
	local left
	left="$(find "$dest_dir" -name '*.partial.*')"
	[ -z "$left" ]
}

selftest() {
	# A failed condition is a case result here, not the end of the run.
	set +e
	work="$(mktemp -d)"
	trap 'rm -rf "$work"' EXIT
	dest_dir="$work/dest with spaces"
	mkdir "$dest_dir" "$work/src"
	local src="$work/src" dest="$dest_dir/out file.bin" sha256 sha512 bad other
	printf 'pinned payload\n' >"$src/good.bin"
	head -c 7 "$src/good.bin" >"$src/truncated.bin"
	printf 'old contents\n' >"$work/old"
	sha256="$(digest sha256 "$src/good.bin")"
	sha512="$(digest sha512 "$src/good.bin")"
	bad="$(printf '%064d' 0)"
	manifest="$work/manifest.txt"
	cat >"$manifest" <<-EOF
		# name kind algorithm hash url version
		good file sha256 $sha256 file://$src/good.bin 1
		good512 file sha512 $sha512 file://$src/good.bin 1
		upper file sha256 $(printf '%s' "$sha256" | tr '[:lower:]' '[:upper:]') file://$src/good.bin 1
		tampered file sha256 $bad file://$src/good.bin 1
		truncated file sha256 $sha256 file://$src/truncated.bin 1
		missing file sha256 $sha256 file://$src/no-such-file 1
		twice file sha256 $sha256 file://$src/good.bin 1
		twice file sha256 $sha256 file://$src/good.bin 2
		version-only record - - - 1.0
		short file sha256 $sha256 file://$src/good.bin
		badalgo file md5 $sha256 file://$src/good.bin 1
	EOF

	run good "$dest"
	cmp -s "$src/good.bin" "$dest" && [ "$code" = 0 ] && no_temp_left
	result "a good file lands at a destination with spaces" $?

	run good512 "$dest"
	[ "$code" = 0 ]
	result "a sha512 row passes" $?

	run upper "$dest"
	[ "$code" = 0 ]
	result "an upper-case hash in the manifest passes" $?

	cp "$work/old" "$dest"
	run tampered "$dest"
	[ "$code" = 1 ] && cmp -s "$work/old" "$dest" && no_temp_left &&
		[[ "$err" == *"expected $bad"* ]] && [[ "$err" == *"actual   $sha256"* ]]
	result "a wrong hash exits 1, prints expected and actual, leaves the destination" $?

	run truncated "$dest"
	[ "$code" = 1 ] && cmp -s "$work/old" "$dest" && no_temp_left
	result "a truncated file exits 1 and leaves the destination" $?

	run missing "$dest"
	[ "$code" = 3 ] && cmp -s "$work/old" "$dest" && no_temp_left
	result "a failed download exits 3 and leaves the destination" $?

	run good "$dest"
	[ "$code" = 0 ] && cmp -s "$src/good.bin" "$dest"
	result "an existing destination is replaced once the new file passes" $?

	other="$work/link target"
	cp "$work/old" "$other"
	rm -f "$dest"
	ln -s "$other" "$dest"
	run tampered "$dest"
	[ "$code" = 1 ] && [ -L "$dest" ] && cmp -s "$work/old" "$other" && no_temp_left
	result "a wrong hash leaves a symlinked destination and its target" $?
	rm -f "$dest"

	run nosuch "$dest"
	[ "$code" = 2 ] && [[ "$err" == *"nosuch: not in"* ]] && [ ! -e "$dest" ]
	result "an unknown name exits 2 naming it" $?

	run twice "$dest"
	[ "$code" = 2 ] && [[ "$err" == *"twice: listed 2 times"* ]] && [ ! -e "$dest" ]
	result "a name listed twice exits 2 naming it" $?

	run version-only "$dest"
	[ "$code" = 2 ] && [[ "$err" == *"version-only: a record row"* ]] && [ ! -e "$dest" ]
	result "a record row is not fetched (exit 2)" $?

	run short "$dest"
	[ "$code" = 2 ] && [[ "$err" == *"short: a row needs the six fields"* ]]
	result "a row with a missing field exits 2" $?

	run badalgo "$dest"
	[ "$code" = 2 ] && [[ "$err" == *"badalgo:"* ]]
	result "an unknown algorithm exits 2" $?

	run good "$work/no such folder/out"
	[ "$code" = 2 ] && [ ! -e "$work/no such folder" ]
	result "a missing destination folder exits 2 and creates nothing" $?

	run good
	[ "$code" = 2 ]
	result "a missing argument exits 2" $?

	PINS_MANIFEST="$work/no-manifest" bash "$SCRIPT" good "$dest" 2>/dev/null && code=0 || code=$?
	[ "$code" = 2 ]
	result "a missing manifest exits 2" $?

	manifest="$work/crlf.txt"
	awk '{ printf "%s\r\n", $0 }' "$work/manifest.txt" >"$manifest"
	run good "$dest"
	[ "$code" = 0 ] && cmp -s "$src/good.bin" "$dest" && grep -q $'\r$' "$manifest"
	result "a manifest with CRLF line ends is read" $?
	awk '{ printf "%s\r\n", $0 }' "$REAL_MANIFEST" >"$work/real-crlf.txt"
	check_manifest "$work/real-crlf.txt"
	result "the real manifest with CRLF line ends is well formed" $?
	manifest="$work/manifest.txt"
	rm -f "$dest"

	mkdir "$work/bin"
	local tool
	for tool in curl mktemp mv rm tr dirname basename cat; do
		ln -s "$(command -v "$tool")" "$work/bin/$tool"
	done
	code=0
	PINS_MANIFEST="$manifest" PATH="$work/bin" "$BASH" "$SCRIPT" good "$dest" 2>"$work/err" >/dev/null || code=$?
	[ "$code" = 2 ] && grep -q "no hash tool" "$work/err" && [ ! -e "$dest" ]
	result "no hash tool exits 2 before downloading" $?

	local c1=0 c2=0
	PINS_MANIFEST="$manifest" bash "$SCRIPT" good "$dest" >/dev/null 2>&1 &
	local p1=$!
	PINS_MANIFEST="$manifest" bash "$SCRIPT" good "$dest" >/dev/null 2>&1 &
	local p2=$!
	wait "$p1" || c1=$?
	wait "$p2" || c2=$?
	[ "$c1" = 0 ] && [ "$c2" = 0 ] && cmp -s "$src/good.bin" "$dest" && no_temp_left
	result "two runs at once each use their own temporary file" $?

	check_manifest "$REAL_MANIFEST"
	result "every row of the real manifest is well formed and named once" $?

	if [ -n "$FAILED" ]; then
		echo "fetch-pinned selftest: FAIL:${FAILED#,}"
		return 1
	fi
	echo "fetch-pinned selftest: ok: every case passed"
}

# Check every row of manifest $1 in a subshell, so a bad row reports instead of ending the selftest.
check_manifest() {
	(
		set -e
		MANIFEST="$1"
		rows="$(manifest_rows)"
		[ -n "$rows" ] || die 2 "the manifest has no rows"
		while IFS= read -r row; do
			read -r name _ <<<"$row"
			find_row "$name" >/dev/null
			check_row "$name" "$row"
		done <<<"$rows"
	)
}

case "${1:-}" in
	selftest)
		[ $# -eq 1 ] || die 2 "usage: fetch-pinned.sh selftest"
		selftest
		;;
	*)
		[ $# -eq 2 ] && [ -n "$1" ] || die 2 "usage: fetch-pinned.sh <name> <destination> | selftest"
		fetch "$1" "$2"
		;;
esac
