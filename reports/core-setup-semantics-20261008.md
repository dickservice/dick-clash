# Core setup TestURL semantics — 2026-10-08

## Decision

**Do not restore unconditional legacy empty assignment.** Keep the current, intentional safe compatibility policy: an explicitly empty setup URL preserves the last nonempty configured URL; before any setup, delay requests fall back to the built-in probe. `constant.DefaultTestURL` remains nonempty under normal wrapper setup. This is a documented parity exception, not full legacy parity and not binary-proven legacy disable semantics.

No production change to `core/common.go` was warranted. Added only `core/setup_semantics_test.go` and this report. Other agents' production edits were left intact. No protocol, Geo handler, dependency, pubspec, native code, original binary, or commit changes were made.

## Evidence: binary-derived Dart AOT (static, not runtime/native proof)

Existing offline disassembly under `../aot-dick-full/asm/fl_clash/` was read; the APK/native libraries were not run or modified.

- `models/core.dart`, `_$SetupParamsToJson`, address **0x67ce80**: literal `selected-map` at 0x67ceb0; literal `test-url` at **0x67cf14**; load SetupParams `field_b` at **0x67cf20** and store it directly into the JSON map at 0x67cf28. There is no empty-string filtering or replacement in the serializer.
- `providers/action.dart`, `SetupAction::_setupParams`, **0x67cd0c**: reads selected map and an `AppSettingProps -> String` selection, allocates `_SetupParams` at 0x67ce04, and directly stores that String into `field_b` at **0x67ce0c**. SetupAction calls `CoreController::setupConfig` at **0x67ca64**.
- `core/interface.dart`, `CoreHandlerInterface::setupConfig`, **0x67cc88**: JSON-encodes the SetupParams object at **0x67ccc0**, then invokes the action at 0x67cce4. There is no setup-URL normalization in this path.
- `providers/state.dart`: a second SetupParams allocation at **0xc5c58c** directly stores a previously loaded settings field into `field_b` at **0xc5c59c**, confirming the same data shape in the system-state caller.
- `models/config.dart`, AppSettingProps deserialization: reads `testUrl` at **0x849334**, checks its nullable String type, and replaces **null only** with `https://www.gstatic.com/generate_204` at **0x849380–0x849390**. Non-null empty strings survive this path.

Conclusion supported by AOT: a persisted empty String can reach setup JSON unchanged, and both setup callers carry a String rather than an optional "field omitted" marker. **This does not prove that an empty URL is an intentional disable command, that users actually used it, or how the original APK's Go core consumed it.** Original Go binary behavior was not established by these Dart instructions.

## Evidence: historical/current source (not binary proof)

- Historical `../source/core/common.go`, `applyConfig`, directly assigns `constant.DefaultTestURL = params.TestURL`, including empty strings. Historical default setup parameters already supply the built-in URL for ordinary startup.
- Current `core/common.go`, `setTestURL`, rejects only the exact empty String, updates both the native default and atomic wrapper pointer for nonempty values. `currentTestURL` falls back for nil or empty pointers.
- Existing `core/config_test.go::TestSetTestURLIgnoresAnEmptyValue` explicitly requires a custom URL to survive a subsequent empty setup. `TestCurrentTestURLFallsBackToTheBuiltInProbe` explicitly requires nil/empty atomic state to produce the built-in probe. These are strong source evidence that current behavior is deliberate, not an accidental missed assignment.
- Current `core/method.go` setup dispatch starts from `defaultSetupParams`; missing or JSON-null `test-url` leaves the initialized Go String default intact. An explicit empty value remains distinguishable at decode time, but is ignored by the setter. Omitted setup URL therefore resets to the built-in default; explicit empty preserves the previous value. Tests document that asymmetry rather than pretending the two payloads are identical.
- Current Dart `lib/models/core.dart` / generated serializer and `lib/providers/actions/setup.dart` agree with the AOT's direct String serialization and setting caller.

## Native safety audit (current mihomo source)

- `core/Clash.Meta/adapter/outboundgroup/parser.go`: groups with no explicit URL inherit `constant.DefaultTestURL` (or first available provider health URL).
- `adapter/provider/healthcheck.go::NewHealthCheck`: an empty inherited URL forces the health-check interval to zero. `HealthCheck.execute` skips a blank URL entirely. Restoring empty assignment can therefore disable automatically inherited URL-test/fallback group health checking, not merely clear an informational field. Explicit profile/group/provider URLs remain separate and must not be overridden.
- `adapter/adapter.go::urlToMetadata`: empty input has no supported http/https scheme and returns an error **before any dial**. `Proxy.URLTest` nevertheless records a failed/alive=false measurement in its deferred bookkeeping. Simply returning empty from `currentTestURL` would mark probes failed rather than provide a native fallback.
- `core/hub.go::handleTestDelay` resolves an empty per-request URL through `currentTestURL`. Retaining wrapper fallback while making the native default empty would split manual and automatic probing semantics. There is insufficient binary evidence to justify introducing that divergence.
- The atomic pointer protects wrapper delay reads. The native default remains a plain global with the existing config locking discipline; this task does not claim to solve all native read/write races.

## Safe compatibility strategy

1. Preserve current empty-as-no-change setup semantics and nonempty exact-string assignment. Do not trim, validate, reject, or rewrite existing nonempty URLs in this bounded task.
2. Preserve default-before-first-setup behavior, default-initialized partial/null decode behavior, and explicit profile/group URL precedence.
3. Keep config parsing/rejection and setup error/listener behavior unchanged. The URL setter currently precedes config loading; this task does not change its error-path transaction semantics.
4. Treat legacy empty-as-global-disable as an unverified/incompatible edge. If exact disable semantics are later required by independently confirmed native binary evidence or an explicit product decision, introduce a separately specified opt-in disable policy with both automatic and manual behavior tested; do not silently repurpose empty now.

## New isolated tests

`core/setup_semantics_test.go` adds:

- `TestSetupSemanticsDecodedTestURL`: omitted, null, explicit empty, and explicit custom URL decode and effective native/wrapper behavior, including custom -> empty preserving custom.
- `TestSetupSemanticsEmptyBeforeFirstSetup`: empty cannot clear the native startup URL and manual lookup remains built-in.
- `TestSetupSemanticsEmptyPreservesInheritedHealthCheckURL`: real mihomo config parsing shows URL-test compatible providers inherit the preserved URL while an explicit group URL wins. Parsing only: no `hub.ApplyConfig`, provider initialization, listeners, or HTTP requests; providers are closed on cleanup.
- `TestSetupSemanticsNativeEmptyProbeIsNotAFallback`: a real Direct proxy with an empty native probe returns unsupported-scheme failure and records alive=false without dialing. The global URL-test hook is temporarily disabled/restored, preventing test events from leaking into the message batcher.

All new tests restore changed process-global state and do not run in parallel. Existing tests in `config_test.go` were not edited.

## Validation

The default `/usr/bin/go` is Go 1.18 and cannot compile current `cmp`, `slices`, and `crypto/ecdh` imports. Switched to the already installed **`/opt/go/bin/go` (go1.24.4 linux/amd64)**; no toolchain/dependency downloads or edits.

Passed targeted verbose setup/default/config-rejection/setup-error tests, then passed this expanded offline/read-only check:

```sh
CGO_ENABLED=0 GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local /opt/go/bin/go test -mod=readonly . -run '^(TestSetupSemantics|TestDefaultSetupParams|TestCurrentTestURL|TestSetTestURL|TestUpdateConfig.*Reject|TestLoadConfigReports|TestHandleSetupConfig|TestDelayTestSlotsBoundConcurrency|TestAcquireDelayTestSlotGivesUpOnTheDeadline|TestDelayTestTimeoutFallsBackWhenUnset|TestTestDelayRejectsAnUnknownProxy)' -count=1
```

Result: **`ok core 0.050s`**. The selected delay checks cover semaphore bounds, expired queue deadlines, timeout defaults, and missing-proxy fast rejection without sockets. Existing loopback probing tests were inspected but deliberately not run under the no-network constraint. No full native build, live APK exercise, or original-Go-binary behavioral proof is claimed.
