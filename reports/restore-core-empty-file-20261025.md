# Core zero-byte configuration-file error restoration — 2026-10-25

## Delivered scope and verdict

Reserved scope: **`restore-core-empty-file-error-contract`**.

Implemented the concrete wrapper mismatch, rather than another read-only audit:

- `core/common.go:378–380`: `loadConfig(path)` now delegates to the existing maintained `executor.ParseWithPath(path)` instead of reading bytes and calling `executor.ParseWithBytes`.
- New `core/empty_profile_restore_test.go:1–136`: four focused test functions, **13 subcases**, exercising the file gate, preserved error paths, and decode-only empty-byte distinction.
- This report and scratch evidence under `../verification/restore-workers-direct-20261025/core-empty-file/`.

The new regressions fail on the saved pre-fix wrapper under a fail-closed full-parser overlay and pass on the actual fixed wrapper without an overlay. Twenty-five shuffled repetitions also pass. This closes the **zero-byte file load/error boundary only**. It does not prove fallback application or original/device runtime parity.

**Integration conflict requiring owner action outside this worker's scope:** the unchanged pre-existing `core/config_test.go:567–581`, `TestLoadConfigTreatsAnEmptyProfileAsTheDefaults`, asserts the opposite empty-file-success contract. A separate guarded selected run safely confirms it now fails at line 576 with the restored empty-file diagnostic. It was not edited. Therefore this report does **not** claim the entire wrapper test suite passes.

## Original static provenance — separate from local execution

Read-only source of the original control-flow expectation:

- `../audit-coordinator-status.json`, exact saved `scopeStates["native-empty-profile-defaults-application-proof"]`.
- Reviewed run **`925b4a4f-1379-4436-a1d4-d805a56066d8`**; status `reviewed`.
- Original ARM64 `libclash.so` SHA-256 **`1926812144bfec1b939a16e5a944facfcc18951af17bd56699dc4500a36e0f71`**.
- Original `executor.readConfig` range **0x197de70–0x197df90**: zero-length branch **0x197ded4**, error construction **0x197df10**. A successfully read zero-byte file is rejected before the YAML decoder on the file-path route.
- Exact diagnostic format: **`configuration file %s is empty`**. Substitution preserves the input path, without quotes or an added prefix/newline.
- The reviewed finding also traces original `main.applyConfig` at **0x19b8be8**: on load error it constructs/parses defaults at **0x19b8c20/0x19b8c24**, applies fallback through `hub.ApplyConfig` at **0x19b8c58**, and returns the original error at **0x19b8c6c–0x19b8c98**. That fallback is context, **not this patch's edit or execution scope**.

The exact reviewed scope record is preserved in scratch `original-static-provenance.json`. This worker did not redo the ARM64 control-flow disassembly. It independently read/hash-checked `../unpack/dick/lib/arm64-v8a/libclash.so` and read the exact literal at file offset **0x5c0155**; see `original-input-readonly.json`. The file is 47,784,112 bytes and matches the SHA-256 above. `reports/restore-go-config-20261025.md` separately documents the earlier APK/archive-entry identity check; it was read, not modified or re-run here.

**Neither the original ELF/APK nor any device/Android runtime was executed. Local Go passes below are not original execution evidence.** The saved static finding explicitly leaves decoder-side empty-input acceptance conditional/unknown; local decode-only tests do not upgrade that original evidence.

## Exact production change and why it is minimal

```diff
 func loadConfig(path string) (*config.Config, error) {
-    buf, err := os.ReadFile(path)
-    if err != nil {
-        return nil, err
-    }
-    return executor.ParseWithBytes(buf)
+    return executor.ParseWithPath(path)
 }
```

`core/Clash.Meta/hub/executor/executor.go:48–81` already supplies the required route:

1. `readConfig` checks a nonexistent path via `os.Stat`, then reads the file.
2. Read failures are returned unchanged.
3. Successfully read `len(data) == 0` produces `fmt.Errorf("configuration file %s is empty", path)`.
4. Only nonempty successfully read data proceeds through `ParseWithBytes` to `config.Parse`.

No duplicate parser or custom fallback was added. Imports were not changed: `os` is still used elsewhere in `common.go`, as recorded in `common-os-uses.txt`. Existing fallback/application logic, test-URL safety policy, listeners, providers, routes, transport, and all nested production code are unchanged.

A missing path now naturally reports the maintained reader's `*os.PathError` operation `stat`, rather than the old direct-read operation `open`. Tests preserve the path and underlying `os.ErrNotExist` identity, not the obsolete operation text. The directory case preserves the read failure's path/cause; it is a reliable unreadable-as-file fixture even when tests run as root.

## New regression assertions

All test paths below are relative to `fork/`.

- **`core/empty_profile_restore_test.go:15–40`, `TestRestoreLoadConfigRejectsZeroByteFile` (2):** an owned `t.TempDir` zero-byte `config.yaml` and a second filename containing spaces and a literal `%s`. Requires nil config, exactly `configuration file <full path> is empty`, and the file remains zero bytes.
- **Lines 42–73, `TestRestoreLoadConfigPreservesFileErrors` (2):** absent path and a directory named `config.yaml`. Requires nil config, a `*os.PathError` with the supplied path and the original filesystem cause; the absent case also requires `errors.Is(err, os.ErrNotExist)`. No root-sensitive mode-bit assumptions.
- **Lines 75–117, `TestRestoreLoadConfigPreservesDecodeErrors` (5):** malformed nonempty YAML, leading whitespace followed by malformed YAML, invalid integer `mixed-port`, invalid boolean `allow-lan`, and scalar-as-list `proxies`. Every fixture is first proved to fail `config.UnmarshalRawConfig` with nil raw config, then `loadConfig` must return the same decoder error text and nil config. Type-invalid cases must retain `*yaml.TypeError`. Fixture bytes remain unchanged.
- **Lines 119–136, `TestRestoreRawConfigEmptyYAMLBytesAreDecodeOnly` (4):** nil bytes, a zero-length byte slice, whitespace, and comment-only YAML are accepted by the current local **raw decoder only**. These tests never call `config.Parse`, `ParseRawConfig`, `executor.ParseWithBytes`, or `loadConfig` on a successful nonempty profile.

**Zero bytes in a file are not the same boundary as empty YAML supplied as bytes.** The file-path gate rejects before decode. Current `UnmarshalRawConfig` accepting empty/whitespace/comment-only byte input does not imply a zero-byte file should succeed, and is not a claim about the original decoder. Whitespace-only nonzero files and successful-profile full parsing were deliberately not executed because they could progress into broader configuration construction.

## Baseline proof without invoking broad configuration construction

The pre-fix `loadConfig` bypasses the file gate. Running it normally on a zero-byte file would decode defaults and enter `config.ParseRawConfig`, whose body can temporarily update general settings and construct providers/listeners. That would violate this task's resource boundary.

Instead, compiler overlays replace only the full-parser entry point **in scratch**, returning:

```text
restore safety stop: ParseRawConfig must not run
```

The original full-parser body is retained under an unused name in the scratch copy solely to keep its imports valid; it is not called. Nested production files on disk were never edited. The raw decoder, file reader, executor path parser, tests, and baseline wrapper remain real.

Evidence sequence:

1. Captured `common.go.before` and pre-edit hashes/status; added and formatted the new test file.
2. Built `baseline.test` while the wrapper was still pre-fix, with `baseline-safety.overlay.json` replacing only the nested full-parser entry. Both zero-byte subcases **failed**: actual error was the safety-stop sentinel rather than the required path-bearing empty-file error. The other 11 subcases passed.
3. Applied the one-function `ParseWithPath` change.
4. Built/reran `fixed-safety.test` under the identical full-parser safety overlay: **all 13 subcases passed**. This demonstrates none of those selected fixed cases needs the full parser.
5. Built/reran `fixed.test` with **no source overlay**: **all 13 passed**. Repeated the selection **25 times**, shuffle seed **41**, also passed (325 subcase executions).
6. Rebuilt `baseline-recheck.test` after the fix, using a second overlay mapping `common.go` to the saved pre-edit copy as well as the full-parser safety stub. It again failed **only the same two zero-byte subcases**, with all 11 controls passing. The working tree was never reset.

This is a deliberately intercepted pre-fix failure proof, **not** an observed assertion that an unrestricted baseline full parser successfully initialized defaults. It establishes that baseline reaches the forbidden broad-parser boundary instead of producing the file-level error. The fixed normal binary is un-intercepted.

`baseline-test.sha256` and `after-source-sha256.json` confirm the same new regression source was used before/after. `prepare_overlays.py` recreates the overlays from the saved baseline and verifies source hashes before writing scratch copies.

## Offline/toolchain/resource isolation

Read required repository guidance and inspected wrapper/dependency initialization before executing the first test binary. Initial guarded `go list -deps -json .` enumerated **828 dependency records**; `init-locations.txt` and `init-excerpts.txt` preserve **132 nonstandard `init` declarations** for review. Wrapper test files were checked for `init`/`TestMain` hooks (none). A later guarded `go list -deps -test -json .` enumerated 836 records and confirmed the additional init declarations are the standard fuzz integer-table initializer and generated test harness import-path assignment; see `init-review-summary.json`.

Relevant unavoidable initialization is distinguished from config application:

- `config.init` installs a DNS parser callback. `dns.init` constructs in-memory resolver/cache/client objects; no exchange is requested by these tests.
- Statistics/message batching initialization starts package-level background goroutines. They are not a profile apply or traffic-handler start.
- Imported TUN support performs a metadata-only `stat("/dev/tun")` to choose a control path. Traces show **no TUN device open** and no TUN/control ioctl.
- HTTP profiling init registers handlers in memory; it does not start a listener. Other inspected init functions primarily register codecs/transports, seed randomness, initialize tables/pools, or inspect build/kernel/terminal metadata.

The requested executable spelling `/opt/go/bin/go1.24.4` does not exist here. The installed `/opt/go/bin/go` reports **`go version go1.24.4 linux/amd64`**, so the requested Go version was used via its available path. No installation/download was needed.

All Go dependency listing, compilation, selected binaries, and vet used:

```sh
GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local GOWORK=off GOFLAGS=-mod=readonly CGO_ENABLED=0
```

The existing, inspected `../verification/restore-workers-direct-20261025/go-config/resource_guard.py` was reused unchanged. Before each child exec it sets `PR_SET_NO_NEW_PRIVS` and seccomp `KILL_PROCESS` rules for network/socket syscalls, mount/namespace operations and `io_uring_setup`. No persistent host configuration is changed. `run_guarded.py` records exact argv/cwd/environment, stdout/stderr and exit status and uses scratch `TMPDIR` for tests/newer builds.

**Fresh strace result:** all **14** saved traces contain **zero network syscalls**, including zero socket/socketpair, bind/listen/connect, send/receive, and socket-control operations. Six selected-binary runs additionally trace files/ioctl: zero TUN device opens; only ordinary `TCGETS`/`FIOCLEX` ioctls, no TUN control ioctl. The metadata-only `/dev/tun` stat is explicitly visible and is not hidden as “no device references.” Network-only compilation/listing/vet traces do not establish filesystem/device-I/O absence for those commands. See `trace-summary.json` and the raw `.strace` files.

No `applyConfig`, `hub.ApplyConfig`, executor `ApplyConfig`, TUN/listener/provider constructor, traffic handler, original ELF, or device was invoked by the selected test bodies. No unrelated broad suite was executed.

## Exact commands and fresh results

Commands ran from `fork/core`. `S` below is the absolute scratch directory, and `R` is its evidence runner. The runner expands each command to `strace -f -qq -e trace=<trace-set> -o <saved-file> python3 <existing-resource-guard.py> <child argv...>`; every exact expanded invocation and environment is saved in the corresponding `.command.json`. Early dependency/first compilation commands use the same guard directly and likewise have saved argv/env.

```sh
S=/root/.openclaw/workspace/work/flclash-diff/verification/restore-workers-direct-20261025/core-empty-file
R="$S/run_guarded.py"
# First baseline build was made before changing loadConfig:
# guarded go list -deps -json .
# guarded /opt/go/bin/go test -p=2 -vet=off -overlay="$S/baseline-safety.overlay.json" -c -o "$S/baseline.test" .
python3 "$R" baseline-tests network,file,ioctl "$S/baseline.test" '-test.run=^TestRestore(LoadConfig|RawConfigEmptyYAML)' -test.count=1 -test.v -test.timeout=20s
python3 "$R" compile-fixed-safety network /opt/go/bin/go test -p=2 -vet=off "-overlay=$S/baseline-safety.overlay.json" -c -o "$S/fixed-safety.test" .
python3 "$R" compile-fixed network /opt/go/bin/go test -p=2 -vet=off -c -o "$S/fixed.test" .
python3 "$R" fixed-safety-tests network,file,ioctl "$S/fixed-safety.test" '-test.run=^TestRestore(LoadConfig|RawConfigEmptyYAML)' -test.count=1 -test.v -test.timeout=20s
python3 "$R" fixed-tests network,file,ioctl "$S/fixed.test" '-test.run=^TestRestore(LoadConfig|RawConfigEmptyYAML)' -test.count=1 -test.v -test.timeout=20s
python3 "$R" repeat-fixed-tests network,file,ioctl "$S/fixed.test" '-test.run=^TestRestore(LoadConfig|RawConfigEmptyYAML)' -test.count=25 -test.shuffle=41 -test.timeout=30s
python3 "$R" vet-fixed network /opt/go/bin/go vet -p=2 .
python3 "$R" existing-empty-success-conflict network,file,ioctl "$S/fixed-safety.test" '-test.run=^TestLoadConfigTreatsAnEmptyProfileAsTheDefaults$' -test.count=1 -test.v -test.timeout=20s
python3 "$R" compile-baseline-recheck network /opt/go/bin/go test -p=2 -vet=off "-overlay=$S/baseline-recheck.overlay.json" -c -o "$S/baseline-recheck.test" .
python3 "$R" baseline-recheck network,file,ioctl "$S/baseline-recheck.test" '-test.run=^TestRestore(LoadConfig|RawConfigEmptyYAML)' -test.count=1 -test.v -test.timeout=20s
python3 "$R" go-version network /opt/go/bin/go version
python3 "$R" deps-with-tests network /opt/go/bin/go list -deps -test -json .
/opt/go/bin/gofmt -l common.go empty_profile_restore_test.go
git diff --check -- common.go
```

| Evidence prefix/check | Fresh result |
| --- | --- |
| `deps`, `deps-with-tests`, `go-version` | exit 0; Go 1.24.4, offline dependency inspection |
| `compile-baseline`, `compile-fixed-safety`, `compile-fixed`, `compile-baseline-recheck` | exit 0; guarded compilation only, no tests run by `-c` |
| `baseline-tests`, `baseline-recheck` | exit 1 **expected**; exactly the two zero-byte subcases fail with safety-stop sentinel; 11 controls pass |
| `fixed-safety-tests`, `fixed-tests` | exit 0; 4 functions / 13 subcases pass |
| `repeat-fixed-tests` | exit 0; same selection ×25, shuffle seed 41 |
| `vet-fixed` | exit 0; no diagnostics; package `.` only, not a recursive suite |
| `existing-empty-success-conflict` | exit 1 **expected integration conflict**; restored file diagnostic contradicts old success expectation; no broad parse |
| `gofmt -l` / `git diff --check -- common.go` | exit 0, empty output (`gofmt-l.txt`, `diff-check.txt`) |

`gofmt -w empty_profile_restore_test.go` was used when adding the file; production `common.go` was already formatted. No dependency files were changed. No full `go test ./...`/broad wrapper run, race run, successful-profile parse, fallback-apply test, or network/device integration test is claimed.

## Preservation and hashes

Saved before/after wrapper and nested `git status --porcelain=v1`, `before-sha256.json`, `after-source-sha256.json`, `source-preservation.json`, and `own-common.patch`. A byte-for-byte comparison against `common.go.before` with exactly the permitted function replacement verifies **nothing outside `loadConfig` changed in `common.go`**.

SHA-256:

- `core/common.go` before: `ed3deb51021920ffbc5168288ab486f72e36274ebff4c8c1136c66536e546c0c`
- `core/common.go` after: `3965d9feb368ec101d74a1f0620540080241f97c8586024ae980307d84dececb`
- New `core/empty_profile_restore_test.go`: `b4bcb9a9e73ab27f3cbaf5fe39fbc03475451779cf049be16b1cce9a2123aa10`

The other **13** hashed pre-existing files are unchanged: wrapper `config_test.go`, `config_contract_test.go`, `hub.go`; nested `executor.go`, `config.go`; the completed `parsed_tun_restore_test.go`, `parsed_sniffer_restore_test.go`, `constructor_restore_test.go`, `sniffer_state_restore_test.go`; and both modules' `go.mod`/`go.sum`. The nested worktree status is byte-identical before/after. Completed TUN/sniffer tests were **neither edited nor re-run**. Existing unrelated dirty work was not reset/stashed/cleaned/committed/pushed. No Dart/coordinator/memory/scheduler/runtime/configuration files were written.

## Remaining boundary / owner handoff

The requested production restoration and its targeted offline regressions are delivered. The old empty-as-success test is an explicit out-of-scope integration follow-up, not silently skipped evidence of a green whole suite. Original fallback application/error-return behavior is attributed only to the supplied reviewed static proof and was not changed or exercised. Whitespace-only nonzero files, successful profiles, encrypted profiles, permission-denied files beyond the portable directory read-failure control, full configuration construction, runtime listener/TUN/provider behavior, and original/device parity remain outside this evidence.
