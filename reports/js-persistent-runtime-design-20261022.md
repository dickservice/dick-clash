# Persistent QuickJS runtime design — 2026-10-22

## Scope

Offline, source- and AOT-evidence-bounded design proposal. No network, device/APK execution, source edits, generated-binding edits, dependency changes, commits, or pushes. This is a design only; it does not claim complete restoration or verify behavior beyond cited evidence.

## Evidence and confidence

| AOT evidence | Established by inspected artifact | Not established |
|---|---|---|
| `flutter_js/javascript_runtime.dart:0x64eca8-0x64ed1c` | `_setupSetTimeout` evaluates a literal that initializes a counter at `-1`, increments it, converts the timer index to a string, stores the callback by ID, and sends `SetTimeout` with JSON `{timeoutIndex, timeout}`. There is no explicit return statement in the literal. | The observable return value (including whether a host wrapper changes it), ID guarantees beyond this code, and `clearTimeout` support. |
| `flutter_js/javascript_runtime.dart:0x64ed28` | Registered `SetTimeout` host callback reads integer `timeout` and string `timeoutIndex`, constructs a Dart duration from `timeout * 1000` microseconds, and creates a `Timer`. | Exact handling of malformed values, overflow, zero/negative delays, cancellation, and scheduling order. |
| `flutter_js/javascript_runtime.dart:0x64f064` | Dart timer later evaluates JS that calls the stored callback with `.call()` and deletes that callback entry. This proves retention and re-entry after initial evaluation. | Whether deletion occurs on throw, exact exception propagation/reporting, and ordering relative to other callbacks. |
| `flutter_js/flutter_js.dart:0x633ec0-0x633ed0` | `getJavascriptRuntime` path invokes `enableFetch` and Promise helpers. | The complete fetch API, transport contract, completion/error semantics, and whether the fork needs parity with all helper behavior. |
| `extensions/xhr.dart:0x6347d4-0x6348b4` | XHR extension has a 40 ms periodic timer and retains request callbacks. | Full message schema, request/response semantics, terminal states, and exact role of the periodic timer. |
| `fl_clash/common/javascript.dart:0x62b828-0x62b928` | A `QuickJsRuntime2` is constructed per `handleEvaluate` invocation, `evaluateAsync` is awaited, and no dispose/close is visible in the inspected range. | Whether cleanup occurs elsewhere/finally, intentional resource lifetime, and behavior under overlapping evaluations. |

The fork confirms the architectural mismatch independently: `lib/common/javascript.dart` awaits a single native `evaluateScript` result; `api/script.rs` exports synchronous `evaluate_script(String, String) -> Result<String, String>`; `script/mod.rs` constructs `Runtime` and `Context` inside each evaluation and returns a snapshot; `script/console.rs` routes only `ConsoleLog`. Runtime/context drop at function return makes retained JS values unusable. The source does not prove which thread/worker FRB invokes today; that must be checked during implementation.

AOT supports timer delay expressed as seconds at the JS message boundary and callback retention, but return value, clear/cancel semantics, ordering, negative-delay normalization, and precise exception propagation are unverified. These must not be silently invented as parity facts. XHR/fetch enablement and timer evidence are not sufficient to infer their wire protocol.

## Why the synchronous per-call model cannot close the gap

A timer callback must stay rooted in a live Context after `evaluate_script` returns, then be invoked by host work against that same Context. A fresh Runtime/Context per call plus synchronous FRB snapshot API destroys the owning state before a delayed callback can run. A message-only shim can announce scheduling but cannot invoke retained JS; a no-op or immediate-callback substitute changes observable behavior and falsely advertises support. XHR/fetch also need pending request state and completion delivery, not merely globals or a message emitter.

## Proposed minimal architecture

**Ownership and lifetime.** Add an explicitly owned `ScriptRuntime` handle, one QuickJS Runtime + Context per `handleEvaluate` invocation. Dart owns the opaque FRB handle and a lifecycle scope; Rust owns QuickJS objects, callback roots, timer/request registries, and serialized access. A fresh handle per evaluation best matches AOT construction evidence and isolates scripts. Do not use a process singleton: it would mix globals and pending work across unrelated profiles and has no AOT support. The handle remains live until the result is delivered and all supported asynchronous work has settled, or a bounded host-defined deadline/explicit cancellation fires. Exact idle policy is a design choice, not established AOT behavior.

**FRB API shape.** Replace the one-shot call with lifecycle operations conceptually equivalent to `create_runtime() -> RuntimeHandle`, `evaluate(handle, script, config) -> Future<Result<Snapshot, Error>>`, and `dispose(handle)`. If async FRB methods cannot carry JS callbacks safely, expose a typed event stream/poll channel from Rust to Dart and a host-response operation back to the handle. Do not expose QuickJS values or raw pointers to Dart. Keep handle IDs opaque, validate stale/unknown handles, and make disposal idempotent. Generated FRB bindings must be regenerated as part of a later implementation, not hand-maintained independently.

**Runtime pump and callback retention.** Execute every QuickJS operation (initial eval, timeout firing, XHR completion, fetch completion, promise/job draining and result extraction) serially on the runtime's owning worker/queue. Maintain a Rust map from handle-scoped ID to rooted JS callback value; never retain borrowed `Ctx`/`Value` outside its valid scope. For the established timer contract, install compatible JS timer setup and register a Dart timer from `{timeoutIndex, timeout}`; on firing, enqueue the ID onto that runtime's worker, invoke the rooted callback, then remove the entry according to observed AOT behavior (the AOT code deletes after invocation; behavior on throw still requires confirmation). Cancel all outstanding Dart timers on handle disposal. Do not add `clearTimeout` until evidence establishes it, or explicitly document and test the chosen compatibility behavior.

**XHR/fetch boundary.** Use a typed, versioned host-event envelope with runtime handle ID, request/callback ID, operation, and payload; host replies must carry the same IDs and a terminal success/error/cancel status. The envelope should be designed only after recovering the extension's actual channels and message fields from authorized local AOT evidence. Keep this route absent until schema and semantics are established; do not invent generic HTTP behavior or enable a fetch/XHR facade that cannot complete requests. The known 40 ms XHR periodic timer and fetch enablement are evidence to guide further extraction, not protocol specifications.

**Completion and async semantics.** Preserve current result snapshot boundary for a synchronous object result. Add an explicit completion signal for pending supported operations; do not assume that any returned Promise is automatically awaited, since current fork tests deliberately demonstrate that Promise roots are not unwrapped and the supplied AOT fragments do not settle that contract. Promise job draining and callback-triggered output need a defined rule before implementation.

**Thread safety and shutdown.** Put each QuickJS Context behind a single-threaded executor/actor; no concurrent `Ctx` access. FRB entry points enqueue commands and await replies. Serialize dispose with queued commands: mark closing, reject new work, cancel host timers/requests, drain or fail queued events deterministically, release JS roots, then drop Context and Runtime. Define timeout/interrupt behavior for synchronous infinite loops separately from asynchronous idle lifetime. Dart owner must dispose in `finally` on evaluation failure, cancellation, route teardown, or app shutdown. Prevent a callback from racing with final disposal by ordering both through the same queue.

## Test plan before claiming restoration

- Timer callback executes after initial evaluation returned and mutates state observable through a defined completion/result mechanism.
- Multiple timers: verify delay ordering and equal-deadline policy against additional AOT evidence; do not claim parity until known.
- Callback throws: verify whether the timer entry is removed and whether error is reported, propagated, or isolated, based on recovered AOT behavior.
- Disposal before firing: timer is cancelled, callback is never run, stale handle messages are rejected, and resources are released.
- Concurrent evaluations: globals and callbacks remain isolated; concurrent commands to one handle serialize; disposal races are deterministic.
- XHR: test the evidenced 40 ms polling/retention lifecycle only after message schema is recovered, including success, error, and disposal.
- Fetch: test resolved/rejected/delayed completion and disposal only after AOT contract is recovered.
- Regression: preserve current snapshot conversion, console behavior, timeout/interrupt guard, and Dart configuration-object validation.

## Assumptions and decision

The per-`handleEvaluate` owner is the minimal scope supported by AOT construction evidence, not proof that the original lifetime intentionally leaks or lasts until all work completes. Event schema, fetch semantics, Promise behavior, cancellation, timer ordering, negative delays, and exception details remain evidence gaps. No production source change is justified until those contracts are recovered and the FRB lifecycle API, generated bindings, thread owner, and shutdown path can be implemented and tested together. This proposal therefore adds no shim and makes no parity claim.
