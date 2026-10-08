# Network-free login/import/logout regression — 2026-10-08

## Delivered

`test/pages/dick_service_flow_test.dart` adds one end-to-end widget regression covering:

1. Enter credentials and submit the actual `DickServiceLoginPage` (whitespace trimming included).
2. Execute the real `DickServiceApi.login`, subscription URL validation, account/subscription merge, and real signing interceptor.
3. Persist raw auth, bootstrap flag, subscription cache fields and signature through real `SharedPreferences`/cache-store calls.
4. Execute the **unmodified** `ProfilesAction.addDickServiceBoundProfile`, `Profile.update`, bound URL resolution, private subscription downloader, `Profile.saveFile`, insertion, current-profile selection, and navigation label update.
5. Hold Core validation pending: assert auth/cache are already saved, busy UI is visible, no profile has yet been inserted, and completion has not fired. Release validation, assert saved YAML and parsed subscription metadata, and verify completion sees the inserted profile and persisted credentials.
6. Mount the actual Mine page, cancel logout once (no cleanup), then confirm logout. Exercise real auth URL resolution, exact-URL candidate selection, cache/auth cleanup, real action deletion/file cleanup/Core clear-effect forwarding, selection fallback and login-route replacement.
7. Verify exact nine-request sequence, login body, authenticated API headers and HMAC signature against captured wire-body bytes. Unknown URLs/methods are rejected; payments/orders are not allowed by the fixture.

## Injection rationale and boundaries

Inspected existing login/API/cache/provider/profile-save tests and `test/helpers/test_app.dart`, `test_profiles.dart`, and `test_database_providers.dart` before choosing injection.

Existing overrides are reused:

- `TestProfiles` substitutes in-memory profile-list persistence for Drift. Profile provider action methods are **not** replaced.
- The real `currentProfileIdProvider` supplies initial null selection. A container listener models the surrounding application's selection consumer, preventing this auto-dispose provider from resetting between pumps in the minimal page harness.
- `coreHandlerProvider.overrideWithValue(CoreController.scoped(mock))` substitutes native Core validation and `clearEffect` only. Validation checks the actual temporary file content, blocks on a completer, then returns success; this is **not** a native Clash YAML-validity assertion.
- `TestApp` supplies existing localization, navigator, theme and measurement setup.
- SharedPreferences mock backend replaces OS-backed persistent storage. Actual preference/cache serialization and signature generation/loading still run.
- A temporary local directory and path-provider fixture replace application-support/cache/temp locations. Real temporary/saved profile-file I/O is retained; original path/preference/HTTP state is restored at teardown and the directory is removed.

HTTP is intercepted at `dart:io`'s existing `HttpOverrides` boundary using mock HttpClient/HttpClientRequest and an in-memory response stream. This reaches internally constructed APIs in both `Profile.update` and Mine, plus the private `Request._clashDio`, without changing production code or overriding profile actions. Dio request transformation, response decoding and the signing interceptor remain real. No real socket, DNS, TLS, remote account, order, payment, or external write is performed. Remote-looking URLs are fixture identifiers only; the fake has no real-client fallback. Successful API responses and downloaded YAML are synthetic fixtures, not captured account data.

## Important observed behavior: logout does not remove the bound marker

Production logout uses `dickServiceLogoutCandidates(resolvedSubscribeUrl)`, exact equality against the fetched subscription URL. A newly imported bound profile retains `kDickServiceBoundSubscribeUrl`, not that fetched URL. Therefore successful logout clears auth/cache but **retains the newly imported bound-marker profile**.

The regression deliberately pins that current APK-compatible distinction: it seeds an additional profile whose URL exactly matches the resolved URL and an unrelated profile. Confirmed logout deletes only the exact-URL profile and its real saved file, calls Core clear-effect, falls back selection to the retained bound profile, and preserves the unrelated profile. It does not falsely assert removal of the imported marker. If product acceptance requires the newly imported profile itself to disappear, this is a production behavior gap to resolve separately; this task did not modify `lib`.

## Validation performed

- `/opt/flutter/bin/dart format test/pages/dick_service_flow_test.dart`
- `/opt/flutter/bin/dart analyze test/pages/dick_service_flow_test.dart`
- Analyzer result: **No issues found**.

No tests were run, per assignment: parent owns native hook/test execution configuration. No `lib`/pubspec edits, commit, persistent scheduler changes or external writes. Runtime execution remains for the parent to verify; static analysis is not an execution pass or live acceptance evidence.

Suggested parent-owned execution after its hook configuration is ready:

```sh
flutter test test/pages/dick_service_flow_test.dart
```

## Parent execution follow-up

Parent's first execution failed at the initial validation checkpoint (`../verification/autonomous-20261008/flow-tests.log`). The wait helper previously entered `runAsync` for the entire wait, leaving fake-zone Dio interceptor timers unable to advance. Updated it to alternate `tester.pump(10 ms)` with a real `runAsync` delay, allowing both fake-zone timer/interceptor work and real filesystem I/O to progress. Timeout assertions now include request method/path/body byte counts, rejected requests and visible UI text (synthetic fixtures only) for any further diagnosis. Reformatted and statically analyzed the amended test: **No issues found**. This child did not execute tests; parent retry remains pending.

Parent retry reached successful import but selection read back null. Inspection confirms `putProfile` really selects the first imported profile; `CurrentProfileId` is an auto-dispose provider, and this minimal page harness had no selection consumer. Removed the unnecessary build override and added a real-provider listener for the harness lifetime (closed during teardown). This fixes fixture lifetime rather than changing/asserting a fabricated production contract. Parent retry remains pending; no child test execution.

A subsequent parent retry passed import and reached profile-list deletion, but checked the login route before logout finished. `deleteProfile` updates the list first, then awaits real file cleanup/Core effect and selects the fallback; Mine only pushes the login route after that await. Updated the checkpoint to require both deletion and a mounted login route before settling/asserting the final cleanup. This keeps real logout ordering intact and continues advancing real I/O and fake timers while waiting. Static analysis passes; parent runtime retry remains pending.

This is a synthetic network-free regression, not live Dick Service acceptance testing.
