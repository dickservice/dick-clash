# Core Publication Review: 2026-10-23

## Verdict

**No blocking correctness issue found in the reviewed dirty nested core changes.** The changes are confined to the intended fingerprint restoration and sing-tun startup cleanup. Focused tests, the complete standard suite, and the complete gVisor-tagged suite passed offline with Go 1.24.4. No source edits, git mutations, network operations, or device/TUN creation were performed by this review.

## Nested Repository Scope

- Repository: `core/Clash.Meta`
- HEAD/base: `70f0570405c3c2c47bb113b88db95006d239b346`
- Parent: `ac017cdd246ce8bd547653d927e7bf77d7ee73d5`
- Base subject: `feat: support FlClash`
- Modified tracked paths (7): `component/tls/utls.go`, `config/config.go`, `go.sum`, `hub/executor/executor.go`, `listener/sing_tun/server.go`, `transport/jls/utls.go`, `transport/tlsmirror/client.go`
- Untracked tests/helpers (9): `component/tls/global_fingerprint_test.go`, `config/global_fingerprint_test.go`, `hub/executor/global_fingerprint_test.go`, `listener/sing_tun/stack_lifecycle_test.go`, `listener/sing_tun/stack_partial_cleanup_gvisor.go`, `listener/sing_tun/stack_partial_cleanup_gvisor_test.go`, `listener/sing_tun/stack_partial_cleanup_other.go`, `listener/sing_tun/stack_partial_cleanup_test.go`, `transport/tlsmirror/client_hello_test.go`

Recommend one nested commit containing all these core changes, including the tests/build-tagged helpers and `go.sum`. They are one coherent restoration/cleanup patch; `go.sum` adds previously missing checksums (no `go.mod` change), needed for reproducible offline module verification/builds. Parent should then update its submodule pointer. Do not treat these Go checks as APK parity or Android integration validation.

## Review Notes

- Global fingerprint is stored as an immutable string behind `atomic.Pointer[string]`, with nil representing unset. This avoids races/torn reads and makes empty clear behavior explicit. `GetFingerprint` consults global only when the local setting is empty, so explicit local profiles and `none` retain precedence. The `random` selection remains routed through the existing process-once mechanism.
- Config parsing and `General` serialization preserve the old field. `updateGeneral` sets the global every time, including empty, so profile switch/reset removes stale fallback. `GetGeneral` reports current runtime state. The warning moved from parse-time to apply-time, avoiding repeated/log-only rejection during config parsing.
- JLS and TLS mirror deliberately use `GetFingerprintWithoutGlobal`, preserving protocol-specific semantics instead of applying the restored default to protocols that historically did not inherit it. Existing ordinary uTLS consumers continue through global-aware `GetFingerprint`.
- sing-tun takes ownership before `Start`, allowing `New`'s deferred `Listener.Close` to clean partial startup. With `with_gvisor`, failure of `Mixed.Start` hands cleanup to embedded `System` because upstream `Mixed.Close` returns early when its gVisor stack is nil; success retains the `Mixed` owner, avoiding a double close. Non-gVisor build uses the original stack owner. Tests cover ownership, worker/listener close, an actual partial system-stack bind failure, and successful Mixed cleanup without creating a TUN device.
- `git diff --check` passed. No unexplained dependency/version change in `go.mod`; `go.sum` additions appear to be checksum population, not dependency upgrades.

## Verification

Commands used `GOPROXY=off GOTOOLCHAIN=local SKIP_INTEROP_TEST=true` and `/opt/go/bin/go` (Go 1.24.4); no coverage flags.

- Focused: `go test ./component/tls ./config ./hub/executor ./listener/sing_tun ./transport/jls ./transport/tlsmirror` — 6 packages passed.
- Targeted lifecycle with build tag: `go test -tags with_gvisor ./listener/sing_tun` — passed, including real partial IPv4 listener / IPv6 bind failure reproduction.
- Full standard: `go test ./...` — passed.
- Full gVisor: `go test -tags with_gvisor ./...` — passed.
- Static diff hygiene: `git diff --check` — passed.

Logs are in `../verification/publication-20261023/`.

## Remaining Validation Boundary

These checks ran on Linux only. They do not establish cross-platform compilation (especially the `with_gvisor` helper's platform-specific test constraints), Android NDK/cgo behavior, runtime APK parity, or production TUN operation. Those require the parent publication/build steps and platform CI/device validation.