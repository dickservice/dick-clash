#!/usr/bin/env bash
# Hermetic runner-contract tests: fake compiler/binaries, not JNI evidence.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
mkdir -p "$out/headers with spaces" "$out/java home/include/linux"
: > "$out/headers with spaces/libclash.h"
: > "$out/java home/include/jni.h"
: > "$out/java home/include/linux/jni_md.h"
cat > "$out/fake compiler" <<'COMPILER'
#!/usr/bin/env bash
set -euo pipefail
# The runner must contain assertion/fatal-path core dumps in compiler children
# as well as fixture children, independently of the caller's soft limit.
[[ "$(ulimit -c)" == 0 ]]
ubsan=0
fatal=0
pthread=0
cpp17=0
function_sections=0
data_sections=0
gc_sections=0
output=''
source=''
includes=()
while (($#)); do
  case "$1" in
    -fsanitize=undefined) ubsan=$((ubsan + 1)) ;;
    -fno-sanitize-recover=undefined) fatal=$((fatal + 1)) ;;
    -pthread) pthread=$((pthread + 1)) ;;
    -std=c++17) cpp17=$((cpp17 + 1)) ;;
    -ffunction-sections) function_sections=$((function_sections + 1)) ;;
    -fdata-sections) data_sections=$((data_sections + 1)) ;;
    -Wl,--gc-sections) gc_sections=$((gc_sections + 1)) ;;
    -I*) includes+=("${1#-I}") ;;
    -o) shift; output="$1" ;;
    android/tests/native/*.cpp) source="${1##*/}"; source="${source%.cpp}" ;;
  esac
  shift
done
[[ "$ubsan" == "$EXPECT_UBSAN" && "$fatal" == "$EXPECT_UBSAN" ]]
[[ "$cpp17" == 1 && "$function_sections" == 1 && "$data_sections" == 1 && "$gc_sections" == 1 ]]
[[ -n "$source" && -n "$output" ]]
[[ "${#includes[@]}" == 4 ]]
[[ "${includes[0]}" == "$JAVA_HOME/include" ]]
[[ "${includes[1]}" == "$JAVA_HOME/include/linux" ]]
[[ "${includes[2]}" == android/core/src/main/cpp ]]
[[ "${includes[3]}" == "$EXPECT_HEADER_DIR" ]]
case "$source" in
  jni_returned_string_test|resolver_returned_string_test|jni_daemon_thread_lifetime_test|jni_tls_key_initialization_failure_test|jni_initialization_failure_test)
    [[ "$pthread" == 1 ]] ;;
  *) [[ "$pthread" == 0 ]] ;;
esac
printf 'compile %s\n' "$source" >> "$RUNNER_LOG"
if [[ "$source" == "${FAIL_COMPILE:-}" ]]; then exit 23; fi
printf '#!/usr/bin/env bash\n[[ "$(ulimit -c)" == 0 ]] || exit 31\nprintf "run %%s\\n" %q >> "$RUNNER_LOG"\n' "$source" > "$output"
if [[ "$source" == "${FAIL_RUN:-}" ]]; then printf 'exit 29\n' >> "$output"; fi
chmod +x "$output"
COMPILER
chmod +x "$out/fake compiler"
export CXX="$out/fake compiler" JAVA_HOME="$out/java home" RUNNER_LOG="$out/log"
export EXPECT_HEADER_DIR="$out/headers with spaces"
# Reject ambiguous header selection before creating artifacts or invoking tools.
for args in "extra" "one two"; do
  : > "$RUNNER_LOG"
  status=0
  bash tool/test_android_tun_jni.sh "$out/headers with spaces" $args > "$out/stdout" 2> "$out/stderr" || status=$?
  [[ "$status" == 2 && ! -s "$RUNNER_LOG" && ! -s "$out/stdout" ]]
  printf 'Usage: bash tool/test_android_tun_jni.sh [generated-header-directory]\n' > "$out/expected-stderr"
  cmp "$out/expected-stderr" "$out/stderr"
done
# Invalid generated headers must fail before tools or temporary artifacts exist.
mkdir -p "$out/preflight temp"
for kind in missing directory dangling; do
  header_dir="$out/generated header $kind"
  mkdir -p "$header_dir"
  case "$kind" in
    directory) mkdir "$header_dir/libclash.h" ;;
    dangling) ln -s "$out/nonexistent Go header" "$header_dir/libclash.h" ;;
  esac
  : > "$RUNNER_LOG"
  status=0
  TMPDIR="$out/preflight temp" bash tool/test_android_tun_jni.sh "$header_dir" > "$out/stdout" 2> "$out/stderr" || status=$?
  [[ "$status" == 2 && ! -s "$RUNNER_LOG" && ! -s "$out/stdout" ]]
  printf 'Missing generated Go header: %s/libclash.h\n' "$header_dir" > "$out/expected-stderr"
  cmp "$out/expected-stderr" "$out/stderr"
  [[ -z "$(find "$out/preflight temp" -mindepth 1 -print -quit)" ]]
  case "$kind" in
    missing) [[ ! -e "$header_dir/libclash.h" && ! -L "$header_dir/libclash.h" ]] ;;
    directory) [[ -d "$header_dir/libclash.h" ]] ;;
    dangling) [[ -L "$header_dir/libclash.h" && "$(readlink "$header_dir/libclash.h")" == "$out/nonexistent Go header" ]] ;;
  esac
done
for header in include/jni.h include/linux/jni_md.h; do
  for kind in missing directory dangling; do
    java_home="$out/java $kind ${header##*/}"
    mkdir -p "$java_home/include/linux"
    : > "$java_home/include/jni.h"
    : > "$java_home/include/linux/jni_md.h"
    rm "$java_home/$header"
    case "$kind" in
      directory) mkdir "$java_home/$header" ;;
      dangling) ln -s "$out/nonexistent JNI header" "$java_home/$header" ;;
    esac
    : > "$RUNNER_LOG"
    status=0
    JAVA_HOME="$java_home" TMPDIR="$out/preflight temp" bash tool/test_android_tun_jni.sh "$out/headers with spaces" > "$out/stdout" 2> "$out/stderr" || status=$?
    [[ "$status" == 2 && ! -s "$RUNNER_LOG" && ! -s "$out/stdout" ]]
    printf 'Missing host JNI header: %s/%s\n' "$java_home" "$header" > "$out/expected-stderr"
    cmp "$out/expected-stderr" "$out/stderr"
    [[ -z "$(find "$out/preflight temp" -mindepth 1 -print -quit)" ]]
    case "$kind" in
      missing) [[ ! -e "$java_home/$header" && ! -L "$java_home/$header" ]] ;;
      directory) [[ -d "$java_home/$header" ]] ;;
      dangling) [[ -L "$java_home/$header" && "$(readlink "$java_home/$header")" == "$out/nonexistent JNI header" ]] ;;
    esac
  done
done
for kind in missing non-executable directory dangling; do
  compiler="$out/compiler $kind"
  case "$kind" in
    non-executable) : > "$compiler" ;;
    directory) mkdir "$compiler" ;;
    dangling) ln -s "$out/nonexistent compiler target" "$compiler" ;;
  esac
  : > "$RUNNER_LOG"
  status=0
  CXX="$compiler" TMPDIR="$out/preflight temp" bash tool/test_android_tun_jni.sh "$out/headers with spaces" > "$out/stdout" 2> "$out/stderr" || status=$?
  [[ "$status" == 2 && ! -s "$RUNNER_LOG" && ! -s "$out/stdout" ]]
  printf 'Missing executable host C++ compiler: %s\n' "$compiler" > "$out/expected-stderr"
  cmp "$out/expected-stderr" "$out/stderr"
  [[ -z "$(find "$out/preflight temp" -mindepth 1 -print -quit)" ]]
  case "$kind" in
    missing) [[ ! -e "$compiler" && ! -L "$compiler" ]] ;;
    non-executable) [[ -f "$compiler" && ! -x "$compiler" ]] ;;
    directory) [[ -d "$compiler" ]] ;;
    dangling) [[ -L "$compiler" && "$(readlink "$compiler")" == "$out/nonexistent compiler target" ]] ;;
  esac
done
# Isolate child artifacts and verify EXIT cleanup on success and every failure.
# A caller-owned sibling must survive: cleanup may remove only its mktemp dir.
export TMPDIR="$out/runner temp with spaces"
mkdir -p "$TMPDIR"
printf 'caller-owned sentinel\n' > "$TMPDIR/preserve me"
assert_cleanup() {
  local entries=("$TMPDIR"/* "$TMPDIR"/.[!.]* "$TMPDIR"/..?*)
  local entry
  for entry in "${entries[@]}"; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    [[ "$entry" == "$TMPDIR/preserve me" && -f "$entry" && ! -L "$entry" ]]
  done
  printf 'caller-owned sentinel\n' > "$out/expected sentinel"
  cmp "$out/expected sentinel" "$TMPDIR/preserve me"
}
fixtures=(tun_start_failure_test callback_retention_test jni_string_failure_test jni_string_helper_test jni_returned_string_test resolver_returned_string_test jni_daemon_thread_lifetime_test jni_tls_key_initialization_failure_test jni_initialization_failure_test)
: > "$out/expected"
for fixture in "${fixtures[@]}"; do
  printf 'compile %s\nrun %s\n' "$fixture" "$fixture" >> "$out/expected"
done
# The default compiler name must resolve through PATH during both preflight and execution.
mkdir -p "$out/compiler on path"
cp "$out/fake compiler" "$out/compiler on path/g++"
(
  PATH="$out/compiler on path:$PATH"
  export PATH EXPECT_UBSAN=0
  unset CXX JNI_HOST_UBSAN
  : > "$RUNNER_LOG"
  bash tool/test_android_tun_jni.sh "$out/headers with spaces" > "$out/stdout" 2> "$out/stderr"
  assert_cleanup
  diff -u "$out/expected" "$RUNNER_LOG"
  [[ ! -s "$out/stderr" ]]
  grep -Fx 'JNI TUN, callback-retention, string conversion, and thread-attachment host fixtures passed (9 fixtures)' "$out/stdout" > /dev/null
)
ln -s "$out/fake compiler" "$out/compiler symlink"
(
  export CXX="$out/compiler symlink" EXPECT_UBSAN=1 JNI_HOST_UBSAN=1
  : > "$RUNNER_LOG"
  bash tool/test_android_tun_jni.sh "$out/headers with spaces" > "$out/stdout" 2> "$out/stderr"
  assert_cleanup
  diff -u "$out/expected" "$RUNNER_LOG"
  [[ ! -s "$out/stderr" && -L "$CXX" ]]
  [[ "$(readlink "$CXX")" == "$out/fake compiler" && -x "$out/fake compiler" ]]
  printf '%s\n' 'JNI TUN, callback-retention, string conversion, and thread-attachment host fixtures passed (9 fixtures)' > "$out/expected-stdout"
  cmp "$out/expected-stdout" "$out/stdout"
)
mkdir -p "$out/failing tools"
cat > "$out/failing tools/mktemp" <<'MKTEMP'
#!/usr/bin/env bash
printf 'mktemp allocation failed\n' >&2
exit 37
MKTEMP
chmod +x "$out/failing tools/mktemp"
(
  export PATH="$out/failing tools:$PATH"
  : > "$RUNNER_LOG"
  status=0
  bash tool/test_android_tun_jni.sh "$out/headers with spaces" > "$out/stdout" 2> "$out/stderr" || status=$?
  assert_cleanup
  [[ "$status" == 37 && ! -s "$RUNNER_LOG" && ! -s "$out/stdout" ]]
  printf 'mktemp allocation failed\n' > "$out/expected-stderr"
  cmp "$out/expected-stderr" "$out/stderr"
)
for mode in unset 0 1; do
  : > "$RUNNER_LOG"
  unset JNI_HOST_UBSAN
  export EXPECT_UBSAN=0
  if [[ "$mode" != unset ]]; then export JNI_HOST_UBSAN="$mode" EXPECT_UBSAN="$mode"; fi
  bash tool/test_android_tun_jni.sh "$out/headers with spaces" > "$out/stdout" 2> "$out/stderr"
  assert_cleanup
  diff -u "$out/expected" "$RUNNER_LOG"
  [[ ! -s "$out/stderr" ]]
  grep -Fx 'JNI TUN, callback-retention, string conversion, and thread-attachment host fixtures passed (9 fixtures)' "$out/stdout" > /dev/null
done
for mode in 2 true '1 0'; do
  : > "$RUNNER_LOG"
  status=0
  JNI_HOST_UBSAN="$mode" bash tool/test_android_tun_jni.sh "$out/headers with spaces" > "$out/stdout" 2> "$out/stderr" || status=$?
  assert_cleanup
  [[ "$status" == 2 && ! -s "$RUNNER_LOG" && ! -s "$out/stdout" ]]
  printf 'JNI_HOST_UBSAN must be 0 or 1\n' > "$out/diagnostic"
  diff -u "$out/diagnostic" "$out/stderr"
done
export JNI_HOST_UBSAN=1 EXPECT_UBSAN=1
# Cover both the four explicit commands and every position in the five-fixture
# loop, including the final fixture: no failure may reach the success summary.
for index in "${!fixtures[@]}"; do
  fixture="${fixtures[$index]}"
  for stage in compile run; do
    : > "$RUNNER_LOG"
    unset FAIL_COMPILE FAIL_RUN
    if [[ "$stage" == compile ]]; then
      export FAIL_COMPILE="$fixture"; expected_status=23
      prefix_lines=$((index * 2 + 1))
    else
      export FAIL_RUN="$fixture"; expected_status=29
      prefix_lines=$((index * 2 + 2))
    fi
    status=0
    bash tool/test_android_tun_jni.sh "$out/headers with spaces" > "$out/stdout" 2> "$out/stderr" || status=$?
    assert_cleanup
    [[ "$status" == "$expected_status" && ! -s "$out/stdout" && ! -s "$out/stderr" ]]
    head -n "$prefix_lines" "$out/expected" > "$out/prefix"
    diff -u "$out/prefix" "$RUNNER_LOG"
  done
done
unset FAIL_COMPILE FAIL_RUN
# Use an explicitly nonzero caller limit so removing the runner's ulimit
# cannot pass accidentally on a host whose default already disables dumps.
(
  ulimit -c 1
  : > "$RUNNER_LOG"
  bash tool/test_android_tun_jni.sh "$out/headers with spaces" > "$out/stdout" 2> "$out/stderr"
  assert_cleanup
  [[ "$(ulimit -c)" == 1 && ! -s "$out/stderr" ]]
  diff -u "$out/expected" "$RUNNER_LOG"
  grep -Fx 'JNI TUN, callback-retention, string conversion, and thread-attachment host fixtures passed (9 fixtures)' "$out/stdout" > /dev/null
)
printf 'JNI host runner contracts passed (41 scenarios; fake compiler/binaries only)\n'
