# FlClash parity continuation closeout — 2026-10-22

## Scope

This continuation performed four read-only residual audits against the current
fork and the reconstructed AOT evidence. No production source, dependency,
generated binding, device state, APK, signing material, or Git history was
changed. No network, original-binary execution, device execution, commit, or
push was used.

The current dirty worktree was preserved. The result is an evidence-bounded
restoration audit, not a claim of complete original-binary or device parity.

## Audit results

### Go/Core

No additional high-confidence production mismatch was found in setup, update,
config, geo, bridge, or typed dispatch behavior. The following boundaries
remain explicit:

- Parsed `global-client-fingerprint` behavior is not proven equivalent. The raw
  contract accepts and preserves the field, but parsed `General` behavior was
  not exercised ([core-config-contract-20261008.md:73-77](core-config-contract-20261008.md:73)).
- `legacyDispatchEndpoint` is an integration seam only. JNI `invokeAction`
  still decodes the typed `MethodCall` envelope and dispatches through
  `handleMethodCall`; no authorized legacy mode is installed
  ([legacy_dispatch.go:60-71](../core/legacy_dispatch.go:60)).
- Legacy event delivery is not connected to the native listener path. The
  production path uses `sendMessageBatch` and `deliverEvent` with the typed
  callback pointer; `sendMessageToListener` remains an explicit unbound hook
  ([message.go:45,207](../core/message.go:45), [lib.go:316,345](../core/lib.go:316)).
- The legacy event encoder deliberately returns `EventUnsupported` for
  `GeoUpdateMessage`; no legacy wire representation was established
  ([legacy_events.go:194-197](../core/legacy_events.go:194)).
- An explicit empty `test-url` preserves the previous nonempty URL. This is a
  deliberate safety policy, but exact historical Go behavior for that edge was
  not established ([core-setup-semantics-20261008.md:5-23](core-setup-semantics-20261008.md:5)).
- Parsed TUN prefix derivation, ICMP propagation, and effective sniffer
  override resolution remain unverified; existing contracts cover raw decoding
  only ([core-config-contract-20261008.md:34,77](core-config-contract-20261008.md:34)).

These are either known compatibility decisions or evidence gaps. No safe
production change was justified by this audit.

### JavaScript transport

The existing residual conclusion remains supported:

- The AOT runtime retains timer callbacks for later host invocation and
  enables XHR/fetch extensions. The fork creates and drops a QuickJS runtime
  per synchronous evaluation, with no persistent owner, callback route,
  cancellation contract, or disposal lifecycle
  ([javascript-residual-20261020.md:10-40](javascript-residual-20261020.md:10)).
- Null/undefined/Promise roots are rejected through the fork's tagged transport
  and generic non-configuration error path. The exact AOT error/detail behavior
  is not fully recoverable from the available evidence.
- Enumerable symbol/private atom handling, thrown-key enumeration, NUL
  truncation, snapshots, cycles, and root Map rejection have focused coverage.
  Null-key collision ordering remains unverified against AOT, not demonstrated
  as a mismatch.

Adding a timer, XHR, or fetch shim without first defining a persistent runtime
owner would expose a partial API and would not restore the proven callback
lifetime behavior. No JavaScript production change was made.

### Android/native

No original-vs-fork mismatch was proven. The remaining boundaries are:

- TUN start/revoke, detached-fd ownership, and cleanup remain unverified on a
  real Android service/device. The current native fixture stubs `startTUN` and
  checks exception handling, not Android fd lifecycle
  ([android-vpn-harness-20261008.md:1-20](android-vpn-harness-20261008.md:1)).
- Protect behavior has host JNI fixture coverage but no Android callback
  validation through the actual service callback.
- Callback-retention failure paths are fixture-only; Android lifecycle and
  concurrent listener replacement remain untested.
- `jni_get_string` null/byte-extraction/native-allocation failure branches and
  callback-returned string conversion failures remain untested. The existing
  `jni_new_string` failure coverage is narrower than those input paths
  ([jni_helper.cpp:34-66](../android/core/src/main/cpp/jni_helper.cpp:34)).

The named `vpn-start-revoke-*` reports were not present in the fork report tree,
so no stronger device/AOT claim was made.

### Dick Service

The requested target behaviors remain implemented and covered:

- Plan visibility filtering and positive price parsing are covered in
  `dick_service_api.dart`/`dick_service_models.dart` and focused API tests.
- Orders and tickets support direct and nested list envelopes with `data`
  precedence and malformed-inner-list coverage.
- Expiry gating, the exactly-10% traffic warning boundary, and the nonnegative
  three-day renewal window have focused coverage.

Offline grace and exact core-stop behavior remain documented as unverified in
`docs/dick-service-port.md`; they were not promoted to proven defects.

## Verification

The fresh offline verification completed without source changes:

- Flutter tests: **2,130 passed, 3 skipped, 0 failed**; Flutter printed
  `All tests passed!`.
- Flutter analyzer: **No issues found!**
- Top-level Go `test ./...`: passed with network disabled.
- Top-level Go `vet ./...`: passed.
- Nested `core/Clash.Meta` `vet ./...`: passed.
- Nested `core/Clash.Meta` `SKIP_INTEROP_TEST=true go test ./...`: passed.
- Rust `cargo check --locked --offline`: passed.
- `tool/test_android_tun_jni.sh`: passed, including TUN, callback-retention,
  and string-failure fixtures.
- `tool/test_protect_status.sh`: passed.
- `git diff --check`: passed.

The Flutter wrapper returned exit status 2 only because `/bin/sh` does not
support the Bash `PIPESTATUS` syntax used by the result collector; Flutter
itself reported all tests passed. The worktree remains intentionally dirty and
uncommitted.

## Final boundary

No further production patch is justified by the available evidence. Remaining
work, if exact parity is required, needs a separately authorized persistent
QuickJS host-runtime design, real Android VPN/TUN lifecycle execution, and
additional original-binary/AOT behavior evidence. This report does not claim
those boundaries are closed.
