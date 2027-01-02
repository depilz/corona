# Sourced by build_dmg.sh and tools/GHAction/build_native.sh to choose the macOS code signing identity.
#
# S2D_SIGN_IDENTITY names the certificate; "-" signs ad hoc. When it is not set, Corona Labs' certificate is used if this
# Mac has it, else ad hoc. With RELEASE not empty, ad hoc signing is an error.

CORONA_LABS_IDENTITY="Developer ID Application: Corona Labs Inc"
AD_HOC_WARNING="WARNING: SIGNED AD HOC. This build is not for distribution: it cannot be notarized."

SIGN_IDENTITY="${S2D_SIGN_IDENTITY:-$CORONA_LABS_IDENTITY}"
if [ -z "$S2D_SIGN_IDENTITY" ] && [ -z "$RELEASE" ] && ! security find-identity -p codesigning | grep -qF "$CORONA_LABS_IDENTITY"
then
	SIGN_IDENTITY="-"
fi

if [ "$SIGN_IDENTITY" != "-" ]
then
	SIGN_PROBE="$(mktemp)"
	cp /usr/bin/true "$SIGN_PROBE"
	codesign --force --sign "$SIGN_IDENTITY" "$SIGN_PROBE" || { rm -f "$SIGN_PROBE"; echo "ERROR: cannot sign as '$SIGN_IDENTITY'. Set S2D_SIGN_IDENTITY to a certificate this Mac has."; exit 1; }
	rm -f "$SIGN_PROBE"
	echo "Signing as '$SIGN_IDENTITY'"
elif [ -n "$RELEASE" ]
then
	echo "ERROR: a release cannot be signed ad hoc. Set S2D_SIGN_IDENTITY to a certificate this Mac has."
	exit 1
else
	echo "$AD_HOC_WARNING"
fi

if [ "$SIGN_IDENTITY" != "$CORONA_LABS_IDENTITY" ]
then
	export S2D_SIGN_IDENTITY="$SIGN_IDENTITY"
	# xcodebuild reads this variable; the file replaces the identities written in the projects
	export XCODE_XCCONFIG_FILE="${XCODE_XCCONFIG_FILE:-$(cd "$(dirname "${BASH_SOURCE[0]}")" ; pwd)/signing.xcconfig}"
fi
