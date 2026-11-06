# Go/Core Residual Design: Evidence-Bounded Closure

Date: 2026-10-22
Scope: offline design only; no production Go changes, network, device/APK execution, commits, or pushes.

## Purpose and evidence boundary

The current fork has strong raw-schema and typed-dispatch contracts, but several remaining questions concern the transition from raw configuration to parsed `config.General`, effective runtime overrides, or an integration transport that is not installed. This document defines the minimum closure work without treating raw acceptance as runtime equivalence.

Primary evidence:

- [`core-config-contract-20261008.md`](core-config-contract-20261008.md), especially raw-vs-parsed noncoverage and the global-fingerprint/TUN/sniffer boundary.
- [`core-setup-semantics-20261008.md`](core-setup-semantics-20261008.md), especially empty `test-url` and native health-check behavior.
- [`core-update-fields-20261008.md`](core-update-fields-20261008.md), especially nullable update semantics and the existing dispatcher setter boundary.
- [`continuation-closeout-20261022.md`](continuation-closeout-20261022.md), which records the residual audit and transport non-installation.
- Current source: [`core/common.go`](../core/common.go), [`core/constant.go`](../core/constant.go), [`core/config_test.go`](../core/config_test.go), [`core/setup_semantics_test.go`](../core/setup_semantics_test.go), [`core/legacy_dispatch.go`](../core/legacy_dispatch.go), [`core/legacy_events.go`](../core/legacy_events.go), [`core/lib.go`](../core/lib.go), [`core/message.go`](../core/message.go), [`core/method.go`](../core/method.go), and the nested parser/executor sources cited below.

## Residual 1: `global-client-fingerprint`

### What is proven

The raw contract accepts and preserves `global-client-fingerprint`; the historical fixture contains the key and the raw-config test compares it. The nested parser source has a `General.GlobalClientFingerprint` field ([`core/Clash.Meta/config/config.go`](../core/Clash.Meta/config/config.go), `General`) and the parser copies the raw value into `General`. The nested executor source logs the setting as deprecated and calls `tlsC.SetGlobalFingerprint` in `updateGeneral` ([`core/Clash.Meta/hub/executor/executor.go`](../core/Clash.Meta/hub/executor/executor.go), around the `global-client-fingerprint` warning). The dependency-level `global_fingerprint_test.go` exercises reset, `none`, JSON output, and temporary rollback.

### What remains unverified in this fork boundary

The top-level core contract intentionally does not call `ParseRawConfig` because that path can initialize broader state and resources. Therefore it does not prove that a complete parsed profile loaded through the fork's `loadConfig`/`applyConfig` path produces equivalent `General.GlobalClientFingerprint` and effective TLS fingerprint behavior. Raw equivalence is not parsed equivalence.

This is documented as an unresolved functional difference because a removal, rename, default change, or executor wiring mismatch could accept the key while changing its effect. The evidence does not justify either claiming parity or deleting the compatibility field. The current field and executor behavior are source evidence, not proof against the original dirty APK runtime.

### Minimal closure design

1. Add an offline parser-level test in the nested config/executor ownership boundary using a minimal raw config with `global-client-fingerprint: chrome`, `none`, and empty values.
2. Assert parsed `General.GlobalClientFingerprint` exactly, then use the existing executor update seam in a controlled test to assert `tlsC.GetGlobalFingerprint()` and reset/rollback behavior.
3. Keep resource-free fixtures: no providers, listeners, GEO loads, network, or `hub.ApplyConfig` unless a narrowly isolated executor test requires it.
4. If the test cannot isolate parsing from resource initialization, do not add a production adapter. Record the remaining gap and require original-binary or additional source evidence.

No production delta is justified this turn: current source already retains the field and calls the existing TLS setter; changing it without a failing parsed test risks inventing semantics.

## Residual 2: parsed TUN route prefixes and ICMP timeout

### What is proven

Raw tests cover mixed TUN input with `route-address`, UID/package filters, and `icmp-timeout`; the raw contract requires the expected raw values and exact invalid-prefix errors. The nested `parseTun` implementation derives `Inet4Address` from the DNS fake-IP range (falling back to `198.18.0.1/16`, narrowed to `/30`) and copies `RouteAddress`, `RouteExcludeAddress`, the route-address-set fields, and `ICMPTimeout` into `config.General.Tun` ([`core/Clash.Meta/config/config.go`](../core/Clash.Meta/config/config.go), `parseTun`). The route schema exposes the corresponding fields in [`core/Clash.Meta/hub/route/configs.go`](../core/Clash.Meta/hub/route/configs.go).

### What remains unverified

The raw contract does not exercise parsed `General.Tun`. It therefore does not prove prefix derivation from the configured DNS fake-IP range, preservation of IPv4/IPv6 route lists, or ICMP timeout propagation after parsing. It also does not prove listener/TUN effective behavior, which would require TUN creation and routing and is outside the offline constraint.

### Minimal closure design

1. Add a parser-only test around `parseTun` or a narrowly controlled `ParseRawConfig` fixture that supplies a deterministic fake-IP range and mixed route/ICMP values.
2. Assert the derived IPv4 prefix, copied route prefixes and exclusions, and exact `ICMPTimeout`; include the invalid-prefix parser error already locked at raw level.
3. Keep an explicit separate label for effective TUN/device behavior. Do not create a TUN, touch routes, or modify Android/native code in this closure.
4. If the parser API cannot be isolated without provider/resource side effects, use a source-level contract test or obtain additional binary evidence before modifying production code.

No production delta is justified this turn: `parseTun` visibly copies the fields, while the missing evidence is test coverage, not a demonstrated implementation defect.

## Residual 3: effective sniffer overrides

### What is proven

Raw tests cover explicit `sniffer.enable`, `sniff` maps, per-protocol `override-destination`, and nil preservation. The nested `parseSniffer` source constructs the effective `sniffer.Config`, uses the global `sniffer.override-dest` as the default, and replaces it with a per-sniff override when non-nil ([`core/Clash.Meta/config/config.go`](../core/Clash.Meta/config/config.go), `parseSniffer`). The update-field tests separately prove that `UpdateParams.Sniffing` stores the requested value and calls `tunnel.SetSniffing`, while preserving the existing dispatcher boundary ([`core/config_update_fields_test.go`](../core/config_update_fields_test.go) and `core-update-fields-20261008.md`).

### What remains unverified

Raw preservation does not prove effective parsed override resolution. In particular, it does not prove global override inheritance versus per-protocol override, nor the behavior when the dispatcher is disabled or absent after parsing. The update setter is a runtime toggle, not a parser test, and intentionally does not construct a disabled dispatcher.

### Minimal closure design

1. Add parser-only table cases: global `override-destination=true/false`, per-protocol omitted, explicit true, and explicit false.
2. Assert each resulting `sniffer.SnifferConfig.OverrideDest` and the top-level `Enable` value.
3. Add a separate effective-dispatcher test asserting that `SetSniffing(true)` cannot activate a profile with no enabled dispatcher, while false/true transitions work when one exists. Keep it serial and restore global state.
4. Do not add a parser normalization or force-enable production change unless a test demonstrates a mismatch with the existing nested parser/executor source contract.

No production delta is justified this turn: the current source has an explicit, coherent precedence rule and existing update setter behavior.

## Residual 4: empty `test-url`

### What is proven

AOT/Dart evidence shows that non-null empty strings can be serialized into setup JSON unchanged; null is replaced by the Dart default before serialization. Current setup decoding starts with `defaultSetupParams`, so omitted/null and explicit empty are distinguishable. Current [`core/common.go`](../core/common.go) `setTestURL` ignores the exact empty string, and `currentTestURL` falls back to the built-in URL. Tests in [`core/config_test.go`](../core/config_test.go) and [`core/setup_semantics_test.go`](../core/setup_semantics_test.go) lock that policy and show that an inherited URL-test group retains the previous URL while an explicit group URL wins.

### What remains unverified

The AOT does not prove the original Go core's behavior for an explicitly empty setup URL. Historical source assigned the value directly, but that is not original dirty-binary runtime proof. Native mihomo evidence shows that an empty global health-check URL can disable inherited health checks, while an empty manual probe fails unsupported-scheme validation. Therefore restoring unconditional empty assignment could create a safety regression and split automatic versus manual behavior.

### Minimal closure design

Keep the current policy: empty means no change; before first setup, use the built-in probe; nonempty strings are assigned exactly. Continue to test omitted, null, empty-after-custom, empty-before-first-setup, inherited group URL, explicit group URL, and native empty probe behavior. If exact legacy disable semantics become a product requirement, require independently confirmed original-core evidence and specify both automatic health checks and manual delay tests before changing the setter.

No production delta is justified: the current behavior is a deliberate safety policy, not an accidental omission, and the historical disable interpretation is unverified.

## Residual 5: legacy action dispatch and event wiring

### What is proven

[`core/legacy_dispatch.go`](../core/legacy_dispatch.go) provides an explicit `legacyDispatchEndpoint` requiring `LegacyActionV1`, an authorization callback, and a dispatcher. It captures the endpoint generation and completion sink, rejects unauthorized calls, and does not infer or downgrade modes. [`core/legacy_events.go`](../core/legacy_events.go) provides an explicit event slot with either typed enqueue or legacy delivery, bounded queues, generation-safe retirement, and `EventUnsupported` for unknown legacy event types.

The seam is not a production listener. Current JNI [`core/lib.go`](../core/lib.go) `invokeAction` JSON-decodes a typed `MethodCall` and dispatches via `handleMethodCall`; it has no legacy mode selector or separately authorized binding. Current event production batches through [`core/message.go`](../core/message.go) `sendMessageBatch`, then calls `deliverEvent`, which uses the typed JNI callback pointer. `sendMessageToListener` is an explicit hook only; nil retains the typed batch path, and a supplied retired listener never falls back to another listener.

`GeoUpdateMessage` has no proven legacy wire enum/payload. The encoder deliberately returns `EventUnsupported` rather than guessing a representation. Its typed path remains available because `classOfMessage` treats it as state and `sendMessageBatch` carries the typed `Message`.

### Minimal closure design

Do not connect the legacy seam to JNI in this turn. A safe future integration requires:

1. An explicitly authorized native/desktop binding that supplies the mode, home-root/path/capability policy, captured callback, release function, queue and frame bounds.
2. A separate legacy action entry point or negotiated binding; never reinterpret `invokeAction` or sniff payload shape.
3. Production event routing installed at the owner boundary, before batching, with a captured listener generation and no fallback after retirement.
4. A separately specified legacy representation for `geoUpdate`, or continued typed-only delivery with an explicit unsupported result for legacy listeners.
5. Integration tests for typed dispatch rejection, authorized legacy dispatch, cancellation/late completion, listener replacement, overflow, transport failure, and event mode separation.

The minimal immediate tests are seam tests: reject invalid endpoint construction, typed dispatch remains the JNI path, `sendMessageToListener` returns `EventUnsupported` for geo, and typed listeners accept geo. No production wiring delta is safe without an identified authorized owner and a proven wire contract.

## Proposed test matrix

- Parsed global fingerprint: `chrome`, `none`, empty, reset, TLS getter, JSON/state output, rollback.
- Parsed TUN: deterministic fake-IP derivation, route prefixes/exclusions, ICMP timeout, nil/default cases, invalid prefix.
- Parsed sniffer: global override inheritance, per-protocol true/false/omitted override, enable state, disabled dispatcher boundary.
- Setup URL: omitted/null/empty/custom decode, empty preservation, first-setup fallback, inherited versus explicit health-check URLs, empty native probe failure.
- Typed/legacy dispatch: wrong typed payload rejection with one response, explicit legacy authorization, cancellation, no replay/fallback, stale listener identity rejection.
- Events: typed batch path, explicit legacy encoding, bounded overflow, transport failure retirement, geo unsupported on legacy and accepted on typed.

All tests must run offline with `GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local`, avoid provider/network/GEO/TUN/device side effects, restore process-global state, and leave the dirty worktree unchanged except for this report.

## Closure decision

This turn produces design only. The proven gaps are missing parsed/effective tests and an uninstalled legacy integration contract, not demonstrated production defects. Existing source already contains the relevant parser copies, TLS setter, sniffer precedence, TUN propagation, safe URL policy, and typed JNI wiring. A production patch without a failing, isolated parsed/effective test or an authorized legacy transport contract would be speculative, so no production Go change is made.
