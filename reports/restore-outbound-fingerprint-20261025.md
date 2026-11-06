# Outbound fingerprint propagation regressions — 2026-10-25

## Disposition

**Implemented and freshly verified the scoped, current-source regression tests.** Two new same-package `adapter/outbound` files execute real VMess, VLESS and Trojan constructors and their stream/TLS-WebSocket consumers; this is not another setter-only/static audit. Production Go, existing TLS tests, manifests/lockfiles, generated bridges and shared Flutter flags are unchanged.

Final verification: **10 top-level tests / 366 distinct leaf cases passed**, followed by **20 shuffled repetitions / 7,320 leaf-pass events**. The normal `go test` driver, separate `go vet`, and formatting/scoped diff checks passed. Traces show **zero network/forbidden syscall attempts**; direct runtime traces also show **zero write-opens/file mutations**. No forbidden startup occurred. No current-source production discrepancy was found in the exercised contracts.

This does **not** mean project completion, original APK/ELF execution, enabled REALITY success, on-wire ClientHello/ALPN parity, full outbound-suite acceptance, or executor/provider reload coverage. Final ALPN inspection is limited to the real deferred VMess/VLESS WebSocket configuration; other ALPN claims below are explicitly narrower.

## Scope, identity and evidence

Canonical root: `/root/.openclaw/workspace/work/flclash-diff` (called **R** below).

Only new repository source files:

- `fork/core/Clash.Meta/adapter/outbound/outbound_fingerprint_restore_test.go` — 561 lines, package `outbound`.
- `fork/core/Clash.Meta/adapter/outbound/websocket_fingerprint_restore_test.go` — 138 lines, package `outbound`.

This report is the only new fork report for this task. All commands, traces, outputs, inventories and intermediate attempts are under:

`R/verification/leikwan-refill-20261025/outbound-fingerprint/` (called **S**).

Read the assigned `go.task.txt`, fork AGENTS/applicable `.agents` guidance, `reports/recovery-parent-review-20261025.md`, `fork/reports/restore-effective-fingerprint-20261025.md`, existing `component/tls/*restore*test.go`, and the original/historical fingerprint reports. Existing mechanisms were sufficient: Go testing, the existing ECH callback and logger subscription, and read-only reflection of the existing deferred WebSocket wrapper. No framework, dependency, copied production harness, overlay, unsafe/linkname hook, production seam or guard bypass was added.

Identity (`S/{fork-head,nested-head}.txt`, `toolchain-identity.stdout`, `buildinfo-delivery.stdout`):

- Fork HEAD: `a3785031015fffd4634eed39345f5bfa2d2a8190`.
- Nested mihomo HEAD: `70f0570405c3c2c47bb113b88db95006d239b346`, with its pre-existing dirty restoration work preserved, not a clean original checkout.
- Installed toolchain: `/opt/go/bin/go`, **go1.24.4 linux/amd64**. Compiled test executable: Linux/amd64, CGO disabled, no additional build tags.
- Current nested module requirements: `github.com/metacubex/utls v1.8.7`, `github.com/metacubex/tls v0.1.8`.
- Prescribed unchanged guard SHA256: `9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473`.

### Original evidence versus new current-source evidence

`S/original-provenance.json` references the existing **read-only static** findings in `reports/fingerprint-parity-20261009.md` and `verification/parity-20261008/baseline-original-buildinfo.txt`. Original input is `unpack/dick/lib/arm64-v8a/libclash.so`, reported SHA256 `1926812144bfec1b939a16e5a944facfcc18951af17bd56699dc4500a36e0f71`, Go 1.24.4, main `core v0.8.94-0.20260705130944-5b6138390317+dirty`, Android/arm64 c-shared with CGO=1 and a local devel mihomo replacement. It used utls v1.8.4 / tls v0.1.5, not the current requirements.

The original named `tls.GetFingerprint` disassembly at VA `0xe49e80` loads global string storage `0x2da0060/0x2da0068` only for empty local input, then rejects empty/`none`; named `updateGeneral` at `0x197f4f0` writes that same storage even for empty input, with empty skipping only the warning log. These original symbol/control-flow findings support fallback/opt-out/reset. Browser-name tables and known consumers in historical dependency `7bdcd60da9db10b681d7507af96d4fad797f3774` are **source-derived context**, not proof of the dirty original dependency identity or every original outbound path. Stable strings alone do not prove propagation. The new tests below execute the **current restored source**; no original APK/ELF was loaded or executed by this task, and the old report's then-current API-removal blocker is historical, not a fresh blocker in the restored tree.

## Reviewed startup and fail-closed observation boundaries

Startup source review was performed **before executing tests**, including the compiled dependency/global initializer inventory and selected constructors; see `S/startup-safety-review.md`.

Guarded dependency discovery passed. The exploratory inventory covered 688 package records, 489 nonstandard import paths, 4,214 source files and 159 visible initializer definitions, but included dependency test sources not run here. The refined inventory uses selected `GoFiles`: **2,848 nonstandard source files / 112 visible initializer definitions**, with initializer bodies/global declarations retained. The generated test-main cache file is included and explicitly identified as such; these counts are not a complete dynamic reachability proof. Standard-library/package initialization and the relevant callbacks were considered in the safety review rather than treating the inventory as automatic safety proof.

Relevant reviewed behavior:

- Outbound's existing `mieru_test.go` has no TestMain; its tests are compiled but not selected. Build-tag-excluded Tailscale init is not executed.
- DNS startup creates resolver/client descriptors; no Exchange/Dial is invoked. CA loading is lazy and, with system CA disabled, selected consumers use embedded trust bytes. WireGuard init stores socket-control closures without invoking them.
- Tunnel statistics starts an atomic-counter/ticker goroutine, not a listener/TUN service. Mieru initialization configures in-memory/stdout state, not metrics export. Other reviewed initializers build tables, factories/descriptors, pools, crypto/random/CPU/kernel state and flags.
- VMess uses the ordinary sing-vmess/base/dialer-**descriptor** construction; VLESS uses the ordinary client with empty flow/encryption; Trojan uses password hashing/base/dialer descriptors with Shadowsocks disabled. grpc/gun, mekya, KCP, xhttp, TLSMirror, ShadowTLS, RESTLS and JLS paths are not invoked. Calling an outbound DialContext, resolver exchange, provider/executor reload or listener is forbidden and absent.

For normal TLS, each test constructs a real outbound and injects a memory-only ECH callback into that instance. The callback checks original context and effective SNI, inspects `runtime.CallersFrames` for the exact outbound method and real transport function, and distinguishes `ech.(*Config).ClientHandleUTLS` from `ClientHandle`. It returns a unique sentinel **after fingerprint/standard-versus-uTLS selection and before TLS client construction/handshake**. Tests require nil returned connection, `errors.Is(err, sentinel)`, one callback, unchanged constructor options/global, and no connection method calls. The temporary log subscriber uses an ordered barrier to observe the consumer's actual browser-family diagnostic rather than infer it from nonempty strings.

Every supplied `net.Conn` method, including address, close and deadline methods, increments a counter and panics. All executed paths require **net.Conn=0**. No sockets, `net.Pipe`, dialing, TUN, handshake, ClientHello construction/state build, executor/provider reload or configuration activation is used.

For live ALPN/trust inspection, VMess/VLESS WebSocket `MaxEarlyData=64` returns the real, still-unhandshaken wrapper with its outbound-produced configuration. Reviewed protocol continuations use VMess `DialEarlyConn` / plain VLESS wrapper construction only; `context.Background()` avoids watcher setup. Read-only `reflect` accessors inspect retained fields; they do not call wrapper I/O/Close or unwrap into a copied replacement implementation. `N.NeedHandshake` remains true. Trojan is deliberately excluded because its continuation immediately writes its protocol header.

## Executed contracts

Counts below are **leaf test cases**, not consumer calls; `S/test-counts.json` records both.

| Top-level test | Leaves | New current-source contract |
|---|---:|---|
| `TestRestoreOutboundFingerprintConsumers` | 72 | 12 global/local policy states × VMess/VLESS/Trojan × verification on/off. Empty inherits Chrome/Firefox/process-once random; explicit Firefox overrides Chrome; local `none`, invalid and whitespace do not fall back; disabled/invalid globals select ordinary TLS; explicit iOS/Safari survive disabled/invalid globals. Real consumer branch and browser diagnostic are observed. |
| `TestRestoreOutboundFingerprintGlobalChanges` | 21 | Reuse four already-constructed outbounds per kind (empty, Firefox, none, invalid local) through Chrome → Firefox → none → invalid → empty → Chrome → empty. Actual use-time inheritance changes; explicit/invalid/opt-out settings stay local. 84 consumer observations, not reconstruction with injected defaults. |
| `TestRestoreOutboundServerNameRoutesAndALPNOptions` | 120 | Actual public TCP/HTTP/h2/WS paths for VMess/VLESS, TCP/WS for Trojan; inherited versus local-none; nil/explicit-empty/custom ALPN input retention; default versus explicit SNI. VMess/VLESS WS Host supplies SNI only without explicit ServerName; Trojan defaults SNI to server at construction and does not use WS Host for that override. **ECH sees SNI/branch, not final ALPN.** |
| `TestRestoreOutboundIPv6DefaultServerName` | 3 | Real constructors/consumers retain the unbracketed IPv6 server as effective default SNI. |
| `TestRestoreOutboundCertificatePinPrecedence` | 96 | TCP/h2/WS where supported, four local fingerprint states. Browser-as-certificate-pin guidance, wrong-length SHA256 and malformed-hex errors occur before ECH and before any selected-browser diagnostic, even with skip-cert-verify=true. `Fingerprint` and `ClientFingerprint` are not substituted. |
| `TestRestoreOutboundRealityRejectsDisabledFingerprint` | 18 | Real public key/8-byte short-ID/ML-KEM flag survive all three constructors. A disabled/invalid effective client fingerprint returns exact `REALITY is based on uTLS, please set a client-fingerprint` before ECH/I/O. An invalid certificate pin still rejects before that REALITY error. Enabled REALITY is never invoked. |
| `TestRestoreOutboundRealityConstructorValidation` | 14 | Invalid base64/key length, invalid/oversized hex short ID, and VMess/VLESS `REALITY requires TLS` errors are checked exactly on real constructors. Trojan is always TLS and has no requires-TLS test. |
| `TestRestoreOutboundTLSDisabledDoesNotConsumeFingerprintOrPin` | 2 | VMess/VLESS stream helper returns the original trap connection with TLS disabled, for isH2=false/true, even with browser-as-pin input; no ECH/connection call or option/global mutation. |
| `TestRestoreOutboundDeferredWebsocketALPNOverride` | 12 | VMess/VLESS actual retained WS `NextProtos` is exactly `[http/1.1]` for nil, explicit-empty and custom ALPN inputs, with/without requested skip verification. Explicit Firefox, ECH, early data, SNI, roots and explicit pin-verifier presence survive. NeedHandshake remains true. |
| `TestRestoreOutboundDeferredWebsocketTrustOptions` | 8 | Actual VMess/VLESS deferred config distinguishes ordinary verify, ordinary skip, name-only verifier and leaf-pin verifier, with WS Host-derived SNI, roots present, no VerifyPeerCertificate replacement and no underlying connection calls. |

Per focused run: **279 actual ECH boundary observations**, **132 pre-ECH rejection calls**, **12 live deferred ALPN observations**, plus eight deferred trust checks, constructor validation and TLS-disabled checks. These are not additional distinct tests beyond the 366 leaves. Name/pin verifier **presence/wiring**, not certificate-chain acceptance, is observed by the deferred tests; no verification callback is invoked on peer data here. Existing parent-accepted component TLS/CA tests remain separate evidence and were not re-counted as this worker's new tests.

### ALPN and name-verification limits

Current source statically shows VMess/VLESS `streamTLSConn` passing option ALPN, replacing it with `[h2]` for h2; WS replaces it with `[http/1.1]`. Trojan selects defaults only for nil input (not explicit-empty), otherwise preserves the supplied list. The new executable checks prove constructor nil/empty/list preservation and actual route/SNI/branch traversal for all three; **only VMess/VLESS deferred WS final configuration is inspected dynamically**. The ECH resolver signature exposes no final TLS `NextProtos`; do not turn its branch/SNI evidence into a final TCP/h2/Trojan ALPN assertion. Negotiated ALPN is never observed.

Likewise, name-certificate strings remain distinct from SNI and are retained by all constructors; actual verifier installation is observed on VMess/VLESS deferred WS. The exact captured name/pin value inside the final callback, accepted/rejected chains, and Trojan/TCP/h2 final verifier behavior are not directly observed by these new tests. None of this changes trust settings in production.

## Fresh guarded verification and reproduction

Every native format/build/test/vet/probe command uses the unchanged:

`R/verification/restore-workers-direct-20261025/go-config/resource_guard.py`

via task-local `S/run_guarded.py`, under `strace -f -qq`. Exact argv/cwd/environment/source hashes/limits and result are in each `<label>.command.json` / `.result.json`; stdout, stderr and trace are retained separately. Final-source consistency is recorded in `S/final-input-consistency.json`.

```text
GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local CGO_ENABLED=0
GOWORK=off GOFLAGS=-mod=readonly GOMAXPROCS=2 GOMEMLIMIT=512MiB
DISABLE_SYSTEM_CA=true DISABLE_EMBED_CA=false
XDG_CONFIG_HOME=S/uncreated-xdg  GOTMPDIR=S/gotmp
```

Wall limit 180s; per-process CPU limit 120s; each output-file limit 128MiB; no core dumps; package build parallelism `-p=1`; test timeout 30s. `GOMEMLIMIT` is a soft Go memory target, **not a hard aggregate RSS limit**. The scoped XDG path was initially uncreated, but Go build/format/vet tooling subsequently created local `go/telemetry` counters there; its name `uncreated-xdg` must not be mistaken for its final existence state. It contains no mihomo configuration directory. `S/final-input-consistency.json` and `S/xdg-build-artifacts.json` record the actual state. `constant.Path` first stats an existing `$HOME/.config/mihomo`, so XDG is not claimed to relocate that default; no config/host-CA file is opened in the runtime traces. Compiler cache/temp and scoped Go-tool telemetry writes are build artifacts, not application runtime writes.

Final commands below are children of `python3 S/run_guarded.py <label> <mode> ...`, with cwd `R/fork/core/Clash.Meta`; expand R/S to their absolute paths. This is a command-recording runner, not an alternate guard.

| Label / mode | Guarded child command | Exit / wall | Outcome |
|---|---|---|---|
| `compile-delivery network` | `/opt/go/bin/go test -c -vet=off -p=1 -o S/outbound-delivery.test ./adapter/outbound` | 0 / 4.829s | Real outbound package/test binary compiled. |
| `focused-delivery runtime` | `S/outbound-delivery.test -test.run '^TestRestoreOutbound' -test.v -test.count=1 -test.timeout=30s` | 0 / 0.116s | 10 top-level, 366 leaves, 379 PASS nodes; no failures/skips. |
| `shuffled-delivery runtime` | `S/outbound-delivery.test -test.run '^TestRestoreOutbound' -test.v -test.count=20 -test.shuffle=20261025 -test.timeout=30s` | 0 / 0.867s | 7,320 leaf-pass events / 7,580 PASS nodes; 5,580 ECH observations and 2,640 pre-ECH rejections; no failures/skips. |
| `vet-delivery network` | `/opt/go/bin/go vet -p=1 ./adapter/outbound` | 0 / 3.527s | Clean. |
| `go-test-delivery network` | `/opt/go/bin/go test -p=1 -json ./adapter/outbound -run '^TestRestoreOutbound' -count=1 -shuffle=20261025 -timeout=30s` | 0 / 3.525s | Normal driver/default vet; same 366 leaves, no failures/skips. |
| `format-check-delivery network` | `/opt/go/bin/gofmt -l <the two new test files, absolute paths>` | 0 / 0.033s | Empty stdout. |

Only reviewed new `^TestRestoreOutbound` tests execute. The existing outbound Mieru tests and a complete outbound/application suite were **not** run. The normal driver is a separate validation of the same cases, not 366 extra distinct tests. Race mode is not used (CGO=0 required).

### Retained intermediate failure

`S/intermediate-attempts.md` records all superseded attempts. Initial single-file compile/focused execution passed. After adding random-profile and deferred WebSocket coverage, `focused-final` exited **1 / 6.132s**: six test-observer failures (three outbounds × verification on/off) waited for `use specified fingerprint:` although actual random resolution emits `use initial random HelloID:`. The ECH boundary had been reached; no forbidden syscall/startup occurred. Corrected only the observer to accept the two actual prefixes, consistent with existing TLS tests. Final complete compile/focused/shuffle/vet/driver/format checks were rerun after subsequent assertions were finalized; none of the intermediate passes substitutes for them. Failed outputs/traces/binary remain retained. Read-only wrong-path/glob lookups and an atomic failed exact edit were non-blocking and not counted as verification passes.

## Forbidden-call, preservation and diff audit

Run `python3 S/audit_evidence.py` to regenerate scoped summaries from retained logs/current inputs; it does not execute tests. `S/resource-audit.json` records **zero network syscall attempts and zero forbidden syscall/SIGSYS events in every trace**, including compile/vet/driver and the retained observer failure. The final direct runtime `%network,%file` traces contain 343 lines (focused) and 455 lines (20 repetitions), with:

- write-open attempts: **0**;
- file-mutation attempts: **0**;
- config/host-CA read opens: **0**;
- TUN/device references: **0**;
- network/forbidden syscall attempts: **0**.

The unchanged guard kills socket/socketpair/connect/bind/listen/accept/send/receive, mount/namespace and io_uring setup attempts; zero trace attempts is stronger evidence than only an exit-0 check. Build/vet/driver traces are network/forbidden-call traces, not file-write audits; the no-runtime-write claim comes from the separately executed direct binary traces and source checks.

`before-sha256.json` / `after-sha256.json` / `source-preservation.json`: **1,047/1,047 captured pre-existing inputs unchanged**, zero missing/changed baseline files, exactly the two new Go tests. Baseline includes nested production/tests/module inputs, outer core Go, manifests/lockfiles, selected generated bridges, shared pubspec, parent review/recipe and guard. `dependency-preservation.json`: **2,321/2,321 selected external module-cache Go sources unchanged**. These are bounded captured-input checks, not a hash of the whole machine.

Nested status delta contains only the two new test files. Outer status also reflects concurrent authorized Rust timer/JNI-worker changes; those are not attributed to this worker. Some before/after untracked-directory listings differ because the final status uses `--untracked-files=all`; no full-tree-clean claim is made. No reset/clean/stash/commit/push, source checkout, install/download, manifest edit, ledger/global learning/skill write, lifecycle/config/scheduler change, child worker, Flutter/native target execution or network exception occurred.

`S/diff-format-checks.json`:

- Nested `git diff --check`: exit **0**.
- Fork scoped diff check: exit **0**.
- New files: no trailing whitespace/missing final newline; no-index diff check emits no diagnostics (exit 1 denotes new-file differences).
- Fork-wide diff check: **exit 2**, only existing unrelated trailing whitespace in `assets/images/empty/proxy.svg:17` and `rule.svg:28`. Left untouched; this is not a clean whole-repository result.

Delivery SHA256 (`S/delivery-sha256.json`):

```text
outbound_fingerprint_restore_test.go
  a22e8abd84656f8aec417709da93f60efd9e0b4da4e9099668a0f0a6cc4ef07a
websocket_fingerprint_restore_test.go
  7df204b5823d1bf413272b2886005a02203efbcafd3673f9627d0a1eb5d48bf3
S/outbound-delivery.test (28,647,985 bytes; scratch host executable, not a release artifact)
  e4e44143456e7b1fea2a26dae2c53936cb7c3a1f67381e04085263e1f6bb1242
```

## Remaining gaps / blockers

**No execution blocker remains for the scoped new tests.** The retained observer-only failure is fixed; unrelated fork whitespace remains a whole-tree diff-check exception. Deliberate coverage limits remain open, not silently counted green:

- Original dirty dependency-source identity, original APK/ELF runtime and Android/arm64 behavior; original/browser-name equivalence is not ClientHello-byte/extension/cipher/PQ parity across changed utls/tls versions.
- Final TCP/h2/Trojan TLS ALPN/config capture and all negotiated ALPN; actual chains/name-certificate/pin acceptance and any completed TLS/WS/VMess/VLESS/Trojan protocol handshake.
- Enabled REALITY (including full ML-KEM behavior), ECH DNS lookup/config validity/real ECH handshake, ShadowTLS/RESTLS/JLS/TLSMirror and special transport paths. Constructor ECH fixture bytes are intentionally only in-memory base64 round-trip data, **not a valid live ECH config**.
- Dialing/socket/resolver/TUN/device behavior, grpc/mekya/KCP/xhttp, UDP/vision/encryption, provider refresh/override precedence, executor/controller/applyConfig reload/rollback, persistence and concurrent config/connection lifetime equivalence. Reusing constructed outbounds through global updates is bounded use-time behavior, not end-to-end reload.
- A complete outbound suite, race run, full core/app build, generated bridge, Flutter or device validation. Other workers' Rust/JNI results and their acceptance remain separate.

The specific new evidence is real outbound **constructor-to-consumer** propagation, precedence and reset behavior stopped before handshake, plus real deferred VMess/VLESS WS ALPN/trust configuration. It supplements the accepted TLS component tests without claiming project completion or original wire/runtime parity.
