# Dick Service functional parity audit — 2026-10-08

## Evidence and scope

Inspected `docs/dick-service-port.md`, existing sibling `../reports` audit material, current Dick Service login/post-login pages, API/models/cache tests, and reconstructed original APK AOT under `../aot-dick-full/asm/fl_clash/`. Changes are limited to Dick Service pages and tests; this report is the requested documentation exception. No core/native edits, external API writes, real login, payment/order submission, commit, or push was performed.

This is an actionable static-evidence parity increment, **not verified 100% parity**, original signing reproduction, or exact original core reproduction.

## Fixed concrete differences

1. **Login incorrectly imported a subscription when no active plan existed.** Original `_submit` at `0x88a5ac–0x88a618` first tests subscription field `0x1b`, then time expiry; false active-plan or expired time reaches the existing expiry error and returns before profile import. Original `isExpired` at `0x685ecc–0x685f08` establishes field `0x1b` as active-plan state and implements the same combined predicate. Fork tested only `isTimeBasedExpired()`, so an account with no plan and expiry zero proceeded to import. Login now uses `isExpired()`, retaining the original persistence ordering: bootstrap flag, auth and expiry cache are saved before rejection.
2. **Login error presentation retained `Exception: `.** Original closure `0x88c32c–0x88c3d8` stringifies the error and calls `replaceFirst('Exception: ', '')`. Fork used shared `compactError`, which does not strip that prefix and also changes Dio errors. Login now follows the original presentation locally without changing shared logging.
3. **Password keyboard submission was absent.** Original build attaches closure `0x88c4b4` at `0x889b8c–0x889ba0`; closure `0x88c4b4–0x88c4e0` calls `_submit` with the submitted string ignored. Restored password `onSubmitted`, retaining the existing busy guard.
4. **Bootstrap account-check failures escaped an unawaited future.** Original `_checkAccountStatus` catch landing pad `0x8f4bdc` proceeds to the null async return at `0x8f4be0–0x8f4be4`, rather than rethrowing failed cache/network/status work. Fork had no catch around this best-effort status check. Restored broad suppression; successful warning generation/deduplication is unchanged.
5. **Login async continuation could access a disposed Riverpod ref or invoke completion on an unmounted page.** Added mounted guards before profile import and after import completion. This is defensive lifecycle correctness, not a claim that the original APK fixes the same race.

Added optional API injection to login/bootstrap for network-free regression tests. Injected login clients are caller-owned and are not closed by the page; ordinary login clients retain existing per-submission closure.

## Verification

Using `/opt/flutter/bin/flutter`:

- Focused suite: `flutter test --no-pub test/pages/dick_service_login_test.dart test/common/dick_service_api_test.dart test/common/dick_service_expiry_cache_test.dart test/models/dick_service_script_test.dart --reporter expanded`: **28 passed, 0 failed**.
- Four new widget regressions cover no-plan rejection with saved auth, original error text, keyboard submit/reentrant guard plus unmount completion, and swallowed bootstrap offline errors.
- Formatting applied to changed Dart files.
- Targeted analysis: `flutter analyze --no-pub lib/pages/dick_service test/pages/dick_service_login_test.dart`: **No issues found**.
- `git diff --check` verified.
- Initial hook-enabled test attempt failed because the shell selected Go 1.18 (missing standard-library `cmp`, `crypto/ecdh`, `slices`). Only for subsequent Dart tests both existing `build_assets` hook values were temporarily disabled, with a shell EXIT trap restoring the inspected original `pubspec.yaml`. Both values are restored to **true**, with no pubspec diff.
- Test output retained locally in `/tmp/dick-functional-tests.log`; analysis output in `/tmp/dick-functional-analysis.log`.

## Remaining specific blockers / audit observations

- Static AOT cannot establish live server acceptance, original-vs-fork session equivalence, real payment WebView callbacks, polling, token refresh, pagination, or offline grace. No speculative functionality was added.
- Post-login Mine/Orders/Shop/Tickets `_reload` futures are awaited, matching original Orders `0x90d62c–0x90d6b0`. Calling these reloads unawaited during initialization may surface failures even when FutureBuilder renders an error; original AOT has the same await shape. This needs a separately scoped failure-policy decision/device comparison, not an unsupported parity rewrite.
- Shared empty/error StateView lists currently lack always-scrollable physics even though populated lists supply it. Exact original helper physics were not established in this pass; do not claim short-content refresh parity from the current implementation.
- Original private signing key remains unavailable: a self-signed release cannot update the original signed APK.
- Exact Dick native core dirty revision/source diff and complete original build provenance remain unavailable. No signing/core changes were attempted.
- Full Flutter suite, release build, actual APK/device login flow and physical-device VPN acceptance were not rerun in this focused page audit.

## Changed files

- `lib/pages/dick_service/login.dart`
- `lib/pages/dick_service/gates.dart`
- `test/pages/dick_service_login_test.dart`
- `reports/functional-parity-20261008.md`

## Parent verification

Full Flutter suite rerun: **1,897 passed, 3 skipped, exit 0**. Full analysis: **No issues found**, exit 0. Original pubspec bytes restored after test run and `git diff --check` clean. Durable logs copied to sibling `verification/parity-20261008/`. No new APK built in this increment.
