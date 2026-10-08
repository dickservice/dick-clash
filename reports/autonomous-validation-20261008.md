# Autonomous validation checkpoint — 2026-10-08

Scope: evidence-backed functional restoration; not exhaustive acceptance.

## Parent verification so far

- Android common/service/app debug unit tasks: exit 0. XML totals 30 + 23 + 58 = 111 tests, zero failures/errors/skips. Gradle reported many tasks UP-TO-DATE: this revalidated cached results, not 111 freshly executed tests.
- Native JNI TUN startup success/failure injection: exit 0. Host stub, not Android TUN traffic.
- Added `test/pages/dick_service_expiry_gate_test.dart`: 4 passed after allowing SharedPreferences asynchronous work to complete with runAsync. Covers valid fresh cache avoiding network, forced resume refresh, offline retention of valid signed cache, tampered cache expiry lock, timer cancellation and pending completion after dispose.
- These fixtures describe current implemented behavior; they do NOT establish original offline-grace parity.
- Native hooks temporarily disabled only during Flutter widget tests and original pubspec bytes restored with Python finally.
- Emulator live inspection reports `x86_64,arm64-v8a` and `libndk_translation.so`. Earlier blanket statement that original arm64 cannot run here is too strong: translated isolated-app feasibility is being investigated; this cannot substitute for actual arm64-device acceptance.

Evidence: sibling `verification/autonomous-20261008/`. See the completed page/flow reports in this directory and Core/arm64 reports in the sibling `../reports/`.

## Verified follow-up

- Existing full Flutter suite rerun: **1901 passed, 3 skipped, zero failures**, `full-existing-tests.log/.exit=0`. Excludes the two new flow/page test files, subsequently executed separately.
- New login/import/logout plus post-login page suite: **26 passed, zero failures**, `new-flows-verified.log/.exit=0`. Earlier failed attempts remain recorded; they were fixture async-zone/lifetime/frame checkpoint defects, not ignored failures.
- Combined coverage is 1927 passing tests across these executions, **not a single unified run**. HTTP, profile persistence and native/Core substitutions limit the flow proof: real credentials, VPN packets, external payments and original-vs-fork live acceptance were not exercised.
- Core update restoration: nullable sniffing/interface-name patches now reach existing runtime setters; omitted/null fields preserve state. Host `go test -mod=readonly ./...` passed after changes (`go-tests-updates.log/.exit=0`). Historical source proves candidate semantics, not exact original dirty-tree identity. Optional Dart fields are an explicit safe extension, not recovered original UI wiring.
- Safe isolated arm64 experiment actually attempted: separate network namespace/private userdata, no existing app replacement. New emulator boot timed out after 180 seconds, exit 3. Original APK install/native probe were not reached; no original runtime acceptance. See sibling arm64 report and `arm64-execution.*`.

## Open acceptance boundaries

Original private signing key and unpublished dirty changes are unavailable in inspected inputs. Legacy action/result/event protocol still differs from the current typed protocol; ABI compatibility is not wire compatibility. No unsafe original traffic getter transplantation is permitted. Physical-arm64, real-account login, Android TUN/Always-on/revocation and payment callbacks remain unverified. Token refresh/pagination/polling/offline grace cannot be invented. Logout currently deletes exact resolved-URL profiles while retaining bound-marker/unrelated profiles; current-flow test does not independently prove original parity.

Updated release build **exit 0**, native hooks enabled, arm64 and x86_64 self-signed APKs produced (`release-build.log/.exit`). SHA256 evidence: `release-sha256.txt`. Final Flutter analysis exit 0, no issues (`final-analysis.log/.exit`); pubspec diff empty and diff check clean. Build logs include file-modified/watcher diagnostics despite successful completion. APK build is packaging proof, not live VPN or 100% restoration proof.

8f99665f9b6a7a9d42e6de0882757e4e09006837787dedbc2e95a5578c9d1014  build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
697e7e6d850eed84c416cf8515ccc84521c6a0201c80f4c5fdc0578ed7a20770  build/app/outputs/flutter-apk/app-x86_64-release.apk

