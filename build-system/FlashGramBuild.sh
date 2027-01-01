#!/bin/bash
# Build Ghostgram for the simulator (debug_sim_arm64), with bazel's progress visible.
#
#   build-system/FlashGramBuild.sh [extra Make.py args...]      e.g. --continueOnError
#
# Config: build-system/flashgram-configuration.json (gitignored, holds api_id / api_hash /
# team_id; the committed template is flashgram-configuration.example.json).
# Signing: the simulator ignores signatures, but Make.py still resolves aps-environment from a
# profile whose application-identifier is <team_id>.<bundle_id>. The fake profiles are issued for
# ph.telegra.Telegraph, so the Ghostgram profiles (build-system/flashgram-codesigning, gitignored)
# are used when present; GG_CODESIGN overrides.
#
# Do not pipe this through grep: bazel's "[N / TOTAL] <action>" line is the only progress
# indicator. The full output goes to the log named below.

set -uo pipefail
cd "$(dirname "$0")/.."

CONFIG="build-system/flashgram-configuration.json"
# FlashGramBuildRelease.sh calls this file with GG_PATCHES_ONLY=1 just for the patch step and checks
# its own configuration afterwards.
if [ "${GG_PATCHES_ONLY:-0}" != "1" ]; then
    [ -f "$CONFIG" ] || { echo "ERROR: $CONFIG is missing — copy flashgram-configuration.example.json and fill in the keys." >&2; exit 1; }
fi
CODESIGN="${GG_CODESIGN:-build-system/flashgram-codesigning}"
[ -d "$CODESIGN/profiles" ] || CODESIGN="build-system/fake-codesigning"

LOG="${GG_BUILD_LOG:-/tmp/flashgram-build.log}"
echo "config     : $CONFIG"
echo "signing    : $CODESIGN"
echo "log        : $LOG"
echo

build-system/FlashGramXcodeConfig.sh || exit 1

# Our changes inside submodules live as patches (a submodule commit would point at nothing upstream).
# Each is applied once per checkout; an already-applied patch is left alone.
apply_patch() {
    local dir="$1" patch="$2"
    # From the root: a checkout copied from another Mac keeps `.git` files of submodules that point nowhere, and git
    # refuses to do anything inside of such a folder.
    if git apply --directory="$dir" --check "$patch" 2>/dev/null; then
        git apply --directory="$dir" "$patch" && echo "patched    : $dir ($patch)"
    elif ! git apply --directory="$dir" --reverse --check "$patch" 2>/dev/null; then
        echo "ERROR: $patch neither applies nor is already applied — $dir changed, update the patch." >&2
        exit 1
    fi
}
# rules_apple's strip action ignores --action_env (see FlashGramXcodeConfig.sh).
apply_patch build-system/bazel-rules/rules_apple build-system/GGPatches/rules_apple-strip-shell-env.patch
# Masks and the virtual camera in calls (W3-2): the frame hook in tgcalls' camera capturer.
apply_patch submodules/TgVoipWebrtc/tgcalls build-system/GGPatches/tgcalls-call-camera-masks.patch

# FlashGramBuildRelease.sh reuses the patch step only.
[ "${GG_PATCHES_ONLY:-0}" = "1" ] && exit 0

python3 build-system/Make/Make.py --overrideXcodeVersion \
    --cacheDir ~/telegram-bazel-cache \
    build \
    --configurationPath "$CONFIG" \
    --codesigningInformationPath "$CODESIGN" \
    --buildNumber=1 --configuration=debug_sim_arm64 \
    "$@" 2>&1 | tee "$LOG"

# PIPESTATUS[0] is Make.py's status; [1] would be tee's, which is always 0.
status=${PIPESTATUS[0]}
echo
if [ "$status" = "0" ]; then
    echo "BUILD OK"
else
    echo "BUILD FAILED (exit $status) — errors:"
    grep -E "^ERROR:|error: " "$LOG" | head -20
fi
exit "$status"
