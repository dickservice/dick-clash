# Effective TLS consumer fingerprint restoration regression — 2026-10-25

## Result

Added **two new, allowed test files**, with **four top-level tests / 76 leaf cases**, and executed actual current-source TLS consumer configuration paths offline. The new coverage is not another RawConfig/setter-only or static review:

- Real `transport/vmess.StreamTLSConn` and TLS `StreamWebsocketConn` select ordinary TLS versus uTLS using the restored global/local policy.
- The consumers' own selected-browser diagnostic distinguishes global Chrome from explicit Firefox/Safari/iOS, rather than treating every nonempty value as equivalent.
- Already-created consumer configuration objects follow **Chrome → Firefox → none → invalid → empty/default → Chrome → empty** global updates, while explicit Firefox stays explicit and local `none` remains opted out.
- Separate real `TLSConfig.ToStdConfig`, `UConfig`, `UClient` and ordinary TLS client constructors check selected HelloID and trust/SNI/ALPN/verification configuration without a handshake.
- Certificate pinning remains independent of browser ClientHello selection, including positive/negative in-memory leaf-pin checks after standard-to-uTLS configuration conversion.

**Focused: PASS. Twenty shuffled repetitions: PASS. Complete component/tls package tests: PASS. Vet: PASS after correcting a test-only copylocks issue.** No production file was changed, no overlay was needed, and all **987 captured existing source/module/guard/pubspec hashes remained unchanged**. This replaces the explicitly assigned failed native run `6faad4fe`; it does not duplicate a working native run or claim original dirty-APK runtime/ClientHello-byte parity.

## Scope and provenance

Root: `/root/.openclaw/workspace/work/flclash-diff`.

Only repository code additions:

1. `fork/core/Clash.Meta/component/tls/effective_fingerprint_restore_test.go` — 234 lines.
2. `fork/core/Clash.Meta/component/tls/client_config_restore_test.go` — 129 lines.

Both use external package `tls_test`, avoiding a production import cycle while invoking existing transport APIs. No adapter, executor, parser, production TLS, dependency, Rust, Kotlin or shared pubspec source was edited. Report is this file; all other outputs are under:

`verification/watchdog-review-repair-20261025T1518Z/effective-fingerprint/` (called **S** below).

Read `fork/AGENTS.md`, required `.agents/{project,commands,rules}.md`, architecture/skills guidance and `core-platform/SKILL.md`. Inspected existing implementation/tests and `fork/reports/go-core-residual-design-20261022.md` Residual 1, plus the prior `reports/{fingerprint-parity,global-fingerprint-restoration}-20261009.md` evidence. Existing solution chosen: Go standard testing, existing ECH callback, existing log subscription and existing TLS constructors; no new testing framework or production seam.

Identity (`S/identity.json`):

- Fork HEAD: `a3785031015fffd4634eed39345f5bfa2d2a8190`.
- Nested mihomo HEAD: `70f0570405c3c2c47bb113b88db95006d239b346`, with the separately preserved dirty restoration work, not a clean original-source checkout.
- Installed Go: `/opt/go/bin/go`, `go1.24.4 linux/amd64`.
- Current nested dependencies: `github.com/metacubex/utls v1.8.7`, `github.com/metacubex/tls v0.1.8`.
- Existing unchanged guard SHA256: `9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473`.

## Safe actual-consumer observation, not a handshake

Reviewed dependency initializers and consumer flow **before test execution**. Evidence: `S/deps.json`, `init-locations.txt`, `initializer-bodies.txt`, `init-safety-review.md`. Guarded offline dependency enumeration yielded 356 dependency/test records and 157 unique non-stdlib import paths; extracted 30 distinct non-stdlib init definitions, including the generated test entrypoint. The inspected initializers do table/CPU/environment/build-info/random-seed setup. The logger's existing observable starts a channel-draining goroutine, not a network service. `constant.Path` stats the existing configuration directory, without opening configuration. Resolver/cache defaults allocate memory; no resolver service, interface enumeration, provider or listener constructor is called by these tests.

The selected existing ECH seam is substantive and fail-closed:

1. Each real consumer creates/uses its TLS configuration and calls its actual `GetFingerprint(local)` branch.
2. It enters either `ech.(*Config).ClientHandleUTLS` or `ClientHandle` **before** TLS client construction, `BuildWebsocketHandshakeState` and `HandshakeContext`.
3. The injected callback observes the real stack with `runtime.CallersFrames`, checks original context and SNI, then returns a sentinel error. Tests require exactly one callback, nil returned connection and `errors.Is(err, sentinel)`.
4. Every method of the supplied test-only `net.Conn` trap panics and increments a counter. All observations report **zero connection method calls**. No `net.Pipe`, dial/listen/socket, handshake or ClientHello-state generation is used.
5. A temporary existing logger subscription observes the actual consumer's selected-browser diagnostic. A channel-order barrier excludes pending previous-test events. The subscriber is removed with defer. This supplies browser-family evidence in addition to stack-derived branch evidence; it is intentionally not an assertion about an on-wire ClientHello.

`DISABLE_SYSTEM_CA=true` avoids host system-trust loading in `ToStdConfig`; the embedded CA bundle is retained. Empty certificate/key inputs avoid file loaders/watchers. Runtime traces confirm no configuration or CA-file reads and no TUN/device reference. The only Go-runtime/production file observations beyond normal Python/loader reads are a transparent-hugepage read, the configuration-directory stat and timezone read. No runtime write-open/file mutation occurred.

## New executable contracts

### 1. `TestRestoreEffectiveFingerprintConsumers` — 48 leaf cases

Twelve policy states × two actual consumers × verification on/off:

- Empty global/local → ordinary TLS.
- Empty local inherits global Chrome, Firefox or process-random → uTLS, observed browser family.
- Global `none` or invalid → ordinary TLS.
- Explicit Firefox overrides global Chrome → Firefox uTLS.
- Explicit `none`, invalid local and whitespace local suppress otherwise-valid global fallback → ordinary TLS.
- Explicit iOS/Safari still work when global is disabled/invalid.

The consumer must preserve global setting and proxy/TLS options, including ALPN and skip-verification choice. WebSocket configuration uses `Config.Clone` plus a detached ALPN snapshot, not a lock-containing struct copy. Invalid values intentionally produce existing warning logs.

### 2. `TestRestoreEffectiveFingerprintConsumerReloadReset` — 14 leaf cases / 42 calls

For each consumer, reuse three configuration objects (empty local, explicit Firefox, explicit `none`) through seven sequential global states. Checks inherited branch **and browser diagnostic** at every state, explicit override stability, and both empty resets after a valid profile. The configuration objects are not reconstructed with injected defaults. This closes the bounded **use-time consumer configuration reload/reset** gap; it is not full executor/controller/provider reload activation.

Together the two consumer tests make **90 actual consumer observations** per focused run, including 44 selected-browser diagnostics.

### 3. `TestRestoreFingerprintClientConfiguration` — nine leaf cases

Exercises existing `TLSConfig.ToStdConfig`; when enabled, converts via `UConfig` and constructs actual memory-only `UClient`, verifying the exact current HelloID (Chrome-133, Firefox-120, Safari-16.0 or iOS-14). Disabled cases construct ordinary TLS client. All remain unhandshaken and never touch the trap connection. Checks that global/browser choice does not silently change SNI, ALPN, roots, skip-verification or custom-verifier presence. This constructor contract is separate from the actual-consumer ECH probe, not a claim that a completed consumer connection was returned.

### 4. `TestRestoreFingerprintPinningRemainsIndependent` — five leaf cases

Across Chrome/Firefox/none/invalid/empty globals, builds explicit SHA256 leaf-pin configuration, calls the installed standard and uTLS verification callbacks with matching/mismatching synthetic leaf bytes, and requires accept/reject respectively. `fingerprint: chrome` is still rejected with the certificate-pinning guidance. Synthetic bytes exercise the existing leaf digest branch only; they are not valid X.509 chains and do not establish chain-validation or peer-handshake equivalence.

All tests restore the incoming process-global fingerprint with cleanup and do not run in parallel.

## Guarded execution and actual results

Every build/test/vet uses unchanged:

`verification/restore-workers-direct-20261025/go-config/resource_guard.py`

under `/usr/bin/strace -f -qq`. No alternate guard, network exception, downloaded dependency, toolchain install or compile overlay. `S/run_guarded.py` is a task-local command recorder/runner, not a modified guard. Exact argv, cwd, environment, limits, exit and elapsed time are in the named `.command.json` / `.result.json`; stdout/stderr/trace remain separate.

Environment on every recorded verification command:

```text
GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local CGO_ENABLED=0
GOWORK=off GOFLAGS=-mod=readonly GOMAXPROCS=2 GOMEMLIMIT=512MiB
DISABLE_SYSTEM_CA=true DISABLE_EMBED_CA=false
```

Limits: 180-second runner wall bound, 120-second CPU bound per process, 128-MiB output-file limit, core dumps disabled; test binary timeout 30 seconds; Go package work `-p=1`. `GOMEMLIMIT=512MiB` is a Go soft memory target, **not** a hard aggregate RSS limit. Trace/read/output files and Go compiler cache/build-temp writes are build evidence, not test application configuration writes.

Final-source commands (after the profile diagnostic enhancement):

| Label in S | Guarded child command, from nested module | Exit / elapsed | Result |
|---|---|---|---|
| `compile-consumer` | `/opt/go/bin/go test -p=1 -vet=off -c -o S/tls.restore.test ./component/tls` | 0 / 2.070s | Real package test binary compiled |
| `consumer-focused` | `S/tls.restore.test -test.run '^TestRestore' -test.v -test.count=1 -test.timeout=30s` | 0 / 0.065s | 4 top-level, 76 leaf cases, 82 PASS nodes; 90 consumer observations |
| `consumer-repeat` | `S/tls.restore.test -test.run '^TestRestore' -test.v -test.count=20 -test.shuffle=20261025 -test.timeout=30s` | 0 / 0.265s | 1,520 leaf PASS events, 1,640 total PASS nodes; 1,800 consumer observations, 880 profile diagnostics |
| `consumer-all` | `S/tls.restore.test -test.v -test.count=1 -test.shuffle=20261025 -test.timeout=30s` | 0 / 0.065s | Complete TLS package: 10 top-level tests, 91 leaf cases, 98 PASS nodes |
| `consumer-vet` | `/opt/go/bin/go vet -p=1 ./component/tls` | 0 / 1.569s | Vet clean |
| `consumer-go-test` | `/opt/go/bin/go test -p=1 -json ./component/tls -run '^TestRestore' -count=1 -shuffle=20261025 -timeout=30s` | 0 / 2.021s | Normal Go test driver + default vet pass; JSON retained |
| `consumer-format-check` | `/opt/go/bin/gofmt -l <the two new tests>` | 0 / 0.065s | Empty stdout; formatted |

Counts are explicitly **leaf cases versus parent/test PASS nodes**, not inflated as 1,640 distinct tests; see `S/test-counts.json`. No failure or skip in these final test runs. The complete TLS package includes the existing six global-fingerprint tests; no full transport/adapter/application suite is claimed.

An earlier `vet` attempt caught three copylocks diagnostics from a test-only by-value `tls.Config` snapshot. Corrected to `Clone`/pointer comparison and detached ALPN; preserved failed `vet.stderr` / result, then reran final compile/focused/repeat/full/vet. Earlier successful runs without profile-diagnostic assertions remain evidence of intermediate versions, not substituted for final-source results. A few read-only exploratory probes had wrong relative paths or sh brace assumptions; none was interpreted as verification success.

Resource audit (`S/resource-audit.json`): **zero network syscall attempts in every trace**, including compile/vet/normal go test. Final runtime file+network traces have 336 (`consumer-focused`), 355 (`consumer-repeat`), and 336 (`consumer-all`) lines. Each has:

- network syscall attempts: **0**;
- write-open attempts: **0**;
- file-mutation attempts: **0**;
- TUN/device references: **0**;
- configuration/host-CA read opens: **0**.

The unchanged guard's seccomp kills socket/socketpair/connect/bind/listen/accept/send/receive, mount/namespace and io_uring setup attempts; traces independently show no such networking attempt rather than relying solely on absence of a returned error.

## Preservation, format and hashes

`S/before-sha256.json` captured existing nested Go/module inputs plus shared `fork/pubspec.yaml` and the guard before test additions. `after-sha256.json` / `source-preservation.json`: **987/987 unchanged**, no missing or modified baseline file; exactly the two new Go test files appeared. This includes pre-existing dirty `component/tls/utls.go`, config/executor, go.sum, JLS/TLSMirror and sing-tun work. None was reverted or attributed to this worker. `before-nested-status.txt` / `after-nested-status.txt` retain the boundary.

- Nested `git diff --check`: exit 0.
- New files: gofmt-list empty; explicit trailing-whitespace/final-newline scan has zero violations. `git diff --no-index --check /dev/null <file>` emits no diagnostic and returns 1 because it compares a new file, not because of whitespace failure.
- Outer fork-wide `git diff --check`: **exit 2**, solely trailing whitespace in unrelated dirty `assets/images/empty/proxy.svg:17` and `rule.svg:28`. Left untouched; do not misreport a globally clean fork. Scoped path checks are clean.

SHA256:

```text
effective_fingerprint_restore_test.go
99c1ace7d05737024490cce175e81b77f1bacc0430b049924493ab8062f61054
client_config_restore_test.go
8ecea3c3dc0d90bb0b1411d28b09a2e0aca251985d3e352f00f0fefcb1b854ee
S/tls.restore.test  (15,933,983 bytes; scratch host test executable only)
0356ce54651c8bfc86944daae8b248d95721bc5f882c9870a5d36595475f146c
```

No commit/push/reset/clean/stash, dependency installation, source checkout, scheduler/configuration change, target executable loading, APK/JS/device execution, recursive delegation, provider/TUN/routes or applyConfig activation occurred.

## Boundaries — current-source closure is not exact original parity

These are executable **current-source** consumer/configuration regressions, supporting the earlier independently established original global-fallback policy. They do not run the original APK native library. Prior read-only evidence identifies original input `unpack/dick/lib/arm64-v8a/libclash.so` SHA256 `1926812144bfec1b939a16e5a944facfcc18951af17bd56699dc4500a36e0f71`, dirty main `core v0.8.94-0.20260705130944-5b6138390317+dirty`, local devel dependency and older utls/tls versions. That identity is inherited evidence from the cited reports, **not re-established by executing it here**.

Still outside this task: on-wire ClientHello bytes/extensions/ALPN negotiation, certificates accepted in a live handshake, completed REALITY/ShadowTLS/JLS/TLSMirror connections, adapter dial behavior, provider refresh, executor/controller/applyConfig end-to-end reload and rollback, Android lifecycle/device behavior, and broad config concurrency/race equivalence. Race mode is intentionally not used because this task requires CGO_ENABLED=0. Current-only explicit-isolation and concurrent getter tests remain existing coverage; this worker does not claim safe handshake-free observation inside ShadowTLS's handshake closure.

The new coverage closes the specific missing **real TLS-stream and TLS-WebSocket effective branch, proxy precedence, and subsequent-use reset** regressions without crossing the forbidden network/handshake boundary. Exact dirty-source provenance and APK/runtime/byte parity remain separate open evidence requirements.
