#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# No network or Cargo registry is needed. The Rust toolchain must have the macOS ARM64 target.
set -euo pipefail

if [[ $# != 1 || -z "$1" ]]; then
    echo "Usage: bash Engines/TinyASR/build.sh OUTPUT_BIN_DIRECTORY" >&2
    exit 2
fi
if [[ $(uname -s) != Darwin ]]; then
    echo "Building mimo-tiny requires macOS and Xcode Command Line Tools." >&2
    exit 1
fi
compiler=$(command -v "${RUSTC:-rustc}") || {
    echo 'rustc required (tested with Rust 1.94.0). Set RUSTC to a local compiler path.' >&2
    exit 1
}
if [[ "$compiler" != /* ]]; then compiler="$PWD/$compiler"; fi
mkdir -p "$1"
out=$(cd "$1" && pwd -P)
stage=$(mktemp -d "$out/.mimo-tiny.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT

cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
flags=(--edition=2024 --target=aarch64-apple-darwin -C target-cpu=apple-m1
       -C opt-level=3 -C codegen-units=1 -C panic=abort -C embed-bitcode=yes)
"$compiler" "${flags[@]}" --crate-type=rlib --crate-name tinyasr --cfg 'feature="std"' \
    vendor/tinyasr/src/lib.rs -o "$stage/libtinyasr.rlib"
"$compiler" "${flags[@]}" --crate-type=bin --crate-name mimo_tiny --extern "tinyasr=$stage/libtinyasr.rlib" \
    -C lto=thin -C strip=symbols main.rs -o "$stage/mimo-tiny"
mv -f "$stage/mimo-tiny" "$out/mimo-tiny"
