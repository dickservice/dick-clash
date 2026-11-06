# Go configuration restoration regressions — 2026-10-25

## Delivered scope and verdict

Restoration worker 2 added **four package-local test files (11 new top-level tests)** in the nested `core/Clash.Meta` worktree. These close the previously missing parsed TUN, parsed sniffer precedence, sniffer constructor-error, and state-only gate/reset seams. All targeted offline runs, ten-repeat shuffled runs, and scoped `go vet` passed.

**No production change was warranted for these seams:** the inspected current implementations already match the confirmed original contracts. In particular, the additive modern `ICMPTimeout` field was retained and explicitly distinguished from original-APK semantics. The existing dirty fingerprint implementation/test files were preserved, not reimplemented or claimed as this worker's changes. No wrapper, Android/JNI, Dart, manifest, build/dependency configuration, coordinator ledger, or scheduler files were edited.

The nested fidelity-test feature is intentionally package-local because `parseTun`, `parseSniffer`, and the state under test are unexported; the wrapper's raw-schema tests cannot exercise these parsed seams. This is not a transport rewrite or a claim of complete APK restoration.

## Exact input and original-evidence boundary

Read-only archive inspection confirmed that the extracted library equals the corresponding entry in the user's APK:

- APK: `downloads/dick-service-1.0.15.apk`
  - SHA-256: `21ec9b04b9904e0a36452a4ed095ca3e3d2551a2993f5ea5208e1692d2cabfa1`
- Entry: `lib/arm64-v8a/libclash.so`; extracted file: `unpack/dick/lib/arm64-v8a/libclash.so`
  - SHA-256 for both: `1926812144bfec1b939a16e5a944facfcc18951af17bd56699dc4500a36e0f71`

Identity details are saved in `verification/restore-workers-direct-20261025/go-config/original-input-identity.json` (paths in this section are relative to the diff root, one directory above `fork`). Neither APK nor original ELF was executed.

The regression expectations use the following **previously reviewed static evidence**, read from `audit-coordinator-status.json` and copied, without altering that ledger, to scratch `reviewed-evidence.json`. This worker did not redo the original ARM64 disassembly and does not present local test passes as original-binary execution evidence.

| Reviewed scope | Confirmed original boundary used here |
| --- | --- |
| `native-tun-parser-field-binary-proof` | `parseTun` VA `[0x19662c0,0x19667b0)`: invalid/absent fake-IP prefix falls back to `198.18.0.1/30`, host bits are not masked, route prefix slices are preserved. Recovered original `RawTun`/`Tun` descriptors lack `ICMPTimeout`. |
| `native-tun-unknown-key-decode-proof` | Original `UnmarshalRawConfig` uses yaml.v3 with `knownFields=false`; well-formed unknown `tun.icmp-timeout` is ignored and cannot reach the absent field. This does not make malformed YAML or incompatible known-key types valid. |
| `native-sniffer-parser-precedence-binary-proof` | `parseSniffer` VA `[0x19667b0,0x1966fe0)`: nil protocol override inherits global, explicit false overrides global true, explicit true sets that protocol's override. These are override-destination values, not an authorization to enable the entire sniffer independently of `Enable`. |
| `native-sniffer-disabled-gate-binary-proof` | Nil/disabled dispatcher makes both `SetSniffing(true)` and `SetSniffing(false)` no-ops. `UpdateSniffer` installs the new pointer and resets the toggle from its `Enable`, including nil → false. |
| `native-sniffer-constructor-error-dispatcher-proof` | `NewDispatcher` VA `[0xcedf60,0xcee280)`, `NewSniffer` `[0xcee2a0,0xcee590)`, executor update `[0x197f340,0x197f410)`: unsupported key outside 0/1/2 returns nil sniffer + error; dispatcher error path allocates a fresh zeroed nonnil disabled dispatcher (`0xcee234–0xcee23c`), discards partial state, and executor installs that returned pointer (`0x197f39c`) rather than preserving old state. Evidence covers ordinary returned errors in the recovered ranges, not panics or allocation failures. |

The residual-design starting point was `reports/go-core-residual-design-20261022.md`, especially residuals 2–3. Residual 1's parsed fingerprint seam already exists in `config/global_fingerprint_test.go` and was rerun, not duplicated.

## Changed paths and assertions

All paths below are relative to `fork/`.

### `core/Clash.Meta/config/parsed_tun_restore_test.go`

- `TestParseTunRestoreFakeIPPrefix`: default, custom non-network host bits, a larger range, and a `/32` input. The output narrows to `/30` while retaining the supplied address. The DNS input is not mutated.
- `TestParseTunRestoreFieldCopy`: nil routes, explicitly empty routes/sets, and noncanonical mixed IPv4/IPv6 route/exclusion prefixes. Explicit independent expected values catch prefix masking, sorting/order changes, missing filters, or a parser that drops copied fields. It also checks the raw fixture is not mutated.
- Fixtures cover `Inet6Address`, legacy family-specific routes/exclusions, route-address-set names, DNS hijack, interface/UID/package/port/MAC filters and scalar settings. These extra copy checks pin current parser propagation; this report does **not** claim that every modern copied field is independently established as original-APK behavior. A fake numeric file descriptor and TUN enable/route booleans are data only: no listener/TUN constructor is called.
- `TestParseTunCurrentAdditiveICMPTimeout`: decode-only baseline versus omitted, explicit zero, and `17`, followed by direct `parseTun`. It asserts the only changed raw/parsed TUN field is `ICMPTimeout`. **Expected original behavior remains unknown-key ignored, while current fork behavior is additive propagation.** No field removal, forced original default, or effective timeout assertion was introduced.
- Copying means value/order preservation at the parser boundary; no new deep-copy/no-alias guarantee is asserted. Existing raw invalid-prefix tests are not duplicated with synthetic validation of the already typed `RawTun` input.

### `core/Clash.Meta/config/parsed_sniffer_restore_test.go`

- `TestParseSnifferRestoreOverridePrecedence`: `Enable` false/true × global override false/true × protocol override nil/false/true (12 cases), each with HTTP, TLS and QUIC. Explicit protocol ports are preserved, mixed-case supported names resolve, and `Enable` is copied independently from destination override.
- `TestParseSnifferRestoreIndependentProtocolOverrides`: inherited, explicit false, and explicit true values coexist without bleeding across protocols.
- All force/skip rule inputs are empty and `ruleProviders` is nil: no GEO lookup, provider construction, or full configuration initialization occurs. Ports, case handling, and auxiliary flag assertions are current local propagation guards, not additional original binary proofs.

### `core/Clash.Meta/component/sniffer/constructor_restore_test.go`

- `TestRestoreNewSnifferConstruction`: keys 0/1/2 construct the supported protocol; `-1`, `3`, and `255` return nil interface plus `ErrorUnsupportedSniffer`.
- `TestRestoreNewDispatcherConstruction`: disabled/enabled × empty/all-supported maps, protocol uniqueness and per-protocol policy retention, and nil dispatcher's `Enable=false`. It does not impose current deterministic construction order on the original.
- `TestRestoreNewDispatcherUnsupportedReturnsFreshDisabled`: unsupported-only and mixed supported/unsupported maps, with both requested enable states. Nonempty sentinel policy slices make retained partial state detectable; they are not evaluated. Both calls must return nonnil zeroed disabled dispatchers, with a fresh pointer on the second call.
- No packet sniffing, connection wrappers, QUIC sender, DNS operation, or socket is needed for these constructors.

### `core/Clash.Meta/tunnel/sniffer_state_restore_test.go`

- `TestRestoreSnifferSetGate`: nil/disabled/enabled dispatcher × initial false/true × request false/true. Seeding an otherwise inconsistent true state deliberately verifies that *both* requests are no-ops for an unavailable dispatcher.
- `TestRestoreSnifferUpdateResetsToggle`: new nil/disabled/enabled dispatcher resets the old false/true toggle and installs the supplied pointer.
- `TestRestoreSnifferConstructorFailureReplacesOld`: directly composes `NewDispatcher`'s unsupported result with `UpdateSniffer`, replacing an old enabled dispatcher and preventing re-enable. This tests that resource-free composition, **not the unexecuted executor call site**.
- Tests are sequential, restore the saved dispatcher/toggle via cleanup, and assert TCP/UDP queue handles and worker-queue count were not initialized. No traffic handlers, `TCPIn`, `UDPIn`, providers or executor are called.

## Isolation review and observed resources

Before executing a test binary, production and dependency init declarations were inspected using offline `go list -deps -test -json` and the scratch `init-locations.txt` inventory. Important boundaries:

- `config.init` assigns a DNS parser callback. `dns.init` constructs in-memory resolver/cache/client objects but does not exchange a DNS query; the selected tests never use them.
- Resolver blacklist, sniffer constructors/LRU, and `nat.New` are in-memory only. TUN/provider constructors, lazy cachefile open, and GEO paths are not invoked.
- Imported logging starts its channel consumer; imported `tunnel/statistic` starts its existing one-second in-memory counter ticker. These are pre-existing package-init goroutines, **not** traffic workers or a full hub/executor initialization. Thus "resource-free" here means no external networking/provider/TUN/route creation or test-time filesystem writes, not literally no allocations, goroutines or metadata reads.
- The `config` dependency graph includes sing-tun's Linux init, which only stats `/dev/tun` to select a path. The trace confirms one `newfstatat("/dev/tun") = ENOENT`, and no open of either TUN device. Other imported init behavior includes environment/CPU/kernel metadata and in-memory registries; no `hub` or `hub/executor` package appears in the selected dependency graph.

For defense in depth, every compile, test and vet child was run under scratch `resource_guard.py`: a per-child seccomp filter inherited across exec/threads, killing on socket/socketpair, connect/bind/listen/accept, network send/receive syscalls, mount/namespace operations and io_uring creation. It uses `no_new_privs` and does not alter persistent host configuration or safeguards. `strace` independently records network syscalls; test runs also record file syscalls and ioctls. The guard is scratch verification tooling, not an installed project workflow or policy change.

Final `resource-audit.json` shows:

- **0 network syscall attempts** in all three compilation traces, all three first test runs, all three ten-repeat runs, and scoped vet.
- **0 write-capable file opens and 0 file mutations during every test execution**, including Python guard startup. Compile/vet logs and Go build-cache output are separate, intentionally written verification/build artifacts.
- No TUN open or TUN/route ioctl; the only test trace TUN reference is the metadata-only `stat` described above. Python startup performs harmless terminal/file-descriptor ioctl probes.

No network access, dependency fetching, device execution, original binary execution, full config parser/executor, network sockets/listeners/providers, TUN or routes were used. No race/coverage/device testing or full-tree test suite was run.

## Commands and results

Working directory for Go commands:

```sh
/root/.openclaw/workspace/work/flclash-diff/fork/core/Clash.Meta
```

Environment for all recorded successful Go commands:

```sh
export GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local
export GOWORK=off GOFLAGS=-mod=readonly CGO_ENABLED=0
S=/root/.openclaw/workspace/work/flclash-diff/verification/restore-workers-direct-20261025/go-config
```

Toolchain: `/opt/go/bin/go version` → `go1.24.4 linux/amd64`. The initial system `/usr/bin/go` (Go 1.18) dependency probe could not satisfy cached packages importing `crypto/ecdh`; no dependency/config edit was made, and the existing `/opt` toolchain resolved that host issue.

The executed compile commands (each exited 0) were:

```sh
strace -f -qq -e trace=%network -o "$S/compile-config.network.strace" python3 "$S/resource_guard.py" /opt/go/bin/go test -p=2 -c -o "$S/config.test" ./config
strace -f -qq -e trace=%network -o "$S/compile-sniffer.network.strace" python3 "$S/resource_guard.py" /opt/go/bin/go test -p=2 -c -o "$S/sniffer.test" ./component/sniffer
strace -f -qq -e trace=%network -o "$S/compile-tunnel.network.strace" python3 "$S/resource_guard.py" /opt/go/bin/go test -p=2 -c -o "$S/tunnel.test" ./tunnel
```

Exact run patterns:

```sh
CONFIG_RUN='^(TestParseTunRestoreFakeIPPrefix|TestParseTunRestoreFieldCopy|TestParseTunCurrentAdditiveICMPTimeout|TestParseSnifferRestoreOverridePrecedence|TestParseSnifferRestoreIndependentProtocolOverrides|TestGlobalFingerprintRawToGeneral|TestGlobalFingerprintRawDecoding)$'
SNIFFER_RUN='^(TestRestoreNewSnifferConstruction|TestRestoreNewDispatcherConstruction|TestRestoreNewDispatcherUnsupportedReturnsFreshDisabled)$'
TUNNEL_RUN='^(TestRestoreSnifferSetGate|TestRestoreSnifferUpdateResetsToggle|TestRestoreSnifferConstructorFailureReplacesOld)$'
strace -f -qq -e trace=%network,%file,ioctl -o "$S/test-config.resource.strace" python3 "$S/resource_guard.py" "$S/config.test" -test.run="$CONFIG_RUN" -test.count=1 -test.v -test.timeout=20s
strace -f -qq -e trace=%network,%file,ioctl -o "$S/test-sniffer.resource.strace" python3 "$S/resource_guard.py" "$S/sniffer.test" -test.run="$SNIFFER_RUN" -test.count=1 -test.v -test.timeout=20s
strace -f -qq -e trace=%network,%file,ioctl -o "$S/test-tunnel.resource.strace" python3 "$S/resource_guard.py" "$S/tunnel.test" -test.run="$TUNNEL_RUN" -test.count=1 -test.v -test.timeout=20s
strace -f -qq -e trace=%network -o "$S/vet.network.strace" python3 "$S/resource_guard.py" /opt/go/bin/go vet -p=2 ./config ./component/sniffer ./tunnel
```

Every command above exited **0**; all selected tests passed. The three test-binary commands were also rerun with `-test.count=10 -test.shuffle=41 -test.timeout=20s` (without `-test.v`), using `repeat-*.resource.strace`; all exited **0**. Error-level `Sniffer name[Unknown] is error` lines in sniffer/tunnel logs are expected constructor error-path logging, not test failures.

Scratch contains the exact argv, cwd and environment in `compile-*.command.json`, `test-*.command.json`, `repeat-*.command.json` and `vet.command.json`, plus matching `.log`, `.exit` and syscall traces. `deps.json`/`deps.stderr` document successful offline dependency discovery.

Self-review checks:

- `gofmt -l` on the four new files: no output.
- Nested `git diff --check`: exit 0, no output.
- Checked the new tests for forbidden full-config/executor/traffic entry points and `t.Parallel`: none.
- Added no production edits. Pre-run and final hashes match for `config/config.go`, pre-existing `config/global_fingerprint_test.go`, `component/sniffer/dispatcher.go`, `tunnel/tunnel.go`, `go.mod` and `go.sum` (`before-sha256.json` and `preserved-sha256.json`). Existing nested status was preserved with only these four new test paths added; snapshots are `before-nested-status.txt` and `after-nested-status.txt`.
- No reset, clean, stash, commit, push, delegation, network fetch, shared runtime/config/scheduler edit, or coverage instrumentation.

## Remaining unproved behavior

1. Passing host tests establish current source behavior at these isolated boundaries, **not** actual execution or runtime parity of the original APK.
2. `ICMPTimeout` remains a documented source-generation difference: original ignores that well-formed key; current fork decodes/copies it. No effective original/current ICMP timeout, forwarding, packet lifetime, or kernel behavior is inferred.
3. TUN device creation, actual routes, DNS interception/fake-IP resolution, Android UID/package behavior, real file descriptors, IPv6 feasibility and effective platform defaults require separate authorized runtime/device validation.
4. Unsupported enum construction is tested directly. Reachability of such enum keys through an ordinary user profile, earlier sniffer parser failures, GEO/provider errors, panics and allocation failures are not established.
5. Executor's install-on-error branch is supported by the reviewed static original evidence, but the executor itself was deliberately not initialized/executed here. Error-path tests cover the resource-free constructor → tunnel composition only.
6. Live HTTP/TLS/QUIC packet parsing, actual domain replacement, concurrency/race behavior and persisted/UI toggle state are not tested by these state/configuration seams. Current deterministic protocol order, modern fields and safety policies have not been rewritten to speculate about the original.
