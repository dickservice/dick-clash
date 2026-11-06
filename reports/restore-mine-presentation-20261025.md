# Mine/account presentation restoration — 2026-10-25

## Scope and disposition

Implemented the bounded Mine/account presentation deltas in `lib/pages/dick_service/mine.dart` and added `test/pages/dick_service_mine_presentation_test.dart`. This is a source implementation, not a second read-only audit. **Parent review and Flutter widget execution remain pending.** No APK build, device run, signing, live service/payment request, original executable execution, screenshot comparison, or pixel-parity claim is included.

Paths under `aot-dick-full/` and `verification/` below are relative to the work root (`/root/.openclaw/workspace/work/flclash-diff`); application paths are relative to `fork/`.

Only the assigned production file, new test, this report, and worker scratch directory were written. Dependencies, pubspec/build/config/hooks, APIs/cache/models/providers/generated code, other pages, coordination files and existing tests were not edited. No install/network/commit/delegation was performed. Existing nearby Material UI/Card APIs and the existing injected-API test seam were sufficient; no replacement component or dependency was introduced.

## Baseline and dirty-work preservation

- Before worker changes, `lib/pages/dick_service/mine.dart` SHA-256 was `c32348ffca7849b56cdce587aad1ad3b617b3aa4d4f98f440af121a78a5374df`, matching the parent-supplied snapshot.
- Exact pre-worker bytes and the pre-existing diff against HEAD are saved under `verification/restore-workers-direct-20261025/mine-presentation/baseline/`. The new test/report were absent at baseline, also recorded there.
- `worker-only-mine.diff` compares the saved dirty baseline to the candidate, not HEAD. `worker-only.patch` also includes the two new files. This separates worker edits from pre-existing restoration work.
- `preserved-source-spans.json` records successful byte-equality/hash checks for initialization/reload/refresh/load/cache/redeem/disposal methods; token/reset/logout/message methods; the entire error view; the traffic-ratio calculation; and action tiles/callbacks. These are preservation checks, not a substitute for runtime tests.
- In particular, `_refresh()` still catches the duplicate reload future's error; `_MineErrorView` retains `AlwaysScrollableScrollPhysics`; caller-owned API disposal, mounted checks, token/cache behavior, reset guards/confirmations, logout sequencing and URL/resource containment remain unchanged. Existing 48px plan icon decoration, padding, compact traffic chips, copy, formatting, thresholds and action order were not redesigned.

## Independent static evidence and implemented changes

The parent review (`../reports/mine-parent-review-20261024.md`, from `fork/`) was treated as a lead, then the target assembly, object/pool dumps and relevant cached framework source were read independently. The numbered excerpts, source paths and hashes are saved in `static-evidence-excerpts.txt` and `static-evidence-supplement.txt`.

Target input hashes:

- `aot-dick-full/asm/fl_clash/pages/dick_service_mine.dart`: `fd1dde22baa835eb304c1997c9b64e867cdf3a602fc57e33e65c498db038ee89`
- `aot-dick-full/objs.txt`: `31b0aa796072c2351f5d19ea396da2ad6fe1c42e0610d564ba4db0ee33dc67de`
- `aot-dick-full/pp.txt`: `bc9bfa92ef15d4f062f704cb1bc3dac12adcb38fbd4742e8083a3c695f80818e`

### Filled cards

All four target card constructors store `_CardVariant@c10501`:

- Summary: target Mine assembly lines 6175–6190, `0xab06f4–0xab0714`.
- Traffic: lines 5586–5601, `0xab0ab8–0xab0ad8`.
- Alert: lines 4903–4921, `0xab15f4–0xab161c`.
- Actions: lines 4396–4411, `0xab18f4–0xab1914`.

`objs.txt:53430–53435` and `pp.txt` entry `[pp+0x33f40]` identify this enum as `filled`. Changed the four plain `Card` constructions to the existing `Card.filled`; the alert's explicit tertiary-container color is retained. Cached `material_ui-1.0.1/lib/src/card.dart` confirms that, absent a theme override, M3 filled cards resolve to elevation 0 and `surfaceContainerHighest`, unlike the plain elevated variant. That is a widget/default contract, not proof of identical pixels under the application's complete theme.

### Summary and full-width info rows

- `0xab02b0–0xab02f8` (target lines 5750–5777) loads TextTheme `field_33` and ColorScheme `field_a3`/fallback; the label now explicitly uses `bodySmall` with `onSurfaceVariant`.
- `0xab0340–0xab0360` loads TextTheme `field_1f` plus `FontWeight@bf2fc1`; the plan name remains `titleLarge` but now uses w800.
- `0xab0570–0xab0580` places `SizedBox@c09d51` (height 18) after the header, then the remaining-time tile. `0xab05b8–0xab0674` appends the reset gap/tile only when reset day is non-null and constructs a `Column`, not a `Wrap`. The implementation uses direct children of the existing summary Column, a header gap of 18 and a conditional reset gap of 10; it does not invent an extra nested layout layer. Null/zero/negative reset-day semantics and the existing ` 天后` formatting are unchanged.
- `0xab0530–0xab053c` selects `IconData@becd61`; `objs.txt:3232–3236` gives codepoint `0xf02c`. Cached icons source maps it to `event_available_outlined`, now used for remaining time.
- `_InfoTile::build` at `0xab0e38–0xab0ee8` explicitly themes the icon and `bodyMedium` label with the same on-surface-variant role. `0xab0f20–0xab0f40` applies w800 to the `bodyMedium` value; `0xab0f80–0xab0fa4` supplies the 10px icon-label gap and the existing Spacer. `0xab0fe8–0xab0ff0` uses `MainAxisSize@c0f181`; `objs.txt:52338–52343` identifies it as `max`. These contracts are now reflected in each info row.

TextTheme field interpretation is supported by both the original TextTheme stores (`asm/flutter/src/material/text_theme.dart`, `0x502910–0x502978`) and the named typography entries in `objs.txt:34994–35296`: compressed AOT loads `field_f/1f/23/2f/33` correspond to dump slots `off_10/20/24/30/34` and the named `displaySmall/titleLarge/titleMedium/bodyMedium/bodySmall` styles. For the color role, original ColorScheme code resolves `MaterialDynamicColors.onSurfaceVariant` at `0x509018`, stores the resulting Color in the `-360` stack slot, and assigns that slot to `field_a3` at `0x509a94–0x509a9c`. Cached public `onSurfaceVariant` provides the same semantic fallback; no target ARGB palette is guessed or hard-coded.

### Traffic and alert hierarchy

- Traffic heading `0xab07d4–0xab07f4`: `titleMedium`, w800.
- Remaining traffic `0xab082c–0xab084c`: `displaySmall`, w900.
- Traffic child-list construction `0xab09d8–0xab0a08`: `SizedBox@c09bf1` = height 12 (`objs.txt:47432–47434`) between heading/value/progress/chips. Only the mismatched heading gap changed, from 8 to 12; existing 12px gaps and 12/8 chip-wrap spacing remain.
- Alert heading `0xab1170–0xab11a0`: `titleMedium`, on-tertiary-container and w800.
- Renewal and traffic alert pre-gaps `0xab1394–0xab13a4` and `0xab1518–0xab1528`: `SizedBox@c09d31`, height 10 (`objs.txt:47498–47500`), now applied to both branches. Branch predicates/order, warning copy and the trailing 12px reset-action gap are preserved.
- Weight objects are explicit numeric evidence: `objs.txt:20917–20919` gives `bf2fc1 = 0x320 = 800`, while `:20913–20915` gives `bf2fb1 = 0x384 = 900`. `FontWeight.bold` (700) is not equivalent.

### Toolbar and loading predicate

- Toolbar gift icon: `0x88c560–0x88c568` (target lines 1092–1096) references `Icon@c07891`; `objs.txt:45942–45948` and `:2722–2726` resolve `IconData@bec261`, codepoint `0xef2d`, to `card_giftcard_outlined`. Only the toolbar's formerly filled gift icon changed; gift/logout/refresh order and callbacks remain intact.
- FutureBuilder: `0x88c7e8–0x88c808` compares with `ConnectionState@c0df21`, which `pp.txt` entry `[pp+0x2f9e0]` identifies as `done`, returning the centered spinner for every other state. Changed `== waiting` to `!= done`. This is a confirmed predicate difference; `active` is not claimed to be a normal FutureBuilder lifecycle state or a demonstrated ordinary-flow failure.

## Authored offline widget regressions — not yet executed

The new file registers **15 widget cases** (including parameterized variants), all using the real public `DickServiceMinePage` and its existing caller-owned `api` seam. It does not read source strings or load the app database. A completer-controlled API records subscriptions/tokens; its Dio client uses a rejecting adapter and a reserved `.invalid` origin so accidental transport cannot contact the service, and each case requires zero adapter requests. SharedPreferences are mocked, the global preferences completer is restored after each case, and the widget/API are disposed by the harness.

Coverage authored:

1. Toolbar tooltip/icon/action order and enabled controls during a real pending load; pending→success transition.
2. Summary label/name roles, info-row styles, full width, Spacer, actual vertical geometry, padding and no summary Wrap in light and dark themes; dark also uses a 320px-wide viewport.
3. Optional reset rows for null, zero and negative values; ordinary no-alert plans have three cards.
4. All four filled-card rendered defaults, body/card/action order, traffic typography/gaps/progress/formatted values and compact chips; both alert branches, heading style and reset-action alignment.
5. Renewal-only and traffic-only branches and their 10px gaps, including the real 10% traffic warning boundary.
6. The real mounted FutureBuilder callback returns the spinner for none/waiting/active snapshots, including stale data/error. Those synthetic snapshots exercise the predicate rather than claiming FutureBuilder naturally emits all of them.
7. Initial/toolbar/retry/onRefresh failure handling and recovery, unchanged error styling and scroll physics, and refresh-future resolution after failure.
8. A real pull gesture on short non-scrolling error content.
9. Late initial and pending-refresh failures after disposal remain observed without closing the injected caller-owned client.
10. Missing reset-price guard; two-stage reset confirmation cancellation; logout confirmation cancellation. Confirmed reset/logout effects and payment/navigation success paths are deliberately not exercised, avoiding database/native resources and scope expansion.

Ordinary fixtures use perpetual expiry for deterministic presentation. A test-only `DickServiceSubscribe` subclass overrides only renewal-warning/time text because the model exposes no clock seam; renewal rendering is covered without pretending to validate clock arithmetic or changing models. Cache writes still run against mocked preferences, but this suite is not a new exhaustive cache/security contract test.

## Actual verification and pending parent work

**Passed in this worker:**

```sh
cd /root/.openclaw/workspace/work/flclash-diff/fork
/opt/flutter/bin/cache/dart-sdk/bin/dart format \
  lib/pages/dick_service/mine.dart \
  test/pages/dick_service_mine_presentation_test.dart
/opt/flutter/bin/cache/dart-sdk/bin/dart format --output=none --set-exit-if-changed \
  lib/pages/dick_service/mine.dart \
  test/pages/dick_service_mine_presentation_test.dart
/opt/flutter/bin/cache/dart-sdk/bin/dart analyze \
  lib/pages/dick_service/mine.dart \
  test/pages/dick_service_mine_presentation_test.dart
git diff --check -- lib/pages/dick_service/mine.dart
```

The scoped analyzer reported **No issues found**. Final check output, worker patch whitespace checks, hashes and source-preservation assertions are saved under the assigned scratch directory. Dart analysis does not execute these widgets, and this was not a whole-repository analysis.

**Not run:** Flutter tests, because no parent lease confirming both native hooks disabled and exclusive Flutter access was received. The worker did not change hook/pubspec state or start a competing build. Exact focused command ready for the parent's serialized hook-off window:

```sh
cd /root/.openclaw/workspace/work/flclash-diff/fork
/opt/flutter/bin/flutter test --no-pub --concurrency=1 --reporter expanded \
  test/pages/dick_service_mine_presentation_test.dart
```

**Parent integration issue identified, not edited:** `test/pages/dick_service_post_login_test.dart:671,695` still expects `FontWeight.bold` for Mine's plan name and info value. Those two older assertions conflict with independently confirmed w800 evidence and the restored source. The parent should reconcile them under separate write authority before claiming broader regression success. Other `FontWeight.bold` expectations in that file belong to other pages and should not be blanket-replaced. The parent can then additionally run the existing post-login and logout-contract suites in its validation window.

## Limits and handoff

The original artifacts were used strictly as static text/object evidence; no target APK/ELF/JS was run. No golden screen, target font rasterization, full app theme/palette equivalence, navigation success, account/payment backend compatibility, Android runtime, APK/signing or 100% restoration was established. Framework slots/defaults were mapped to existing public APIs, not used to justify unrelated radius/theme/copy redesigns. The authored widgets still require parent execution/review; any runtime harness problem must be reported and corrected rather than counted as a pass.

Review artifacts: `worker-only-mine.diff`, `worker-only.patch`, baseline snapshots, numbered static excerpts/supplement, `preserved-source-spans.json`, validation logs, `validation-status.json`, `final-sha256.txt`, and `artifact-sha256.txt` in `verification/restore-workers-direct-20261025/mine-presentation/`.
