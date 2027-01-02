#!/bin/bash -e
#
# Notarize an .app or a .dmg with Apple and staple the ticket to it.
# usage: APPLE_ISSUER=... APPLE_KEY_ID=... APPLE_KEY="contents of the .p8 file" notarize.sh path

if [ -z "$APPLE_ISSUER" ]
then
	echo "WARNING: NOT NOTARIZED, APPLE_ISSUER is not set: $1"
	exit 0
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
echo "$APPLE_KEY" > "$WORK_DIR/key.p8"

SUBMISSION="$1"
if [ -d "$1" ]
then
	SUBMISSION="$WORK_DIR/app.zip"
	ditto -c -k --keepParent "$1" "$SUBMISSION"
fi

xcrun notarytool submit --key "$WORK_DIR/key.p8" --issuer "$APPLE_ISSUER" --key-id "$APPLE_KEY_ID" --wait "$SUBMISSION"
xcrun stapler staple "$1"
