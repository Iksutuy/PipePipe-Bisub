#!/usr/bin/env bash
#
# Build a PipePipe APK with the bisub (bilingual subtitle) patches applied.
#
# Usage:
#   ./build.sh                                # default refs from .upstream-state
#   ./build.sh <client_ref> [extractor_ref]   # e.g. ./build.sh dev main
#   ./build.sh dev main --keep-source         # keep the cloned source directory
#
# Requirements: git, JDK 25, Android SDK (ANDROID_HOME or local.properties).
# Note: the local machine in this environment only has JDK 21 and no Android
# SDK configured, so CI is the compile/test gate; fallbacks below match the
# current v5.7.1 patch stack (client 994c63dd / extractor 3f0e7424).
#
# NOTE: PipePipeClient's settings.gradle has includeBuild('../PipePipeExtractor'),
# so both repos are cloned side by side under src/ with their original names.

set -euo pipefail

CLIENT_URL="https://github.com/InfinityLoop1308/PipePipeClient.git"
EXTRACTOR_URL="https://github.com/InfinityLoop1308/PipePipeExtractor.git"
# The CI writes the upstream SHAs it last built into .upstream-state. Use them
# as the local default so a manual build reproduces CI instead of silently
# staying on an old baseline. The env overrides are handy for testing a
# specific upstream ref without editing the repository.
WORKDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UPSTREAM_STATE="$WORKDIR/.upstream-state"
state_value() {
    [ -f "$UPSTREAM_STATE" ] || return 0
    sed -n "s/^$1=//p" "$UPSTREAM_STATE" | head -n1 | tr -d '\r'
}
# Only trust .upstream-state when it was written for the current patch tree.
# A rebase (e.g. the v5.7.1 sync) leaves the previous state file pointing at
# refs that may not even exist on the new remote; those old SHAs cannot apply
# the new patches, so fall back to the pinned v5.7.1 refs with a warning.
CURRENT_PATCH_HASH=$(git -C "$WORKDIR" ls-tree -r HEAD -- patches patches-extractor .github/workflows/build.yml debug.keystore .gitattributes 2>/dev/null | sha256sum | cut -d' ' -f1 || true)
STATE_PATCH_HASH=$(state_value patch_hash)
STATE_CLIENT=$(state_value client)
STATE_EXTRACTOR=$(state_value extractor)
if [ -n "$CURRENT_PATCH_HASH" ] && [ "$CURRENT_PATCH_HASH" != "$STATE_PATCH_HASH" ]; then
    echo "WARNING: .upstream-state patch_hash is stale for this patch tree; using pinned v5.7.1 refs (client 994c63dd / extractor 3f0e7424)." >&2
    STATE_CLIENT=""
    STATE_EXTRACTOR=""
fi
DEFAULT_CLIENT_REF="${BISUB_CLIENT_REF:-$STATE_CLIENT}"
DEFAULT_CLIENT_REF="${DEFAULT_CLIENT_REF:-994c63ddd3596e713557ba0db6caec796c705f24}"
DEFAULT_EXTRACTOR_REF="${BISUB_EXTRACTOR_REF:-$STATE_EXTRACTOR}"
DEFAULT_EXTRACTOR_REF="${DEFAULT_EXTRACTOR_REF:-3f0e7424adbfa2656668c7055dcbfe7aa81f1b27}"

CLIENT_REF="${1:-$DEFAULT_CLIENT_REF}"
EXTRACTOR_REF="${2:-$DEFAULT_EXTRACTOR_REF}"
KEEP_SOURCE="${3:-}"

SRC_DIR="$WORKDIR/src"
PATCH_DIR="$WORKDIR/patches"
PATCH_DIR_EXT="$WORKDIR/patches-extractor"

echo "==> Cleaning previous source"
rm -rf "$SRC_DIR"
mkdir -p "$SRC_DIR"

echo "==> Cloning upstream PipePipeClient ($CLIENT_REF)"
# core.autocrlf=false: `git am` matches upstream context lines byte-for-byte and
# needs them to stay LF. On Windows the default autocrlf=true checks the tree out
# as CRLF, so every context-bearing hunk fails with "does not match index".
git -c core.autocrlf=false clone "$CLIENT_URL" "$SRC_DIR/PipePipeClient"
cd "$SRC_DIR/PipePipeClient"
git config core.autocrlf false
git checkout "$CLIENT_REF"

echo "==> Cloning upstream PipePipeExtractor ($EXTRACTOR_REF)"
git -c core.autocrlf=false clone "$EXTRACTOR_URL" "$SRC_DIR/PipePipeExtractor"
cd "$SRC_DIR/PipePipeExtractor"
git config core.autocrlf false
git checkout "$EXTRACTOR_REF"

echo "==> Applying bisub patches"
cd "$SRC_DIR/PipePipeClient"
# `git am` creates commits: a fresh machine without a global git identity would
# otherwise abort with "Please tell me who you are".
git config user.name "bisub-build"
git config user.email "bisub-build@localhost"
git am "$PATCH_DIR"/*.patch
echo "    Patches applied cleanly."

cd "$SRC_DIR/PipePipeExtractor"
git config user.name "bisub-build"
git config user.email "bisub-build@localhost"
if compgen -G "$PATCH_DIR_EXT/*.patch" >/dev/null; then
    git am "$PATCH_DIR_EXT"/*.patch
    echo "    Extractor patches applied cleanly."
fi

echo "==> Building debug APK (signed with the committed debug.keystore)"
# app/build.gradle signs the debug APK with KEY_PATH when the KEY_* env vars are
# set (patch 0061), so local builds share the signature of the CI releases: a
# local APK can be installed over a release and vice versa. Without this, AGP
# would generate a random debug key per machine and Android would refuse the
# update with INSTALL_FAILED_UPDATE_INCOMPATIBLE.
export KEY_PATH="$WORKDIR/debug.keystore"
export KEY_STORE_PASSWORD="android"
export KEY_ALIAS="androiddebugkey"
export KEY_PASSWORD="android"
# Point the in-app update checker at the repository the build comes from. CI
# passes github.repository; for a local build derive it from origin so a fork
# APK never offers the upstream (or parent) project's releases.
UPDATE_REPO="${BISUB_UPDATE_REPO:-}"
if [ -z "$UPDATE_REPO" ]; then
    REMOTE_URL="$(git -C "$WORKDIR" remote get-url origin 2>/dev/null || true)"
    UPDATE_REPO="$(printf '%s\n' "$REMOTE_URL" \
        | sed -nE 's#.*github\.com[:/]([^/]+/[^/]+?)(\.git)?$#\1#p' | head -n1)"
fi
cd "$SRC_DIR/PipePipeClient"
if [ -n "$UPDATE_REPO" ]; then
    echo "==> Update checker repository: $UPDATE_REPO"
    ./gradlew assembleDebug --stacktrace -DskipFormatKtlint \
        "-PbisubUpdateRepo=$UPDATE_REPO"
else
    ./gradlew assembleDebug --stacktrace -DskipFormatKtlint
fi

echo ""
echo "==> Done. APK location:"
find "$SRC_DIR/PipePipeClient/app/build/outputs" -name "*.apk" -exec ls -lh {} \;

if [ "$KEEP_SOURCE" != "--keep-source" ]; then
    echo "==> Cleaning up source directory"
    cd "$WORKDIR"
    rm -rf "$SRC_DIR"
fi
