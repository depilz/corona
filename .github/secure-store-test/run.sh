#!/bin/bash
# Runs the secure-store case in the macOS Simulator and checks that it passed and that no value reached its output.
# usage: run.sh "<path>/Corona Simulator.app/Contents/MacOS/Corona Simulator"
# Exit 0: passed. Exit 1: failed. Exit 2: could not run.
#
# On an Apple Silicon Mac, a Lua error raised inside an engine function aborts an arm64 Simulator, pcall included. So
# there the case runs twice: as arm64 without the checks that raise, and as x86_64 (Rosetta) with every check. The
# Simulator must then be a universal binary.
simulator=$1
if [ ! -x "$simulator" ]; then
	echo "run.sh: no Simulator binary at '$simulator'" >&2
	exit 2
fi
case_dir=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# run_case <arch> <checksRaises>: prints the case's result lines, returns 0 when it passed with no value in its output.
run_case() {
	local project="$work/secure-store-test-$1" output="$work/output-$1.txt" status sandbox
	mkdir "$project"
	cp "$case_dir/main.lua" "$project/"
	echo "return { checksRaises = $2 }" > "$project/mode.lua"
	arch "-$1" perl -e 'alarm 60; exec @ARGV' "$simulator" -ApplePersistenceIgnoreState YES -no-console YES \
		-allowLuaExit YES -project "$project/main.lua" > "$output" 2>&1
	status=$?
	sandbox=$(sed -n 's/^Project sandbox folder: *~\(.*\)$/\1/p' "$output" | head -1)
	if [ -n "$sandbox" ] && [ -d "$HOME$sandbox" ]; then
		rm -rf "$HOME$sandbox"
	fi
	echo "$1:"
	grep -E '^(FAIL |UNTESTED |secure-store-test: )' "$output"
	if grep -q 'SECURE-STORE-TEST-VALUE' "$output"; then
		echo "run.sh: a value reached the $1 output"
		return 1
	fi
	if [ $status -ne 0 ] || ! grep -q '^secure-store-test: PASS$' "$output"; then
		echo "run.sh: the $1 case failed (exit $status)"
		return 1
	fi
}

if [ "$(uname -m)" = "arm64" ]; then
	run_case arm64 false; arm64_status=$?
	run_case x86_64 true; x86_64_status=$?
	[ $arm64_status -eq 0 ] && [ $x86_64_status -eq 0 ] || exit 1
else
	run_case x86_64 true || exit 1
fi
exit 0
