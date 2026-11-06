# Core configuration regression contracts — 2026-10-08

## Delivered

New files only:

- `core/config_contract_test.go`
- `core/testdata/config-historical-contract.json` (8,974 bytes)
- `reports/core-config-contract-20261008.md`

The tests execute the **current actual dependency library**, not replacement implementations: `config.DefaultRawConfig`, `config.UnmarshalRawConfig`, `provider.NewSubscriptionInfo`, `constant.TUNStack.UnmarshalText`, actual `constant.Metadata`/Type JSON serialization, and real public proxy-provider constructors/MarshalJSON. No dependency, existing source, defaults, pubspec, GEO helpers, legacy-wire files, or module files were changed. No commit made.

## Golden provenance and compactness

Grounded in `../reports/config-golden-20261008.md` and both `../verification/autonomous-20261008/config-{historical,fork}-golden.json`.

Historical source candidate: main `45015f856b44cb52cca755c04c885d73c45ae6b9`, dependency `7bdcd60da9db10b681d7507af96d4fad797f3774`. Recorded fork dependency: `70f0570405c3c2c47bb113b88db95006d239b346`. Golden file SHA256s are recorded in the new fixture. This is a historical coherent-source contract, **not an original dirty APK runtime golden**.

The bounded fixture retains one complete historical constructor default, all eight input/error cases with only changed leaf patches, four subscription outputs, four stack outputs, and historical zero Metadata. It does not copy the approximately 86 KB pair of repeated full probe snapshots. During extraction the fork golden's identical error cases were checked; known successful-output differences are expressly encoded in the test allowlist, not swallowed by general normalization.

## Assertions and explicitly allowed differences

Full JSON object equality is enforced after these narrowly checked differences only:

- Rename `tun.auto-detect-interface` to historical `AutoDetectInterface` in the comparison view.
- Rename experimental `fingerprints`, `quic-go-disable-gso`, `quic-go-disable-ecn`, `dialer-ip4p-convert` to historical `Fingerprints`, `QUICGoDisableGSO`, `QUICGoDisableECN`, `IP4PEnable`.
- Require each canonical renamed key to exist and each historical key to be absent; preserve its value unchanged.
- Require additive `external-controller-routing-mark=0`, `dns.fallback-lazy-query=false`, `dns.listen-routing-mark=0`, then remove them from the historical comparison view.
- Require `tun.icmp-timeout=17` in the routes case only; it must remain omitted in default/other cases because all other keys are compared strictly.
- Zero Metadata allows precisely the additive `rematchName=""` field, while comparing every historical field.

Unexpected extra keys, removed keys, nil/empty changes, and shared default changes fail equality. `global-ua` is asserted against `"clash.meta/" + constant.Version`, and `geodata-mode` against the actual process `geodata.GeodataMode()` rather than claiming fresh-host historical probe values are APK invariants. Their keys are not dropped and no globals are mutated.

Raw cases cover `{}`, partial System stack, explicit null lists/maps, mixed stack with route prefixes/UID/package/ICMP, sniffer explicit false versus nil override, legacy JSON-key input, invalid stack and invalid prefix exact errors. This locks the known behavior that legacy JSON keys are not canonical YAML decoder keys. Sniffer tests exercise **raw preservation only**, not dispatch/sniff packets or unexported parseSniffer's effective override resolution.

Subscriptions lock uppercase `Upload/Download/Total/Expire` keys, nonnil zero info for empty header, case/space normalization, truncation, scientific notation, negative upload, invalid field skipping and duplicate-last-wins. The intentional invalid field logs a library warning.

Metadata covers exact zero schema, populated string ports, valid IPv4/IPv6 strings, nil versus empty GeoIP slices, named enum encoding, and all 19 historical shared Type wire names. It does not assert numeric enum identities or treat added Snell/ShadowQuic as historical values.

## Provider public real types: stronger evidence than the original projection

The tests safely construct a real uninitialized `ProxySetProvider` with no payload, disabled health checking and a FileVehicle that is never read/written. Constructor and real MarshalJSON lock empty proxies, omitted nil subscriptionInfo, required envelope keys, and zero time emitted as `0001-01-01T00:00:00Z` despite omitempty. The parser is a tripwire that fails if called. No Initial/Update/HealthCheck/SideUpdate/resource load is invoked.

Two real `InlineProvider` cases use a deliberately trivial in-memory parser returning nil or empty proxy slices. Both preserve `null` versus `[]` and omit subscriptionInfo. Constructor-populated updatedAt is required to be a nonzero RFC3339Nano string; its nondeterministic exact timestamp is not snapshotted. Providers are explicitly closed in test cleanup. No fake nonnil proxy elements are used.

**Important discovered projection limitation, not silently waived:** the earlier standard-library envelope projection had `expectedStatus=""`. Actual providers emit `expectedStatus="*"` because nil `utils.IntRanges.String()` returns `"*"`. The first targeted run failed all three provider cases on this difference. Inspection confirms historical and fork `common/utils/ranges.go` are byte-identical, including that String implementation. The regression contracts therefore explicitly assert actual real-library `"*"`; this is not evidence of historical-to-fork drift, but a limitation of the earlier projection input. Real File/Inline vehicleType values likewise replace the old projection's arbitrarily chosen HTTP label.

Present subscriptionInfo in an actual provider envelope is **not** tested: that field is private and populated through HTTP response/cache/Initial paths outside this bounded no-I/O task. Actual public SubscriptionInfo parsing and serialization is tested independently. No copied provider envelope projection is introduced in this test file. Real proxy object serialization, provider fetch/update behavior and initialized provider state remain outside coverage.

## Offline execution and count

Successful final command from `fork/core`:

```sh
GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local CGO_ENABLED=0 /opt/go/bin/go test -mod=readonly -run '^TestConfigContract' -count=1 -timeout=120s -v .
```

Exit **0**, `PASS`, `ok core 0.009s`.

**6 top-level tests, 40 named subtests, 41 leaf executions** (constructor is a leaf; the other five top-level tests contain the 40 subtests):

- Constructor: 1 leaf.
- Raw decode: 8 subtests.
- Subscription parser/JSON: 4 subtests.
- Stack enum/error: 4 subtests.
- Metadata: 2 schema cases + 19 historical shared Type names = 21 subtests.
- Actual provider envelopes: 3 subtests.

Initial execution exited 1 solely for the three real expectedStatus mismatches described above; they were resolved using historical source evidence, not a broad skip or accept-anything normalization. No other contract failed.

Only the selected new tests ran; this is not a claim that the entire core suite passed. Go compiled the current core package with concurrent agents' work as present at execution. No network fetch was enabled (`GOPROXY=off`, `GOSUMDB=off`, `GOTOOLCHAIN=local`, readonly modules).

## Explicit noncoverage / unresolved differences

No `ParseRawConfig` call: it can load GEO/provider resources and broader state. No TUN creation/routing, packet sniffing, DNS resolution, provider I/O, watcher start, resource load, Android/native binary execution, or encrypted AGE fixture. Plaintext UnmarshalRawConfig was inspected: constructor, AGE plaintext pass-through, YAML decode only.

The known **parsed General removal of global-client-fingerprint remains an unresolved functional difference**, not an allowlisted parsed equivalence: these contracts lock RawConfig acceptance but do not claim that accepted raw setting still has effect. Parsed Tun prefix derivation, parsed ICMP propagation and effective sniffer overrides are not exercised via unsafe whole-config parsing. Existing report/source evidence remains the boundary for those surfaces. No rollback or production compatibility adaptation was made.
