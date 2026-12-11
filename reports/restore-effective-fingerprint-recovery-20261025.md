# Effective-fingerprint retained-work recovery — 2026-10-25

## Verdict and scope

**Fresh current-source regression PASS; predecessor remains cancelled/killed, not retroactively completed.** Independently adopted its substantive test artifacts rather than trusting its final note. Read fork instructions, required guides/core-platform skill, provenance/restoration reports, retained tests and real consumers; inspected effective initialization before execution.

Only new repository source: `core/Clash.Meta/component/tls/reality_fingerprint_restore_test.go`. Existing two restore tests, production, dependencies, shared pubspec, old report/evidence and guard were not edited. Scratch **S**: `verification/restoration-resume-20261025T1648Z/tls-recovery/` relative to workspace root.

## Executable findings

- Retained matrix freshly passes **4 top-level / 76 leaves / 82 PASS nodes**: 48 stream/WebSocket policy cases, 14 reload/reset leaves making 42 calls, nine constructor cases and five pinning cases. Each run records **90 actual consumer branch observations / 44 selected-browser diagnostics**.
- Actual VMess TLS-stream and TLS-WebSocket consumers reach their own ordinary-TLS/uTLS selection, then a sentinel ECH callback stops execution before client construction/handshake. Context/SNI, browser diagnostic and unchanged options/global are asserted; every connection method is trapped, with **zero calls**. Reused configurations follow Chrome→Firefox→none→invalid→empty→Chrome→empty updates while explicit override/opt-out remains stable.
- Separately, real `ToStdConfig`, `UConfig`, `UClient`/TLS constructors preserve HelloID, trust/SNI/ALPN and verifier settings without handshake. Matching/mismatching synthetic leaf pins pass/fail independently of browser choice; this is not X.509-chain or wire parity.
- Concrete new seams: **five** actual `StreamTLSConn` REALITY-disabled/invalid-profile rejections, plus **two** browser-as-certificate-pin error-precedence cases. Exact rejection/diagnostic, no ECH/connection access and unchanged policy are checked. Disabled-resolution preflight prevents accidental REALITY handshake-state construction.

## Fresh guarded verification

All commands use `/opt/go/bin/go`, unchanged `resource_guard.py` SHA256 `9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473`, offline `GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local CGO_ENABLED=0 GOWORK=off GOFLAGS=-mod=readonly`, `-p=1`, and separate stdout/stderr/strace. Exact argv/environment/limits/results are in S’s per-label JSON.

- `compile`, `ca-compile`: real package binaries built with `go test -vet=off -c`.
- `retained-76`: **4/76**; `recovery-focused`: **6/83**, 91 PASS nodes.
- `recovery-repeat`: 20 shuffled repetitions, **1,660 leaf PASS events**, no failures/skips.
- `all-tls`: complete TLS package **12 top-level / 98 leaves**, 107 PASS nodes.
- `go-test-full`: normal default-vet Go driver for TLS + VMess passes; VMess reports **no test files**, not extra tests.
- `ca-full`: complete CA package **4 top-level / 11 leaves**, including existing chain/name/expiry rejection tests.
- `tls-vet` (TLS + VMess), `ca-vet`, three-file `format-check`: clean.

All **13 traces** show **zero network syscall attempts**. Five runtime file+network traces also show zero write-opens, file mutations, configuration/system-CA read-opens or TUN references. No dial/listen/handshake/apply/provider/device/APK execution occurred.

## Preservation and remaining boundary

S’s manifests verify **989/989 baseline hashes unchanged**, including both retained tests; all **987 predecessor baseline hashes** still match. **132 old evidence and report hashes** and **1,062 effective dependency-source hashes** remain unchanged. Exactly one new Go test file appears, SHA256 `fc29f600bb96c5379e80902cb60592ddef8c307ca235401791694eaec62224ef`. Scoped whitespace checks pass.

Current-source closure does **not** establish unknown original dirty-APK source/runtime or ClientHello-byte parity. Outbound option propagation, enabled REALITY, ShadowTLS handshake closure and executor/provider reload remain untested. Next prerequisite is a separately initialization-reviewed, handshake-free outbound consumer probe; absent that, importing unrelated outbound transports merely to inflate counts is inappropriate.
