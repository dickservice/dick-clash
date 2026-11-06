# Logout contract evidence — 2026-10-08

## Verdict

**No proven functional mismatch in the current Mine logout implementation. No production change made.** The residual lifecycle audit describes an older source version: current Mine already captures the resolved URL and deletes all exact-URL candidates, retaining the static bound marker unless the resolver actually returns that marker URL. Do not replace this with marker deletion or union-of-marker-and-resolved deletion.

This is static AOT/source evidence, not an original-APK runtime capture. After fixing a fixture-only cross-scenario async deadlock, the focused Flutter run **passed all 8 widget tests** (`+8`, exit 0); targeted analysis also reported no issues. This does not assert a completed full-suite run.

## Predicate: follow the captured value, not adjacent symbols

Evidence files (relative to fork):

- `../aot-dick-full/asm/fl_clash/pages/dick_service_mine.dart`
- `../aot-dick-full/asm/fl_clash/models/profile.dart`
- `../aot-dick-full/asm/fl_clash/common/dick_service_api.dart`

The logout context allocated at `0x8b40ec–0x8b4100` has two captured slots: state at `field_f`, and the URL result subsequently stored at `field_13`.

1. `0x8b41c8` reads saved `dick_service_auth_data`.
2. `0x8b41d4` invokes `fetchSubscribeUrlFromAuthData`; `0x8b41e0` awaits it.
3. `0x8b41f0` stores the **awaited result** into the context's `field_13`.
4. `0x8b42d4–0x8b42e4` supplies that context when allocating closure `0x8b5298`.
5. In that closure, `0x8b52a8` loads the closure context; `0x8b52c0` loads the argument profile's field at offset `0x17`; `0x8b52c8` loads context `field_13`.
6. `0x8b52d8–0x8b52e8` passes those two operands into the dispatched equality call and directly returns its result. The `0x17` profile field is independently identified as **url** by serialization at `0x65721c–0x657224`; it is not guessed from the decompiler's `ArrayLoad` label.
7. There is no bound-marker constant load or `isDickServiceBound` call in the closure. Thus the predicate is `profile.url == resolvedSubscribeUrl`, not `isDickServiceBound`, not an OR of both, and not a profile-update step.
8. `0x8b4268–0x8b4270` skips the entire profile scan for a null resolver result. The loop obtains a WhereIterable iterator at `0x8b4314`, deletes each matching profile by its id at `0x8b44f0–0x8b44f4`, awaits at `0x8b4500`, and loops at `0x8b4510`. It is not first-match-only deletion.

Current `mine.dart::_logout` and `dickServiceLogoutCandidates` implement this exact target rule. The helper additionally guards an empty result; the normal resolver extracts HTTP(S) URLs rather than returning empty strings. No reachable empty-result deletion discrepancy has been demonstrated.

## Bound marker and resolver fallback are distinct

`ProfileExtension.isDickServiceBound` at `0x67bb44` compares the stored URL with the static marker loaded at `0x67bb6c`. Current `lib/common/dick_service_profile.dart` implements that separate predicate.

The profile-update path at `0x66c160` checks that predicate, resolves saved auth at `0x66c1a4`, and uses the resolved result as a **download target** (`0x66c1c8–0x66c208`). Null becomes an empty string at `0x66c1b4–0x66c1bc`, then fails the empty check; this is not permission to substitute the marker as a real subscription URL. Critically, the returned profile stores the original URL from `fp-0x18` at `0x66c3dc–0x66c3e0`, not the resolved download target. Current `Profile.update` likewise uses local `fetchUrl` and preserves `url` in the copied/saved profile. Current `addDickServiceBoundProfile` updates the first exact marker profile or creates one with the static marker.

Consequently, login/import can produce a marker profile which **survives logout**. That may seem counterintuitive, but it is supported by this static path; changing it for UX consistency would change the recovered deletion predicate.

Resolver `0x67a64c` returns null for absent/empty auth (`0x67a678–0x67a690`), calls getSubscribe with that auth, unwraps, and calls `_findUrl` at `0x67a770`. Its exception tail `0x67a778–0x67a780` returns null. `_findUrl` at `0x67a78c` tries named keys (the 14-key list at `0x67a7b8` includes `subscribe_url`, `url`, `clash_url`) then traverses response values. That is a **response-shape/key fallback**, not a fallback deletion target or a fallback to static bound identity. The fork's inherited resolver traverses keys/nested maps; Mine catches resolver exceptions and continues with a null target.

## Session/auth/navigation order

AOT after confirmation: read saved auth → await URL resolution → remove auth (`0x8b421c`) → remove last alert (`0x8b4238`) → set bootstrap false (`0x8b4258`, await `0x8b4264`) → scan/delete matching profiles sequentially → check mounted/context (`0x8b4518–0x8b452c`) → push login/remove previous routes (`0x8b4594`). No server revoke call or marker-update step is present in this sequence.

Current Mine uses saved preferences auth for deletion resolution even if `widget.token` was supplied for the display loader; clears session/alert/bootstrap before awaited deletions; clears expiry cache as well; and navigates only after deletion. The expiry-cache clearing is a current-source contract asserted by the fixture, **not claimed to be an extra call recovered from the cited AOT logout body**. Provider/list snapshot capture happens before async preference writes in the fork, whereas the AOT reads the list after those writes. This ordering distinction is recorded, but no concurrent-profile mutation reproducer establishes a functional mismatch; no speculative change made.

Unmounting/provider teardown races, native cleanup failures, and original-APK runtime behavior remain outside this fixture's parity claim.

## Focused fixture added

`test/pages/dick_service_logout_contract_test.dart` contains eight widget scenarios:

- two duplicate exact resolved URLs removed; marker, old URL, query near-match and empty/file URL retained;
- nested `clash_url` resolver fallback produces the same exact target;
- rotated resolved URL removes neither old URL nor marker;
- response without URL retains all profiles;
- resolver error still clears session and retains profiles;
- absent saved auth does not fall back to the display token;
- empty saved auth does not fall back to the display token;
- resolver returning the marker itself deletes only that exact marker.

Each scenario exercises real Mine confirmation/cancellation and the inherited API URL resolver (only `getSubscribe`/display load are overridden). Cancellation is inert. A completer holds URL resolution to assert saved auth/bootstrap/profiles remain untouched while resolution is pending. An isolated action override holds deletion to assert session/cache clear precedes deletion and login navigation waits for completion; it then updates the in-memory profiles provider. The duplicate scenario verifies all matches are deleted in order. No transport, original account, native core, file cleanup or production test hook is involved. Existing flow tests remain untouched and independently cover real ProfilesAction deletion.

Validation performed:

```text
/opt/flutter/bin/cache/dart-sdk/bin/dart format test/pages/dick_service_logout_contract_test.dart
/opt/flutter/bin/cache/dart-sdk/bin/dart analyze test/pages/dick_service_logout_contract_test.dart
Analyzing dick_service_logout_contract_test.dart...
No issues found!
```

## Fixture deadlock repair and focused execution

The parent's full-suite log stalled on the second scenario (`nested resolver fallback`, while unrelated tests advanced to `+1935 ~3`). A bounded focused reproduction passed the first scenario and hung at the second scenario's initial await of `preferences.sharedPreferencesCompleter.future`, before resolver/UI work. Temporary checkpoint instrumentation localized that await and was removed after diagnosis.

The singleton's original preferences future was initialized inside the first widget test's FakeAsync zone, then restored during teardown. Awaiting that restored future from a later scenario stranded its continuation in the disposed first-test zone; the nested resolver itself was not the blocker. The fixture now initializes the singleton in `setUpAll`, outside individual widget FakeAsync zones, and obtains each scenario's fresh mock preferences through `tester.runAsync(SharedPreferences.getInstance)`. API/deletion completers remain intentionally pending only until their asserted checkpoints, then are explicitly completed; production code is unchanged.

Executed offline, with bounded runtime:

```sh
export GOPROXY=off GOSUMDB=off CGO_ENABLED=0 CARGO_NET_OFFLINE=true
/opt/flutter/bin/cache/dart-sdk/bin/dart format test/pages/dick_service_logout_contract_test.dart
timeout 90s /opt/flutter/bin/flutter test --no-pub --reporter expanded test/pages/dick_service_logout_contract_test.dart
timeout 40s /opt/flutter/bin/cache/dart-sdk/bin/dart analyze test/pages/dick_service_logout_contract_test.dart
```

Actual results: **8/8 widget tests passed**, no skips or failures, `00:02 +8: All tests passed!`, exit 0. Targeted analyzer: `No issues found!`, exit 0. Flutter also printed `File modified during build. Build must be rerun.` after the passing test output; this warning does not change the recorded test result and is not a claim of clean full-suite/build validation.

Only this fixture and report were edited. No production files, other tests, pubspec, Android, Core or Geo files were edited; no commits, network calls or original-binary/account operations were performed. Flutter's normal generated test/build artifacts are outside the source-edit scope. The full parent suite was not rerun by this subagent.
