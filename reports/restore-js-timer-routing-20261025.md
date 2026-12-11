# JavaScript SetTimeout registration and retained-owner routing — 2026-10-25

## Result: implemented internal integration, not application parity

Advanced the reviewed `OwnedRuntime` foundation to **actual JS `setTimeout` registration → `SetTimeout` JSON routing → host request → explicit millisecond event → same-context callback invocation and retirement**. This is production module code, not a test-only timer duplicate. The non-test module and its exact-source libtest harness both compile.

**16 new timer integration tests pass; all 14 existing foundation tests remain byte-for-byte unchanged and pass.** The unfiltered script suite is **47 passed, 1 failed**, not all-green: the previously reported, unchanged syntax-location assertion still expects `:1:` while the engine reports `eval_script:2:21`.

`OwnedRuntime::install_timers()` explicitly enables the optional route on an internal retained owner. **The exported one-shot FRB evaluator is unchanged and still does not create or pump that owner.** No persistent FRB handle, Flutter/Dart timer scheduler, real wall clock, `clearTimeout`, XHR or fetch integration is claimed.

### Exclusive write scope used

- `plugins/rust_api/rust/src/script/timers.rs` — new production timer registry/route.
- `plugins/rust_api/rust/src/script/runtime.rs` — owner integration, logical-clock synchronization and 16 appended tests.
- `plugins/rust_api/rust/src/script/mod.rs` — only the internal module declarations/comment; everything from the first `use rquickjs` onward is byte-preserved against the task baseline.
- This report.
- New task-local evidence in `../verification/leikwan-refill-20261025/js-timers/`, relative to `fork/`.

No manifest/lockfile, generated bridge, API entry, Dart source, shared build-hook flag, project ledger, previous report, guard, JNI or Go file was edited. Existing dirty work was preserved; no reset/clean/stash/commit/push, dependency installation, network, original binary/ELF/extracted-JS execution, device, signing, account, payment, TUN or route activity was used.

## Corroborated AOT boundary

Read repository guidance, the recovery-parent review, retained-runtime report, JavaScript residual audit, fetch/XHR review and the actual static AOT source `aot-dick-full/asm/flutter_js/javascript_runtime.dart`. Task-local `aot-timer-anchors.txt` records line/address excerpts and source hash. No extracted literal was executed: tests use repository-authored synthetic fixtures and the implementation's own bounded shim.

| Static anchor | Established behavior | Treatment here |
|---|---|---|
| `_setupSetTimeout`, `0x64eca8`, literal at `0x64ece0` | Counter starts at -1; callback is retained under a string ID beginning at `"0"`; `sendMessage('SetTimeout', JSON.stringify({timeoutIndex, timeout}))`; no explicit return. Catch calls `console.error('ERROR HERE', e.message)`. | Supported persistent roots replace the JS callback map. The shim dynamically resolves `sendMessage`/`JSON.stringify`, sends the evidenced fields, catches registration errors and has no returned browser-style timer ID. |
| Host closure, `0x64ed28`; null default/type check at `0x64ed88..0x64edd4` | Missing/null timeout becomes zero; otherwise the decoded host value is checked as `int`; `timeoutIndex` is checked as `String`. | Missing/null defaults to zero; nonnumeric/fractional values are rejected. Additional bounded policies and decoder limitations are listed below. |
| Duration/Timer construction, `0x64ee5c..0x64eea0` | Duration stores `timeout * 1000` microseconds: the unit is **milliseconds**, not seconds. | Requests/deadlines and host-supplied time are explicit `*_ms` values. No sleep, automatic readiness scan or invented immediate callback is used. |
| Retained timer callback, `0x64f064` | Re-enters the captured runtime and evaluates retained callback `.call()` followed by deletion. | Root is restored in the same retained context; the callback expression is `.call()` with no arguments. Success removes the root. A throwing call is not treated as successful deletion. |

The fragment does not establish `clearTimeout`, full zone/exception propagation, negative/overflow normalization, equal-deadline scheduling order, wall-clock behavior, async idle disposal or completion delivery. The older design's inconsistent sentence describing seconds was not followed.

## Production implementation

### Owner-local registry and real host path

`timers.rs` uses `Persistent<Value<'static>>` through rquickjs's supported `save`/`restore` API. It retains any supplied callback value rather than prevalidating it as a function: the evidenced `.call()` operation can reject a number/string/null or invoke a custom object's/function's `call` property. Strings are never evaluated as timer source.

The installed shim retains a callback first, then invokes the live public `sendMessage('SetTimeout', JSON.stringify(...))`. Its channel wrapper routes `SetTimeout` to the native registry and delegates other/type-invalid channel calls to the existing console bridge. The original console module is untouched. Messages are parsed as JSON, not executable code; canonical decimal callback IDs must refer to this registry's currently unrouted callback. Only own JSON fields are consulted, avoiding inherited JS prototype getters. Duplicate or nonexistent routing is rejected. NUL-terminated channel/message handling is bounded to the prefix, consistent with the existing FFI string boundary.

`OwnedRuntime` exposes the internal owner-thread operations:

1. `install_timers()` — explicit, idempotent installation; a partial installation failure disposes the owner rather than keeping a half-live route.
2. `advance_timer_clock(now_ms)` — explicit monotonic logical time before later registration. The old callback foundation's `pump(now_ms, ...)` also synchronizes an installed registry's clock; its original tests are preserved.
3. `take_timer_requests(limit)` — drains bounded `TimerRequest { channel, id, timeout_ms, deadline_ms }` requests for a future host scheduler.
4. `queue_timer_event(id, now_ms)` — validates runtime scope, monotonicity, deadline and state; rejects early events, returns false for duplicates/retired IDs, queues a unique event and does not execute JS.
5. `pump_timer_events(limit)` — invokes queued events FIFO, only on the owner thread, with one shared execution deadline and the existing stack/heap interruption policy. A nested timer produces a new host request; it cannot run until the host separately supplies its event.
6. `cancel_timer`, `retained_timers`, `release_failed_timers` — explicit owner-side cleanup/inspection; these are not JS `clearTimeout` or claims of original cancellation semantics.

The timer registry/request/event state machine is bounded to **4096 retained timer values**, separate from the unchanged 4096-slot legacy foundation callback registry. Host request/event/release operations accept at most **1024 steps per call**. Message prefix size is capped at **16 KiB**. All limits are internal safety policies, not recovered original constants.

### Lifetime, cancellation and failure retirement

Native JS closures capture `Weak` registry ownership, avoiding a cycle of owner → rooted JS value → native closure → owner. Registry roots are fields before Context/Runtime and are released before their teardown. `Rc` scope tokens distinguish runtimes even if both issue index `"0"` and keep all JS/root ownership thread-local. Only the existing atomic cancellation signal crosses a thread boundary; no raw JS handle or borrowed `Ctx` does.

The integration preserves the foundation's before-entry and after-operation cancellation lifetime repairs. New tests cover a captured timer root cancelled before context entry, a newly constructed timer registry/root cancelled after context work, cancellation during an infinite timer callback, queued/failed/pending roots at disposal, and partial installation failure that registers a callback before throwing. All complete without a QuickJS teardown assertion.

A successful `.call()` retires its root. On a callback throw/interruption, the result is reported once, the timer leaves the runnable set, its root remains `Failed`, and that pump stops while preserving subsequent queued events. Explicit failed-root release, host cancellation or owner disposal releases it. The AOT delete is after `.call()`, not a `finally` block; retaining on failure avoids inventing unconditional successful deletion. Exact original error conversion/zone behavior remains unverified, and stop-after-first-error/release APIs are internal policy.

Registration/serialization failures likewise retain a failed root until explicit cleanup. The catch logs the evidenced `ERROR HERE` prefix. If user code replaces `sendMessage` with a successful nonrouting function, a registration can remain unrouted and retained until disposal/cap; this work does not invent an acknowledgement protocol or silently execute it.

### Explicit validation policies and known mismatches

- No browser `ToNumber`, negative-delay clamp, fractional truncation, returned ID, extra callback arguments or `clearTimeout` behavior is invented.
- After normal JSON serialization, omitted/null timeout becomes zero. `NaN`/±Infinity become JSON null and therefore zero, and -0 becomes zero. This is the evidenced JSON path plus host null default, not direct acceptance of non-finite host numbers.
- String/bool/object/array delays and nonintegral numbers are rejected rather than browser-coerced. BigInt and throwing `toJSON` fail serialization. Roots are retained as failed; tests verify none execute.
- Negative delays, delays over JavaScript's exact integer range (`2^53 - 1`), ID exhaustion, deadline overflow, message/root/step limits and backwards logical time have explicit rejection policies; no original normalization is claimed.
- The host parser uses QuickJS JSON values and an exact-integral numeric check, not Dart's full `jsonDecode` number-token semantics. A manually forged/replaced-serialization message with `timeout: 1.0` or `1e0` can be accepted here after normalization where Dart would distinguish a double and its `int` check may reject it. Very large raw numeric-token precision/range behavior is not restored. Normal safe integer `setTimeout` registration is tested; arbitrary forged-message numeric parity is **not**.
- The original publicly named `__NATIVE_FLUTTER_JS__setTimeoutCount`/callback object, script-side map tampering, writable global/prototype edge cases, all thrown-value logging details and cross-platform bridge error classes are not reproduced by the private rooted registry. Canonical/native scoped IDs intentionally avoid constructing executable source from message text.

## Fresh guarded verification

Evidence directory: `verification/leikwan-refill-20261025/js-timers/` from the canonical project root.

The harness contains only a `#[path = ".../fork/plugins/rust_api/rust/src/script/mod.rs"] mod script;` declaration. It compiles **the current production script modules and their actual tests**, not copied implementations. A non-test rlib compile additionally checks the non-`cfg(test)` integration.

Every native compile/test/format/version invocation ran under the unchanged guard SHA-256 **`9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473`**, `strace`, timeout and `prlimit`: 2 GiB address space, core size zero, 128 descriptors, 512 MiB output and 90-second compile/30-second test CPU/wall limits. The trace covers all guard-forbidden calls plus child execs and file write/mutation operations. **All recorded invocations in this task have zero forbidden syscall attempts.** No repeated full-crate/default-linker startup, socket allowance, preload, syscall stubs or guard weakening was used.

Used installed Rust **1.95.0** directly, with `-C linker-features=-lld -C linker=/usr/bin/gcc`; no rustup/download or Cargo build/test. Reused unchanged verified unwind rlibs/provenance from `verification/restoration-resume-20261025T1648Z/js-recovery/` and the existing production QuickJS archive. Production rquickjs/core/sys are **0.12.2**. Test-only JSON assertions use cached **serde_json 1.0.133**, not lockfile **1.0.151**. Direct rustc has no Cargo `--locked` resolution step: manifests/lockfiles/dependencies were hash-checked unchanged; this is **not** a full locked Cargo dependency-graph/platform build claim. Early recorded `CARGO_LOCKED=true` was not treated as a substitute for such a build.

### Final current-source invocations

Each basename has `.json` exact argv/environment/source/dependency/binary hashes, `.log` output and `.strace`; `*.sources/` stores the exact script inputs for the final invocations.

| Basename | Result | Exit | Forbidden calls | Child write opens / mutation calls |
|---|---|---:|---:|---:|
| `compile-production-final2` | Current production-mode module rlib compiles; 0.22 s. Only isolated-harness unused evaluator warnings. | 0 | 0 | 4 / 11 |
| `compile-test-final2` | Current exact-source libtest binary compiles; 2.78 s. | 0 | 0 | 9 / 15 |
| `tests-runtime-final2` | **30 passed**, 0 failed, 18 filtered; includes all original 14 and new 16. | 0 | 0 | 0 / 0 |
| `tests-js-timer-final2` | **16 passed**, 0 failed, 32 filtered; explicit new integration subset. | 0 | 0 | 0 / 0 |
| `tests-full-suite-final2` | **47 passed, 1 failed**, **none filtered**; unchanged syntax-location failure. | 101 | 0 | 0 / 0 |
| `tests-syntax-location-isolated-final2` | Reproduces that single unchanged assertion failure at `mod.rs:480`, reporting `eval_script:2:21`. | 101 | 0 | 0 / 0 |

Compiler writes are only task-scratch object/rmeta/linker temporary/archive/binary files; mutation counts include temporary cleanup and an existing-directory mkdir probe. Test invocations have **zero file write opens or file mutation calls**. The driver itself writes only task-local logs, traces, source snapshots and JSON evidence outside the child trace.

Coverage includes registration return/message/units, retained lexical state after return/GC, strict receiver/argument behavior, no early or duplicate callbacks, scoped IDs and stale events, FIFO host order/pump bounds, nested registration requiring host delivery, throw retention/release, malformed/nonfinite/negative/overflow inputs, nonfunctions/custom `.call()`, JSON own-field/injection checks, root/queue capacity and recovery, bounded infinite callback/job behavior, cancellation/disposal lifetime cases, console delegation, absence of unsupported globals and unchanged one-shot behavior.

### Failures preserved, not hidden

- `compile-initial`: exit **1**. The first callback-retain closure passed independently inferred `Ctx` and `Value` lifetimes into `Persistent::save`, producing a compile-time invariant-lifetime error. Fixed by taking `Value::ctx()` from that same value, then using supported `Persistent::save`. `compile-initial.sources/` preserves exact failed source; no unsafe lifetime cast was used.
- `rustfmt-timers`: exit **127** because the pinned 1.95.0 toolchain has no `rustfmt` executable. The recorded command attempted formatting, not a successful `--check`; it made **no source writes/mutations**. Its exact pre-format source is retained in `rustfmt-timers.sources/`; the new module was formatted manually. No component installation or alternate toolchain was used. Formatting parity remains unverified.
- Earlier successful compile/test iterations are retained under their original labels; final claims above use only `final2` records matching the final source hashes.
- The separate known syntax-line failure was neither edited nor silently skipped in the full-suite result. It also occurred in the retained foundation and parent-independent review. Fixing that evaluator/assertion lies outside this task's minimal `mod.rs` declaration scope.
- The read-only Python finalizer initially overstrictly compared the module declaration comment; it failed before producing final evidence. `finalizer-initial.py` and `finalizer-initial-failure.log` preserve that attempt. Its corrected assertion recognizes the permitted declaration comment and still separately requires the evaluator/existing tests to be byte-identical. No production source, guard or test result was changed for this reconciliation.

## Reproduction and preservation

Run from `/root/.openclaw/workspace/work/flclash-diff`; choose fresh append-only labels:

```sh
/usr/bin/python3 /root/.openclaw/workspace/work/flclash-diff/verification/leikwan-refill-20261025/js-timers/verify.py compile-lib review-production
/usr/bin/python3 /root/.openclaw/workspace/work/flclash-diff/verification/leikwan-refill-20261025/js-timers/verify.py compile review-tests
/usr/bin/python3 /root/.openclaw/workspace/work/flclash-diff/verification/leikwan-refill-20261025/js-timers/verify.py test review-runtime script::runtime::tests:: --nocapture
/usr/bin/python3 /root/.openclaw/workspace/work/flclash-diff/verification/leikwan-refill-20261025/js-timers/verify.py test review-all --nocapture
```

The last invocation is expected to exit **101**, not zero, until the unrelated syntax-location assertion is resolved. `verify.py` constructs the full guard/trace/resource-cap command and writes exact evidence; no shell wrapper around unguarded native test commands is needed.

`baseline.json` contains **156 pre-edit hashes**. Final reconciliation verifies **154 unchanged**, with only baseline `runtime.rs` and declaration-only `mod.rs` changed; the new `timers.rs` was not present at baseline. This includes preservation of prior recovery/parent-independent evidence, console, toolchain, manifests/locks, FRB/API/Dart files, pubspec and the original AOT source. `*.scoped.diff` records task deltas against the actual dirty baseline, not a misleading whole-worktree Git diff. `source-preservation-check.json` verifies all 14 foundation tests byte-for-byte. `final-evidence.json` binds final source, binary, library, every result/log/trace, snapshots and side-effect checks. `finalize_evidence.py` regenerates only task-local diffs and summaries and verifies those relationships.

| Final artifact | SHA-256 |
|---|---|
| `runtime.rs` | `d896b4a4d979db08debddb9813e8342fb18d48edf4e848a1b0dbe13cd0c22e37` |
| `timers.rs` | `2084ebd02eb2947b4c60f46fc79fd7595ff84c641eab5f5a386b6231c7e5fe87` |
| `mod.rs` | `72c70f09648c15464e2d74873c47e049cfcfa53a1f653399f47c3011f64b9c5d` |
| Executed final libtest binary | `265da34a003e558b9f13a4746012b490b8201699398bcd8162c69d165d031f16` |
| Final production-mode rlib | `20022829263ba39388c0b16544ec66f57d299f76a75ddcdd5ae9c9cc0796b84a` |
| Reused native QuickJS archive | `5f19d55e9833a6013583f709f6bf532c2c212cbe848981ea116f3f9cfaa632e2` |

## Remaining restoration gaps

1. **Application ownership/FRB:** exported `evaluate_script` still constructs/drops its one-shot runtime. Persistent owner handles, serialized owner-thread commands, stale lifecycle completion and Dart `finally` shutdown are not wired. No user-facing timer capability is advertised by that path.
2. **Real host timing:** no Flutter/Dart timer scheduling, wall-clock wakeups, cross-thread event mailbox or production app event-loop integration. These tests deliberately provide synthetic same-thread millisecond events; FIFO supplied-event order is an internal policy, not original wall-clock ordering proof.
3. **Completion and jobs:** no changed Promise awaiting or result-delivery policy. Timer callbacks do not implicitly drain jobs; callers must explicitly pump jobs. Async idle lifetime and original app result completion still need evidence and integration.
4. **Full timer parity:** original mutable callback-map globals, manual JSON number-token behavior, negative/large/overflow handling, all bridge errors, throw cleanup/zone behavior, runtime limits and cancellation semantics are not established/reproduced. No JS `clearTimeout` or interval is supplied.
5. **Transport and platforms:** no fetch/XHR schema, HTTP transport, terminal/cancellation states, XHR 40 ms periodic work, original-APK execution, device test, full Rust crate/Cargo graph, Flutter test/build, ABI or platform verification. No claim of project completion follows from these isolated-module current-source results.
