# JNI initialization and callback readiness — 2026-10-25

## Result and strict scope

Added **one new actual-source host fixture with 39 isolated cases** for native
`JNI_OnLoad`, initialization failure, and ready/error dispatch. Final selected
verification passes **39/39 with the arm64-v8a generated headers, 39/39 with the
x86_64 generated headers, and 39/39 under ASan+UBSan**: **117 pass events, not
117 distinct cases**. Eight retained pre-repair executions demonstrate defects;
only initialization and immediately necessary callback guards were repaired.
The old seven fixtures, plus the pre-existing separate protection-status
fixture, were rerun unchanged as regression neighbors, **not new coverage**.

These are Linux x86_64 executables compiled by installed `g++`, using installed
JDK **headers only**, injected JNI/JavaVM function tables, ordinary host
allocations, and host pthread key creation. The fixture includes production
`jni_helper.cpp`, `core.cpp`, and `core/bride.c`; it contains no copied
initialization/dispatch implementation. Unused Go entry points are discarded by
section GC, not invoked. There was no JVM/Kotlin startup attempt, Android
ART/device/emulator, target APK/ELF execution, NDK/cross-compile/link, actual Go
runtime, TUN operation, route or VPN consent, network/download/install,
configuration/lifecycle change, commit, reset, clean, stash, push, or child
worker. Android runtime/ABI acceptance and project completion are **not claimed**.

Evidence directory (`E`, relative to the parent `flclash-diff/` root):
`verification/leikwan-refill-20261025/jni-init/`. Primary machine-readable results:
`E/summary.json`, `E/selected-command-results.json`, `E/preservation.json`, and
`E/self-review.json`.

## Original and source provenance

Fresh ZIP-byte/hash comparison, without executing the target, is recorded in
`E/original-provenance.json`:

- `downloads/dick-service-1.0.15.apk`: 52,339,124 bytes; SHA-256
  `21ec9b04b9904e0a36452a4ed095ca3e3d2551a2993f5ea5208e1692d2cabfa1`.
- Its `lib/arm64-v8a/libcore.so` is byte-identical to
  `unpack/dick/lib/arm64-v8a/libcore.so`; SHA-256
  `44caf9918997fa6a3e1efa7b90d89402c581c56e442f12c4df80ccda0b9fa5f1`.
- Its `lib/arm64-v8a/libclash.so` is byte-identical to the unpacked copy;
  SHA-256 `1926812144bfec1b939a16e5a944facfcc18951af17bd56699dc4500a36e0f71`.
- Older `source/android/core/src/main/cpp/{core.cpp,jni_helper.cpp,jni_helper.h}`
  hashes are retained for comparison, **not substituted for target evidence**.
  Target decoded-smali declaration hashes are supplemental static evidence,
  not a fresh decompilation or runtime result.

Fresh bounded static-tool output is `E/target-onload-disassembly.log`,
`E/target-rodata.log`, and `E/target-symbols.log`, each with exact command,
input hash, result and forbidden-syscall trace. It confirms:

- Original `JNI_OnLoad` at `[0x1f78,0x21c4)` calls VM `GetEnv` for 1.6 via
  table offset 48 at `0x1fc0`; its nonzero branch returns `-1` (`JNI_ERR`).
- Success stores the VM at `0x2004`, finds `java/lang/String`, promotes the
  class through `NewGlobalRef` (JNI table offset 168, call at `0x2030`),
  and resolves String constructor/getBytes plus callback methods through
  `GetMethodID` (table offset 264). It then stores the five native callback
  pointers at `0x2174`, `0x2180`, `0x2194`, `0x21a0`, and `0x21ac`.
- Original rodata contains `([B)V`, `()[B`, resolver descriptor
  `(ILjava/lang/String;Ljava/lang/String;I)Ljava/lang/String;`,
  `onResult(Ljava/lang/String;)V`, and the String/TunInterface/InvokeInterface
  class names. Existing decoded target interface declarations agree.
- **Known intentional fork difference remains:** target protection is
  `protect(I)V`, while the pre-existing fork uses checked Boolean `(I)Z`.
  This work neither changes nor calls that mismatch target parity. Existing
  cached daemon-thread attachment also remains a fork policy, not original
  thread-behavior equivalence.

The original instructions visibly proceed after class/method/global lookups
without the new failure checks. They establish the successful-load contracts
and GetEnv failure result; they do **not** establish a safe original OOM path.
Fail-closed null/exception handling, cleanup, and no partial publication below
are explicitly **safety compatibility decisions**, not assertions that the
original handles unspecified failures the same way. Non-null results plus
pending exception are deliberately adversarial host injections.

## Demonstrated defects and narrow repair

Only these existing production files changed relative to the worker's saved
starting copies (`E/baseline/`, hashes in `E/baseline-inputs.json`):

- `android/core/src/main/cpp/jni_helper.cpp:20-59`: validate supplied VM/env
  and pending exception; stage the String class global and both methods;
  release the String local on success/failure and the staged global on failed
  lookup. Publish `global_vm`, String globals/methods, and create the TLS key
  only after all String lookups succeed. Pending initialization exceptions
  are **not described or cleared**. `initialize_jni(JavaVM*, JNIEnv*)` remains
  void with the same signature; a C++ readiness query `jni_initialized()`
  reports whether its staged state was published.
- `jni_helper.h:12`: declaration for that internal C++ readiness query.
  This is an added helper symbol, not a changed existing JNI/Go/C signature.
- `core.cpp:229-283`: reject null VM, GetEnv error/null env, and a pending
  entry exception. Stage TunInterface/InvokeInterface methods with local-class
  cleanup and immediate failure returns. Resolve these first, then initialize
  the String helper, avoiding a retained helper global/TLS key when a later
  interface lookup fails. Publish callback method IDs and all five bridge
  function pointers only after complete readiness. Return JNI 1.6 only then.
- `core.cpp:161-166,203-208`: resolver/result methods must be ready before
  attachment; reject a null environment. Result dispatch now retires a
  pre-existing callback exception before String construction, matching the
  pre-existing protection/resolver policy. A load failure's pending exception
  remains preserved because no dispatch pointer is installed.

The `startTun` JNI wrapper, `startTUN` bridge, TUN fd handling, existing
protection implementation, exported JNI names/descriptors, C bridge, Kotlin
interfaces, Go code, manifests, generated headers, and existing runner are
unchanged. No mutex, unload hook, retry lifecycle, public test hook, cached
attachment policy change, or broad refactor was introduced. The helper's
attach/string-conversion/release implementations after initialization are
byte-identical to baseline (`E/self-review.json`).

### Retained red/green proof

`E/release-final-fixture-baseline-compile.*` compiles the **final fixture**
against the saved pre-repair actual source with the same installed headers.
`E/release-final-baseline-red-{0..7}.*` retains the failures below. Expected
negative return codes are assertion aborts/segfaults in this deliberately
failing **mock-host test**, not execution of target ELF code.

| Case | Pre-repair result | Reason exposed | Repaired result |
|---|---:|---|---:|
| before-load | -11 | direct unready resolver attempted attachment through null VM | 0 |
| get-env-error | -11 | load rejected, but direct unready resolver still unsafe | 0 |
| success | -6 | leaked String local class reference | 0 |
| resolver-method:null | -6 | failed lookup still reported JNI 1.6 | 0 |
| string-global:null | -6 | null/invalid String class used by later lookup | 0 |
| result-method:throw-null | -6 | exception/failure still reported JNI 1.6 | 0 |
| callback-pending | -6 | JNI String operation continued with pending exception | 0 |
| callback-null-env | -11 | resolver dereferenced a null callback environment | 0 |

Initial smaller pre-repair runs are also retained (`E/pre-repair-*`): bridge-only
preload and GetEnv-error controls passed before direct readiness assertions
were added; four other cases failed. Later strengthened-baseline replays are
not new case counts. No pre-existing source was restored over dirty work.

## New 39-case coverage and ownership assertions

New fixture: `android/tests/native/jni_initialization_test.cpp`.
Each case is a separate process, preventing a previous success from masking a
cold-load failure. Exact list is also exported by `E/verify.py::CASES`.

- **1** inert before-load dispatch case: all production C bridge pointers are
  null, bridge calls are inert; direct protect/resolver/result callbacks also
  fail closed without reaching the VM or Java methods.
- **5** successful initialization/readiness cases: normal callbacks;
  protect/resolver/result callback exceptions; pre-existing callback exceptions;
  null callback env; and injected `pthread_key_create` EAGAIN. Normal/error
  callbacks run through the **installed production C bridge pointers**, with
  exact object, method, payload, arguments, result/free, and global release
  assertions. Key-creation failure still permits complete load readiness and
  borrowed-thread callbacks; daemon/fallback attachment itself remains covered
  only by the unchanged existing thread fixture.
- **6** VM/entry rejections: null VM; `JNI_EDETACHED`, `JNI_EVERSION`, and
  `JNI_ERR` from GetEnv; JNI_OK with null env; pending entry exception. No class
  lookup, attachment or callback publication is allowed.
- **27** individual lookup fault cases: String/TunInterface/InvokeInterface
  `FindClass`; String `NewGlobalRef`; String constructor/getBytes;
  protect/resolver/onResult method lookups. Each of the nine points receives
  (a) null without exception, (b) exception+null, (c) exception+non-null.

Every failed load must return `JNI_ERR`, preserve the pending exception exactly,
stop further lookups except allowed reference deletion, retain no local/global
reference, create no TLS key, and publish no VM/String/method/callback state.
Tracked local/global identity and kind reject wrong ownership and double delete.
Successful load deletes exactly three local class references, retains exactly
one String global, resolves all nine lookup points, and installs the exact five
production pointers. Callback String/byte-array/package refs must all retire;
the callback global is released only through the production release bridge.

The only test-time interception of production initialization is a lexical
`pthread_key_create` wrapper for counted/EAGAIN injection; successful creation
uses real pthreads. JNI/VM tables are mock-owned. No preload, guard bypass,
network syscall stub, JVM emulation, or copy of the production algorithm is
used. This fixture does not test allocator-failure fallback exhaustively; the
accepted returned-string fixtures remain separate.

## Fresh bounded execution and reproducibility

Every native compiler/fixture/static-tool command starts behind the **unchanged**
`verification/restore-workers-direct-20261025/go-config/resource_guard.py`,
SHA-256 `9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473`.
`E/run_guarded.py` adds `strace -f -qq` for exactly all 19 syscall names denied by
that guard, a 90-second process-group wall deadline, 60-second CPU cap, 128 MiB
file cap, core 0, 128 descriptors, and 16 MiB stack. Plain commands have a 2 GiB
address-space cap. ASan needs its virtual shadow, so sanitized commands use
ASan's 512 MiB hard RSS setting instead of an address/data limit, plus the same
other caps. No guard syscall or host setting was altered.

Each uniquely labeled command has `.command.json`, `.result.json`, `.log`, and
`.strace`; selected release records include actual-source, C bridge, generated
headers, JDK headers, runner, and binary/input/output hashes. `E/summary.json`
verifies **168 selected guarded commands**: 3 new-fixture compiles, 117 new
passing case executions, 1 baseline compile, 8 expected baseline failures,
16 unchanged-neighbor compiles + 16 executions (old seven plus separate
protect-status, two header sets), 4 separate production-object compiles, and
3 original static-tool reads. Both C++ units also compile separately with
`-fno-exceptions -fno-rtti` against both header sets. Neighbor passes are not
counted as new test cases.

**Zero forbidden syscall attempts** are present across **all 424 retained
commands**, including failed development attempts. No `SIGSYS` startup retry
occurred. Header-set names do not imply arm64/x86_64 Android code generation;
all produced objects/executables are host x86_64.

Reproduce from any working directory with a **fresh unused prefix**; the evidence
runner refuses to overwrite existing result labels:

```sh
E=/root/.openclaw/workspace/work/flclash-diff/verification/leikwan-refill-20261025/jni-init
# These Python drivers do not start a JVM. Each native command is separately guarded.
/usr/bin/python3 -B "$E/verify.py" arm64-matrix --prefix review1-
/usr/bin/python3 -B "$E/verify.py" x86-matrix --prefix review1-
/usr/bin/python3 -B "$E/verify.py" sanitizers --prefix review1-
/usr/bin/python3 -B "$E/verify.py" baseline-red --prefix review1-
/usr/bin/python3 -B "$E/verify.py" neighbors --prefix review1-
/usr/bin/python3 -B "$E/verify.py" objects --prefix review1-
# Re-check the recorded release commands/source hashes without executing tests:
/usr/bin/python3 -B "$E/summarize.py"
```

The `neighbors` driver covers exactly the reviewed seven; the two separate
protect-status commands and all expanded argv are in
`E/selected-command-results.json`. `objects` writes only evidence object files.

### Sanitizer limitations and all failed attempts

Final **39/39 ASan+UBSan cases pass**, no sanitizer error observed. LeakSanitizer
is **not** claimed: required strace uses ptrace, which LSan refuses. JNI reference
balance is independently asserted by the fixture, but this is not a general
native heap-leak detector.

Four retained exploratory result mismatches are recorded, not silently dropped:

- `final-baseline-red-0` and `replay-final-baseline-red-1`: strengthened direct
  readiness assertions turned former bridge-only controls into the now expected
  baseline segfaults. Expectations were corrected only for the saved pre-repair
  source; final repaired expectations remain exit 0.
- `sanitized-00`: an initial 2 GiB RLIMIT_DATA prevented ASan shadow allocation
  before the case. The **evidence runner's** resource-cap selection was corrected;
  production source and seccomp guard were not changed.
- `sanitized-resource-check`: the next run demonstrated LSan/ptrace incompatibility.
  Final sanitizer options disable LSan only, retain ASan+UBSan, and keep strace.

Initial sanitizer resource failures and all earlier matrices/red replays remain
under `E/`; only the release 39-case matrices are used for final coverage claims.

## Preservation and remaining gaps

`E/preservation.json` freshly checks **38 pre-worker inputs: 35 byte-identical,
exactly three permitted production deltas**, with no unexpected change. Baseline
copies match the original hashes. This includes unchanged existing native
fixtures/header, existing `tool/test_android_tun_jni.sh`, Kotlin interfaces/core,
C/generated bridges, packaged native libraries, CMake/Gradle, manifest inputs,
pubspec/lock and the guard. `E/worker-scoped-existing-files.patch` isolates this
worker's production delta from older dirty changes. `E/self-review.json` verifies
unchanged start/protect/core prefix and helper attach/string/release suffix;
scoped `git diff --check` and new-fixture whitespace review pass. No other worker
source, report, ledger, timer, outbound test or shared Flutter build flag was
written.

Still **unproven**: Android class-loader/ART lookup behavior and actual pending
exception semantics; NDK compilation/linking and device ABI; real Java/Go callback
threads; target error/OOM equivalence; repeat/concurrent initialization,
unload/class-loader lifecycle; service lifecycle, callback races beyond this
cold-load readiness scope; VPN/TUN and actual app integration. The fork's known
protection-signature/daemon-policy differences remain explicit. The retained
Kotlin event-retirement cases remain unexecuted because of the parent's blocked
JDK preflight; this work made **no JVM retry** and does not resolve that blocker.
This is a bounded native host safety/readiness improvement, not Android or
whole-project restoration acceptance.
