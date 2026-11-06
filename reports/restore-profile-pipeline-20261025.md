# Native setup-result disposition restoration — 2026-10-25

## Result and scope

Implemented the concrete APK/fork mismatch in `lib/providers/actions/setup.dart`: a returned native setup message succeeds only when it is empty or ends **exactly** with the eight-character suffix `is empty`. Every other nonempty returned message still throws `MessageException(message)`.

The production change is one condition. It does not trim, case-fold, normalize, inspect the diagnostic's prefix, or turn thrown exceptions into successful returned messages. No new production helper was necessary: the existing `CoreController.scoped` / `ProviderContainer` seam exercises the real action.

Worker-owned changed paths:

- `lib/providers/actions/setup.dart`
- `test/providers/native_setup_result_test.dart` (new)
- `reports/restore-profile-pipeline-20261025.md` (this report)

Existing dirty changes were preserved. No generated/model/provider declaration, dependency, pubspec/build-hook flag, platform/native/core file, coordination ledger, scheduler, or runtime configuration was edited by this worker. Scratch evidence and logs are under `../verification/restore-workers-direct-20261025/profile/` relative to the fork.

## Exact original-artifact evidence

Artifacts read locally, without executing the APK, ELF, or JavaScript:

| Artifact | SHA-256 |
| --- | --- |
| `../unpack/dick/lib/arm64-v8a/libapp.so` | `504166a0aa94757e572c7be078683c5d24fa100cb171250416167bf2701d635d` |
| `../unpack/dick/lib/arm64-v8a/libclash.so` | `1926812144bfec1b939a16e5a944facfcc18951af17bd56699dc4500a36e0f71` |
| `../aot-dick-full/asm/fl_clash/providers/action.dart` | `fab3a5be391b872cf2b533362e76a699e83b04c372398c7bf6703b3d15a3b3b7` |

### 1. Setup action, returned result, and callback order

Independently inspected `../aot-dick-full/asm/fl_clash/providers/action.dart`, the anonymous async closure at **0x67c904–0x67cb58** inside `SetupAction::_setupConfig`:

- **0x67ca64–0x67ca74**: call and await `CoreController::setupConfig`, retaining its returned string.
- **0x67ca78–0x67ca7c**: load string length; zero length jumps straight to the continuation at **0x67caa4**.
- **0x67ca80–0x67ca9c**: compute `length - 8`, load the literal `"is empty"`, and invoke `_StringBase::_substringMatches` at that position.
- **0x67caa0**: a nonmatch branches to the throw path at **0x67cb44**. Consequently, suffix followed by newline, CRLF, space, NUL, or any further text is not accepted.
- **0x67cadc–0x67cb10**: on the accepted path, obtain `checkIpNumProvider` and call `add()`.
- **0x67cb18–0x67cb38**: invoke the captured `onUpdated` closure and await it, after the IP-check counter increment.
- **0x67cb44–0x67cb48**: throw the original nonempty, nonmatching message.

Equivalent predicate:

```dart
message.isEmpty || message.endsWith('is empty')
```

This is lexical, not a parsed diagnostic category: `is empty`, `prefixis empty`, and unrelated prefixes ending in that literal must all be accepted. Requiring the `configuration file` prefix would be less faithful.

### 2. Controller/interface preserve the result string

Independently inspected:

- `../aot-dick-full/asm/fl_clash/core/controller.dart`, `CoreController::setupConfig` at **0x67cbec–0x67cc88**: forwards setup parameters to the interface, optionally invokes preload, and returns the interface result future without stripping or reclassifying the message.
- `../aot-dick-full/asm/fl_clash/core/interface.dart`, `CoreHandlerInterface::setupConfig` at **0x67cc88–0x67cd0c**: encodes the parameters, invokes the setup method expecting a `String`, and only maps a null result to `''` at **0x67ccf4–0x67ccfc**.
- `../aot-dick-full/asm/fl_clash/state.dart`, `GlobalState::loadingRun` at **0x602ee0** and `safeRun` at **0x6030d4**: setup is enclosed by the normal safe-run wrapper; its catch path logs and displays the error's string representation rather than treating a rejected message as a successful setup continuation.

The fork's controller/interface do not own the suffix decision either. Their files were not modified. The fork currently awaits asynchronous preload together with native setup; the new gated test preserves that existing contract, not a claim that the APK waited for asynchronous preload in exactly the same way.

### 3. Empty-file native diagnostic and defaults context

Independently read the original `libclash.so` bytes and confirmed the exact format string at file offset **0x5c0155**:

```text
configuration file %s is empty
```

The earlier reviewed static finding is recorded read-only in `../audit-coordinator-status.json`:

- `native-setup-error-string-dart-disposition`, run `6ad86b97-4fa3-48bb-aef4-a1e0db2dcc31`;
- `native-empty-profile-defaults-application-proof`, run `925b4a4f-1379-4436-a1d4-d805a56066d8`.

The latter finding traces original `executor.readConfig` at **0x197de70–0x197df90**: the zero-length branch at **0x197ded4**, with error construction via `fmt.Errorf` at **0x197df10**, rejects a zero-byte file before the normal YAML decode path. It further traces `main.applyConfig` at **0x19b8be8**: the error branch at **0x19b8c1c** constructs/parses defaults at **0x19b8c20/0x19b8c24**, applies the fallback through `hub.ApplyConfig` at **0x19b8c58**, and returns the original parse error at **0x19b8c6c–0x19b8c98**.

Those Go control-flow claims are attributed to the supplied reviewed static finding, not newly executed or independently redisassembled by this worker. This explains why the exact Dart exception-to-normal-continuation exception exists: native defaults can have been applied even though a nonempty empty-file diagnostic is returned. This Dart patch does not itself implement or prove native defaults application.

## Implementation and preserved error behavior

Before:

```dart
if (message.isNotEmpty) {
  throw MessageException(message);
}
```

After:

```dart
if (message.isNotEmpty && !message.endsWith('is empty')) {
  throw MessageException(message);
}
```

The accepted suffix falls through into the existing normal work: update `lastConfigMd5`, increment `checkIpNumProvider`, then await `onUpdated` (group update followed by provider sync). No early success return skips those operations.

The pre-existing fork catch/handoff semantics remain intact:

- No preload/handoff: a nonmatching result is wrapped in `MessageException`, caught by setup/safe-run, and makes `applyProfile` return `false`; IP-check and `onUpdated` work are not reached.
- With preload/handoff: setup captures the failure and stack and rethrows it after safe-run, so the caller receives a typed `MessageException` with the unchanged `.message` and bare `.toString()` text.
- A thrown failure is not run through the returned-string suffix classifier.

The APK throws a raw message; `MessageException` deliberately retains this fork's required typed-exception semantics without adding an `Exception:` prefix to displayed text. Existing digest-commit timing, profile-build-failure behavior, scheduler/lifecycle arbitration, and post-setup callback error policies were not redesigned as part of this narrowly scoped result-disposition repair.

## Focused regression tests added

`test/providers/native_setup_result_test.dart` declares **26 tests** against the real `SetupAction.applyProfile` using an isolated `ProviderContainer`, mocked `CoreHandlerInterface`, temporary path-provider fixture, null-profile setup state, TUN disabled, and recorded group/provider callbacks. There is no real Core setup, database/profile fetch, network request, or listener/device operation in these fixtures.

Coverage:

- Six accepted returned messages: empty string; suffix alone; original-shaped empty-file diagnostic; arbitrary prefix; no separator before the literal suffix; Unicode/newline before the suffix.
- Nine rejected messages, each tested both without preload and with typed handoff rethrow: ordinary error; whitespace only; short nonmatch; case mismatch; suffix plus LF; CRLF; space; further text; NUL.
- Accepted results increment the IP-check counter exactly once before group update/provider sync; rejected results run neither downstream callback and preserve the existing digest.
- A completer-gated accepted result verifies no continuation before native/preload completion, group update before provider sync, and waiting for asynchronous `onUpdated` work.
- A native future that throws `MessageException('... is empty')` is still failure, not successful suffix classification.
- Returned failure assertions use `isA<MessageException>().having(...)`, including both exact `.message` and bare `.toString()`.

## Validation actually performed

All commands below used installed local SDK/cache files, with no pub resolution, dependency installation, network/device access, or target-artifact execution.

1. **Passed:**

   ```sh
   /opt/flutter/bin/cache/dart-sdk/bin/dart format --output=none --set-exit-if-changed \
     lib/providers/actions/setup.dart test/providers/native_setup_result_test.dart
   ```

   Result: two files checked, zero changes.

2. **Passed**, separately:

   ```sh
   /opt/flutter/bin/cache/dart-sdk/bin/dart analyze lib/providers/actions/setup.dart
   /opt/flutter/bin/cache/dart-sdk/bin/dart analyze test/providers/native_setup_result_test.dart
   ```

   Final results: `No issues found!` for each. Logs: `setup-analysis.log`, `test-analysis.log` in the worker scratch directory.

3. **Passed:** scoped `git diff --check`; explicit new-test trailing-whitespace/final-newline audit. A direct diff against `setup.dart.before` confirms the production file changed only the single condition above.

4. **Passed, limited supplementary runtime check:** extracted the actual production guard verbatim into `source_guard_offline_check.dart`, imported the real pure-Dart `MessageException` file, and executed that scratch fixture with the VM directly:

   ```sh
   /opt/flutter/bin/cache/dart-sdk/bin/dart --disable-dart-dev \
     ../verification/restore-workers-direct-20261025/profile/source_guard_offline_check.dart
   ```

   Result (exit 0):

   ```text
   PASS: 15 extracted production guard cases, exact typed errors and text, ordered fake-Future continuation, awaited callback, thrown failure identity
   ```

   Ran the same fixture with the preserved **pre-edit** production guard in `baseline_guard_offline_check.dart`; it failed as expected on `is empty` with exit **255**. This red/green check runs the extracted guard and a small fake-Future continuation, **not the Riverpod action or Flutter suite**. Logs: `source-guard-check.log`, `baseline-guard-check.log`.

### Parent-owned Flutter validation still required

**The 26-test Flutter provider suite was not executed by this worker.** At handoff, both native build hooks in the shared `pubspec.yaml` were still `build_assets: true`. Repository instructions state `flutter test` invokes Go/Rust build hooks; this task assigns the temporary shared validation switch and serialization to the parent. This worker neither changed those flags nor invoked a command that might start native builds/downloads.

After the parent safely serializes validation and handles its existing native-hook switch, the focused command is:

```sh
CI=true DART_SUPPRESS_ANALYTICS=true FLUTTER_SUPPRESS_ANALYTICS=true \
  /opt/flutter/bin/flutter test --no-pub --reporter expanded \
  test/providers/native_setup_result_test.dart
```

Recommended neighboring regression command under the same parent-controlled validation window:

```sh
CI=true DART_SUPPRESS_ANALYTICS=true FLUTTER_SUPPRESS_ANALYTICS=true \
  /opt/flutter/bin/flutter test --no-pub --reporter expanded \
  test/providers/setup_action_test.dart test/core/controller_test.dart
```

Use `flutter test`, not `dart test`, for these suites because the action/models depend on Flutter. Local SDK reported Dart **3.13.1**; the repository's package configuration was reused as-is.

## Boundaries / no completion overclaim

This restores and locally checks one exact Dart native-result disposition mismatch. It does not establish full-APK, native runtime/default-application, platform delivery, Android service/JNI, listener, device, network, or end-to-end profile-loading parity. Native defaults/error generation and JNI restoration remain separate worker scopes. The new Flutter provider suite still needs the parent-run check above before claiming those action-level regressions passed at runtime.
