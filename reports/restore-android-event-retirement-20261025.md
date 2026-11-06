# Android event retirement: retained fixture and execution recovery — 2026-10-25

## Outcome

**Kotlin compilation and all 11 Kotlin fixture cases remain UNEXECUTED.** The original failed run `424a084a-b6c3-4411-839d-3d8efef52105` left a useful source-backed host fixture. This continuation adopted it without copying or changing production `ServicePlugin.kt` or `MainThreadResult.kt`. It found the exact execution prerequisite, hardened the fixture runner, and tested the runner's fail-closed behavior. No production regression or original-APK runtime parity was established.

All paths below are relative to `work/flclash-diff/`. Recovery evidence is under `verification/restoration-resume-20261025T1648Z/android-recovery/` (`E`). The prior compile failure remains under `verification/watchdog-review-repair-20261025T1518Z/android-events/run-1/`; it is not overwritten or counted as passing evidence.

## Why the installed JVM cannot enter the compiler

The prior trace only showed AF_UNIX `socket` followed by SIGSYS. A bounded guarded `strace -f -k -e trace=network` probe of **`java -version`**, not another full compile, now identifies the call chain:

```text
libc __socket
libc nscd helper (nearest exported symbol misleadingly printed as svc_run)
libc getpwuid_r -> getpwuid
libjava GetJavaProperties+0x188
Java_jdk_internal_util_SystemProps$Raw_platformProperties
SIGSYS
```

`E/jdk17-startup-stack.trace` contains the native stack. Static disassembly independently shows:

- Installed `libjava.so` `GetJavaProperties` at `0x1734c..0x17358` calls `getuid`, then **unconditionally** `getpwuid`. No check of an explicit Java user property precedes that call.
- libc `getpwuid_r` reaches its nscd helper. The helper creates `socket(AF_UNIX, SOCK_STREAM|SOCK_CLOEXEC|SOCK_NONBLOCK, 0)` at `0x170d0b`; its following code constructs `/var/run/nscd/socket`. The construction is visible in the saved disassembly; `E/glibc-nscd-socket-literal.txt` records the `.rodata` bytes. The socket is forbidden before a connection can occur.
- An evidence-directed second probe adding `-Duser.name=offline-fixture` and a scratch-only `-Duser.home` still terminates in exactly the same initialization chain. `E/startup-diagnostics.json` records both commands and exits. Explicit properties do **not** avoid this native initialization.

This is **libc optional nscd lookup reached from mandatory JVM platform-property initialization**, not a Kotlin daemon, attach listener, Kotlin assertion, service event, or known production failure. `-XX:-UsePerfData` / `-XX:+DisableAttachMechanism` cannot remove it. Removing a Kotlin daemon JAR or adding compiler daemon switches cannot fix a failure before Java entry. The displayed strace return field next to a seccomp-killed syscall is not successful socket permission or evidence that a usable socket was created.

The offline inventory `E/toolchain-inventory.json` found only `/usr/lib/jvm/java-17-openjdk-amd64` across the installed JDK, `/opt`, `/usr/local`, Gradle, common SDK/cache, and local project tool locations. Its release file identifies Ubuntu JDK **17.0.20.1+1-1-22.04-Ubuntu**, GNU libc. No second locally installed/cached JDK was found. The JDK source ZIP is a dangling link; no source-based new runtime was built. Binary disassembly and release/hash evidence are saved under `E/`.

### Exact prerequisite for actual execution

A separately supplied/reviewed, already-installed JDK 17 compatible with cached Kotlin 2.2.20 must first complete guarded `java -version` with **zero network syscall attempts**, without native interposition, syscall stubs, guard changes, account/NSS/global configuration changes, permissions widening, or socket allowances. A runtime/libc combination without the nscd socket probe is a possible prerequisite, **not a tested available option**. No JDK flag is claimed to solve the installed binary's unconditional call.

After that prerequisite, run the fixture runner using absolute paths and `--java-home` for that runtime, then independently repeat compilation and fixture runs and compare preserved inputs/outputs. No such alternate runtime was downloaded, installed, or exercised here. The bounded diagnosis stopped rather than retry the unchanged failed compiler recipe.

## Changes delivered within owned test scope

Retained unchanged:

- `fork/android/tests/event-retirement/EventRetirementFixture.kt` and its seven host-stub files.
- The fixture imports the **real live** production `ServicePlugin.kt` and `MainThreadResult.kt`. There is no mock copy of those production classes.
- Cached compiler Kotlin 2.2.20 and runtime coroutines core/test 1.10.2 remain pinned; compiler bootstrap retains its cached coroutines 1.8.0 dependency.

Updated `fork/android/tests/event-retirement/run_host.py`:

- Runs all subprocesses from the exact project root, not `fork/`.
- Adds an already-installed `--java-home` selector and an unchanged-guard **JDK preflight before compilation**.
- Pins reviewed guard SHA-256 `9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473`, checking again before every launch.
- Keeps `strace` around the Python guard and each real child. A missing trace, any recorded network syscall, nonzero exit, or timeout cannot pass. Signals/stack lines are distinguished from syscall attempts.
- Clears inherited Java launcher-injection options and `LD_PRELOAD` from child environment; adds no preload or policy workaround.
- Writes a manifest even on failed preflight/timeout, hashes sources, JARs, runner, launchers and guard before/after, and explicitly distinguishes compilation/fixture attempts from successful execution.

Added `test_run_host.py`: five **Python runner-control tests** with injected subprocess outcomes cover SIGSYS short-circuit, timeout recording, missing-trace rejection, zero-exit-with-network rejection, and syscall-vs-signal parsing. These tests do not simulate Kotlin semantics or claim compiler success.

Actual integration of the fail-closed runner is in `E/preflight-integration/run-manifest.json`: runner exit 1; guarded JVM exit -31; one forbidden AF_UNIX socket attempt; status `blocked:jdk-preflight`; `compile_attempted=false`; `fixtures_executed=false`; input preservation true. The requested five fixture repetitions were **not reached**. This intentional blocked integration verifies the runner gate, not the Kotlin suite. Its manifest predates the final additive `fixtures_attempted` bookkeeping field; the final two Python runner-control runs exercise the delivered revision. No extra JVM retry was made for that bookkeeping-only addition.

## Retained fixture assertions: intended coverage, not passing evidence

The eleven source cases address:

1. Main-dispatch queuing and exact nullable event payload.
2. Detach cancelling a queued body and retiring listener/handler.
3. A retained callback invoked after cancellation but before reattach being dropped.
4. An already-started, non-suspending send not being rolled back by cancellation.
5. Same-instance reattach not reviving a queued old scope.
6. A different retired plugin instance not redirecting to a successor engine.
7. In-flight native-shaped read lease draining while retirement waits, followed by reattach.
8. **Conditional** externally retained same-instance callback resolving mutable new scope/channel fields after reattach.
9. Event data selected only after listener replacement using the current listener.
10. No event path between retirement and new initialization.
11. A late method response using `MainThreadResult`'s looper hop and its captured old result instead of the cancelled event scope/new channel.

`StandardTestDispatcher`, `TestCoroutineScheduler`, barriers, host threads, fake Flutter channels, and fake Handler/Looper form a deterministic **host simulation**. The ServiceController stub uses a JVM read/write lock to model selection/retirement ordering; it does not execute Go locks, JNI global references, ART, or a Flutter messenger. Its registry/probe intentionally retains callbacks for conditional tests, unlike actual released native ownership. Case 8 is therefore a counterfactual retained-callback probe, **not evidence that production native code retains an obsolete callback past its read lease**. It must not justify an epoch patch by itself.

Case 4 models cancellation after body entry; it does not prove a real Flutter channel accepts transmission after engine disposal. The fake Handler proves only the selected result callback routing/thread in this host model, not messenger behavior when an actual engine is destroyed. No fresh coroutines bytecode-disassembly verification was reached because `javap` also requires a JVM. All Kotlin/coroutines assertions remain unverified.

## Provenance and non-equivalence boundary

Read repository guidance and core-platform instructions, `fork/reports/android-vpn-design-20261022.md`, the prior VPN harness assessment, `fork/reports/android-apk-contract-audit-20261022.md`, `reports/continued-parent-review-20261024.md`, and the restoration parent review before editing.

The October 24 parent report supplies the downstream source boundary: global typed batches select the current listener at delivery; Go `deliverEvent` holds RLock while synchronous JNI/Kotlin invocation occurs, and replacement takes Lock and releases the old reference. Current `Core.updateEventListener` invokes the Kotlin lambda directly; current `ServicePlugin.sendEvent` launches on Main using the plugin scope. Detach cancels that scope and unregisters the native listener. Inspection of the same current sources confirms those shapes. Neither the parent report nor this host stub proves an escaped native callback after retirement.

The Android APK contract audit separately establishes original target identity and its historical service/action/process differences. It explicitly warns that normalized component shape is not bytecode/behavior equality. The legacy event report also distinguishes its optional ingress-bound seam from the deployed typed global queue. This continuation does not activate a legacy endpoint, claim original event wire parity, or equate current Kotlin scheduling with original APK runtime behavior.

## Verification and preservation

Runner-control tests were executed repeatedly as real Python processes beneath the **unchanged deny-socket guard**, each wrapped by network-only strace; all five tests pass per run and their network traces are empty. These are runner tests only. Logs are `E/python-runner-tests*.log`; final repeated results and hashes are in `E/verification-summary.json`.

`E/preservation-before.json`, `preservation-after.json`, and `preservation-check.json` verify both read-only production files, all inspected Gradle files, pubspec/lock, guard, original fixture, and original stubs. Only the owned runner was intentionally modified and the Python test/report added. Production hashes remain:

```text
ServicePlugin.kt     518a7cbe4d1516f5da575154a3b77359853246b81a593fb9e14a499ba6a8a010
MainThreadResult.kt   cd993dee6dca8e768ab4c07a6e20567a61084751214ce4a801becadbef06e1b9
resource_guard.py    9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473
```

No network calls outside the guarded rejected probes, installs, dependency resolution, external services, devices/emulators, TUN/routes, JNI execution, target APK/ELF execution, shared pubspec/Gradle edits, delegation, commit/push/reset/clean/stash, private memory, or transcripts were used. Full Android runtime, listener-reference lifetime, engine teardown, device lifecycle, original APK parity and deterministic Kotlin repeat acceptance remain OPEN.
