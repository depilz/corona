#!/bin/bash
# Runs update_manifest.lua on each case in cases/ and compares what it writes with the case's expected files.
# A case with expected/ must pass and write exactly those files (the manifest and the backup rule files).
# A case with expected-error.txt must fail, print that text and write no backup rule file.
# usage: run.sh <Lua 5.1 binary, such as Corona's Native/Corona/mac/bin/lua>
# Exit 0: passed. Exit 1: failed. Exit 2: could not run.
lua=$1
if [ ! -x "$lua" ]; then
	echo "run.sh: no Lua binary at '$lua'" >&2
	exit 2
fi
case_dir=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$case_dir/../.." && pwd)
template="$repo/platform/android/template"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# generate <case> <output folder>: runs the generator as the Android build does; prints its output to <folder>.log.
generate() {
	mkdir -p "$2/out/xml"
	"$lua" -e "package.path='$repo/platform/resources/?.lua;'..package.path" "$template/update_manifest.lua" \
		"$template/AndroidManifest.template.xml" "$case_dir/cases/$1/build.properties" "Fixture" \
		"$2/out/AndroidManifest.xml" "" "$template/strings.xml" "$2/strings.xml" "$2/CopyToApk.txt" \
		"$2/out/xml" > "$2.log" 2>&1
}

# matches <case> <output folder>: compares the manifest and the rule files written with the case's expected/.
# A case without expected/xml expects no rule file.
matches() {
	local expected_xml="$case_dir/cases/$1/expected/xml"
	[ -d "$expected_xml" ] || expected_xml="$work/no-files"
	mkdir -p "$work/no-files"
	diff "$case_dir/cases/$1/expected/AndroidManifest.xml" "$2/out/AndroidManifest.xml" && diff -r "$expected_xml" "$2/out/xml"
}

fail() {
	echo "FAIL $1: $2"
	failed=1
}

for path in "$case_dir"/cases/*/; do
	name=$(basename "$path")
	generate "$name" "$work/$name"
	status=$?
	if [ -f "$path/expected-error.txt" ]; then
		expected=$(cat "$path/expected-error.txt")
		if [ $status -eq 0 ]; then
			fail "$name" "the build did not fail"
		elif ! grep -qF -- "$expected" "$work/$name.log"; then
			fail "$name" "the output lacks '$expected'"
		elif [ -n "$(ls "$work/$name/out/xml")" ]; then
			fail "$name" "backup rule files were written"
		else
			echo "PASS $name"
		fi
	elif [ $status -ne 0 ]; then
		fail "$name" "the generator failed (exit $status)"
		cat "$work/$name.log"
	elif ! matches "$name" "$work/$name"; then
		fail "$name" "the output differs from expected/"
	else
		echo "PASS $name"
	fi
done

# Opting out after opting in: the same output folder, first with both rules false, then without the key.
generate both-false "$work/opt-out" && generate absent "$work/opt-out"
status=$?
if [ $status -ne 0 ]; then
	fail opt-out-after-opt-in "the generator failed (exit $status)"
elif ! matches absent "$work/opt-out"; then
	fail opt-out-after-opt-in "the rule files of the first build remain, or the manifest differs"
else
	echo "PASS opt-out-after-opt-in"
fi

if [ $failed -ne 0 ]; then
	echo "backup-rules-test: FAIL"
	exit 1
fi
echo "backup-rules-test: PASS"
