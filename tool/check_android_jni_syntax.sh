#!/usr/bin/env bash
# Offline Android-target syntax checks, not linking or device behavior tests.
set -euo pipefail
if [[ $# -ne 1 ]]; then
  echo "Usage: bash $0 <installed-ndk-directory>" >&2
  exit 2
fi
ndk="$1"
# Resolve relative input against the caller, before changing to the repository.
[[ "$ndk" = /* ]] || ndk="$PWD/$ndk"
cd "$(dirname "$0")/.."
# This worker runs on Linux x86_64; require an explicit existing NDK, never install one.
bin="$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin"
abis=(armeabi-v7a arm64-v8a x86_64)
targets=(armv7a-linux-androideabi21 aarch64-linux-android21 x86_64-linux-android21)
sources=(jni_helper.cpp core.cpp)
# Validate every translation unit and the complete matrix before any compiler.
for source in "${sources[@]}"; do
  source_path="android/core/src/main/cpp/$source"
  [[ -f "$source_path" ]] || { echo "Missing JNI source: $source_path" >&2; exit 2; }
done
shared_header="android/core/src/main/cpp/jni_helper.h"
[[ -f "$shared_header" ]] || { echo "Missing shared JNI header: $shared_header" >&2; exit 2; }
for i in "${!abis[@]}"; do
  compiler="$bin/${targets[$i]}-clang++"
  header="android/core/src/main/cpp/includes/${abis[$i]}/libclash.h"
  [[ -f "$compiler" && -x "$compiler" ]] || { echo "Missing NDK compiler: $compiler" >&2; exit 2; }
  [[ -f "$header" ]] || { echo "Missing generated Go header: $header" >&2; exit 2; }
  bridge_header="android/core/src/main/cpp/includes/${abis[$i]}/bride.h"
  [[ -f "$bridge_header" ]] || { echo "Missing JNI bridge header: $bridge_header" >&2; exit 2; }
done
for i in "${!abis[@]}"; do
  for source in "${sources[@]}"; do
    "$bin/${targets[$i]}-clang++" -std=c++17 -fno-exceptions -fno-rtti -fsyntax-only \
      -Iandroid/core/src/main/cpp \
      -I"android/core/src/main/cpp/includes/${abis[$i]}" \
      "android/core/src/main/cpp/$source"
    printf 'PASS Android API 21 syntax: %s %s\n' "${abis[$i]}" "$source"
  done
done
echo 'Android JNI syntax checks passed (3 ABIs x 2 translation units); no link or device verification'
