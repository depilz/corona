#!/bin/bash
# Runs the backup-flag case in the macOS Simulator and checks the items it leaves with NSURL and xattr.
# usage: run.sh "<path>/Corona Simulator.app/Contents/MacOS/Corona Simulator"
# Exit 0: passed. Exit 1: failed. Exit 2: could not run.
simulator=$1
if [ ! -x "$simulator" ]; then
	echo "run.sh: no Simulator binary at '$simulator'" >&2
	exit 2
fi
case_dir=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
project="$work/backup-flag-test"
sandbox=
trap 'rm -rf "$work"; [ -n "$sandbox" ] && rm -rf "$sandbox"' EXIT
mkdir "$project"
cp "$case_dir/main.lua" "$project/"

# Prints "<0|1> <path>" per path: whether NSURL reads the path as excluded from backups.
cat > "$work/excluded.swift" <<'SWIFT'
import Foundation
for path in CommandLine.arguments.dropFirst() {
	let values = try URL(fileURLWithPath: path).resourceValues(forKeys: [.isExcludedFromBackupKey])
	print("\(values.isExcludedFromBackup == true ? 1 : 0) \(path)")
}
SWIFT

# run_phase <phase>: runs the case; returns 0 when it passed. Sets paths to the items it printed.
run_phase() {
	local output="$work/output-$1.txt" status folder
	echo "return { phase = \"$1\" }" > "$project/mode.lua"
	perl -e 'alarm 60; exec @ARGV' "$simulator" -ApplePersistenceIgnoreState YES -no-console YES -allowLuaExit YES \
		-project "$project/main.lua" > "$output" 2>&1
	status=$?
	folder=$(sed -n 's/^Project sandbox folder: *~\(.*\)$/\1/p' "$output" | head -1)
	[ -n "$folder" ] && sandbox="$HOME$folder"
	echo "$1:"
	grep -E '^(FAIL |backup-flag-test: )' "$output"
	paths=()
	while IFS= read -r line; do paths+=("$line"); done < <(sed -n 's/^path [^ ]* //p' "$output")
	if [ $status -ne 0 ] || ! grep -q '^backup-flag-test: PASS$' "$output" || [ ${#paths[@]} -ne 3 ]; then
		echo "run.sh: the $1 phase failed (exit $status)"
		return 1
	fi
}

# check_items <expected 0|1 per item>: compares NSURL's flag per item and checks that no item keeps the old attribute.
check_items() {
	local expected=("$@") i flags failed=0
	flags=($(swift "$work/excluded.swift" "${paths[@]}" | cut -d' ' -f1)) || return 2
	for i in 0 1 2; do
		if [ "${flags[$i]}" != "${expected[$i]}" ]; then
			echo "FAIL NSURL reads ${paths[$i]##*/} as excluded=${flags[$i]}, expected ${expected[$i]}"
			failed=1
		fi
		if xattr -p com.apple.MobileBackup "${paths[$i]}" > /dev/null 2>&1; then
			echo "FAIL ${paths[$i]##*/} carries com.apple.MobileBackup"
			failed=1
		fi
	done
	return $failed
}

run_phase exclude || exit 1
# The file and the folder are excluded; the third item is not.
check_items 1 1 0 || exit 1
# What an older version wrote to exclude an item: one byte, 1.
xattr -wx com.apple.MobileBackup 01 "${paths[0]}" && xattr -wx com.apple.MobileBackup 01 "${paths[2]}" || exit 2
run_phase include || exit 1
check_items 0 0 0 || exit 1
echo "run.sh: PASS"
exit 0
