# Parsed-General fingerprint setter/reset regression — 2026-10-26

## Result and source scope

**PASS: current-source, offline parser-to-TLS policy seam. No production mismatch found; no production changes.**

New repository test only: `core/Clash.Meta/config/parsed_global_fingerprint_restore_test.go` (SHA-256 `12e51891dce72a5e597a8b9870f8007ef2bea45e957ce565b7eb8f42ea8f6495`). Existing dirty production and tests were preserved, not adopted as this task's changes. Nested HEAD: `70f0570405c3c2c47bb113b88db95006d239b346`.

Evidence directory **S**, relative to project root `/root/.openclaw/workspace/work/flclash-diff`:
`verification/go-parsed-fingerprint-20261026-worker-8dde7b22/`.

## Actual functions and assertions

- Production `config/config.go:603` `UnmarshalRawConfig` uses real defaults, plaintext age pass-through and project YAML wrapper. `parseGeneral` at line 756 copies `GlobalClientFingerprint` at line 793. Empty defaults remain empty, not Chrome.
- Production `component/tls/utls.go:336` `SetGlobalFingerprint` stores a string snapshot and explicitly stores nil on empty; `GetGlobalFingerprint` at line 345 reads empty for nil. `GetFingerprint` at line 43 inherits only for an empty local value, while explicit `none` disables selection.
- New **one top-level / 12 leaf cases**: three prior global states (empty, Chrome, none) × four plaintext profiles (Chrome, none, explicit `''`, omitted). Each asserts raw and **parsed General** values, verifies decoding/parsing does not itself activate the value, then deliberately passes that General value into the real TLS setter.
- Effective resolution uses independent `utls.HelloChrome_Auto` as oracle; it asserts the full HelloID and enabled boolean for inherited empty local, explicit Chrome and explicit none. After the setter call, mutating both raw and parsed structs must not change stored policy. Clear → repeated clear → re-enable Chrome → clear checks reset and idempotence. Each leaf restores its original TLS global with `t.Cleanup`; no parallel tests.

**Isolation boundary:** this is `UnmarshalRawConfig → parseGeneral → SetGlobalFingerprint/GetFingerprint`, not full `Parse`/`ParseRawConfig` or executor integration. `ParseRawConfig` temporarily updates executor globals and always constructs providers through `parseProxies`; neither is required here. No `ApplyConfig`, `updateGeneral`, provider construction/reload, config.Init, listener, connection, dial, handshake, CA getter, geodata load, or replacement/linkname stub is used. The real package is compiled; symbol evidence retains actual UnmarshalRawConfig/parseGeneral/TLS functions and does not link ParseRawConfig or executor updateGeneral. Startup review is in S/`scope-and-init-review.md`.

## Fresh guarded verification

All **9 commands exit 0**, using installed **Go 1.24.4 linux/amd64**, immutable seccomp guard SHA-256 `9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473`, strace, 180-second wall / 120-second per-process CPU / 128-MiB per-file / zero-core limits. Each holds the existing `verification/restore-workers-direct-20261025/flutter-parent-validation.lock` exclusively/nonblocking; no pubspec/build-hook changes. Builds/vet use `-p=1`; test execution is serial. Dependency resolution is locked readonly: `GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local CGO_ENABLED=0 GOWORK=off GOFLAGS=-mod=readonly`. HOME/XDG/temp paths are isolated. Exact complete argv, environment, source hashes, output hashes, limits and lock evidence are in S/`*.command.json` and `*.result.json`.

| Label | Fresh result |
|---|---|
| `format-check` | `gofmt -d` new test: empty diff |
| `toolchain` | `go version go1.24.4 linux/amd64` |
| `dependencies` | Actual `go list -deps -test -json ./config`; exact package/file/init manifests retained |
| `compile-config` | Actual config package test binary compiled with `go test -p=1 -vet=off -c` |
| `focused` | New test only: **12/12 leaves**, 13 PASS nodes, zero failures/skips |
| `repeat-shuffle` | New test + two pre-existing raw/general fingerprint tests, seed **84731**, **20 repetitions**: **240 new leaf passes + 40 existing test passes**, 300 PASS nodes, zero failures/skips |
| `go-driver` | Normal default-vet `go test -p=1 -count=1 -run '^Test(ParsedGeneralFingerprintSetterResetRestore\|GlobalFingerprintRawToGeneral\|GlobalFingerprintRawDecoding)$' -timeout=30s -parallel=1 -v ./config`: **12 new leaves + 2 existing tests pass**, 15 PASS nodes |
| `vet-config` | Explicit `go vet -p=1 ./config`: clean |
| `binary-symbols` | Actual compiled symbols recorded, no full-parser/executor activation seam |

The regex alternations in the table are visually escaped for Markdown; the authoritative argv JSON contains ordinary `|` characters. The `repeat-shuffle` binary command is exactly `config.test -test.run '^Test(ParsedGeneralFingerprintSetterResetRestore|GlobalFingerprintRawToGeneral|GlobalFingerprintRawDecoding)$' -test.v -test.count=20 -test.shuffle=84731 -test.timeout=30s -test.parallel=1`, with S's absolute binary path and unchanged guard/strace wrapper in its JSON.

Executed dedicated binary SHA-256: `ca36a130046b776169a4c7296d5cbd025fd9e3f7c00f1a3cc0f5923c1a27892e`.

S/`resource-audit.json` records **zero network/forbidden syscall attempts in all 9 traces**. The two dedicated binary runtime traces additionally show **zero write-opens, zero filesystem mutations, and zero config/geodata/CA/host/device opens**. Each has one harmless `newfstatat("/dev/tun") = ENOENT` from the imported sing-tun path-selection initializer; no device was opened or executed. Do not claim zero TUN-path references. The normal Go-driver trace includes expected build-cache/temp/isolated Go-telemetry writes and is **not** described as zero-write; test-binary resource assertions rely on the separate direct runtime traces.

## Preservation and limits

S/`before-sha256.json` and `preservation.json` verify **1,055/1,055 baseline inputs unchanged** (all **1,050** pre-existing nested-module files plus guard, pubspec files and Rust manifests/lock), unchanged fork/nested tracked dirty diffs, and exactly the one new nested test. **4,691/4,691** effective Go source/embed/assembly dependency inputs also remain unchanged; dependency hashes were captured from fresh exact-source package metadata. Existing `go.mod`, dirty `go.sum`, config/TLS/executor production, old tests and canonical guard are unchanged. No reset/clean/stash/commit/push, dependency download, system configuration/scheduler change, or other worker report edit.

One post-test evidence-only assertion initially mistook `git diff --no-index --check` exit 1 (new file differs, empty diagnostics) for a whitespace failure. S/`audit-correction.json` retains that failed auditing assumption; the corrected check records actual exit 1 and requires empty diagnostics. No native build/test failed, and no source was changed to address it.

This closes only the deliberately resource-free parsed-General/setter/reset coverage gap. Full `Parse`/`ParseRawConfig`, executor's temporary application/rollback, profile/provider reload, outbound consumers, real handshake/ClientHello bytes, Android/APK/device execution and original-runtime/wire parity are **not verified by this task**. No project-completion claim.
