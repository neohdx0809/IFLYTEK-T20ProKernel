#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
set -Eeuo pipefail

# Matches build.config.common. Pin the Git commit, not a moving branch.
readonly revision=clang-r416183b
readonly commit=3f17560d9bd078537f29294c2bcf80b591821a09
readonly base_url=https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86

if [[ $(uname -s) != Linux || $(uname -m) != x86_64 ]]; then
    echo 'This Android prebuilt requires an x86_64 Linux host.' >&2
    exit 1
fi

TOOLCHAIN_DIR=${TOOLCHAIN_DIR:-${RUNNER_TEMP:-/tmp}/su30pro-toolchains/$revision}
mkdir -p "$TOOLCHAIN_DIR"
TOOLCHAIN_DIR=$(cd "$TOOLCHAIN_DIR" && pwd -P)
readonly marker="$TOOLCHAIN_DIR/.ci-toolchain-commit"

if [[ ! -x "$TOOLCHAIN_DIR/bin/clang" || ! -f "$marker" ]] ||
   [[ $(cat "$marker" 2>/dev/null) != "$commit" ]]; then
    archive=$(mktemp "${RUNNER_TEMP:-/tmp}/su30pro-clang.XXXXXX.tar.gz")
    trap 'rm -f "$archive"' EXIT
    url="$base_url/+archive/$commit/$revision.tar.gz"
    printf 'Downloading %s from pinned AOSP commit %s\n' "$revision" "$commit"
    curl --fail --location --retry 4 --retry-delay 10 --retry-all-errors \
        --connect-timeout 30 --max-time 1800 --output "$archive" "$url"
    sha256sum "$archive"
    tar -xzf "$archive" -C "$TOOLCHAIN_DIR"
    "$TOOLCHAIN_DIR/bin/clang" --version
    "$TOOLCHAIN_DIR/bin/ld.lld" --version
    printf '%s\n' "$commit" > "$marker"
fi

"$TOOLCHAIN_DIR/bin/clang" --version
"$TOOLCHAIN_DIR/bin/ld.lld" --version
printf 'Toolchain directory: %s\n' "$TOOLCHAIN_DIR"
