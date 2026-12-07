#!/usr/bin/env bash
set -euo pipefail
if [[ $# -gt 1 ]]; then
  printf 'Usage: bash %s [generated-header-directory]\n' "$0" >&2
  exit 2
fi
# Assertion/fatal-path regressions must fail without leaving large core dumps
# in the caller's working tree. This limit is inherited by every host fixture.
ulimit -c 0
cd "$(dirname "$0")/.."
java_home="${JAVA_HOME:-/usr/lib/jvm/java-17-openjdk-amd64}"
# Opt in per invocation without changing release/Android build flags.
# Fail rather than silently ignoring a misspelled sanitizer setting.
sanitizer_flags=()
case "${JNI_HOST_UBSAN:-0}" in
  0) ;;
  1) sanitizer_flags=(-fsanitize=undefined -fno-sanitize-recover=undefined) ;;
  *) printf '%s\n' 'JNI_HOST_UBSAN must be 0 or 1' >&2; exit 2 ;;
esac
header_dir="${1:-android/core/src/main/cpp/includes/arm64-v8a}"
[[ -f "$header_dir/libclash.h" ]] || {
  printf 'Missing generated Go header: %s/libclash.h\n' "$header_dir" >&2
  exit 2
}
for header in "$java_home/include/jni.h" "$java_home/include/linux/jni_md.h"; do
  [[ -f "$header" ]] || {
    printf 'Missing host JNI header: %s\n' "$header" >&2
    exit 2
  }
done
compiler="${CXX:-g++}"
compiler_path="$(command -v -- "$compiler" || true)"
[[ -f "$compiler_path" && -x "$compiler_path" ]] || {
  printf 'Missing executable host C++ compiler: %s\n' "$compiler" >&2
  exit 2
}
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
"$compiler" "${sanitizer_flags[@]}" -std=c++17 -ffunction-sections -fdata-sections -Wl,--gc-sections \
  -I"$java_home/include" -I"$java_home/include/linux" \
  -Iandroid/core/src/main/cpp -I"$header_dir" \
  android/tests/native/tun_start_failure_test.cpp -o "$out/tun_start_failure_test"
"$out/tun_start_failure_test"

"$compiler" "${sanitizer_flags[@]}" -std=c++17 -ffunction-sections -fdata-sections -Wl,--gc-sections \
  -I"$java_home/include" -I"$java_home/include/linux" \
  -Iandroid/core/src/main/cpp -I"$header_dir" \
  android/tests/native/callback_retention_test.cpp -o "$out/callback_retention_test"
"$out/callback_retention_test"

"$compiler" "${sanitizer_flags[@]}" -std=c++17 -ffunction-sections -fdata-sections -Wl,--gc-sections \
  -I"$java_home/include" -I"$java_home/include/linux" \
  -Iandroid/core/src/main/cpp -I"$header_dir" \
  android/tests/native/jni_string_failure_test.cpp -o "$out/jni_string_failure_test"
"$out/jni_string_failure_test"

"$compiler" "${sanitizer_flags[@]}" -std=c++17 -ffunction-sections -fdata-sections -Wl,--gc-sections \
  -I"$java_home/include" -I"$java_home/include/linux" \
  -Iandroid/core/src/main/cpp -I"$header_dir" \
  android/tests/native/jni_string_helper_test.cpp -o "$out/jni_string_helper_test"
"$out/jni_string_helper_test"

for fixture in jni_returned_string_test resolver_returned_string_test jni_daemon_thread_lifetime_test jni_tls_key_initialization_failure_test jni_initialization_failure_test; do
  "$compiler" "${sanitizer_flags[@]}" -std=c++17 -pthread -ffunction-sections -fdata-sections -Wl,--gc-sections \
    -I"$java_home/include" -I"$java_home/include/linux" \
    -Iandroid/core/src/main/cpp -I"$header_dir" \
    "android/tests/native/$fixture.cpp" -o "$out/$fixture"
  "$out/$fixture"
done
echo 'JNI TUN, callback-retention, string conversion, and thread-attachment host fixtures passed (9 fixtures)'
