# Android JNI returned-string restoration — 2026-10-25

## Result and boundary

Implemented the small host-test follow-up from
`reports/android-vpn-design-20261022.md`, plus minimal exception-path fixes
reproduced against the worker's starting source. Final results: **7/7 host
fixtures pass with each of two generated-header sets; the three new fixtures
contain 31 passing cases (14 + 13 + 4)**. The new fixtures also pass
AddressSanitizer/UndefinedBehaviorSanitizer with leak detection and a focused
warnings-as-errors build.

These are Linux host C++ executions with injected JNI/JavaVM function tables,
ordinary host allocations/pthreads, and stubbed Go exports. No JVM, JNI/ART
runtime, APK, target ELF, Android service, device/emulator, JavaScript, socket,
route, VPN-consent flow, or TUN operation was executed. No network/install,
Gradle/app build, commit, reset, worktree cleanup, scheduler/configuration
change, or out-of-scope source edit was performed. Existing dirty work was
preserved.
The header-set names below do **not** mean Android arm64/x86_64 execution or
cross-compilation: both test binaries run on the Linux x86_64 host.

## Exact target evidence

Paths in this section are relative to the parent `flclash-diff/` directory.
The target identity and unpacked-native binding were freshly checked by
reading ZIP bytes and hashing, not executing them:

- `downloads/dick-service-1.0.15.apk`: 52,339,124 bytes, SHA-256
  `21ec9b04b9904e0a36452a4ed095ca3e3d2551a2993f5ea5208e1692d2cabfa1`.
- Its `lib/arm64-v8a/libcore.so` ZIP entry is byte-identical to
  `unpack/dick/lib/arm64-v8a/libcore.so`, SHA-256
  `44caf9918997fa6a3e1efa7b90d89402c581c56e442f12c4df80ccda0b9fa5f1`.
- Its `lib/arm64-v8a/libclash.so` entry is byte-identical to the unpacked
  copy, SHA-256
  `1926812144bfec1b939a16e5a944facfcc18951af17bd56699dc4500a36e0f71`.
- Target `decoded-dick/smali/com/follow/clash/core/TunInterface.smali`
  declares `resolverProcess(ILjava/lang/String;Ljava/lang/String;I)Ljava/lang/String;`.
  Target `Core.smali` declares the two-string native `quickSetup` callback
  entry. These are target files, not modern-source substitutes.
- Static `libcore.so` symbol/disassembly: `jni_get_string` at
  `[0x170c,0x1790)` calls the byte-returning Java method, reads array length
  (JNI table byte offset 1368), calls `malloc` at `0x1750`, copies via table
  offset 1600 at `0x1774`, and writes the terminal NUL at `0x177c`.
- `JNI_OnLoad` stores the resolver callback pointer `0x22a8` through the
  `resolve_process_func` GOT relocation (`0x6ab0`) at `0x2180`. That callback
  calls Java at `0x241c`, passes the returned object to `getBytes` at
  `0x242c`, allocates at `0x2454`, copies at `0x2478`, and terminates at
  `0x2480`. The installed `free_string_func` points to `0x2704`, a branch
  to `free@plt`. These establish the original returned-string/owned-buffer
  contract; they do not prove target error-path safety or runtime parity.
- Original thread helper `[0x19a0,0x1a3c)` uses the normal attach table slot
  and scope detach. The fork's cached **daemon** attachment is an intentional
  existing policy, not claimed to match that original implementation and
  not reverted by this work. Likewise the target's `protect(I)V` differs from
  the fork's pre-existing checked Boolean bridge; this task did not change it.

Raw evidence lives under
`../verification/restore-workers-direct-20261025/android-jni/` (`E` below):
`exact-apk-static-binding.txt`, `original-static-sha256.txt`,
`original-symbols.txt`, `original-rodata.txt`, `original-relocations.txt`,
`original-jni-get-string.disasm.txt`, `original-onload-resolver.disasm.txt`,
`original-resolver-full.disasm.txt`, `original-release-free-callbacks.disasm.txt`,
and `original-jni-thread.disasm.txt`.

The `jni-returned-string` and `jni-thread-attach-localref-lifetime` records in
`../audit-coordinator-status.json` were read as **completed static reviews**,
not passing tests. Their relevant findings were the untested reverse
conversion/resolver branches and conditional reference/exception weaknesses.
No coordination ledger was edited.

## Changes

### Minimal production delta

Only these existing production files were changed by this worker:

- `android/core/src/main/cpp/jni_helper.cpp:43-72`: release a non-null array
  when `CallObjectMethod` also reports an exception; check/clear a length
  exception and release the array before allocation/copy. Existing copy-error
  cleanup remains intact. Removed its three-line restatement comment; there
  is no new copy-error behavioral change.
- `android/core/src/main/cpp/core.cpp:157-199`: reject/clear a pre-existing
  exception before constructing resolver arguments; retain the resolver
  callback's exception status and return an owned empty string rather than
  converting a failed callback's result. Source, target, and any returned
  package local references are still released.

No helper API, bridge header, JNI descriptor, Kotlin lifecycle, Go/Dart,
manifest, or build configuration was changed. `jni_helper.h`, cached
attach/detach logic, `release_string`, and the quickSetup wrapper are
byte-identical to the worker baseline. `E/baseline/` and
`E/worker-scoped-existing-files.patch` separate this worker's small delta
from pre-existing uncommitted edits.

### New fixtures and registration

- `android/tests/native/returned_string_jni_fixture.h`: shared fixture-owned
  function tables, reference identities/liveness, exception injection, and
  allocation tracking. `malloc`/`calloc`/`free` are intercepted only while
  including production source in the fixture. There is no production IPC or
  allocator-injection API. Allocations are poisoned to expose accidental
  uninitialized-copy success; every owned tracked buffer must be released.
- `android/tests/native/jni_returned_string_test.cpp`: **14 cases**: null
  input, null-input fallback allocation failure, null byte array,
  exception/null array, exception/non-null array, length exception, malloc
  failure, malloc+fallback failure, region exception, partial-copy exception,
  region+fallback failure, success, empty string, and embedded NUL bytes.
  Assertions cover no continuation after exceptions, exact NUL termination,
  owned allocation, array cleanup, and caller-owned input retention.
- `android/tests/native/resolver_returned_string_test.cpp`: **13 cases**:
  null callback, pre-existing exception, null result, callback exception with
  null/non-null result, returned string, empty result, getBytes null/error,
  length error, region error, malloc failure, and deferred quickSetup input
  ownership. Uses the **real** `jni_new_string` and `jni_get_string`, the
  source resolver, and production `core/bride.c` dispatch/free functions;
  it does not stub returned-string conversion as the older failure fixture
  does. Every constructed/source/target/package/byte-array local ref is
  tracked and must be released exactly once; the callback is not locally
  deleted.
- `android/tests/native/jni_daemon_thread_lifetime_test.cpp`: **4 cases**:
  borrowed attached thread is never detached; daemon attach is cached across
  three scopes with one detach at host pthread exit; absent TLS key uses
  fallback scope detach; injected `pthread_setspecific` failure uses the same
  fallback. VM callbacks are mocks, host pthread/TLS/destructors are real.
  Neither normal VM attach nor real JVM initialization occurs.
- `tool/test_android_tun_jni.sh`: preserves all four existing fixtures and
  registers the three new executables with `-pthread`.

### Ownership review

Current `core/bride.go:13-34` routes resolver output through `takeCString`,
which copies with `C.GoString` and defers `C.free_string`. `core.cpp`
installs `free_string_impl`, backed by `free`. `core/lib.go:289-312` performs
`takeCString` for **both quickSetup arguments inside its goroutine**, after
the JNI wrapper can have returned. The new ownership case stubs that Go
entry, retains the real converted pointers past JNI wrapper return, deletes
the input Java local refs, then reads the pointers and releases them through
the production free-string bridge. It also releases the retained callback
through the production release-object bridge. This verifies host-side
ownership transfer, not Go scheduling. No borrowed UTFChars conversion,
early C free, or detach-per-normal-call change was introduced.

## Executed checks

Commands below were run from `fork/`. `JAVA_HOME` is the installed JDK 17
header directory; compiler is `g++ (Ubuntu 11.4.0-1ubuntu1~22.04.3) 11.4.0`.

```bash
scratch="$(realpath ../verification/restore-workers-direct-20261025/android-jni)"

# Baseline, before the new registrations/fixes: four fixtures passed.
TMPDIR="$scratch" bash tool/test_android_tun_jni.sh

# Final matrix, each pass builds/runs seven host fixtures.
JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64 TMPDIR="$scratch" \
  bash tool/test_android_tun_jni.sh android/core/src/main/cpp/includes/arm64-v8a
JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64 TMPDIR="$scratch" \
  bash tool/test_android_tun_jni.sh android/core/src/main/cpp/includes/x86_64

# Separate existing protection-status fixture; Go/native starts remain stubs.
g++ -std=c++17 -ffunction-sections -fdata-sections -Wl,--gc-sections \
  -I/usr/lib/jvm/java-17-openjdk-amd64/include \
  -I/usr/lib/jvm/java-17-openjdk-amd64/include/linux \
  -Iandroid/core/src/main/cpp -Iandroid/core/src/main/cpp/includes/arm64-v8a \
  android/tests/native/protect_status_test.cpp -o "$scratch/protect_status_test"
"$scratch/protect_status_test"

# Sanitized builds/runs of all three new fixtures: 31 cases passed.
for fixture in jni_returned_string_test resolver_returned_string_test jni_daemon_thread_lifetime_test; do
  g++ -std=c++17 -pthread -fsanitize=address,undefined -fno-omit-frame-pointer -g \
    -ffunction-sections -fdata-sections -Wl,--gc-sections \
    -I/usr/lib/jvm/java-17-openjdk-amd64/include \
    -I/usr/lib/jvm/java-17-openjdk-amd64/include/linux \
    -Iandroid/core/src/main/cpp -Iandroid/core/src/main/cpp/includes/arm64-v8a \
    "android/tests/native/$fixture.cpp" -o "$scratch/$fixture.sanitized"
  ASAN_OPTIONS=detect_leaks=1 UBSAN_OPTIONS=halt_on_error=1 "$scratch/$fixture.sanitized"
done

# Warnings-as-errors builds/runs: the same 31 cases passed.
for fixture in jni_returned_string_test resolver_returned_string_test jni_daemon_thread_lifetime_test; do
  g++ -std=c++17 -pthread -Wall -Wextra -Werror -Wno-unused-function -Wno-unused-parameter \
    -ffunction-sections -fdata-sections -Wl,--gc-sections \
    -I/usr/lib/jvm/java-17-openjdk-amd64/include \
    -I/usr/lib/jvm/java-17-openjdk-amd64/include/linux \
    -Iandroid/core/src/main/cpp -Iandroid/core/src/main/cpp/includes/arm64-v8a \
    "android/tests/native/$fixture.cpp" -o "$scratch/$fixture.warnings"
  "$scratch/$fixture.warnings"
done

bash -n tool/test_android_tun_jni.sh
git diff --check -- android/core/src/main/cpp/jni_helper.cpp \
  android/core/src/main/cpp/jni_helper.h android/core/src/main/cpp/core.cpp \
  android/tests/native tool/test_android_tun_jni.sh
```

Final run logs: `E/host-arm64-header.log`, `E/host-x86-64-header.log`,
`E/protect-status.log`, `E/*.sanitized.log`, `E/new-fixtures-warnings.log`.
All final executions above exit 0; no sanitizer findings. `bash -n` and scoped
`git diff --check` pass. An additional Python self-review/whitespace check
covers new untracked files and verifies unchanged attach/ownership source
regions (`E/self-review.txt`). Four existing fixture executables were retained;
no blanket case count is assigned to their assertions.

### Red/green evidence and development failures

Before applying the production fixes, the new helper/resolver executables
were built with the same JNI/header flags and run one case at a time with
core dumps disabled (`ulimit -c 0`). `E/expected-red-summary.log` records:

- Existing-success controls: helper `success` and resolver `returned-string`
  both exit 0.
- `exception-nonnull-array`, `array-length-exception`,
  `callback-exception-nonnull`, and `pending-exception` each exit 134 with the
  specific reference-cleanup, pending-call, or incorrect nonempty-result
  assertion. All four are green in the final matrix. A final replay of the
  saved pre-fix executables reproduced both passing controls and all four
  expected `SIGABRT` failures with core dumps disabled
  (`E/expected-red-replay-summary.log`, Python subprocess return code `-6`).
- One exploratory `missing-method` probe also exited 134. It was **removed**
  from the retained fixture: no current initialized production call path
  demonstrating a missing resolver method was established, so no speculative
  method/lifecycle patch was added. This is not claimed as a closed branch.
- One initial resolver-fixture compile failed because the allocator macro
  intercepted a standard-header `free` import. Including `<stdlib.h>` before
  the fixture-only macro fixed the harness; subsequent builds pass. This was
  a fixture-development failure, not an Android/production failure.

The exception-plus-non-null return and length-error cases are deliberate
function-table fault injections. They demonstrate source handling if those
states occur, **not** evidence that valid Android `String.getBytes` or valid
array-length calls produce them in practice. The existing copy-error path
already freed the allocation; the regression does not revive the obsolete
claim that current source returns uninitialized bytes there.

## Residual/blocked evidence

No requested safe host-test branch remains blocked. There is no claim that
all APK behavior is restored. Real charset behavior, JNI handle validity and
local-table capacity, ART attach/GC/lifecycle concurrency, VM initialization
or unload, attach-failure abort, missing-method initialization failure, actual
Go goroutine timing, service/protect integration, detached-fd ownership,
revoke/stop cleanup, routes, sockets, and TUN/device/OS behavior remain
unverified. Allocation fallback can still return null when allocation itself
fails; tests assert that rather than manufacture an always-allocated result.
No production change was made for those unproven platform risks.
