# Root Promise / outer Map boundary — bounded current-source regression

## Disposition and exact scope

Scope **`restore-js-root-promise-map-contract`**; task **`restoration_js_root_promise_map_contract`**; worker **`0006cc9b-fd53-4df4-8177-feafbab28afc`**.

**No production behavior change is justified for the ordinary Promise roots tested here.** The candidate already returns a tagged null rather than awaiting a root Promise. Added **11 focused Rust tests**, plus a three-line `#[cfg(test)]` module registration. They distinguish resolved/rejected/pending native Promise states, queued fulfillment/rejection, synchronous errors, and the candidate's subsequent **non-Map rejection outcome**. The latter is a source-anchored, test-only Rust projection, **not execution of Dart, FRB, or the original adapter**.

Final focused result: **11 passed / 0 failed / 50 filtered**, exit **0**. Full current script suite: **60 passed / 1 failed**, exit **101**. The separate Cargo `--offline --locked` attempt was guard-blocked before tests; it did **not** pass.

Project evidence: **`../verification/js-root-promise-map-contract-20261027-worker-0006cc9b/tests.evidence.json`**. Its `tests.passed=true` refers **only** to the named 11-test focused contract. `tests.evidence` names the actual focused log; the full-suite failure, first test-probe failures, Cargo failure, hashes, command records, and non-parity limits are retained alongside it.

Paths prefixed `../` are relative to `fork/`.

## Exact retained AOT and current caller contract

Inspected `../reports/js-parity-20261014.md`, finding 3, and `reports/js-outer-cast-host-20261026.md:42–60`, then checked the cited retained assembly rather than treating old conclusions as runtime evidence:

1. `../aot-dick-full/asm/flutter_js/quickjs/quickjs_runtime2.dart`, **`evaluateAsync:0x62b92c`**: synchronous `evaluate` is called at **`0x62b944`**; **`<JsEvalResult>`** is loaded at **`0x62b948`**; the saved result is passed to `_Future._asyncComplete` at **`0x62b98c–0x62b990`**. It is the outer evaluation-result wrapper that completes, not a recursively awaited `rawResult`.
2. The same assembly's **`_jsToDart`** checks `jsIsPromise` at **`0x62c288–0x62c2b0`**, reads/converts `then` at **`0x62c2bc–0x62c320`**, allocates a Dart Future/completer at **`0x62c334–0x62c37c`**, invokes `then` with callbacks at **`0x62c444`**, and, on the normal conversion path, returns the Future at **`0x62c4ac–0x62c4b8`**. The later conversion-error branch is distinct; unusual `then`/conversion failures are not covered by this regression.
3. `../aot-dick-full/asm/fl_clash/common/javascript.dart`, **`handleEvaluate:0x62b76c`**: awaits `evaluateAsync` at **`0x62b880–0x62b88c`**, checks `isError`, loads `rawResult` at **`0x62b89c`**, then checks the non-pointer result as **`Map` at `0x62b8fc`**, before `LinkedHashMap<String, dynamic>.from` at **`0x62b908`**. No nested-raw-Future await or successful null fallback is present in that path. A normally converted Promise's Future is not a Map even if already completed or subsequently completed/rejected.
4. Current `plugins/rust_api/rust/src/script/mod.rs:50–60` evaluates synchronously and returns **`Ok("[\"flclash-js\",1,[\"null\"]]")`** for a root Promise without calling `finish`, `into_future`, or a job pump.
5. Current `lib/common/javascript.dart:30–46` awaits the evaluator's **String**, selects `decodeJavaScriptTransport` for the native evaluator, rejects `decoded is! Map` with the existing configuration-object `MessageException`, then calls `Map<String, dynamic>.from`. Current `javascript_transport.dart` decodes `["null"]` to Dart null.

Thus the **bounded agreement is rejection rather than successful configuration acceptance**. Original Future-as-rawResult and candidate null-as-decoded-result are different representations; their cast/exception details are not claimed equivalent. The old report's historical `promise.finish` implementation description is not a description of today's source.

## Added coverage and what actually executes

New file: **`plugins/rust_api/rust/src/script/root_promise_map_contract_tests.rs`**. The only edit to existing Rust is its `#[cfg(test)]` registration in `mod.rs`. The earlier no-JS diagnostic tests in `source_contract_host_tests.rs` remain untouched.

- **Resolved:** `Promise.resolve(config)` and immediate `async main` return are checked as `PromiseState::Resolved`, with no queued jobs, then passed through exact production `evaluate`; both return the exact null envelope and project to non-Map rejection rather than accepting the resolved config.
- **Rejected:** `Promise.reject(Error)` and immediate async throw are checked as `Rejected`, with no queued jobs. Production evaluation still succeeds with the null envelope; neither rejection reason becomes a synchronous evaluator error.
- **Pending without jobs:** an unresolved Promise is `Pending` with an empty job queue. Evaluation returns the null envelope, not a wait/`WouldBlock` error.
- **Queued fulfillment and rejection:** explicit `.then` and `async`/`await` variants are initially `Pending` **with queued jobs**. Both eventual-success and eventual-error shapes produce the same immediate non-Map outcome; the tests never run those jobs to discover their eventual value/reason.
- **Executor versus outer errors:** a throwing Promise executor creates a rejected Promise and reaches null/Map rejection; a synchronous top-level throw before the appended `main(...)`, and a synchronous throw from ordinary `main`, remain Rust `Err` results.
- **No-drain tripwire:** a Promise reaction containing an infinite loop is evaluated with the existing private `evaluate_within` helper and a **100 ms** deadline. It must return the null envelope, not execute/interrupt that reaction. This does not change the production **10-second** deadline or other safeguards.
- **Controls:** synchronous config and empty-object roots project to Map acceptance. A synchronously returned Map with a queued mutation retains the pre-job value in its actual tagged transport.
- **Caller/decoder anchor:** compile-time `include_str!` assertions pin the current caller's evaluator-await → native decode → non-Map rejection → shallow Map copy ordering, absence of a further await after decode, its full whitespace-normalized decode-to-return suffix, and the decoder's exact null-return branch. The test-only projection recognizes only the `null` and `map-def` roots used by these fixtures and never claims to be a general Dart decoder/Map implementation.

The state probe uses the cached rquickjs **public `Promise::state` and `Runtime::is_job_pending`** accessors; it does not call `Promise::result`, attach handlers, or execute pending jobs. Probe runtime/context creation is separate from the subsequent production `evaluate` call; states are evidence about these exact fixture scripts in the current engine, not inspection of a returned production runtime. All focused fixture execution uses existing stack/memory/deadline bounds and the reviewed outer guard. Full-suite execution also runs **pre-existing** explicit runtime job-pump tests; this worker did not add/change their implementation or claim that the full suite contains no job draining.

## Protected validation and failures

Used the **unchanged reviewed driver** `../verification/leikwan-refill-20261025/js-timers/verify.py`:

```text
python3 verification/leikwan-refill-20261025/js-timers/verify.py version root-promise-map-worker-0006cc9b-version
python3 verification/leikwan-refill-20261025/js-timers/verify.py compile root-promise-map-worker-0006cc9b-compile-tests-final2
python3 verification/leikwan-refill-20261025/js-timers/verify.py test root-promise-map-worker-0006cc9b-focused-final2 script::root_promise_map_contract_tests:: --nocapture
python3 verification/leikwan-refill-20261025/js-timers/verify.py compile-lib root-promise-map-worker-0006cc9b-compile-production-final2
python3 verification/leikwan-refill-20261025/js-timers/verify.py test root-promise-map-worker-0006cc9b-full-script-suite-final2 script:: --nocapture
```

Run from the parent project directory. The driver records full child argv, source snapshots, hashes, environment, status, time and strace in append-only labeled `.json`/`.log`/`.strace` files in its existing directory.

- **Compiler:** `rustc 1.95.0 (59807616e 2026-04-14)`, version probe exit **0**.
- **Production script-module compile:** exit **0**, two expected standalone-harness dead-code warnings. Produced library SHA-256 **`039c4b039fab814a6d1b7b80f77c092b74899db3ae52c5178990544461ca35df`**. This scratch rlib's bytes differ from the pre-worker artifact; no binary-identity claim is made. Production source preservation is established separately by removing the test-only registration and comparing exact source bytes.
- **Final test compile:** exit **0**. Test binary SHA-256 **`ea08acc6a45fe31d9a496c6f54362106a2b7fc3f4f4e116fbc809e7e74a2ceca`**.
- **Focused:** exit **0**, **11 passed / 0 failed / 50 filtered**. Actual `tests.evidence`: **`../verification/leikwan-refill-20261025/js-timers/root-promise-map-worker-0006cc9b-focused-final2.log`**; full command/hashes at the matching `.json`.
- **Full script suite:** exit **101**, **60 passed / 1 failed**. `script::tests::reports_a_syntax_error_with_its_location` still expects **`:1:`**, but the diagnostic contains **`eval_script:2:21`** (`mod.rs:486` after the registration). The same failure was recorded before this worker in `../reports/js-timer-parent-review-20261026.md`; it was not changed or hidden. Full evidence is **`../verification/leikwan-refill-20261025/js-timers/root-promise-map-worker-0006cc9b-full-script-suite-final2.log`**.
- **Initial focused test failure is retained:** initial compile passed; first run had **5 passed / 5 failed**, because the new probe called `Runtime::is_job_pending` inside `Context::with`, attempting to reborrow rquickjs's already-borrowed `RefCell`. Moved only that test-probe queue query outside `Context::with`, then recompiled/reran. No runtime production change, unsafe workaround, or guard change was made. Initial labels `...-compile-tests` and `...-focused` remain available. Earlier passing `...-final` logs are also retained. After strengthening the source anchor to pin the complete decode-to-return suffix, final-source compiles and both test runs were repeated under the `...-final2` labels above.

The driver keeps **`CARGO_NET_OFFLINE=true`**, asserts Cargo manifest/lock and cached-library hashes against its retained baseline, and invokes the installed compiler directly. **This is not a successful Cargo `--locked` build:** its test-only cached `serde_json` is **1.0.133**, whereas Cargo.lock specifies **1.0.151**. Production rquickjs **0.12.2** and its retained native library are the existing cached inputs; nothing was downloaded or rebuilt in the dependency cache.

Also attempted the literal locked/offline focused Cargo command from the Rust crate, with exact 1.95 `RUSTC`/`RUSTDOC`, `CARGO_NET_OFFLINE=true`, one job and scratch target directory:

```text
/root/.rustup/toolchains/1.95.0-x86_64-unknown-linux-gnu/bin/cargo test --offline --locked --lib script::root_promise_map_contract_tests:: -- --test-threads=1
```

Under the unchanged seccomp/resource wrapper it failed **before compilation/test discovery**, status **`-31` (SIGSYS)**, after **0.265 s**. The trace records one **`socketpair(AF_UNIX, SOCK_STREAM|SOCK_CLOEXEC|SOCK_NONBLOCK, ...)`** attempt and termination. Log: `timeout: the monitored command dumped core`; the enforced core-size limit was **0**. This run did **not** reach a missing-dependency resolver error, and no Cargo test passed. Exact wrapper/env/trace: `../verification/js-root-promise-map-contract-20261027-worker-0006cc9b/cargo-offline-locked-focused.{json,log,strace}`. No retry with weakened protection occurred.

Reviewed driver hash **`bb3553830c889cfa90deb7e32c6071522a57406cadeb22c28e2c97eb1746d27f`**; guard hash **`9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473`**. Compile/test subprocesses retained **90/30-second** time/CPU bounds, **2 GiB** address-space cap, **128** descriptors, **512 MiB** file cap, zero core, syscall tracing and no-network/no-namespace/no-mount/no-io_uring policy. Every reviewed-driver run recorded **zero forbidden syscall attempts**. The separate denied Cargo socketpair attempt is disclosed, not counted as a clean run.

## Preservation and explicit non-parity limits

`baseline.json`, `mod.rs.before`, and `worker-test-only.patch` in the worker evidence directory retain the before-state and exact patch. The 32-file selected preservation audit found only `mod.rs` changed, and removing its new test registration recovers the exact original bytes. Existing `runtime.rs`, `timers.rs`, `console.rs`, diagnostic tests, Dart production/tests, FRB/generated bindings, API, manifests/locks/toolchain pin, caller/transport, reports used as evidence, driver/harness and guard all hash unchanged. Scoped `git diff --check` passed; new Rust test has no trailing whitespace. No rustfmt component was installed or dirty source reformatted.

- **No original APK/ELF/native runtime, Android/device, network, or async host API was executed/restored.** No packaged APK/ELF, build hook/guard, timer routing, runtime ownership, script, bridge or Dart file was changed; compiler outputs are only the reviewed driver's scratch test/library artifacts. No commit/push/install was performed.
- **No actual Dart caller await/decode/Map exception or FRB delivery was executed.** The bounded projection plus exact source assertions verifies the current-source outcome, not an end-to-end adapter test. The existing Dart native contract tests were read only; they are not new passing evidence here.
- **No representation/error parity claim:** original raw Dart Future versus candidate null, generated cast-error type/text/stack versus candidate `MessageException`, Future identity, host trace, zone logging/unhandled rejection effects and user presentation remain unverified/different.
- Original conversion reads/calls `then`; candidate root short-circuit does not. Overridden `then`, getter/species side effects, conversion failures and callback scheduling are outside these ordinary-Promise fixtures, not restored or declared equivalent.
- No nested Promise serialization, host timer/fetch/XHR lifecycle, Promise completion integration, original job ordering, retained-owner delivery, or APK-wide parity follows from these tests. Full crate/build equivalence remains unverified and the full script suite remains non-green.
