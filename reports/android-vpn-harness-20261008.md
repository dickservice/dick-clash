# Candidate Android VPN lifecycle harness assessment — 2026-10-08

## Outcome and boundary

**Real-device VPN acceptance remains OPEN.** This task performed source inspection and read-only adb queries only. No build/test execution, APK install/uninstall, activity launch, login, consent grant, settings/emulator change, native/core/lib edit, commit, or external write occurred. This report is the only file written. No instrumentation source is presented as passing or runnable.

Used the allowed fallback: an exact minimal build proposal and execution design, not an uncompiled instrumented harness. Existing `android/tests` are JVM tests, not a device harness. There is no `src/androidTest`, configured instrumentation runner, or `androidTestImplementation` in app/service. A custom framework-only runner could technically be written without Gradle changes, but that would not solve safe target-host initialization, fd ownership evidence, or deterministic production native-start failure; it is not a credible shortcut to close this acceptance.

## Read-only device evidence

Executable: `/opt/android-sdk/platform-tools/adb`; selected serial: `emulator-5554`.

- `get-state`: `device`; SDK property: 35.
- Package enumeration found **`org.dickservice.client`**, not `org.dickservice.client.dev`.
- Package metadata: versionName `0.8.98`, versionCode `2026095401`, minSdk 24, targetSdk 36, flags `HAS_CODE ALLOW_CLEAR_USER_DATA ALLOW_BACKUP` (no DEBUGGABLE).
- VPN service component exists: `com.follow.clash.service.VpnService`, protected by `android.permission.BIND_VPN_SERVICE`.
- `dumpsys activity services org.dickservice.client`: no services.
- `pm list instrumentation`: empty.
- `settings get secure always_on_vpn_app` and `always_on_vpn_lockdown`: both `null`.
- `appops get org.dickservice.client ACTIVATE_VPN`: `No operations. Default mode: ignore`. This is not a substitute for `VpnService.prepare(...)` in the target context; it does not prove consent.
- POST_NOTIFICATIONS is not granted. Do not auto-grant it.
- Connectivity dump shows active underlying Wi-Fi/cellular emulator networks. This device is **not an independently isolated offline test environment**.

Package name/version alone cannot distinguish an original artifact from a rebuilt candidate with the same identity. The requester identifies the installed app as candidate; this task neither launched it nor independently verified installed certificate/APK hash. The current app Gradle debug variant is `org.dickservice.client.dev`; release identity depends on local signing inputs. Never infer an install/target identity from the namespace `com.follow.clash`.

## Actual production path and existing test limits

1. `ServiceStateMachine` loads shared preferences, performs `quickSetup`, notification preparation, VPN consent preparation, then calls its host start. Request arbitration handles stop during consent/start and service loss. Tests in `android/tests/app/ServiceStateMachineTest.kt` exercise fake hosts and coroutine scheduling; fake runtime/active flags do **not** prove an Android service, VPN network, TUN fd, or packets.
2. `ServiceController.start` stores `ServiceConfig`, binds the real managed service, invokes `start()`, and only publishes nonzero runtime after success. Failed start stops/unbinds and returns zero. `stop()` stops, unbinds, explicitly stops both managed service components, and zeroes runtime.
3. Production `VpnService.start()` starts notification, network observation, and suspend modules before establishing the TUN. The notification module invokes Core traffic getters; the network module registers real callbacks and updates Core DNS. Binding the service is not by itself a safe substitute for a prepared native runtime.
4. `handleStart()` builds real addresses/routes/DNS, establishes, immediately `detachFd()`s, sets `tunRunning`, then calls JNI `Core.startTun`. Establish returning null throws. Native-start Exception invokes `stopTunLocked`; outer start failure invokes stop. `onDestroy` cleans up; `stop()` cleans up then `stopSelf`; `onRevoke()` stops and broadcasts revoke.
5. `tunRunning` is private and is a Java-side flag, **not** an fd/network oracle. `Core.startTun` returns Unit; JNI throws `IllegalStateException("Native TUN startup failed")` when the Go start result is false. Real native fd ownership transfers to the Android Go TUN implementation, which duplicates the detached fd, closes the original, and owns the duplicate until listener close.
6. `VpnOptions` tests prove CIDR parsing/filtering only. Invalid/empty route input is especially unsuitable for an offline failure fixture: the production service falls back to `0.0.0.0/0`. Likewise an unknown stack string falls back to system stack in `core/tun/tun.go`; **it is not a deterministic failure injector**.
7. Native/Core inspection here was read-only. Existing host JNI stubs/unit failure tests are still mock evidence, not an Android TUN close/revoke test.

## Exact minimal proposed build changes — NOT APPLIED

Prefer the **service library's generated instrumented target host**, not launching the Flutter app. It reuses the candidate `:service`, `:common`, and `:core` code and avoids Flutter UI/accounts. It will be a *new* disposable test host, not proof of the installed release APK or Dick login/import flow.

In `android/service/build.gradle.kts`, merge these additions into the existing blocks:

```kotlin
android {
    defaultConfig {
        // retain the existing minSdk line
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }
}

dependencies {
    // retain every existing dependency
    androidTestImplementation(libs.junit)
    androidTestImplementation("androidx.test:runner:1.7.0")
}
```

No AndroidX rules, Espresso, UI Automator, new plugin, catalog edits, or app runner changes are required for a plain JUnit4 harness using `InstrumentationRegistry`, explicit service binding, latches, and main-thread dispatch. Runner 1.7.0 is a proposed pinned dependency, **not verified resolved in this task**. Local cache inspection found AndroidX test core 1.7.0/monitor 1.8.0, but no runner cache; offline dependency resolution is therefore an additional blocker. Framework APIs suffice for fd/network assertions.

The above is the minimal runner wiring, **not sufficient authorization to execute**. Generated host merged manifest/application/providers must first be inspected: `:common` transitively carries Firebase Analytics/Crashlytics and auto-init providers may be merged even when Flutter UI is never opened. If disabling those in the host requires a debug target manifest or a dedicated test-host module, that is an additional scope request; `src/androidTest/AndroidManifest.xml` alone must not be assumed to change the target application's manifest. Avoid a default app instrumentation start on the connected current emulator.

Service tests avoid app state-machine integration. To instrument real `ServiceController`/`ServiceStateMachine` too, apply the same runner/dependency additions to `:app` instead and separately authorize an isolated target app/initialization policy; never silently count a service-host test as controller/state-machine acceptance.

## Network-free candidate fixture design

Only after explicit build/device/consent authorization and independently denied external egress:

- Use a new disposable host/test package whose actual generated package ids and signatures have been inspected. Do not replace either `org.dickservice.client` or `.dev`, do not launch original, and do not use existing preferences/profile/account data.
- Establish a local temp Core home containing a test-owned `config.yaml`. No provider/subscription/health check/geo rule references, external controller, proxy destinations, or remote URL tests. Disable listeners (`mixed-port`, `port`, `socks-port` zero), DNS service, geodata auto-update, IPv6, sniffing; use literal final `MATCH,REJECT`. Use `selected-map: {}` and a literal loopback `test-url` argument solely to avoid retaining a remote default; never invoke URL/delay tests. Validate this config against the candidate parser in an authorized environment before treating it as ready.
- Fail closed on any non-empty quickSetup result. The Core implementation applies its built-in fallback on a config parse error, so **do not continue after error**.
- Candidate `VpnOptions`: `enable=true`, `port=0`, `ipv6=false`, `dnsHijacking=false`, access control enabled in ACCEPT_SELECTED mode with an empty list (the candidate always includes its own package), `allowBypass=false`, `systemProxy=false`, empty bypass domains, `stack="system"`, `routeAddress=listOf("198.18.0.0/30")` (literal benchmark-only route). Verify the resultant link routes: no accidental default IPv4/IPv6 route.
- Production addresses/DNS remain 172.19.0.1/30 and 172.19.0.2. Do not resolve names, send DNS requests, or treat configured DNS alone as packet evidence.
- No socket traffic in the lifecycle phase. Underlying OS connectivity probing/Firebase initialization may still generate traffic; a REJECT rule only covers traffic that enters this VPN and is **not** an external-egress containment mechanism. The test must be run in an authorized externally isolated environment, not assumed safe because rules say REJECT.

## Proposed cases and evidence requirements

Implement under `android/service/src/androidTest` after runner/host authorization; all service calls must use an actual Android-created/bound service, not `VpnService()` instantiated in a JVM test. Use bounded waits, `try/finally`, explicit unbind, close every test-owned fd, and preserve evidence before cleanup. No arbitrary sleeps as the sole oracle.

### 1. Real establish / fd handoff / stop / restart

- Check `SystemVpnService.prepare(targetContext)` first. If non-null, report **blocked: human VPN consent required** without starting service or silently skipping as pass.
- Enumerate `/proc/self/fd` and read matching fdinfo for TUN interface identifiers; observe VPN transport/link properties via ConnectivityManager. Collect a quiescent baseline before start. Android/Linux fdinfo visibility must be probed; inability to identify a native-owned TUN means fd closure acceptance is unavailable, not passed.
- Bind production VpnService, set fixture options, prepare Core, call `start`. Require actual VPN link with candidate address, exact constrained route, and a newly identifiable TUN descriptor in this process. A service binder/notification/log/`tunRunning=true` alone is insufficient.
- Call actual `stop`, unbind; wait for VPN interface/network removal and absence of candidate TUN descriptors. Descriptor numbers can be reused: compare interface/fdinfo ownership, not merely integer fd counts. Avoid duplicating the native TUN for observation, since a duplicate can keep the tunnel alive and invalidate closure evidence.
- Repeat start/stop with a second bind and require the same invariants, no growth in candidate TUN fd/interface inventory. Run idempotent stop and destruction checks separately; do not conflate bound-service survival with an active tunnel.

### 2. Revoke callback vs real platform revoke

- Calling the bound production service's `onRevoke()` is a **direct callback integration test**: asserts actual cleanup/broadcast behavior but not that Android dispatched revoke or withdrew authorization.
- A real platform revoke needs separately scoped human Settings action for this disposable host. Wait for system callback evidence, VPN removal/fd closure, and `prepare(targetContext)` returning an intent afterward. Do not issue appops grants, shell permission adoption, hidden VpnManager calls, automatic Settings clicks, consent bypass, or enable another/original VPN.
- Revoke controller/state-machine handling requires the app host, not just this service host. Keep it a separate open acceptance row until instrumented there.

### 3. Establish denied / setup failure / post-establish native failure

- Consent-not-granted gate can prove the test refuses to start; it does not prove the production establish-null cleanup path. After an explicitly authorized manual denial/revocation, a separate case may invoke the actual start and require thrown start failure plus no residual VPN/fd, with no privilege bypass.
- A bad Core config tests setup rejection (and must abort), not TUN startup failure.
- Deterministic native-start failure **inside production `VpnService.start()`** has no safe injectable seam in the allowed source scope. Unknown stack/invalid routes are not valid injectors. Exhausting fds, killing Core/process, or racing fd closes is unsafe/non-deterministic.
- A test-only Android VpnService declared in the instrumentation test APK can establish its *own*, separately consented TUN and transfer its detached fd to real `Core.startTun` with an invalid literal address. Candidate native parsing rejects that address and closes the fd; JNI should throw. This proves real-device **native fd ownership/failure cleanup**, not production service catch logic. It needs its own permission/manifest/consent identity and must be labeled separately. Do not substitute it for a production failure case. If full production-path failure is mandatory, request a narrowly reviewed test seam outside the current scope instead of claiming closure.

### 4. Optional tunnel packet evidence — separate authorization

No packets are sent by the proposed lifecycle cases. Packet-level acceptance remains open. If authorized later, a test-owned VpnService that retains its own PFD can read one locally generated UDP datagram to a literal 198.18.0.x endpoint after verifying that exact route and UID scope; packet reads must be bounded/nonblocking, must validate IP/UDP headers and test nonce, and must not forward externally. This is actual Android TUN capture, **not** candidate Core packet handling. Candidate Core REJECT-path handling needs independently observable matching traffic/core evidence; timeout by itself does not prove the packet traversed candidate TUN. Never use public test URLs, DNS names, subscription destinations, proxy nodes, accounts, or payments for either case.

## Parent's next safe action / command policy

1. Present this report and request **separate approval** for (a) runner build wiring and dependency availability, (b) candidate-only disposable host/emulator with denied external egress and reviewed merged manifest, (c) test APK installation and execution, and (d) manual VPN consent/revoke for that named host. Explicitly state current `emulator-5554` will remain untouched unless specifically authorized. Packet tests need an additional scope item.
2. After approval, implement the JUnit4 tests above and inspect actual task discovery/merged manifest/APK package/certificate. The build uses AGP 9.0.1, Flutter compilation and `:core` externalNativeBuild; `:service` also has `:app` evaluation dependency. Do not promise a standalone service instrumentation build avoids native/Flutter tasks. Dependency resolution and native task execution are outside this task's no-build boundary.
3. Derive build task names, output paths, test runner component and adb install/instrument commands from that inspected task list and built manifests. **No build/install/instrument commands were guessed or executed here.** Prefer explicitly selected instrumentation over `connectedAndroidTest` implicitly choosing/reinstalling on the current emulator. Restore/cleanup only the authorized disposable host state; never broad package deletion or global VPN/permission changes.
4. Capture runner result, target hash/certificate, serial/API, human-consent record, fd/network before/after, and failure logs. Report blocked/skipped cases distinctly from passed ones, and retain mock/service-host/installed-release/Core-packet rows separately.

Known-safe read-only checks already used (can be repeated without launching the app):

```sh
/opt/android-sdk/platform-tools/adb -s emulator-5554 get-state
/opt/android-sdk/platform-tools/adb -s emulator-5554 shell pm list packages org.dickservice
/opt/android-sdk/platform-tools/adb -s emulator-5554 shell dumpsys package org.dickservice.client
/opt/android-sdk/platform-tools/adb -s emulator-5554 shell dumpsys activity services org.dickservice.client
/opt/android-sdk/platform-tools/adb -s emulator-5554 shell pm list instrumentation
/opt/android-sdk/platform-tools/adb -s emulator-5554 shell settings get secure always_on_vpn_app
/opt/android-sdk/platform-tools/adb -s emulator-5554 shell settings get secure always_on_vpn_lockdown
/opt/android-sdk/platform-tools/adb -s emulator-5554 shell appops get org.dickservice.client ACTIVATE_VPN
```

## Verification in this task

Source/test/build architecture and read-only device state inspected. No Android/Gradle/Flutter test, lint or build executed. No fd, establish, stop/revoke, restart, failure, or packet assertion passed on device. Existing unrelated test counts are not promoted to lifecycle acceptance. This report narrows the blocker and supplies a safe execution design; it does not close Dick restore acceptance.
