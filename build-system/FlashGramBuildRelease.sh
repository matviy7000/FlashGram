#!/bin/bash
# Build a distribution-signed FlashGram IPA for TestFlight (release_arm64).
#
#   build-system/FlashGramBuildRelease.sh <buildNumber> [extra Make.py args...]
#
# Config:  build-system/flashgram-configuration.json (gitignored keys, see FlashGramBuild.sh);
#          GG_CONFIG overrides it.
# Signing: build-system/flashgram-codesigning/{certs,profiles} — App Store distribution
#          certificate (.p12, empty password, as Make.py imports it) and profiles for
#          com.local.telegram and its extensions. Gitignored; never commit it.
#          GG_CODESIGN and GG_OUTPUT_DIR override the folder and the output directory.
# Output:  build-output/ipa/FlashGram.ipa
#
# The build number must be higher than any build already uploaded for this version.

set -uo pipefail
cd "$(dirname "$0")/.."

BUILD_NUMBER="${1:-}"
[ -n "$BUILD_NUMBER" ] || { echo "usage: $0 <buildNumber> [extra Make.py args...]" >&2; exit 2; }
shift

CONFIG="${GG_CONFIG:-build-system/flashgram-configuration.json}"
CODESIGN="${GG_CODESIGN:-build-system/flashgram-codesigning}"
OUTPUT_DIR="${GG_OUTPUT_DIR:-build-output/ipa}"
[ -f "$CONFIG" ] || { echo "ERROR: $CONFIG is missing." >&2; exit 1; }
[ -d "$CODESIGN/certs" ] && [ -d "$CODESIGN/profiles" ] || { echo "ERROR: $CODESIGN/{certs,profiles} is missing." >&2; exit 1; }

LOG="${GG_BUILD_LOG:-/tmp/flashgram-build-release.log}"
echo "config     : $CONFIG"
echo "signing    : $CODESIGN"
echo "build      : $BUILD_NUMBER (release_arm64)"
echo "log        : $LOG"
echo

build-system/FlashGramXcodeConfig.sh || exit 1
# Patches inside submodules (rules_apple, tgcalls) — same as FlashGramBuild.sh.
GG_PATCHES_ONLY=1 build-system/FlashGramBuild.sh || exit 1

mkdir -p "$OUTPUT_DIR"
python3 build-system/Make/Make.py --overrideXcodeVersion \
    --cacheDir ~/telegram-bazel-cache \
    build \
    --configurationPath "$CONFIG" \
    --codesigningInformationPath "$CODESIGN" \
    --buildNumber="$BUILD_NUMBER" --configuration=release_arm64 \
    --outputBuildArtifactsPath "$OUTPUT_DIR" \
    "$@" 2>&1 | tee "$LOG"

status=${PIPESTATUS[0]}
echo
if [ "$status" = "0" ] && [ -f "$OUTPUT_DIR/Telegram.ipa" ]; then
    mv "$OUTPUT_DIR/Telegram.ipa" "$OUTPUT_DIR/FlashGram.ipa" || exit 1
    if [ -f "$OUTPUT_DIR/Telegram.DSYMs.zip" ]; then
        mv "$OUTPUT_DIR/Telegram.DSYMs.zip" "$OUTPUT_DIR/FlashGram.DSYMs.zip" || exit 1
    fi
    echo "BUILD OK: $OUTPUT_DIR/FlashGram.ipa"
else
    echo "BUILD FAILED (exit $status) — errors:"
    grep -E "^ERROR:|error: " "$LOG" | head -20
    [ "$status" = "0" ] && status=1
fi
exit "$status"
