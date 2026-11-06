# JavaScript outer casts — source audit and no-JS host regressions

## Scope and result

This is a read-only target-source/AOT audit plus narrowly scoped host-test additions. **No production behavior was changed.** Two different outer boundaries must not be conflated:

1. `QuickJsRuntime2.evaluate` requires `_parseJSException`'s result to be a **`JSError`**, before constructing an error `JsEvalResult`.
2. `handleEvaluate` requires a successful, non-pointer `rawResult` to be a **`Map`**, then performs a shallow `Map<String, dynamic>.from` copy.

The lower-level conversion of a thrown primitive does **not** establish the final thrown text: the `JSError` check still intervenes. No primitive-throw normalization, Promise/key conversion, evaluator refactor, or speculative production fix is justified by this checkpoint.

Paths starting `source/` or `aot-dick-full/` below are relative to the parent `flclash-diff/` directory. Candidate paths are relative to `fork/`.

## Evidence: error-path `JSError` check

Target artifact: `aot-dick-full/asm/flutter_js/quickjs/quickjs_runtime2.dart`.

- The actual `QuickJsRuntime2.evaluate` body is **`0x62b9ac..0x62bb80`**, not the similarly named conversion code around `0x62c45c`.
- It calls `jsEval` at `0x62b9f8`, detects an exception at `0x62ba00..0x62ba34`, frees the returned exception marker at `0x62ba44`, and calls `_parseJSException` at **`0x62ba50`**.
- At **`0x62ba64..0x62ba8c`**, it extracts/checks the result's class ID, fast-accepts class **`0x5d5` = 1493**, and otherwise loads **`Type: JSError`** and calls `DefaultTypeTestStub`. The same artifact identifies `JSError` as class 1493 at lines 3526–3530; `aot-dick-full/pp.txt` also identifies the pool entry `pp+0x213a8` as `Type: JSError`.
- Only after that check does it call **`JSError.toString` at `0x62ba98`** and allocate/set `JsEvalResult` with `isError: true` at `0x62baa0..0x62babc`.
- `_parseJSException`, **`0x632694..0x632774`**, obtains the pending exception if needed, calls `_jsToDart` at **`0x632728`**, catches converter exceptions at `0x632734..0x632738`, frees the original value when appropriate at `0x632758`, and returns the converted/caught value. It does not unconditionally construct `JSError`.

Locally cached dependency source independently corroborates this ordering:

- `/root/.pub-cache/git/flutter_js-c0e10a5dab0e22cd616ec92ae71471d76369cbfe/lib/quickjs/quickjs_runtime2.dart:196–199` assigns `JSError exception = _parseJSException(ctx)` before `exception.toString()` and error-result construction.
- Its `wrapper.dart:10–19` returns `_jsToDart(ctx, e)` or a caught converter exception; `wrapper.dart:143–156` returns Dart bool/int/string for their tags, not `JSError`.

**Supported conclusion:** a converted value that does not satisfy `JSError` cannot proceed directly to that error-result/stringification path. A normally converted primitive/string/null is not accepted merely because `_jsToDart` can convert it. The precise generated slow-path cast-error message, its stack, and subsequent application/zone presentation were not independently established or executed. Cached dependency source corroborates the target AOT; it is not an execution oracle.

### Correction to the earlier thrown-error report

`../reports/js-thrown-error-20261017.md` correctly identifies the outer check at `0x62ba64..0x62ba8c` later in its discussion, but its opening attribution of `0x62c45c..0x62c4ac` to `QuickJsRuntime2.evaluate` is inaccurate. That range belongs to **`_jsToDart`'s Promise-conversion branch**. Its exception path branches to `0x62cca0`, parses at `0x62cca8`, then throws at `0x62cce4` (with an `Object` check for null). It is distinct from `evaluate`'s outer `JSError` assignment. The older report was left untouched.

## Evidence: successful configuration-root `Map` boundary

Original source: `source/lib/common/javascript.dart:6–26`.

- It inserts an empty `proxy-providers` map when the existing value is null, JSON-encodes the config, and evaluates the script plus `main(config)`.
- Error `JsEvalResult` values throw `res.stringResult` **before** root conversion.
- An FFI-pointer result uses `runtime.convertValue<Map<String, dynamic>>(res)`.
- A non-pointer result uses **`Map<String, dynamic>.from(res.rawResult)`**, followed by `value ?? config`.

Matching target AOT: `aot-dick-full/asm/fl_clash/common/javascript.dart`, `handleEvaluate` at `0x62b76c`, size `0x1c0`.

- `0x62b880..0x62b88c` calls/awaits `evaluateAsync`.
- `0x62b890..0x62b898` selects error handling; `0x62b910..0x62b91c` throws `stringResult`.
- `0x62b8ac..0x62b8bc` distinguishes pointer class `0x48` from other values.
- The non-pointer arm checks **`Map` at `0x62b8fc`** and calls **`LinkedHashMap<String, dynamic>.from` at `0x62b908`** before returning at `0x62b90c`.
- The pointer arm contains a **`true`** value followed by a **`Map<String, dynamic>` check at `0x62b8c0..0x62b8d8`**, not evidence of a successful pointer-to-Map conversion. Cached `QuickJsRuntime2.convertValue<T>` at lines 212–214 is the stub `return true as T`, consistent with the AOT. No successful pointer conversion or null fallback is claimed.

For the non-pointer arm, null/scalars/lists fail the Map boundary rather than silently returning the input config. An empty Map is a successful result, not a reason to merge/fall back. `Map<String, dynamic>.from` checks outer keys only; values are `dynamic`, so nested Maps keep their own key types/identity. The installed Dart SDK's `lib/collection/linked_hash_map.dart:190–195` corroborates the shallow implementation (`result[k as K] = v as V`); it is not proof of target SDK byte-for-byte identity.

`QuickJsRuntime2.evaluateAsync` at `0x62b92c` calls `evaluate` at `0x62b944` and wraps the **`JsEvalResult`** in a future (`0x62b948..0x62b990`); cached lines 226–228 use `Future.value(evaluate(...))`. This does not establish awaiting a future inside `rawResult`, nor a full Promise/lifetime/key contract.

## Candidate comparison and retained uncertainty

- `lib/common/javascript.dart:28–46` selects the native tagged transport by evaluator identity, uses ordinary `json.decode` for injected evaluators, rejects non-Map roots, and returns `Map<String, dynamic>.from(decoded)`.
- Its **`MessageException`** wrapper/generic non-Map message is a candidate API choice. The new mocked tests assert that existing wrapper, **not target exception-type/message parity**.
- `plugins/rust_api/rust/src/script/mod.rs:294–338` handles `CaughtError::Exception` by coercing the whole Error, reading/truth-testing/coercing stack, then using `diagnostic_string`. Other variants still use their existing Display implementation. Cached `rquickjs-core-0.12.2/src/result.rs:541–549` formats a non-Error `CaughtError::Value` as `Exception generated by quickjs: {value:?}`; that is not a demonstrated match to the target's outer Dart type error.
- Target Error conversion at `0x62c1b8..0x62c260` performs whole-value `jsToCString`, reads/truth-tests stack, then creates `JSError`. `JSError`'s constructor at `0x63002c` falls back to **Dart `StackTrace.current`** for a null stack (`0x6300c8..0x6300d0`); `toString` at `0xa4568c` joins nonempty stack with a newline without trimming. Candidate Rust's absent/falsy-stack path returns only the message. Missing/falsy stack, coercion failure/fallback, and exact host-trace propagation therefore remain report-only differences/uncertainty.
- No assertion was added that freezes current non-Error diagnostic text as the original contract. No getter, `Error.toString`, `Array.isArray`, Promise callback, or JS evaluator is invoked by the new tests.

## Added host regressions and why they do not execute JavaScript

1. **`plugins/rust_api/rust/src/script/source_contract_host_tests.rs` — 2 tests.** The only integration edit is a `#[cfg(test)] mod source_contract_host_tests;` registration in the already-dirty `mod.rs`. Tests directly construct typed `rquickjs::String` values in `Context::base` and call the existing production `diagnostic_string` helper:
   - empty/Unicode/quoted/whitespace strings are preserved;
   - conversion stops at the first NUL, including leading/repeated/trailing NULs.

   Target `ffi.dart` AOT `jsToCString` at `0x6306ac`, especially `0x630714..0x63071c`, calls `Utf8Pointer.toDartString` without a length. Cached `quickjs/ffi.dart:644–652` corroborates the NUL-terminated conversion. In cached rquickjs, `String::from_str` calls `JS_NewStringLen`, and typed-string `to_cstring` calls `JS_ToCStringLen`. In cached QuickJS C, `js_force_tostring` at lines 4471–4478 **immediately duplicates a string-tagged input** instead of calling object coercion. `Context::base` uses raw-context/base-object initialization, not evaluation. These fixed typed inputs cannot trigger JS getters/coercion callbacks. This tests only the string helper, not thrown Error formatting or the outer `JSError` failure.

2. **`test/common/javascript_outer_cast_host_test.dart` — 3 tests.** Two replace `scriptEvaluator` with an async closure returning fixed JSON and restore it in `tearDown`: eight scalar/list roots reject, and an empty object succeeds without config merge/fallback. The third decodes a fixed transport tree and calls Dart `Map.from`, checking outer null-key rejection and nested identity retention. These are ordinary host JSON/Map operations, not native evaluation or engine-backed tests. No production seam/refactor was introduced.

## Validation: exact outcomes, not inferred passes

Scratch evidence: **`../verification/js-outer-cast-20261026-worker-3c591833/`**. Per-command JSON stores the full wrapper, environment, duration, status and syscall trace. The pre-existing no-socket resource guard was unchanged (SHA-256 **`9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473`**).

- Installed compiler probe: `/root/.rustup/toolchains/1.95.0-x86_64-unknown-linux-gnu/bin/rustc --version`, **exit 0**, reports **`rustc 1.95.0 (59807616e 2026-04-14)`**; zero forbidden syscall attempts.
- From `plugins/rust_api/rust`, attempted exactly:

  ```text
  /root/.rustup/toolchains/1.95.0-x86_64-unknown-linux-gnu/bin/cargo test --offline --locked --lib script::source_contract_host_tests:: -- --test-threads=1
  ```

  Environment included `CARGO_NET_OFFLINE=true`, `CARGO_BUILD_JOBS=1`, exact `RUSTC`/`RUSTDOC` paths from 1.95.0, and a scratch `CARGO_TARGET_DIR`. Wrappers imposed a **90 s timeout, CPU 90 s, 2 GiB address-space cap, 128 descriptors, 16 MiB output-file cap, zero core size**, strace and the unchanged seccomp guard.

  **Failed before compilation/test discovery:** child status **`-31` / SIGSYS** after about **0.27 s**; the trace records one **`socketpair(AF_UNIX, SOCK_STREAM|SOCK_CLOEXEC|SOCK_NONBLOCK, ...)`** attempt followed by SIGSYS. Log: `timeout: the monitored command dumped core`; `--core=0` was in force. No new Rust test ran or passed. No guard weakening, socket allowance, unlocked/direct-rustc dependency substitution, retry without protection, or package download was attempted.

  The older missing-cache issue is separate: Cargo.lock specifies `itoa 1.0.18` while local source/archive inventory contains `1.0.14`. This run did **not** reach/report that resolver error, so it must not be presented as the new command's failure reason.

- New Dart file formatting used the **cached formatter directly**, not `flutter test`, `dart run`, dependency resolution or native-asset hooks:

  ```text
  /opt/flutter/bin/cache/dart-sdk/bin/dart --disable-dart-dev --packages=/root/.openclaw/workspace/work/flclash-diff/fork/.dart_tool/package_config.json /root/.pub-cache/hosted/pub.dev/dart_style-3.1.13/bin/format.dart --output=none --set-exit-if-changed /root/.openclaw/workspace/work/flclash-diff/fork/test/common/javascript_outer_cast_host_test.dart
  ```

  Final formatter **exit 0**, **1 file, 0 changed**, zero forbidden syscall attempts under the same guard with 30 s bounds. An earlier show-only format check returned **1** (format changes needed), then formatting was applied to **only this new file**, and the final check passed. Formatter success is syntax/format evidence, **not Dart type analysis or test execution**.
- Scoped `git diff --check`: **exit 0**. Static review of new test bodies found no eval, function-call, `Array.isArray`, or native evaluator invocation; this is not a runtime test result.
- **Dart tests were not run.** Repository `.agents/commands.md` documents native build hooks for `flutter test`; current `pubspec.yaml:8–13` enables both asset hooks. This checkpoint did not toggle configuration or risk unrelated Go/Rust build/asset effects. Existing engine-driven Rust/Dart tests were deliberately not run.
- `rustfmt` is not installed in the pinned toolchain; no component was installed and no whole-file formatting was applied to dirty Rust source.

## Preservation and claim boundary

`baseline.json` and `status-before.porcelain` record **155 pre-existing dirty file hashes**, plus source/artifact/manifest/lockfile hashes. `mod.rs.before` preserves that file's exact pre-edit bytes; `mod-registration-only.diff` isolates the three added test-registration lines. The final preservation audit and worker patch are retained in the scratch directory. No prior dirty lines were rewritten; Android, Go, Dart production code, assets, existing tests, owned-runtime/timers/console source, `core/Clash.Meta`, dependency manifests/locks and the toolchain pin were left unchanged.

No JavaScript, original executable/binary, device tooling or APK build was executed. No network access, package installation, commit, cleanup, generated bridge change or APK edit occurred. The guard-denied local `socketpair` attempt is disclosed above, not counted as a clean run. **There is no device/APK parity claim, no full-crate build claim, and no passing regression-test claim for the unexecuted new tests.**
