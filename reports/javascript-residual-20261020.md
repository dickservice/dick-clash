# JavaScript residual audit — 2026-10-20

## Scope and boundary

Offline comparison of the current Rust QuickJS adapter with the reconstructed
Dick Service AOT runtime. No network access, original-binary execution,
device execution, dependency changes, generated-binding edits, APK build,
commit, or push was used. This report records only behavior directly supported
by the inspected AOT assembly and current source.

## Timer evidence

The AOT runtime installs timer support during `JavascriptRuntime.init`:

- `flutter_js/javascript_runtime.dart:0x64ec58-0x64ec90` calls
  `_setupSetTimeout` after channel functions and console setup.
- `_setupSetTimeout` at `0x64eca8-0x64ed1c` evaluates a JavaScript literal
  that creates `__NATIVE_FLUTTER_JS__setTimeoutCount`,
  `__NATIVE_FLUTTER_JS__setTimeoutCallbacks`, and `setTimeout`.
- The literal starts the internal counter at `-1`, increments it, converts the
  ID to a string, stores the callback in the callback map, and sends
  `sendMessage('SetTimeout', JSON.stringify({timeoutIndex, timeout}))`.
  The function has no explicit return statement, so a returned timer ID is not
  established by this evidence.
- The registered `SetTimeout` host callback at `0x64ed28` reads an integer
  `timeout` and string `timeoutIndex`, creates a Dart `Duration` using
  `timeout * 1000` microseconds (`0x64ee5c-0x64ee80`), and creates a Dart
  `Timer` (`0x64eea0`).
- The timer callback at `0x64f064` evaluates JavaScript that calls
  `__NATIVE_FLUTTER_JS__setTimeoutCallbacks[id].call()` and then deletes that
  callback entry. This proves callback retention across the initial evaluation
  and host-driven invocation.
- The timer bridge contains error branches that print `Exception no setTimeout:`
  or `Erro no setTimeout:`; the complete thrown-value and zone behavior is not
  recoverable from the inspected fragment.
- No `clearTimeout` installation or cancellation path was found in the AOT
  timer literal or the current fork. Timer ordering, negative/overflow delay
  normalization, and exact callback exception propagation therefore remain
  unverified.

## Current fork

The current Rust evaluator in
`plugins/rust_api/rust/src/script/mod.rs` creates a fresh QuickJS `Runtime`
and `Context` inside `evaluate_within`. The exported FRB API in
`plugins/rust_api/rust/src/api/script.rs` is the synchronous
`evaluate_script(String, String) -> Result<String, String>` function. Both
objects are dropped when the evaluation returns.

The current Dart adapter in `lib/common/javascript.dart` only forwards script
evaluation and decodes the returned snapshot. The Rust `console` installer in
`plugins/rust_api/rust/src/script/console.rs` resolves `sendMessage` for
`ConsoleLog`; it has no `SetTimeout` host route. Repository search found no
`setTimeout` or `clearTimeout` implementation in the fork.

Consequently, adding only the AOT JavaScript literal would be incorrect:

1. A callback would need to remain reachable after `evaluate_script` returns.
2. A host timer would need to retain and later invoke a callback in the same
   QuickJS context.
3. FRB/Dart/native ownership would need explicit cancellation and shutdown
   behavior, including disposal during a callback.

The current API cannot satisfy those requirements. A no-op timer, a timer that
only emits a message, or a fake immediate callback would expose a misleading
partial API and would not restore AOT behavior.

## Related host-runtime evidence

The AOT adapter constructs a runtime per `handleEvaluate` invocation at
`fl_clash/common/javascript.dart:0x62b828`, awaits `evaluateAsync` at
`0x62b880-0x62b88c`, and has no visible dispose/close call through `0x62b928`.
`QuickJsRuntime2` owns a receive port and its bridge closures capture the
runtime. This establishes that asynchronous host work is part of the original
runtime design, but does not prove an intentional leak or the exact disposal
policy.

The AOT `getJavascriptRuntime` path calls `enableFetch` and Promise helpers at
`flutter_js/flutter_js.dart:0x633ec0-0x633ed0`; the fetch extension later awaits
asset loading before evaluating its polyfill. XHR installs a 40 ms periodic
timer and retains request callbacks in `extensions/xhr.dart:0x6347d4-0x6348b4`.
These observations reinforce that XHR/fetch and timers require a persistent
host owner. They do not justify adding an unresolved dependency or copying the
polyfills into the synchronous fork adapter.

## Mine residual review

The continuation review found no additional production change justified by
the AOT evidence:

- `_MineErrorView` omits `physics` in AOT, but the current Flutter
  `ScrollView` constructor resolves an omitted vertical, controller-less
  physics value to `AlwaysScrollableScrollPhysics`, so the fork's explicit
  value is behaviorally equivalent here.
- `_refresh` intentionally consumes the duplicate reload error while
  `FutureBuilder` presents the loader failure. This is the documented
  defensive fix in `reports/functional-closeout-20261008.md`, covered by the
  post-login regression suite, and changing it would reintroduce an unobserved
  error future.
- `widget.token` is an intentional caller-injection seam used by offline page
  tests; replacing it with preference-only reads in reset actions would remove
  that contract without proving a user-visible AOT requirement.
- Logout's expiry-cache clearing and provider-capture ordering are deliberate
  local cleanup safeguards covered by the logout contract test. AOT call order
  alone is not evidence that those safeguards are erroneous.

No Mine source or test change was made in this residual review.

## Decision and follow-up boundary

No high-confidence JavaScript production fix remains implementable within the
current synchronous FRB/per-evaluation runtime model. Timer, XHR, fetch, and
exact runtime disposal remain architectural follow-ups. Any future repair must
first define a persistent runtime owner, the `SetTimeout`/XHR message contract,
callback retention and cancellation, generated FRB bindings, and shutdown
semantics, then add tests for callbacks after evaluation, ordering,
exceptions, disposal, and concurrent evaluations.

This is an evidence-bounded restoration result, not a claim of original-binary,
device, ABI, or complete host-runtime parity.

## Verification reconciliation — 2026-10-21

The current fork was rechecked after the API/model continuation. No JavaScript
production change was justified by the additional read-only audit. Offline
verification completed as follows:

- `/opt/flutter/bin/flutter test --no-pub`: `2130` passed, `3` skipped.
- `/opt/flutter/bin/flutter analyze --no-pub`: no issues found.
- `CGO_ENABLED=0 GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local /opt/go/bin/go test ./...`:
  passed in `core`; `core/platform` has no test files.
- The matching offline Go vet run passed.
- `CARGO_NET_OFFLINE=true cargo check --locked --offline`: passed.
- The focused global-fingerprint/JLS/TLS-mirror Go regression passed.
- `CARGO_NET_OFFLINE=true cargo test --locked --offline` could not start its
  tests because the local cache lacks `itoa v1.0.18`; Cargo correctly refused
  the required download under `--offline`. This is an environment/cache gap,
  not a Rust test assertion or source compilation failure.

The timer/XHR/fetch/runtime-lifetime boundary remains an architectural residual:
the current FRB API still creates and drops a QuickJS runtime per synchronous
evaluation, so adding an isolated timer or XHR shim would not establish the
callback retention and shutdown semantics proven by AOT.

## JavaScript transport audit — 2026-10-22

A fresh read-only audit of the current Dart/Rust transport found no additional
production change justified by the available AOT evidence:

- Timers, XHR, and fetch remain unavailable in the fork. `evaluate` creates a
  new `Runtime` and `Context` for each call, and the console installer only
  routes `ConsoleLog`; there is no persistent context, callback retention, or
  host route for asynchronous APIs. See `plugins/rust_api/rust/src/script/mod.rs`
  and `plugins/rust_api/rust/src/script/console.rs`.
- Root `null`, `undefined`, and Promise-like non-Map results are represented by
  the fork's tagged null path and rejected by the Dart boundary with the
  generic configuration-object error. The current tests establish rejection,
  but local AOT evidence does not establish identical error details or
  exception typing. This remains report-only.
- The transport's enumerable Symbol/private-key handling, non-enumerable-key
  omission, failed enumeration, getter/array-element exception conversion,
  NUL truncation, Error/ArrayBuffer snapshots, scalar tags, and bounded graph
  identity/cycles remain covered by focused tests. Null-key collision ordering
  is explicitly defined by the fork but is not independently proven against
  AOT; it is unverified, not a demonstrated mismatch.

No files outside this report were changed by this audit. Restoring the
asynchronous APIs requires first defining a persistent runtime owner,
callback/cancellation/disposal semantics, and generated bindings; a local shim
would be misleading and was not added.
