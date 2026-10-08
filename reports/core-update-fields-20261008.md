# Bounded Core update fields — 2026-10-08

## Implemented

In `fork/` only:
- `core/constant.go`: nullable/pointer `Sniffing *bool` (`sniffing`) and `Interface *string` (`interface-name`) UpdateParams fields, using the historical Go field name/tag.
- `core/common.go`: under the existing `configMu` lock and after the existing unapplied-config rejection, store the requested values in `currentConfig.General` and invoke existing mihomo `tunnel.SetSniffing` / `dialer.DefaultInterface.Store` setters. No new dependency, listener implementation, controller behavior, authentication change, or wire adapter.
- `lib/models/core.dart` plus its two generated outputs: optional `bool? sniffing` and `String? interfaceName` with `includeIfNull: false`. Existing callers compile without supplying these fields and do not accidentally disable sniffing or clear the interface. Explicit false and empty string are serialized. Generated equality, copyWith (including nullable clearing), constructors and JSON codecs include both fields.
- `core/config_update_fields_test.go` and bounded additions in `core/ipc_test.go`: table-driven omission/null/false/true/empty/nonempty and independent-field checks against both stored config and runtime; disable/re-enable and set/clear sequence; disabled-dispatcher boundary; unapplied-config rejection with no runtime effects; wrong JSON types; actual typed method-dispatch rejection of partially decoded wrong-typed input with one error response and no effects.

## Semantics / safety boundaries

Go omitted and null fields both mean no patch. False means disable; empty interface-name means clear the default interface. There is intentionally no OS-interface existence check: historical source and the current mihomo route handler use the same string setter; this task does not make network connections or enumerate privileged devices.

`SetSniffing` only changes the runtime flag when the existing dispatcher is enabled. A requested true is stored in General but cannot activate a profile with a disabled/unavailable dispatcher. This preserves current mihomo and historical setter semantics rather than constructing a new sniffer behind the user's back. The test explicitly locks this boundary.

The existing config lock, null-currentConfig error, typed decoder, once-only response machinery, authentication/controller safeguards and partial TUN patching are retained. Wrong-typed fields are rejected before the update handler even if JSON decoding already populated another field. The tests are serial because they exercise global runtime state; they restore interface/config state and restore the dispatcher reconstructed from the prior currentConfig (or nil before config application). No new production test hooks were introduced.

Dart's existing required/full update schema remains otherwise unchanged. These optional fields expose opt-in behavior, not automatic UI wiring or a profile-wide settings migration. The known shared TUN Enable partial-update hazard is not changed.

## Evidence

Read `reports/core-baseline-next-20261008.md`, `source/core/constant.go`, `source/core/common.go` historical handler and source Dart UpdateParams, and current Core/Dart schemas. Existing runtime setters and mihomo's route config update handler already supply the needed implementation; reused them rather than introducing a custom subsystem.

Host toolchain: `/opt/go/bin/go version` => `go1.24.4 linux/amd64`.

Final targeted test invocation, offline and dependency-readonly:

```sh
CGO_ENABLED=0 GOPROXY=off /opt/go/bin/go test -mod=readonly . -run 'Test(UpdateConfig|UpdateParamsNewFields|HandleUpdateConfig|RouteConfig|HandleMethodCallUpdateFields)' -count=20
```

Run from `fork/core`: **PASS**, `ok core 0.013s`. Earlier single-run targeted tests also passed. Covers existing authentication/controller/TUN/unapplied-config tests selected by the prefix as well as new tests. No network updater was started by the new tests; geo params are nil, ports/TUN remain disabled in fixtures.

```sh
/opt/flutter/bin/dart run build_runner build --build-filter='lib/models/generated/core.*.dart'
/opt/flutter/bin/dart analyze lib/models/core.dart lib/models/generated/core.freezed.dart lib/models/generated/core.g.dart
```

Code generation **exit 0**; targeted Dart analysis **No issues found**. Code generation compiled Dart builders, not a Flutter native build. The filtered generator temporarily removed 13 unrelated tracked generated `.g.dart` outputs; restored the missing outputs from their tracked HEAD bytes, leaving no unrelated generated diff. Existing unrelated page/report/test changes were left alone. `git diff --check` passed. Go sources/tests were gofmt-formatted.

## Proof levels / not claimed

Historical semantics are proven against the source snapshot/coherent historical candidate described in the baseline report: those Go fields and runtime setters existed there. Historical Dart UpdateParams did not expose these fields; the nullable Dart addition is a deliberate safe candidate extension, not recovered original Dart behavior.

Tests demonstrate the modified current fork's host typed update path, config storage, setter effects and rejection boundaries. They do **not** demonstrate exact original dirty-source parity, original Go binary runtime behavior, sniffed-packet behavior, OS interface binding, C/FFI callback behavior, Android arm64 execution or APK packaging. No original binary was executed, no dependency graph or submodule revision changed, no protocol overhaul was attempted. Legacy data/action envelopes remain incompatible as documented by the baseline report.

No pubspec, pages, Android source, dependency files, commits, external writes or native builds were part of this implementation.

## Dart regression follow-up

Parent added four serialization/copyWith/type rejection regressions for optional runtime patches in `test/models/core_test.dart`. This full model file passed **18 tests**, `update-dart-tests.log/.exit=0`; targeted analysis passed, `update-dart-analysis.log/.exit=0`. Omitted/null values omit patch keys, false/empty values round-trip, independent nullable clearing preserves other values, wrong types reject. Native hooks restored to exact original pubspec bytes after execution.
