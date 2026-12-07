#!/usr/bin/env bash
# Offline link smoke check against local Go libraries; never loads Android code.
set -euo pipefail
if [[ $# -ne 1 ]]; then
  printf 'Usage: bash %s <installed-ndk-directory>\n' "$0" >&2
  exit 2
fi
ndk="$1"
[[ "$ndk" = /* ]] || ndk="$PWD/$ndk"
cd "$(dirname "$0")/.."
bin="$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin"
abis=(armeabi-v7a arm64-v8a x86_64)
targets=(armv7a-linux-androideabi21 aarch64-linux-android21 x86_64-linux-android21)
machines=(ARM AArch64 'Advanced Micro Devices X86-64')
classes=(ELF32 ELF64 ELF64)
[[ -f "$bin/llvm-readelf" && -x "$bin/llvm-readelf" ]] || {
  printf 'Missing NDK llvm-readelf: %s\n' "$bin/llvm-readelf" >&2
  exit 2
}
for abi in "${abis[@]}"; do
  library="android/core/src/main/jniLibs/$abi/libclash.so"
  [[ -f "$library" ]] || {
    printf 'Missing local Go library: %s\n' "$library" >&2
    exit 2
  }
done
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
bash tool/check_android_jni_syntax.sh "$ndk"
check_elf_header() {
  local file="$1" label="$2" expected_class="$3" expected_machine="$4"
  local expected_type="$5" header
  header="$(mktemp "$out/header.XXXXXX")"
  "$bin/llvm-readelf" --file-header "$file" > "$header"
  if ! awk -v expected="$expected_machine" -v elf_class="$expected_class" \
      -v elf_type="$expected_type" '
    $1 == "Class:" && $2 == elf_class { class_found = 1 }
    $1 == "Type:" && $2 == elf_type { type_found = 1 }
    $1 == "Data:" {
      line = $0
      sub(/^[^:]*:[[:space:]]*/, "", line)
      sub(/[[:space:]]*$/, "", line)
      if (line == "2\047s complement, little endian") data_found = 1
    }
    $1 == "Machine:" {
      line = $0
      sub(/^[^:]*:[[:space:]]*/, "", line)
      sub(/[[:space:]]*$/, "", line)
      if (line == expected) found = 1
    }
    END { exit !(found && class_found && type_found && data_found) }
  ' "$header"; then
    printf 'Incompatible %s ELF header: %s (expected %s / %s / %s)\n' \
      "$label" "$file" "$expected_class" "$expected_machine" "$expected_type" >&2
    cat "$header" >&2
    rm -f "$header"
    return 1
  fi
  rm -f "$header"
}
for i in "${!abis[@]}"; do
  abi="${abis[$i]}"
  library="android/core/src/main/jniLibs/$abi/libclash.so"
  check_elf_header "$library" 'local Go library' \
    "${classes[$i]}" "${machines[$i]}" DYN
done
for i in "${!abis[@]}"; do
  abi="${abis[$i]}"
  "$bin/${targets[$i]}-clang++" -std=c++17 -O3 -flto -g0 \
    -fno-exceptions -fno-rtti -fPIC -shared \
    -Wl,--no-undefined,--gc-sections,--strip-all,-soname,libcore.so \
    -Iandroid/core/src/main/cpp \
    -I"android/core/src/main/cpp/includes/$abi" \
    android/core/src/main/cpp/jni_helper.cpp android/core/src/main/cpp/core.cpp \
    -L"android/core/src/main/jniLibs/$abi" -lclash -o "$out/$abi.so"
  check_elf_header "$out/$abi.so" 'linked core' \
    "${classes[$i]}" "${machines[$i]}" DYN
  "$bin/llvm-readelf" --dynamic "$out/$abi.so" > "$out/dynamic"
  "$bin/llvm-readelf" --dyn-syms "$out/$abi.so" > "$out/symbols"
  "$bin/llvm-readelf" --program-headers --wide "$out/$abi.so" > "$out/segments"
  if ! awk '
    $1 == "GNU_STACK" {
      found++
      flags = ""
      if (NF >= 8) for (i = 7; i < NF; i++) flags = flags $i
      else invalid = 1
      seen = ""
      for (i = 1; i <= length(flags); i++) {
        flag = substr(flags, i, 1)
        if (flag !~ /^[RWE]$/ || index(seen, flag)) invalid = 1
        seen = seen flag
      }
      if (flags == "" || flags ~ /E/) invalid = 1
    }
    END { exit !(found == 1 && !invalid) }
  ' "$out/segments"; then
    printf 'Invalid linked core GNU_STACK permissions: %s (%s)\n' "$abi" "$out/$abi.so" >&2
    cat "$out/segments" >&2
    exit 1
  fi
  if ! awk '$1 == "LOAD" { found = 1 } END { exit !found }' "$out/segments"; then
    printf 'Missing linked core LOAD segment: %s (%s)\n' "$abi" "$out/$abi.so" >&2
    cat "$out/segments" >&2
    exit 1
  fi
  if awk '
    $1 == "LOAD" {
      flags = ""
      if (NF >= 8) for (i = 7; i < NF; i++) flags = flags $i
      else found = 1
      seen = ""
      for (i = 1; i <= length(flags); i++) {
        flag = substr(flags, i, 1)
        if (flag !~ /^[RWE]$/ || index(seen, flag)) found = 1
        seen = seen flag
      }
      if (flags ~ /W/ && flags ~ /E/) found = 1
    }
    END { exit !found }
  ' "$out/segments"; then
    printf 'Invalid linked core LOAD permissions: %s (%s)\n' "$abi" "$out/$abi.so" >&2
    cat "$out/segments" >&2
    exit 1
  fi
  if ! awk '
    $1 == "LOAD" {
      flags = ""
      for (i = 7; i < NF; i++) flags = flags $i
      if (flags ~ /E/) found = 1
    }
    END { exit !found }
  ' "$out/segments"; then
    printf 'Missing linked core executable LOAD segment: %s (%s)\n' "$abi" "$out/$abi.so" >&2
    cat "$out/segments" >&2
    exit 1
  fi
  if awk '
    $2 == "(TEXTREL)" { found = 1 }
    $2 == "(FLAGS)" {
      for (i = 3; i <= NF; i++) if ($i == "TEXTREL") found = 1
    }
    END { exit !found }
  ' "$out/dynamic"; then
    printf 'Unsupported linked core text relocations: %s (%s)\n' "$abi" "$out/$abi.so" >&2
    cat "$out/dynamic" >&2
    exit 1
  fi
  if awk '
    $2 == "(NEEDED)" && $0 !~ /Shared library: \[[^][]+\][[:space:]]*$/ { invalid = 1 }
    END { exit !invalid }
  ' "$out/dynamic"; then
    printf 'Malformed linked core dependency metadata: %s (%s)\n' "$abi" "$out/$abi.so" >&2
    cat "$out/dynamic" >&2
    exit 1
  fi
  if awk '
    $2 == "(NEEDED)" {
      name = $0
      sub(/^[^[]*\[/, "", name)
      sub(/\].*$/, "", name)
      if (name ~ /\//) found = 1
    }
    END { exit !found }
  ' "$out/dynamic"; then
    printf 'Unsupported linked core dependency path: %s (%s)\n' "$abi" "$out/$abi.so" >&2
    cat "$out/dynamic" >&2
    exit 1
  fi
  awk '$2 == "(NEEDED)" && $0 ~ /Shared library: \[libclash\.so\][[:space:]]*$/ { found = 1 } END { exit !found }' "$out/dynamic" || {
    printf 'Missing linked core metadata: %s (%s; expected NEEDED libclash.so)\n' "$abi" "$out/$abi.so" >&2
    cat "$out/dynamic" >&2
    exit 1
  }
  awk '
    $2 == "(SONAME)" {
      count++
      if ($0 ~ /Library soname: \[libcore\.so\][[:space:]]*$/) found++
    }
    END { exit !(count == 1 && found == 1) }
  ' "$out/dynamic" || {
    printf 'Missing linked core metadata: %s (%s; expected SONAME libcore.so)\n' "$abi" "$out/$abi.so" >&2
    cat "$out/dynamic" >&2
    exit 1
  }
  awk '$4 == "FUNC" && $5 == "GLOBAL" && $6 == "DEFAULT" && $7 ~ /^[0-9]+$/ && $7 + 0 > 0 && $8 == "JNI_OnLoad" { found = 1 } END { exit !found }' "$out/symbols" || {
    printf 'Missing linked core metadata: %s (%s; expected defined FUNC GLOBAL DEFAULT JNI_OnLoad)\n' "$abi" "$out/$abi.so" >&2
    cat "$out/symbols" >&2
    exit 1
  }
  printf 'PASS Android API 21 release link: %s (no undefined link references; JNI_OnLoad exported)\n' "$abi"
done
for i in "${!abis[@]}"; do
  printf 'PASS local Go ELF machine: %s (%s)\n' "${abis[$i]}" "${machines[$i]}"
done
echo 'Android JNI link checks passed (3 ABIs); no loading or device verification'
