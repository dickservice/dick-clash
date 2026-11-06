# Android VPN/native residual design — 2026-10-22

## Scope and evidence boundary

Read-only source and fixture inspection only. No network, Android device, APK,
build, or instrumentation execution was used. No production native or Dart
source was changed. The proposed work below is design, not passing test
evidence. This supplements the prior Android harness assessment
([android-vpn-harness-20261008.md](android-vpn-harness-20261008.md)) and the
continuation boundary ([continuation-closeout-20261022.md](continuation-closeout-20261022.md)).

## What current host fixtures prove

- `tool/test_android_tun_jni.sh` compiles host C++ fixtures against JNI headers
  and stubs the Go entry point. `tun_start_failure_test.cpp` proves a false
  stubbed `startTUN` result becomes `IllegalStateException("Native TUN startup
  failed")`. It does not call Android `VpnService.establish()` or transfer a
  real descriptor into Go.
- `callback_retention_test.cpp` proves action/setup/event-listener JNI global
  reference retention failure does not invoke/publish the callback, preserves
  the old event listener, and either propagates an existing JNI exception or
  throws `IllegalStateException` when `NewGlobalRef` fails without one. This is
  mock coverage, not callback retention across Android service lifecycle or
  concurrent replacement.
- `tool/test_protect_status.sh` verifies ABI bridge headers are identical and
  builds an offline Go/C fixture around production `handleProtect` and socket
  hook extraction. `protect_status_test.cpp` covers true, false, Java exception,
  pending exception, null callback, missing JNI method, missing bridge hook,
  and callback-retention failure. It proves the bridge rejects failed protect
  status; it does not validate `VpnService.this::protect` through a real bound
  Android service or a real socket.
- `jni_string_helper_test.cpp` proves `jni_new_string` handles NewByteArray,
  SetByteArrayRegion, and NewObject failure, success, and local-ref cleanup.
  `jni_string_failure_test.cpp` covers failures constructing callback argument
  strings for resolver/invoke callbacks. These are different from the
  `jni_get_string` input-conversion branches.

## Still unverified

- Detached fd ownership in Android production flow: Kotlin calls
  `establish()?.use { it.detachFd() }`; JNI calls Go `startTUN`; Go's
  `core/tun/tun.go` says `Start` takes ownership, calls `syscall.Dup`, passes
  the duplicate to the listener, and defers closing the original. Listener
  close should release the duplicate. This is implementation evidence, not
  runtime proof of transfer, duplicate lifetime, closure, or descriptor
  leakage.
- Revoke/stop/destroy cleanup ordering and eventual VPN network/interface/fd
  removal in Android. `VpnService.kt` serializes cleanup through `tunLock`,
  invalidates generations, stops modules, then calls `Core.stopTun()` when
  `tunRunning`; on revoke/destroy it also marks the instance terminal. None of
  these lifecycles is exercised by native host fixtures.
- Protect callback validation through a real Android-created, bound
  `VpnService` using the actual `this::protect` callback. Host tests only stub
  Java methods/JNI and bridge hooks.
- `jni_get_string` null, `CallObjectMethod` exception/null byte-array,
  `GetArrayLength`, `malloc`, and `GetByteArrayRegion` failure behavior.
  `jni_string_helper_test.cpp` tests `jni_new_string`, not the reverse
  conversion implemented in `jni_helper.cpp`.
- Callback-returned Java string conversion in
  `call_tun_interface_resolve_process_impl`: the `CallObjectMethod` result,
  pending exception handling, and `get_string(package_name)` path are not
  exercised. Existing `jni_string_failure_test.cpp` fails `new_string` before
  the Java callback and asserts the callback is not invoked; it does not cover
  conversion of the callback's returned `String`.

## Minimal test delta proposal (not applied)

Use generated instrumentation host wiring for the `:service` library, subject
to source review and offline dependency availability. Add
`testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"` to its
existing `defaultConfig`, plus `androidTestImplementation(libs.junit)` and
`androidTestImplementation("androidx.test:runner:1.7.0")` to existing
dependencies. Do not overwrite existing Gradle blocks. No runner or
`androidTest` dependency is currently declared in `android/service/build.gradle.kts`.
The runner coordinate is proposed, not resolved or verified. AndroidX runner
was not found in inspected local dependency cache, so offline resolution is an
explicit blocker until checked in an authorized build environment.

Before running, inspect the merged target manifest and providers for the
generated instrumentation host. `:common` brings Firebase Analytics and
Crashlytics dependencies, and `GlobalState` references Firebase; inspect
whether Firebase auto-init providers are merged and whether service creation
would initialize them. `android/service/src/main/AndroidManifest.xml` also
merges VPN/Proxy services and `FilesProvider`; do not assume a test manifest
alone suppresses target manifest providers. If a dedicated disposable test-host
manifest/application is needed to prevent unrelated initialization, define
that as an explicit follow-up delta after inspecting merge output.

The test host should be a new disposable isolated target, not the installed
application identity. Require explicit preparation gating via
`VpnService.prepare(targetContext)`: a non-null result is a blocked/manual
consent state, never a pass or a reason to auto-grant. Use a temporary Core
home and a minimal literal config with listeners disabled, no remote
references, and a rejecting terminal rule. Abort when setup reports an error;
Core setup may use fallback state on parse failure. Do not generate socket
traffic in lifecycle tests. Keep external egress independently denied; VPN
rules do not contain Firebase, OS connectivity checks, or traffic outside the
test tunnel.

Bind the actual service and assert closed-form state: established VPN network
with expected address and exact test route (no default route); identify the
new TUN fd using `/proc/self/fd` and fdinfo if Android exposes sufficient
ownership metadata; stop, revoke, and destroy in separate cases; assert
network/interface removal and matching fd closure; repeat start/stop and check
for descriptor/interface growth. Do not duplicate the TUN fd to inspect it,
since that can keep the tunnel alive. If reliable fd identification is
unavailable, mark ownership/closure unverified rather than infer from a
private `tunRunning` flag or raw fd count.

Test `this::protect` through a real service callback only with an actual
protectable test socket, and assert the Boolean result with bounded waits;
this is still distinct from exercising Go's protect bridge under production
traffic. Distinguish direct invocation of `onRevoke()` (callback integration)
from platform revoke (requires a separate human Settings action and consent
state evidence). No shell permission adoption, hidden APIs, consent bypass,
or automation of Settings is in scope.

No safe deterministic seam currently forces `Core.startTun` failure from the
production service path: unknown stack names fall back to system stack and
invalid route inputs can fall back to default route. Do not add a speculative
production JNI shim. If runtime testing of fd ownership on native failure is
needed, a separately consented test-only VPN service could pass a detached fd
and invalid TUN address into real `Core.startTun`; label this as native failure
cleanup only, not production service catch-path validation. Full production
catch-path proof requires a separately reviewed test seam.

## Small host-test follow-up

An additional native host fixture can cover `jni_get_string` deterministically
with injected JNI function-table callbacks and allocation-failure injection.
Cases should include null input (empty allocation), `CallObjectMethod`
exception/null array, array length, `malloc` failure, `GetByteArrayRegion`
exception (empty result, no uninitialized bytes returned), and success/NUL
termination/local-ref cleanup. A separate `core.cpp` fixture can validate the
`resolverProcess` returned-string conversion: null result, pending exception,
returned string converted through `get_string`, and local reference release.
These host fixtures close branch-coverage gaps only; they do not provide ART,
real service callback, fd, or lifecycle evidence.

## Evidence citations

- JNI input conversion and new-string paths:
  `android/core/src/main/cpp/jni_helper.cpp` (`jni_get_string`,
  `jni_new_string`).
- JNI TUN start/callback and protect/resolver callbacks:
  `android/core/src/main/cpp/core.cpp`.
- Real service establishment, detached fd, callback binding, generation and
  cleanup: `android/service/src/main/java/com/follow/clash/service/VpnService.kt`.
- Go TUN ownership and close behavior: `core/tun/tun.go` and `core/lib.go`
  (`TunHandler.close`, `handleStartTun`, `stopTunLocked`).
- Existing fixture coverage and execution boundaries:
  `android/tests/native/*.cpp`, `tool/test_android_tun_jni.sh`,
  `tool/test_protect_status.sh`.
- Test-host/provider review inputs:
  `android/service/build.gradle.kts`,
  `android/service/src/main/AndroidManifest.xml`,
  `android/common/build.gradle.kts`,
  `android/common/src/main/AndroidManifest.xml`.
- Prior device/harness safety boundary:
  `reports/android-vpn-harness-20261008.md`.
- Prior residual audit status:
  `reports/continuation-closeout-20261022.md`.
