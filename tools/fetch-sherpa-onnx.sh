#!/bin/sh
# Downloads the prebuilt sherpa-onnx C API (and the onnxruntime it links) for
# macOS, verifies the checksums, and lays it out as <out>/lib + <out>/include.
# Run by build.zig; Zig caches the output directory.
#
# v1.12.40 is the last release whose Kokoro frontend phonemizes with espeak-ng
# (v2 only uses the lexicon and silently drops unknown words and numbers).
#
# usage: fetch-sherpa-onnx.sh <aarch64|x86_64> <out-dir>
set -eu

version=v1.12.40
case "$1" in
aarch64) arch=arm64 lib_sha=9e2cc320490fc30b4dd9e07045d578bb537989a070bbc5f2c47b4a3b8b03d277 ;;
x86_64) arch=x64 lib_sha=7379faf3afe949ab4361821883e4d366c363dc6d74148ed64cd223887feb5276 ;;
*) echo "unsupported architecture: $1" >&2; exit 1 ;;
esac
header_sha=437b1279047877167d8fadc74a60d47f3df514d703fdac1c1b6851da9bc2fdb4
out=$2
name=sherpa-onnx-$version-osx-$arch-shared-lib

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

curl -fsSL -o "$tmp/lib.tar.bz2" "https://github.com/k2-fsa/sherpa-onnx/releases/download/$version/$name.tar.bz2"
echo "$lib_sha  $tmp/lib.tar.bz2" | shasum -a 256 -c - >/dev/null
curl -fsSL -o "$tmp/c-api.h" "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/$version/sherpa-onnx/c-api/c-api.h"
echo "$header_sha  $tmp/c-api.h" | shasum -a 256 -c - >/dev/null

tar -xjf "$tmp/lib.tar.bz2" -C "$tmp"
mkdir -p "$out/lib" "$out/include"
# libsherpa-onnx-c-api links @rpath/libonnxruntime.1.24.4.dylib and has rpath @loader_path.
cp "$tmp/$name/lib/libsherpa-onnx-c-api.dylib" "$tmp/$name/lib/libonnxruntime.1.24.4.dylib" "$out/lib/"
cp "$tmp/c-api.h" "$out/include/"
