#!/bin/bash
#----------------------------------------------------------------------------
#
# This file is part of the Corona game engine.
# For overview and more information on licensing please refer to README.md 
# Home page: https://github.com/coronalabs/corona
# Contact: support@coronalabs.com
#
#----------------------------------------------------------------------------

# Send an APP to an iOS or tvOS device connected to the computer

DEBUG_BUILD_PROCESS=$(defaults read com.coronalabs.Corona_Simulator debugBuildProcess 2>/dev/null)

exec 2>&1

if [ "${DEBUG_BUILD_PROCESS:=0}" -gt 1 ]
then
	set -x
fi

PROGRAM_NAME="ERROR" # "$(basename "$0"): "
CORONA_RES_DIR=$(dirname "$0")
APP="$1"
APPNAME=$(basename "$1")
TARGETOS="$2"

if [ ! -d "$APP" ]
then
	echo "${PROGRAM_NAME}: cannot open '$APP'" >&2
	exit 1
fi

# If a target OS is not provided, assume we're trying to target iOS.
if [ -z "$TARGETOS" ]
then
    TARGETOS="iPhone OS"
fi

. "${CORONA_RES_DIR}/ios_devicectl.sh"

if devicectl_find_devices "$TARGETOS"
then
	ERROR_CODE=0

	for DEVICE in "${DEVICECTL_DEVICES[@]}"
	do
		echo "Installing '$APPNAME' on $(devicectl_device_name "$DEVICE") ..."

		# Failures are reported on lines starting "ERROR:"
		"$DEVICECTL" device install app --quiet --timeout 300 --device "$(devicectl_device_id "$DEVICE")" "$APP" || ERROR_CODE=1
	done

	exit $ERROR_CODE
fi

echo "$PROGRAM_NAME: $DEVICECTL_NO_DEVICES"
exit 1
