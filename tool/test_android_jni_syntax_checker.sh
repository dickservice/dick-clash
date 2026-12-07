#!/usr/bin/env bash
# Hermetic runner-contract tests: fake compilers are NOT Android syntax evidence.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
mkdir -p "$out/repo/tool" "$out/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin"
cp tool/check_android_jni_syntax.sh "$out/repo/tool/"
abis=(armeabi-v7a arm64-v8a x86_64)
targets=(armv7a-linux-androideabi21 aarch64-linux-android21 x86_64-linux-android21)
bin="$out/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin"
export CHECKER_TEST_LOG="$out/invocations"
export CHECKER_TEST_FAIL=''
export CHECKER_TEST_DIAGNOSTIC=''
export CHECKER_TEST_SUCCESS_OUTPUT=''
export CHECKER_TEST_EXIT=17
for i in "${!abis[@]}"; do
  mkdir -p "$out/repo/android/core/src/main/cpp/includes/${abis[$i]}"
  touch "$out/repo/android/core/src/main/cpp/includes/${abis[$i]}/libclash.h"
  touch "$out/repo/android/core/src/main/cpp/includes/${abis[$i]}/bride.h"
  cat > "$bin/${targets[$i]}-clang++" <<'COMPILER'
#!/usr/bin/env bash
set -euo pipefail
[[ $# -eq 7 && "$1" == -std=c++17 && "$2" == -fno-exceptions ]]
[[ "$3" == -fno-rtti && "$4" == -fsyntax-only ]]
[[ "$5" == -Iandroid/core/src/main/cpp ]]
case "${0##*/}" in
  armv7a-*) abi=armeabi-v7a ;;
  aarch64-*) abi=arm64-v8a ;;
  x86_64-*) abi=x86_64 ;;
  *) exit 91 ;;
esac
[[ "$6" == "-Iandroid/core/src/main/cpp/includes/$abi" ]]
case "$7" in
  android/core/src/main/cpp/jni_helper.cpp|android/core/src/main/cpp/core.cpp) ;;
  *) exit 92 ;;
esac
printf '%s %s\n' "$abi" "${7##*/}" >> "$CHECKER_TEST_LOG"
if [[ "$abi ${7##*/}" == "$CHECKER_TEST_FAIL" ]]; then
  if [[ -n "$CHECKER_TEST_DIAGNOSTIC" ]]; then
    printf '%s\n' "$CHECKER_TEST_DIAGNOSTIC" >&2
  fi
  exit "$CHECKER_TEST_EXIT"
fi
if [[ -n "$CHECKER_TEST_SUCCESS_OUTPUT" ]]; then
  printf 'compiler note: %s %s\n' "$abi" "${7##*/}"
  printf 'compiler warning: %s %s: literal * [detail]\n' "$abi" "${7##*/}" >&2
fi
COMPILER
  chmod +x "$bin/${targets[$i]}-clang++"
done
# Empty files are sufficient: these fixtures test preflight/control flow only.
for source in jni_helper.cpp core.cpp; do
  touch "$out/repo/android/core/src/main/cpp/$source"
done
touch "$out/repo/android/core/src/main/cpp/jni_helper.h"
checker="$out/repo/tool/check_android_jni_syntax.sh"
run_expect() {
  local expected="$1"
  shift
  : > "$CHECKER_TEST_LOG"
  local actual=0
  bash "$checker" "$@" > "$out/stdout" 2> "$out/stderr" || actual=$?
  [[ "$actual" -eq "$expected" ]] || {
    echo "Expected exit $expected, got $actual" >&2
    cat "$out/stdout" "$out/stderr" >&2
    exit 1
  }
}
run_expect 2
[[ ! -s "$CHECKER_TEST_LOG" ]]
run_expect 2 "$out/ndk" unexpected-extra-argument
[[ ! -s "$CHECKER_TEST_LOG" && ! -s "$out/stdout" ]]
printf 'Usage: bash %s <installed-ndk-directory>\n' \
  "$checker" > "$out/expected-stderr"
cmp "$out/expected-stderr" "$out/stderr"
run_expect 2 "$out/nonexistent"
[[ ! -s "$CHECKER_TEST_LOG" ]]
# A missing LAST compiler must prevent even the first compiler invocation.
mv "$bin/${targets[2]}-clang++" "$out/saved-compiler"
run_expect 2 "$out/ndk"
[[ ! -s "$CHECKER_TEST_LOG" && ! -s "$out/stdout" ]]
grep -q 'Missing NDK compiler:' "$out/stderr"
mv "$out/saved-compiler" "$bin/${targets[2]}-clang++"
# Existing but non-executable compiler wrappers are also invalid. Check every
# ABI, especially later entries: preflight must not start a partial matrix.
for target in "${targets[@]}"; do
  compiler="$bin/$target-clang++"
  chmod -x "$compiler"
  run_expect 2 "$out/ndk"
  [[ ! -s "$CHECKER_TEST_LOG" && ! -s "$out/stdout" ]]
  grep -Fxq "Missing NDK compiler: $compiler" "$out/stderr"
  chmod +x "$compiler"
done
# A searchable directory satisfies -x but is not a compiler. Reject it in
# preflight for every ABI, before running any earlier matrix entries.
for target in "${targets[@]}"; do
  compiler="$bin/$target-clang++"
  mv "$compiler" "$out/saved-compiler"
  mkdir "$compiler"
  run_expect 2 "$out/ndk"
  [[ ! -s "$CHECKER_TEST_LOG" && ! -s "$out/stdout" ]]
  grep -Fxq "Missing NDK compiler: $compiler" "$out/stderr"
  rmdir "$compiler"
  mv "$out/saved-compiler" "$compiler"
done
# A dangling launcher symlink must not pass preflight for any ABI.
for target in "${targets[@]}"; do
  compiler="$bin/$target-clang++"
  mv "$compiler" "$out/saved-compiler"
  ln -s "$out/missing compiler target" "$compiler"
  run_expect 2 "$out/ndk"
  [[ ! -s "$CHECKER_TEST_LOG" && ! -s "$out/stdout" ]]
  grep -Fxq "Missing NDK compiler: $compiler" "$out/stderr"
  rm "$compiler"
  mv "$out/saved-compiler" "$compiler"
done
# Generated Go headers are an independent prerequisite for every ABI. Both
# absent paths and directories must fail before any compiler runs, even when
# the bad header belongs to the last ABI in the matrix.
for abi in "${abis[@]}"; do
  header="android/core/src/main/cpp/includes/$abi/libclash.h"
  header_path="$out/repo/$header"
  mv "$header_path" "$out/saved-header"
  for kind in missing directory; do
    if [[ "$kind" == directory ]]; then
      mkdir "$header_path"
    fi
    run_expect 2 "$out/ndk"
    [[ ! -s "$CHECKER_TEST_LOG" && ! -s "$out/stdout" ]]
    printf 'Missing generated Go header: %s\n' "$header" > "$out/expected-stderr"
    cmp "$out/expected-stderr" "$out/stderr"
  done
  rmdir "$header_path"
  mv "$out/saved-header" "$header_path"
done
# core.cpp directly includes bride.h from each ABI directory. Validate all
# bridge headers before compiling jni_helper.cpp or an earlier ABI, too.
for abi in "${abis[@]}"; do
  header="android/core/src/main/cpp/includes/$abi/bride.h"
  header_path="$out/repo/$header"
  mv "$header_path" "$out/saved-bridge-header"
  for kind in missing directory; do
    if [[ "$kind" == directory ]]; then
      mkdir "$header_path"
    fi
    run_expect 2 "$out/ndk"
    [[ ! -s "$CHECKER_TEST_LOG" && ! -s "$out/stdout" ]]
    printf 'Missing JNI bridge header: %s\n' "$header" > "$out/expected-stderr"
    cmp "$out/expected-stderr" "$out/stderr"
  done
  rmdir "$header_path"
  mv "$out/saved-bridge-header" "$header_path"
done
# A generated header symlink whose target disappeared is not a usable staged
# header. Check both header types for every ABI, with exact diagnostics and no
# partial compiler matrix (particularly for the last ABI).
for abi in "${abis[@]}"; do
  for name in libclash.h bride.h; do
    header="android/core/src/main/cpp/includes/$abi/$name"
    header_path="$out/repo/$header"
    mv "$header_path" "$out/saved-dangling-header"
    ln -s "$out/missing generated header target" "$header_path"
    run_expect 2 "$out/ndk"
    [[ ! -s "$CHECKER_TEST_LOG" && ! -s "$out/stdout" ]]
    if [[ "$name" == libclash.h ]]; then
      printf 'Missing generated Go header: %s\n' "$header"
    else
      printf 'Missing JNI bridge header: %s\n' "$header"
    fi > "$out/expected-stderr"
    cmp "$out/expected-stderr" "$out/stderr"
    [[ -L "$header_path" && ! -e "$header_path" ]]
    rm "$header_path"
    mv "$out/saved-dangling-header" "$header_path"
  done
done
# An unusable translation unit must prevent all compiler invocations,
# including when the bad path would otherwise compile second. Directories
# and dangling links must fail preflight, not reach a compiler as source input.
for source in jni_helper.cpp core.cpp; do
  source_path="$out/repo/android/core/src/main/cpp/$source"
  mv "$source_path" "$out/saved-source"
  for kind in missing directory dangling-symlink; do
    case "$kind" in
      directory) mkdir "$source_path" ;;
      dangling-symlink) ln -s "$out/missing source target" "$source_path" ;;
    esac
    run_expect 2 "$out/ndk"
    [[ ! -s "$CHECKER_TEST_LOG" && ! -s "$out/stdout" ]]
    printf 'Missing JNI source: android/core/src/main/cpp/%s\n' "$source" > "$out/expected-stderr"
    cmp "$out/expected-stderr" "$out/stderr"
    case "$kind" in
      directory) rmdir "$source_path" ;;
      dangling-symlink) rm "$source_path" ;;
    esac
  done
  mv "$out/saved-source" "$source_path"
done
# Both translation units include the shared JNI header. Reject absent,
# directory, or dangling-symlink headers before invoking any compiler.
shared_header="$out/repo/android/core/src/main/cpp/jni_helper.h"
mv "$shared_header" "$out/saved-shared-header"
for kind in missing directory dangling-symlink; do
  case "$kind" in
    directory) mkdir "$shared_header" ;;
    dangling-symlink) ln -s "$out/missing shared header" "$shared_header" ;;
  esac
  run_expect 2 "$out/ndk"
  [[ ! -s "$CHECKER_TEST_LOG" && ! -s "$out/stdout" ]]
  printf '%s\n' 'Missing shared JNI header: android/core/src/main/cpp/jni_helper.h' > "$out/expected-stderr"
  cmp "$out/expected-stderr" "$out/stderr"
  case "$kind" in
    directory) rmdir "$shared_header" ;;
    dangling-symlink) rm "$shared_header" ;;
  esac
done
mv "$out/saved-shared-header" "$shared_header"
# Verify the exact ABI/source matrix, ordering, and success reporting.
run_expect 0 "$out/ndk"
for abi in "${abis[@]}"; do
  printf '%s jni_helper.cpp\n%s core.cpp\n' "$abi" "$abi"
done > "$out/expected"
cmp "$out/expected" "$CHECKER_TEST_LOG"
[[ $(grep -c '^PASS Android API 21 syntax:' "$out/stdout") -eq 6 ]]
grep -q 'no link or device verification' "$out/stdout"
# Successful compilers may still emit notes and warnings. Preserve both streams
# exactly, interleaving stdout notes with their own PASS rather than hiding or
# reclassifying diagnostics as a matrix failure.
export CHECKER_TEST_SUCCESS_OUTPUT=1
run_expect 0 "$out/ndk"
cmp "$out/expected" "$CHECKER_TEST_LOG"
: > "$out/expected-stdout"
: > "$out/expected-stderr"
while IFS= read -r entry; do
  printf 'compiler note: %s\nPASS Android API 21 syntax: %s\n' "$entry" "$entry" >> "$out/expected-stdout"
  printf 'compiler warning: %s: literal * [detail]\n' "$entry" >> "$out/expected-stderr"
done < "$out/expected"
printf '%s\n' 'Android JNI syntax checks passed (3 ABIs x 2 translation units); no link or device verification' >> "$out/expected-stdout"
cmp "$out/expected-stdout" "$out/stdout"
cmp "$out/expected-stderr" "$out/stderr"
export CHECKER_TEST_SUCCESS_OUTPUT=''
# Installed NDK launchers may be symlinks. The regular-file preflight must
# follow valid symlinks, including targets whose absolute path contains spaces.
mkdir "$out/compiler targets"
for target in "${targets[@]}"; do
  compiler="$bin/$target-clang++"
  mv "$compiler" "$out/compiler targets/$target-clang++"
  ln -s "$out/compiler targets/$target-clang++" "$compiler"
done
run_expect 0 "$out/ndk"
cmp "$out/expected" "$CHECKER_TEST_LOG"
sed 's/^/PASS Android API 21 syntax: /' "$out/expected" > "$out/expected-stdout"
printf '%s\n' 'Android JNI syntax checks passed (3 ABIs x 2 translation units); no link or device verification' >> "$out/expected-stdout"
cmp "$out/expected-stdout" "$out/stdout"
[[ ! -s "$out/stderr" ]]
for target in "${targets[@]}"; do
  compiler="$bin/$target-clang++"
  rm "$compiler"
  mv "$out/compiler targets/$target-clang++" "$compiler"
done
# Generated Go/bridge headers may be staged through symlinks. Validate the
# complete matrix with all six headers linked to regular files in a directory
# containing spaces; unlike dangling-link rejection, these must be accepted.
mkdir "$out/generated header targets"
for abi in "${abis[@]}"; do
  for name in libclash.h bride.h; do
    header="$out/repo/android/core/src/main/cpp/includes/$abi/$name"
    target="$out/generated header targets/$abi-$name"
    mv "$header" "$target"
    ln -s "$target" "$header"
  done
done
run_expect 0 "$out/ndk"
cmp "$out/expected" "$CHECKER_TEST_LOG"
cmp "$out/expected-stdout" "$out/stdout"
[[ ! -s "$out/stderr" ]]
for abi in "${abis[@]}"; do
  for name in libclash.h bride.h; do
    header="$out/repo/android/core/src/main/cpp/includes/$abi/$name"
    rm "$header"
    mv "$out/generated header targets/$abi-$name" "$header"
  done
done
# Valid source/header links must remain usable in staged source checkouts.
mkdir "$out/source targets"
source_files=(jni_helper.cpp core.cpp jni_helper.h)
for name in "${source_files[@]}"; do
  source_path="$out/repo/android/core/src/main/cpp/$name"
  target="$out/source targets/$name"
  mv "$source_path" "$target"
  ln -s "$target" "$source_path"
done
run_expect 0 "$out/ndk"
cmp "$out/expected" "$CHECKER_TEST_LOG"
cmp "$out/expected-stdout" "$out/stdout"
[[ ! -s "$out/stderr" ]]
for name in "${source_files[@]}"; do
  source_path="$out/repo/android/core/src/main/cpp/$name"
  target="$out/source targets/$name"
  [[ -L "$source_path" && -f "$target" && ! -s "$target" ]]
  [[ "$(readlink "$source_path")" == "$target" ]]
  rm "$source_path"
  mv "$target" "$source_path"
done
# NDK paths are caller-relative, even outside the checkout and with spaces.
mkdir -p "$out/caller directory"
mv "$out/ndk" "$out/installed ndk"
(
  cd "$out/caller directory"
  run_expect 0 '../installed ndk'
  cmp "$out/expected" "$CHECKER_TEST_LOG"
  [[ $(grep -c '^PASS Android API 21 syntax:' "$out/stdout") -eq 6 ]]
  grep -q 'Android JNI syntax checks passed' "$out/stdout"
)
# Absolute NDK paths with spaces must work from that same external cwd.
(
  cd "$out/caller directory"
  run_expect 0 "$out/installed ndk"
  cmp "$out/expected" "$CHECKER_TEST_LOG"
  [[ $(grep -c '^PASS Android API 21 syntax:' "$out/stdout") -eq 6 ]]
)
mv "$out/installed ndk" "$out/ndk"
# Fail each matrix position, including the first (no PASS) and last (no
# subsequent compiler to expose a swallowed failure). The failing invocation
# is logged, but only its successful predecessors may be reported as PASS.
position=0
while IFS= read -r entry; do
  position=$((position + 1))
  export CHECKER_TEST_FAIL="$entry"
  run_expect 17 "$out/ndk"
  head -n "$position" "$out/expected" > "$out/expected-partial"
  cmp "$out/expected-partial" "$CHECKER_TEST_LOG"
  head -n "$((position - 1))" "$out/expected" |
    sed 's/^/PASS Android API 21 syntax: /' > "$out/expected-stdout"
  cmp "$out/expected-stdout" "$out/stdout"
  ! grep -q 'Android JNI syntax checks passed' "$out/stdout"
done < "$out/expected"
[[ "$position" -eq 6 ]]
# Preserve compiler diagnostics and the actual nonzero exit status, not just
# one hard-coded failure code. No later ABI may obscure the failing compiler.
position=0
statuses=(1 2 42 126 127 137)
while IFS= read -r entry; do
  export CHECKER_TEST_FAIL="$entry"
  export CHECKER_TEST_EXIT="${statuses[$position]}"
  export CHECKER_TEST_DIAGNOSTIC="fixture compiler: $entry
source.cpp:7:3: error: sentinel diagnostic
  detail with spaces and * literal glob"
  position=$((position + 1))
  run_expect "$CHECKER_TEST_EXIT" "$out/ndk"
  head -n "$position" "$out/expected" > "$out/expected-partial"
  cmp "$out/expected-partial" "$CHECKER_TEST_LOG"
  head -n "$((position - 1))" "$out/expected" |
    sed 's/^/PASS Android API 21 syntax: /' > "$out/expected-stdout"
  cmp "$out/expected-stdout" "$out/stdout"
  printf '%s\n' "$CHECKER_TEST_DIAGNOSTIC" > "$out/expected-stderr"
  cmp "$out/expected-stderr" "$out/stderr"
done < "$out/expected"
[[ "$position" -eq 6 ]]
echo 'JNI syntax checker contract tests passed (59 scenarios; fake compilers only)'
