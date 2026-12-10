#!/bin/sh
# Builds the Android app (an APK and an AAB, arm64 + armv7) into dist-android/.
# Needs python3, JDK 25 and bob.jar for Defold 1.13.1 (as tools/build_web.sh), and the internet: the app carries native
# code (native/glow_signin: Google sign-in; extension-iap from android/android.settings), so bob builds the engine on the
# Defold build server (build.defold.com) for Android. It takes a few minutes.
#
# Why /native is in .defignore: any native extension in the project makes bob build the engine remotely for EVERY
# platform, the web site included. A folder listed in .defignore is invisible to bob, so the web build never sees it.
# This script takes the /native line out of .defignore for the length of the build and ALWAYS puts the file back
# (a copy of the original, byte for byte), also when the build fails or is interrupted.
#
# Environment:
#   BOB (path to bob.jar, default ./bob.jar), JAVA (default java)
#   VARIANT   debug | release (default release). A debug app has cheat keys and the QA bridge: never to Google Play.
#   KEYSTORE, KEYSTORE_PASS (a FILE that holds the password, as bob wants it), KEYSTORE_ALIAS (optional), KEY_PASS (a file,
#             only when the key has another password than the keystore)
#             required for release; for debug they default to ../GLOW-wt-updc/debug.keystore and its .pass.txt
#   OUT       output folder (default dist-android)
#   SKIP_GEN=1  do not run tools/gen_defold.py first
set -e
cd "$(dirname "$0")/.."
BOB="${BOB:-./bob.jar}"
JAVA="${JAVA:-java}"
VARIANT="${VARIANT:-release}"
OUT="${OUT:-dist-android}"

case "$VARIANT" in
	debug|release) ;;
	*) echo "error: VARIANT must be debug or release, not $VARIANT" >&2; exit 1 ;;
esac

if [ "$VARIANT" = "debug" ]; then
	KEYSTORE="${KEYSTORE:-../GLOW-wt-updc/debug.keystore}"
	KEYSTORE_PASS="${KEYSTORE_PASS:-../GLOW-wt-updc/debug.keystore.pass.txt}"
fi
if [ -z "$KEYSTORE" ] || [ -z "$KEYSTORE_PASS" ]; then
	echo "error: a $VARIANT build is signed: set KEYSTORE and KEYSTORE_PASS (and KEYSTORE_ALIAS)" >&2
	exit 1
fi
if [ ! -f "$KEYSTORE" ] || [ ! -f "$KEYSTORE_PASS" ]; then
	echo "error: the keystore ($KEYSTORE) or its password file ($KEYSTORE_PASS) does not exist" >&2
	exit 1
fi

# .defignore: without the /native line for this build only
DEFIGNORE=".defignore"
BACKUP=".defignore.build-backup"
if [ -f "$BACKUP" ]; then
	# an earlier build was killed hard: its copy is the real file
	cp "$BACKUP" "$DEFIGNORE"
	rm -f "$BACKUP"
fi
cp "$DEFIGNORE" "$BACKUP"
restore_defignore() {
	if [ -f "$BACKUP" ]; then
		cp "$BACKUP" "$DEFIGNORE"
		rm -f "$BACKUP"
	fi
}
trap restore_defignore EXIT
trap 'exit 130' INT TERM
grep -v '^/native[[:space:]]*$' "$BACKUP" > "$DEFIGNORE" || true

if [ "${SKIP_GEN:-0}" = "1" ]; then
	echo "SKIP_GEN=1: not running tools/gen_defold.py"
elif command -v python3 >/dev/null 2>&1; then
	python3 tools/gen_defold.py
else
	echo "error: python3 is needed to run tools/gen_defold.py (or set SKIP_GEN=1)" >&2
	exit 1
fi

set -- --platform armv7-android --architectures arm64-android,armv7-android \
	--variant "$VARIANT" --archive --bundle-format aab,apk \
	--settings android/android.settings \
	--keystore "$KEYSTORE" --keystore-pass "$KEYSTORE_PASS"
if [ -n "$KEYSTORE_ALIAS" ]; then set -- "$@" --keystore-alias "$KEYSTORE_ALIAS"; fi
if [ -n "$KEY_PASS" ]; then set -- "$@" --key-pass "$KEY_PASS"; fi
"$JAVA" -jar "$BOB" "$@" --bundle-output "$OUT" resolve distclean build bundle

echo "android bundle ($VARIANT) in $OUT/"
find "$OUT" \( -name '*.apk' -o -name '*.aab' \) -exec ls -l {} \;
if [ "$VARIANT" = "debug" ]; then
	echo "WARNING: a debug app has cheat keys and the QA bridge: never upload it to Google Play"
fi
