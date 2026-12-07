#!/usr/bin/env bash
# Fake tools verify runner control flow, not Android compilation or linking.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
mkdir -p "$out/repo/tool" "$out/ndk with spaces/toolchains/llvm/prebuilt/linux-x86_64/bin" "$out/build temp"
cp tool/check_android_jni_link.sh "$out/repo/tool/"
export LINK_TEST_LOG="$out/log" LINK_TEST_MODE=success TMPDIR="$out/build temp"
cat > "$out/repo/tool/check_android_jni_syntax.sh" <<'SYNTAX'
#!/usr/bin/env bash
set -euo pipefail
printf 'syntax\n' >> "$LINK_TEST_LOG"
[[ "$LINK_TEST_MODE" != syntax-failure ]] || exit 23
SYNTAX
bin="$out/ndk with spaces/toolchains/llvm/prebuilt/linux-x86_64/bin"
abis=(armeabi-v7a arm64-v8a x86_64)
targets=(armv7a-linux-androideabi21 aarch64-linux-android21 x86_64-linux-android21)
for i in "${!abis[@]}"; do
  mkdir -p "$out/repo/android/core/src/main/jniLibs/${abis[$i]}"
  touch "$out/repo/android/core/src/main/jniLibs/${abis[$i]}/libclash.so"
  cat > "$bin/${targets[$i]}-clang++" <<'COMPILER'
#!/usr/bin/env bash
set -euo pipefail
case "${0##*/}" in
  armv7a-*) abi=armeabi-v7a ;;
  aarch64-*) abi=arm64-v8a ;;
  x86_64-*) abi=x86_64 ;;
  *) exit 31 ;;
esac
expected=(-std=c++17 -O3 -flto -g0 -fno-exceptions -fno-rtti -fPIC -shared
  -Wl,--no-undefined,--gc-sections,--strip-all,-soname,libcore.so
  -Iandroid/core/src/main/cpp "-Iandroid/core/src/main/cpp/includes/$abi"
  android/core/src/main/cpp/jni_helper.cpp android/core/src/main/cpp/core.cpp
  "-Landroid/core/src/main/jniLibs/$abi" -lclash -o)
actual=("$@")
[[ ${#actual[@]} -eq $((${#expected[@]} + 1)) ]]
for i in "${!expected[@]}"; do
  [[ "${actual[$i]}" == "${expected[$i]}" ]]
done
[[ "${actual[-1]}" == */"$abi".so ]]
printf 'link %s\n' "$abi" >> "$LINK_TEST_LOG"
[[ "$LINK_TEST_MODE" != link-failure ]] || exit 24
[[ "$LINK_TEST_MODE" != second-abi-link-failure || "$abi" != arm64-v8a ]] || exit 24
[[ "$LINK_TEST_MODE" != third-abi-link-failure || "$abi" != x86_64 ]] || exit 24
touch "${@: -1}"
COMPILER
  chmod +x "$bin/${targets[$i]}-clang++"
done
cat > "$bin/llvm-readelf" <<'READELF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == --program-headers ]]; then
  [[ "$2" == --wide && -f "$3" ]]
  printf '%s %s\n' "$1" "${3##*/}" >> "$LINK_TEST_LOG"
  case "$LINK_TEST_MODE" in
    program-headers-read-failure) echo 'injected program header read failure' >&2; exit 28 ;;
    writable-executable-load|split-writable-executable-load)
      echo '  GNU_STACK 0x0 0x0 0x0 0x0 0x0 RW 0x0'
      if [[ "$LINK_TEST_MODE" == writable-executable-load ]]; then
        echo '  LOAD 0x0 0x0 0x0 0x1 0x1 RWE 0x1000'
      else
        echo '  LOAD 0x0 0x0 0x0 0x1 0x1 RW E 0x1000'
      fi
      ;;
    readonly-loads|writable-only-loads)
      echo '  GNU_STACK 0x0 0x0 0x0 0x0 0x0 RW 0x0'
      echo '  LOAD 0x0 0x0 0x0 0x1 0x1 R 0x1000'
      if [[ "$LINK_TEST_MODE" == writable-only-loads ]]; then
        echo '  LOAD 0x0 0x0 0x0 0x1 0x1 RW 0x1000'
      fi
      ;;
    missing-load) echo '  GNU_STACK 0x0 0x0 0x0 0x0 0x0 RW 0x0' ;;
    missing-stack) echo '  LOAD 0x0 0x0 0x0 0x1 0x1 R E 0x1000' ;;
    executable-stack) echo '  GNU_STACK 0x0 0x0 0x0 0x0 0x0 RWE 0x0' ;;
    split-executable-stack) echo '  GNU_STACK 0x0 0x0 0x0 0x0 0x0 RW E 0x0' ;;
    missing-stack-flags|duplicate-stack-flags|unknown-stack-flag|missing-load-flags|duplicate-load-flags|unknown-load-flag)
      stack='GNU_STACK 0x0 0x0 0x0 0x0 0x0 RW'
      if [[ "$LINK_TEST_MODE" == missing-stack-flags ]]; then stack='GNU_STACK 0x0 0x0 0x0 0x0 0x0'; fi
      if [[ "$LINK_TEST_MODE" == duplicate-stack-flags ]]; then stack='GNU_STACK 0x0 0x0 0x0 0x0 0x0 RWW'; fi
      if [[ "$LINK_TEST_MODE" == unknown-stack-flag ]]; then stack='GNU_STACK 0x0 0x0 0x0 0x0 0x0 RX'; fi
      if [[ "$LINK_TEST_MODE" == missing-load-flags ]]; then load='LOAD 0x0 0x0 0x0 0x1 0x1'; else load='LOAD 0x0 0x0 0x0 0x1 0x1 R E'; fi
      if [[ "$LINK_TEST_MODE" == duplicate-load-flags ]]; then load='LOAD 0x0 0x0 0x0 0x1 0x1 RWW'; fi
      if [[ "$LINK_TEST_MODE" == unknown-load-flag ]]; then load='LOAD 0x0 0x0 0x0 0x1 0x1 RXZ'; fi
      [[ -z "${stack:-}" ]] || echo "  $stack 0x0"
      echo "  $load 0x1000"
      ;;
    duplicate-stack)
      echo '  GNU_STACK 0x0 0x0 0x0 0x0 0x0 RW 0x0'
      echo '  GNU_STACK 0x0 0x0 0x0 0x0 0x0 RW 0x0'
      ;;
    *)
      echo '  GNU_STACK 0x0 0x0 0x0 0x0 0x0 RW 0x0'
      echo '  LOAD 0x0 0x0 0x0 0x1 0x1 R E 0x1000'
      echo '  LOAD 0x0 0x0 0x0 0x1 0x1 RW 0x1000'
      ;;
  esac
  exit 0
fi
[[ -f "$2" ]]
    if [[ "$1" == --file-header ]]; then
      printf '%s %s\n' "$1" "${2##*/}" >> "$LINK_TEST_LOG"
      linked=0
      [[ "${2##*/}" == libclash.so ]] || linked=1
      if [[ "$LINK_TEST_MODE" == input-header-read-failure && "$linked" == 0 ]] ||
          [[ "$LINK_TEST_MODE" == linked-header-read-failure && "$linked" == 1 ]]; then
        echo 'injected ELF header read failure' >&2
        exit 26
      fi
      abi="${2##*/}"
      if [[ "$linked" == 1 ]]; then
        abi="${abi%.so}"
      else
        abi="${2%/*}"
        abi="${abi##*/}"
      fi
      case "$LINK_TEST_MODE" in
        missing-data) ;;
        wrong-endian|linked-wrong-data)
          if [[ "$LINK_TEST_MODE" == wrong-endian ||
              ( "$LINK_TEST_MODE" == linked-wrong-data && "$linked" == 1 ) ]]; then
            echo "Data: 2's complement, big endian"
          else
            echo "Data: 2's complement, little endian"
          fi
          ;;
        *) echo "Data: 2's complement, little endian" ;;
      esac
      case "$LINK_TEST_MODE" in
        missing-type) ;;
        executable-type) echo 'Type: EXEC (Executable file)' ;;
        relocatable-type) echo 'Type: REL (Relocatable file)' ;;
        type-suffix) echo 'Type: DYNINVALID' ;;
        linked-wrong-type)
          if [[ "$linked" == 1 ]]; then echo 'Type: EXEC (Executable file)'; else echo 'Type: DYN (Shared object file)'; fi
          ;;
        *) echo 'Type: DYN (Shared object file)' ;;
      esac
      case "$LINK_TEST_MODE" in
        missing-class) ;;
        wrong-class) echo 'Class: ELF64' ;;
        class-suffix) echo 'Class: ELF32INVALID' ;;
        linked-wrong-class)
          if [[ "$linked" == 1 && "$abi" == armeabi-v7a ]]; then echo 'Class: ELF64';
          elif [[ "$abi" == armeabi-v7a ]]; then echo 'Class: ELF32'; else echo 'Class: ELF64'; fi
          ;;
        *)
          case "$abi" in
            armeabi-v7a) echo 'Class: ELF32' ;;
            *) echo 'Class: ELF64' ;;
          esac
          ;;
      esac
      case "$LINK_TEST_MODE" in
        wrong-machine) echo 'Machine: AArch64' ;;
        machine-prefix) echo 'Machine: NotARM' ;;
        machine-suffix) echo 'Machine: ARM64' ;;
        linked-wrong-machine)
          if [[ "$linked" == 1 ]]; then echo 'Machine: AArch64';
          else
            case "$abi" in
              armeabi-v7a) echo 'Machine: ARM' ;;
              arm64-v8a) echo 'Machine: AArch64' ;;
              x86_64) echo 'Machine: Advanced Micro Devices X86-64' ;;
              *) exit 30 ;;
            esac
          fi
          ;;
        *)
          case "$abi" in
            armeabi-v7a) echo 'Machine: ARM' ;;
            arm64-v8a) echo 'Machine: AArch64' ;;
            x86_64) echo 'Machine: Advanced Micro Devices X86-64' ;;
            *) exit 30 ;;
          esac
          ;;
      esac
      exit 0
    fi
abi="${2##*/}"
abi="${abi%.so}"
printf '%s %s\n' "$1" "$abi" >> "$LINK_TEST_LOG"
[[ "$LINK_TEST_MODE" != readelf-failure ]] || exit 25
if [[ "$LINK_TEST_MODE" == dynamic-read-failure && "$1" == --dynamic ]] ||
    [[ "$LINK_TEST_MODE" == dyn-syms-read-failure && "$1" == --dyn-syms ]]; then
  echo "injected $1 read failure" >&2
  exit 27
fi
if [[ "$1" == --dynamic ]]; then
  case "$LINK_TEST_MODE" in
    textrel-tag) echo '0x00000016 (TEXTREL) 0x0' ;;
    textrel-flag) echo '0x0000001e (FLAGS) TEXTREL' ;;
    textrel-mixed-flags) echo '0x0000001e (FLAGS) BIND_NOW TEXTREL STATIC_TLS' ;;
    *) echo '0x0000001e (FLAGS) BIND_NOW' ;;
  esac
  case "$LINK_TEST_MODE" in
    empty-needed) echo '0x00000001 (NEEDED) Shared library: []' ;;
    malformed-needed) echo '0x00000001 (NEEDED) malformed' ;;
    unterminated-needed) echo '0x00000001 (NEEDED) Shared library: [libextra.so' ;;
    absolute-needed) echo '0x00000001 (NEEDED) Shared library: [/build/libextra.so]' ;;
    relative-needed) echo '0x00000001 (NEEDED) Shared library: [../libextra.so]' ;;
    nested-needed) echo '0x00000001 (NEEDED) Shared library: [libs/libextra.so]' ;;
  esac
  if [[ "$LINK_TEST_MODE" == wrong-needed-tag ]]; then
    echo '0x0000000e (SONAME) Shared library: [libclash.so]'
  elif [[ "$LINK_TEST_MODE" != missing-needed ]]; then
    echo '0x00000001 (NEEDED) Shared library: [libclash.so]'
  fi
  case "$LINK_TEST_MODE" in
    duplicate-soname) echo '0x0000000e (SONAME) Library soname: [libcore.so]' ;;
    conflicting-soname) echo '0x0000000e (SONAME) Library soname: [libother.so]' ;;
    malformed-extra-soname) echo '0x0000000e (SONAME) malformed' ;;
  esac
  if [[ "$LINK_TEST_MODE" == wrong-soname-tag ]]; then
    echo '0x00000001 (NEEDED) Library soname: [libcore.so]'
  elif [[ "$LINK_TEST_MODE" != missing-soname ]]; then
    echo '0x0000000e (SONAME) Library soname: [libcore.so]'
  fi
else
  case "$LINK_TEST_MODE" in
    missing-symbol) echo '1: 0 0 FUNC GLOBAL DEFAULT 1 Not_JNI_OnLoad' ;;
    undefined-symbol) echo '1: 0 0 FUNC GLOBAL DEFAULT UND JNI_OnLoad' ;;
    absolute-symbol) echo '1: 0 0 FUNC GLOBAL DEFAULT ABS JNI_OnLoad' ;;
    common-symbol) echo '1: 0 0 FUNC GLOBAL DEFAULT COM JNI_OnLoad' ;;
    zero-section-symbol) echo '1: 0 0 FUNC GLOBAL DEFAULT 0 JNI_OnLoad' ;;
    malformed-section-symbol) echo '1: 0 0 FUNC GLOBAL DEFAULT 1INVALID JNI_OnLoad' ;;
    object-symbol) echo '1: 0 0 OBJECT GLOBAL DEFAULT 1 JNI_OnLoad' ;;
    local-symbol) echo '1: 0 0 FUNC LOCAL DEFAULT 1 JNI_OnLoad' ;;
    hidden-symbol) echo '1: 0 0 FUNC GLOBAL HIDDEN 1 JNI_OnLoad' ;;
    *) echo '1: 0 0 FUNC GLOBAL DEFAULT 1 JNI_OnLoad' ;;
  esac
fi
READELF
chmod +x "$bin/llvm-readelf"
checker="$out/repo/tool/check_android_jni_link.sh"
count=0
for mode in empty-needed malformed-needed unterminated-needed duplicate-soname conflicting-soname malformed-extra-soname readonly-loads writable-only-loads missing-load writable-executable-load split-writable-executable-load missing-stack executable-stack split-executable-stack duplicate-stack missing-stack-flags duplicate-stack-flags unknown-stack-flag missing-load-flags duplicate-load-flags unknown-load-flag program-headers-read-failure absolute-needed relative-needed nested-needed textrel-tag textrel-flag textrel-mixed-flags input-header-read-failure linked-header-read-failure dynamic-read-failure dyn-syms-read-failure second-abi-link-failure third-abi-link-failure linked-wrong-class linked-wrong-machine linked-wrong-type linked-wrong-data wrong-needed-tag wrong-soname-tag missing-type executable-type relocatable-type type-suffix success syntax-failure link-failure readelf-failure wrong-machine machine-prefix machine-suffix missing-class wrong-class class-suffix missing-data wrong-endian missing-needed missing-soname missing-symbol undefined-symbol absolute-symbol common-symbol zero-section-symbol malformed-section-symbol object-symbol local-symbol hidden-symbol; do
  export LINK_TEST_MODE="$mode"
  : > "$LINK_TEST_LOG"
  status=0
  bash "$checker" "$out/ndk with spaces" > "$out/stdout" 2> "$out/stderr" || status=$?
  case "$mode" in
    success)
      [[ "$status" == 0 && ! -s "$out/stderr" ]]
      printf '%s\n' syntax '--file-header libclash.so' '--file-header libclash.so' '--file-header libclash.so' 'link armeabi-v7a' '--file-header armeabi-v7a.so' '--dynamic armeabi-v7a' '--dyn-syms armeabi-v7a' '--program-headers armeabi-v7a.so' 'link arm64-v8a' '--file-header arm64-v8a.so' '--dynamic arm64-v8a' '--dyn-syms arm64-v8a' '--program-headers arm64-v8a.so' 'link x86_64' '--file-header x86_64.so' '--dynamic x86_64' '--dyn-syms x86_64' '--program-headers x86_64.so' > "$out/expected-log"
      cmp "$out/expected-log" "$LINK_TEST_LOG"
      [[ "$(grep -c '^PASS local Go ELF machine:' "$out/stdout")" == 3 ]]
      [[ "$(grep -c '^PASS Android API 21 release link:' "$out/stdout")" == 3 ]]
      grep -Fxq 'Android JNI link checks passed (3 ABIs); no loading or device verification' "$out/stdout"
      ;;
    readonly-loads|writable-only-loads)
      [[ "$status" == 1 && ! -s "$out/stdout" ]]
      grep -Fq 'Missing linked core executable LOAD segment: armeabi-v7a (' "$out/stderr"
      [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == 1 ]]
      ! grep -q '^link arm64-v8a$' "$LINK_TEST_LOG"
      ;;
    missing-load)
      [[ "$status" == 1 && ! -s "$out/stdout" ]]
      grep -Fq 'Missing linked core LOAD segment: armeabi-v7a (' "$out/stderr"
      [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == 1 ]]
      ! grep -q '^link arm64-v8a$' "$LINK_TEST_LOG"
      ;;
    missing-load-flags|duplicate-load-flags|unknown-load-flag)
      [[ "$status" == 1 && ! -s "$out/stdout" ]]
      grep -Fq 'Invalid linked core LOAD permissions: armeabi-v7a (' "$out/stderr"
      [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == 1 ]]
      ! grep -q '^link arm64-v8a$' "$LINK_TEST_LOG"
      ;;
    writable-executable-load|split-writable-executable-load)
      [[ "$status" == 1 && ! -s "$out/stdout" ]]
      grep -Fq 'Invalid linked core LOAD permissions: armeabi-v7a (' "$out/stderr"
      [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == 1 ]]
      ! grep -q '^link arm64-v8a$' "$LINK_TEST_LOG"
      ;;
    missing-stack|executable-stack|split-executable-stack|duplicate-stack|missing-stack-flags|duplicate-stack-flags|unknown-stack-flag|program-headers-read-failure)
      expected=1
      [[ "$mode" != program-headers-read-failure ]] || expected=28
      [[ "$status" == "$expected" && ! -s "$out/stdout" ]]
      if [[ "$mode" == program-headers-read-failure ]]; then
        grep -Fxq 'injected program header read failure' "$out/stderr"
      else
        grep -Fq 'Invalid linked core GNU_STACK permissions: armeabi-v7a (' "$out/stderr"
      fi
      [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == 1 ]]
      ! grep -q '^link arm64-v8a$' "$LINK_TEST_LOG"
      ;;
    empty-needed|malformed-needed|unterminated-needed|wrong-soname-tag)
      [[ "$status" == 1 && ! -s "$out/stdout" ]]
      grep -Fq 'Malformed linked core dependency metadata: armeabi-v7a (' "$out/stderr"
      [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == 1 ]]
      ! grep -q '^link arm64-v8a$' "$LINK_TEST_LOG"
      ;;
    absolute-needed|relative-needed|nested-needed)
      [[ "$status" == 1 && ! -s "$out/stdout" ]]
      grep -Fq 'Unsupported linked core dependency path: armeabi-v7a (' "$out/stderr"
      grep -Fq 'libextra.so]' "$out/stderr"
      [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == 1 ]]
      ! grep -q '^link arm64-v8a$' "$LINK_TEST_LOG"
      ;;
    textrel-tag|textrel-flag|textrel-mixed-flags)
      [[ "$status" == 1 && ! -s "$out/stdout" ]]
      grep -Fq 'Unsupported linked core text relocations: armeabi-v7a (' "$out/stderr"
      grep -q '^0x.*TEXTREL' "$out/stderr"
      [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == 1 ]]
      ! grep -q '^link arm64-v8a$' "$LINK_TEST_LOG"
      ;;
    input-header-read-failure|linked-header-read-failure)
      [[ "$status" == 26 && ! -s "$out/stdout" ]]
      grep -Fxq 'injected ELF header read failure' "$out/stderr"
      ! grep -q '^--dynamic\|^--dyn-syms' "$LINK_TEST_LOG"
      if [[ "$mode" == input-header-read-failure ]]; then
        [[ "$(wc -l < "$LINK_TEST_LOG")" == 2 ]]
        ! grep -q '^link ' "$LINK_TEST_LOG"
      else
        [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == 1 ]]
        [[ "$(tail -1 "$LINK_TEST_LOG")" == '--file-header armeabi-v7a.so' ]]
      fi
      ;;
    dynamic-read-failure|dyn-syms-read-failure)
      [[ "$status" == 27 && ! -s "$out/stdout" ]]
      [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == 1 ]]
      ! grep -q '^link arm64-v8a$' "$LINK_TEST_LOG"
      if [[ "$mode" == dynamic-read-failure ]]; then
        grep -Fxq 'injected --dynamic read failure' "$out/stderr"
        [[ "$(grep -c '^--dynamic ' "$LINK_TEST_LOG")" == 1 ]]
        ! grep -q '^--dyn-syms ' "$LINK_TEST_LOG"
      else
        grep -Fxq 'injected --dyn-syms read failure' "$out/stderr"
        [[ "$(grep -c '^--dynamic ' "$LINK_TEST_LOG")" == 1 ]]
        [[ "$(grep -c '^--dyn-syms ' "$LINK_TEST_LOG")" == 1 ]]
      fi
      ;;
    second-abi-link-failure|third-abi-link-failure)
      [[ "$status" == 24 && ! -s "$out/stderr" ]]
      completed=1
      [[ "$mode" != third-abi-link-failure ]] || completed=2
      [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == $((completed + 1)) ]]
      [[ "$(grep -c '^PASS Android API 21 release link:' "$out/stdout")" == "$completed" ]]
      [[ "$(grep -c '^--dynamic ' "$LINK_TEST_LOG")" == "$completed" ]]
      [[ "$(grep -c '^--dyn-syms ' "$LINK_TEST_LOG")" == "$completed" ]]
      ! grep -q '^PASS local Go ELF machine:\|^Android JNI link checks passed' "$out/stdout"
      if [[ "$completed" == 1 ]]; then
        ! grep -q '^link x86_64$' "$LINK_TEST_LOG"
      fi
      ;;
    linked-wrong-class|linked-wrong-machine|linked-wrong-type|linked-wrong-data)
      [[ "$status" == 1 && ! -s "$out/stdout" ]]
      [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == 1 ]]
      ! grep -q '^--dynamic\|^--dyn-syms' "$LINK_TEST_LOG"
      grep -Fq 'Incompatible linked core ELF header: ' "$out/stderr"
      grep -Fq '(expected ELF32 / ARM / DYN)' "$out/stderr"
      grep -q '^Type:\|^Class:\|^Machine:' "$out/stderr"
      ;;
    *)
      case "$mode" in
        syntax-failure) expected=23 ;;
        link-failure) expected=24 ;;
        readelf-failure) expected=25 ;;
        *) expected=1 ;;
      esac
      [[ "$status" == "$expected" && ! -s "$out/stdout" ]]
      [[ "$(head -1 "$LINK_TEST_LOG")" == syntax ]]
      if [[ "$mode" == syntax-failure ]]; then
        [[ "$(wc -l < "$LINK_TEST_LOG")" == 1 ]]
      elif [[ "$mode" == wrong-machine || "$mode" == machine-prefix || "$mode" == machine-suffix || "$mode" == missing-class || "$mode" == wrong-class || "$mode" == class-suffix || "$mode" == missing-data || "$mode" == wrong-endian || "$mode" == missing-type || "$mode" == executable-type || "$mode" == relocatable-type || "$mode" == type-suffix ]]; then
        [[ "$(wc -l < "$LINK_TEST_LOG")" == 2 ]]
        grep -Fxq 'Incompatible local Go library ELF header: android/core/src/main/jniLibs/armeabi-v7a/libclash.so (expected ELF32 / ARM / DYN)' "$out/stderr"
        grep -q '^Machine: ' "$out/stderr"
      else
        [[ "$(grep -c '^link ' "$LINK_TEST_LOG")" == 1 ]]
      fi
      case "$mode" in
        missing-needed|wrong-needed-tag) metadata='NEEDED libclash.so' ;;
        missing-soname|wrong-soname-tag|duplicate-soname|conflicting-soname|malformed-extra-soname) metadata='SONAME libcore.so' ;;
        missing-symbol|undefined-symbol|absolute-symbol|common-symbol|zero-section-symbol|malformed-section-symbol|object-symbol|local-symbol|hidden-symbol)
          metadata='defined FUNC GLOBAL DEFAULT JNI_OnLoad' ;;
        *) metadata='' ;;
      esac
      if [[ -n "$metadata" ]]; then
        grep -Fq 'Missing linked core metadata: armeabi-v7a (' "$out/stderr"
        grep -Fq "expected $metadata)" "$out/stderr"
        if [[ "$metadata" == defined* ]]; then
          grep -Fq 'JNI_OnLoad' "$out/stderr"
          grep -q '^1: ' "$out/stderr"
        else
          grep -q '^0x' "$out/stderr"
        fi
        ! grep -q '^link arm64-v8a$' "$LINK_TEST_LOG"
      fi
      ;;
  esac
  [[ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]]
  for abi in "${abis[@]}"; do
    [[ -f "$out/repo/android/core/src/main/jniLibs/$abi/libclash.so" ]]
  done
  [[ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]]
  count=$((count + 1))
done
printf 'Android JNI link checker contracts passed (%s scenarios; fake tools only)\n' "$count"
