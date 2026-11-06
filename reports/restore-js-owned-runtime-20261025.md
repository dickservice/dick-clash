# Owned JavaScript runtime foundation — adopted, repaired and tested

## Result and scope

Adopted the retained `OwnedRuntime` implementation from reconciled failed native run `run8a20f4c1-2233-45c8-99c0-fa5913be0ede`, preserved its exact initial source, and compiled/tested the **actual production script modules**, not a rewritten approximation. A cancellation/root-lifetime defect was reproduced and repaired. All **14 owned-runtime tests pass**.

This is an **internal foundation, not end-to-end timer/fetch restoration**. The existing production FRB/Dart evaluation path still constructs its one-shot runtime; it does not create or pump `OwnedRuntime`. No `setTimeout`, `clearTimeout`, `fetch` or `XMLHttpRequest` global is newly exposed.

Writes in this recovery are limited to:

- `plugins/rust_api/rust/src/script/runtime.rs`: retained implementation plus the repairs/tests below.
- This report.
- Scratch evidence under `../verification/restoration-resume-20261025T1648Z/js-recovery/` relative to `fork/`.

The inherited minimal `mod runtime` declaration in `script/mod.rs` was preserved **byte-for-byte**; no evaluator, API, Dart, generated bridge, manifest, lockfile, dependency declaration or shared build flags were changed. No commit/push or cleanup of others' dirty work was performed.

## Evidence boundary

Read `AGENTS.md`, required project/commands/rules guidance, architecture guidance, current script/console source, the persistent-runtime design, JavaScript residual audit, fetch/XHR review and earlier guarded-run side-effect review.

The local AOT evidence summarized in `javascript-residual-20261020.md` establishes:

- `_setupSetTimeout` at `0x64eca8..0x64ed1c` retains callbacks under string IDs and sends `{timeoutIndex, timeout}` through `SetTimeout`; it does not establish a returned timer ID.
- Host handling at `0x64ed28` constructs a duration from **`timeout * 1000` microseconds** (`0x64ee5c..0x64ee80`): the timeout unit is **milliseconds**, not seconds. The older persistent-runtime design contains an inconsistent sentence saying seconds; that sentence is not followed here.
- The timer callback at `0x64f064` re-enters the same JS runtime, calls the retained callback with `.call()` and deletes it after that invocation.
- Fetch enablement and XHR's 40 ms periodic timer do not establish the full request/response protocol, terminal states, completion or cancellation contract.

Original APKs, ELFs and extracted JavaScript were **not executed**. JS execution was restricted to bounded repository-authored/synthetic test fixtures.

## Implemented retained foundation

`OwnedRuntime` retains one `Runtime` and `Context`, a bounded callback-root registry, and owner-local state after an evaluation returns. `Persistent<Function<'static>>` is used through rquickjs's supported root/restore API. Field/drop ordering releases registry roots before Context and Runtime; no borrowed `Ctx` or JS handle is sent to another thread. An `Rc` owner/scope token keeps the owner non-Send/non-Sync independently of rquickjs parallel feature selection. Only an atomic cancellation signal crosses threads.

The internal API supports:

- Evaluation with the existing tagged result transport and existing Promise-root-as-null behavior, not automatic Promise awaiting.
- Callback registration from a JS function expression, string indices beginning at zero, runtime-scoped IDs and no reuse after removal.
- Explicit host-supplied logical **millisecond** pumping. Ready callbacks are ordered by `(due time, ID)`; zero delay still requires a pump. Each pump is step-bounded and shares one execution deadline across its callbacks.
- Explicit job pumping, separate from timer pumping, with step/execution bounds.
- Cancellation, idempotent disposal, rejection after terminal disposal, callback/root limits, overflow/backwards-clock checks and existing stack/heap caps.

These are bounded implementation policies, **not proven original scheduling parity**. Equal-deadline ordering, negative-delay rejection, cancellation behavior and limits are explicitly internal choices. A throwing callback is reported once, removed from the runnable set but retained until explicit release/disposal; exact original throw cleanup remains unverified. This is not a browser `clearTimeout` implementation.

## Demonstrated repairs

### Cancellation before context entry: rooted closure must precede runtime teardown

`pump` clones a persistent root into the closure passed to `with_context`. Previously `with_context` first called `ensure_active()`. If cancellation had arrived in the meantime, that call disposed the runtime **before the still-unexecuted closure and its captured root were dropped**.

A deterministic synthetic regression reproduces the relevant ordering without timing luck. Before the fix it aborted in QuickJS:

```text
JS_FreeRuntime: Assertion `list_empty(&rt->gc_obj_list)' failed.
```

Evidence: `tests-cancellation-lifetime-before-fix.{json,log,strace}`. It is a lifetime failure, not a seccomp/network failure.

`with_context` now explicitly drops the unexecuted operation before disposing a cancelled runtime. Existing post-operation logic already drops a newly rooted result before teardown. Both sides now have regression tests:

- `cancellation_before_context_entry_releases_captured_roots_before_runtime`
- `cancellation_after_context_work_releases_new_roots_before_runtime`

### Interrupted Promise job expectation

The retained infinite-job test incorrectly expected `pump_jobs(1)` to succeed after the interrupt deadline. The actual engine returns `InternalError: interrupted`. The test now requires that error and verifies subsequent evaluation still works. No deadline or guard was relaxed to force success.

## Safe direct Rust compilation

The old full-crate attempt ended at `Bad system call` before useful tests; it was not evidence of a script compilation defect. To avoid unrelated desktop IPC/hotkey initialization, the scratch harness contains only:

```rust
#[path = "/root/.openclaw/workspace/work/flclash-diff/fork/plugins/rust_api/rust/src/script/mod.rs"]
mod script;
```

Thus `mod.rs`, `console.rs` and `runtime.rs` are loaded directly from production paths, including their existing tests.

Used installed `/root/.rustup/toolchains/1.95.0-x86_64-unknown-linux-gnu/bin/rustc` directly (`rustc 1.95.0 (59807616e 2026-04-14)`), without rustup, Cargo build/test, or downloads (only a guarded Cargo version probe was recorded). Cached release Rust rlibs used `panic=abort`, incompatible with stable unwind-based libtest. `build_cached_dependencies.py` rebuilds cached Rust-only sources as scratch unwind rlibs, without executing Cargo build scripts. It records commands and source hashes in `cached-dependencies.json`.

Production rquickjs/core/sys are the locked **0.12.2**, hashbrown **0.17.1**. The cached native `libquickjs.a` comes from the existing production build; its `quickjs.c` hash matches cached rquickjs-sys 0.12.2 source (`ce9a95d3c011f255c1facb7d4361c71209e71ba58d84acd3281a755d0686a285`). Test-only JSON assertions use cached serde_json **1.0.133**, not Cargo.lock's **1.0.151**; serde_json does not implement production script evaluation. This is not a full Cargo dependency-graph/release/platform build claim.

One initial fully linked default-rustc attempt reached an AF_UNIX `socketpair` and was killed by the unchanged guard (`compile-exact-retained.strace`). It was not permitted to succeed or retried unchanged. Supported options **`-C linker-features=-lld -C linker=/usr/bin/gcc`** avoid that optional default link path. The successful exec traces show GCC, collect2 and system ld; the earlier shorter trace alone does not prove which default subprocess originated the socketpair.

Every dependency compile, final compile and test was run with the **unchanged** `resource_guard.py`, `strace`, outer timeout and `prlimit`: no sockets, network/namespace/mount/io_uring setup; core size zero, 2 GiB address-space cap, 128 descriptors and bounded CPU/output. Tests use one test thread; the cancellation test adds one sleeping signal-only thread. No syscall stubs, preload, seccomp edits or socket allowance were used. The prior killed socketpair trace is retained, not hidden. **All final compile/test traces and all scratch dependency-build traces contain zero forbidden syscall attempts.**

## Actual test results

Evidence basenames below are in `verification/restoration-resume-20261025T1648Z/js-recovery/`:

| Invocation | Result |
|---|---|
| `compile-production-mode-final` | Non-test exact script module rlib compiles; exit 0, 0.21 s. Only expected dead-code warnings from isolated harness. |
| `compile-final` | Exact script module libtest binary compiles; exit 0, 2.52 s. |
| `tests-runtime-final` | **14 passed**, 0 failed, 18 filtered; exit 0, 0.26 s. |
| `tests-all-final` | **31 passed, 1 failed**, none filtered; exit 101, 0.37 s. |
| `tests-script-regression-except-known-line-failure` | **31 passed**, explicitly filtered the one known failure; exit 0, 0.36 s. |
| `tests-existing-syntax-location-failure` | Isolated unchanged syntax-location assertion still fails; exit 101. |

The remaining full-suite failure is `script::tests::reports_a_syntax_error_with_its_location` in unchanged `mod.rs:478`: it asserts `:1:`, while the engine reports `SyntaxError: Unexpected token '('` at **`eval_script:2:21`** for the malformed source joined with the subsequent `main(...)` invocation. It also failed before the lifetime repair. Editing this existing test/evaluator is outside the permitted mod-declaration/minimal-integration scope, so it was reported rather than altered, masked or counted green.

Passing runtime coverage includes retained lexical closures after initial return and GC; no early/duplicate timer callback; argument/receiver semantics; logical time/tie order and pump bounds; isolated runtimes/scoped IDs; throw retention/release; repeated rooted disposal with pending jobs; before-entry and running-JS cancellation; both cancellation/root lifetime regressions; explicit Promise job pumping; bounded infinite evaluation/callback/job loops; overflow/backwards time/negative-delay checks; root cap; and explicit absence of unsupported timer/transport globals. Existing passing module tests cover transport/profile transformations, console, Promise non-await semantics and one-shot interruption.

## Provenance and preservation

`baseline.json`, `runtime.rs.retained-baseline` and `mod.rs.retained-baseline` preserve the adopted artifact. `runtime-adoption.diff` records the exact repair delta. `final-evidence.json` verifies the baseline-preserved files and all final source/run hashes; per-invocation JSON records exact commands, inputs, binary/native/dependency hashes, duration, exit code and forbidden-call scan.

| Artifact | SHA-256 |
|---|---|
| Retained `runtime.rs` | `bde7a67c8f6b95b612608596a14384a30bcee0c1b5c88d54cc09bc68d4226a3e` |
| Final `runtime.rs` | `4ae9720d73a2a8ad22a3a7ce17f3eed2f6af0961aef67200fdd9109822a055dc` |
| Preserved `mod.rs` | `c3148a34a25f5b010cb228c04aab0d95040796d11e85c4a68b716c95975ca757` |
| Unchanged guard | `9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473` |
| Executed libtest binary | `f395607229a0bea10a1cb56037e292c640e5638d1996ee509df6b1d466ab6439` |
| Cached native QuickJS archive used | `5f19d55e9833a6013583f709f6bf532c2c212cbe848981ea116f3f9cfaa632e2` |

Baseline checks also confirm unchanged console source, Cargo.toml/Cargo.lock, API entry, generated Rust bridge, Dart JS adapter and pubspec.

## Remaining integration — not restored by this task

1. Production lifecycle/FRB owner handles and a serialized owner-thread command queue, with explicit creation, evaluation, disposal, stale-event rejection and Dart `finally` shutdown. The current one-shot API remains untouched.
2. Evidence-backed JS `SetTimeout` setup/message routing and a real host timer scheduler delivering events into that owner. The current logical callback pump deliberately does not create wall-clock timers or advertise JS timer support.
3. Defined completion/result-delivery and pending-job policies; no assumption that returned Promises are awaited. Original ordering, malformed/negative delays, callback-throw behavior and async idle lifetime still need corroboration.
4. XHR/fetch request/response schema, transport, completion/error/cancellation state and host delivery, including the evidenced XHR periodic work. No HTTP shim or fake fetch success was added.
5. Full application/platform builds, generated-bridge regeneration after an authorized API change, integration tests and resolution of the separate syntax-line assertion. None is implied by the isolated-module compile/test result.
