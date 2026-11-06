import 'dart:async';

import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_expiry_cache.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import 'package:fl_clash/common/dick_service_profile.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/pages/dick_service/login.dart';
import 'package:fl_clash/pages/dick_service/mine.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

const _savedToken = 'offline-saved-auth';
const _displayToken = 'offline-display-auth';
const _url = 'https://subscription.invalid/current.yaml';
const _oldUrl = 'https://subscription.invalid/old.yaml';
const _cacheKeys = [
  DickServiceExpiryCacheStore.kCachedExpiredAt,
  DickServiceExpiryCacheStore.kCachedHasActivePlan,
  DickServiceExpiryCacheStore.kCachedPlanName,
  DickServiceExpiryCacheStore.kLastSubscribeSyncAt,
  DickServiceExpiryCacheStore.kLastLocalCheckAt,
  DickServiceExpiryCacheStore.kSubscribeCacheSignature,
];

// Exercise the real inherited URL resolver, including its named-key/nested
// fallback, without Dio requests. Resolver fallback is NOT marker fallback.
class _Api extends DickServiceApi {
  final response = Completer<Map<String, dynamic>>();
  final resolverTokens = <String>[];
  final displayTokens = <String>[];

  @override
  Future<Map<String, dynamic>> getSubscribe(String token) {
    resolverTokens.add(token);
    return response.future;
  }

  @override
  Future<DickServiceSubscribe> fetchSubscribe(String token) async {
    displayTokens.add(token);
    return DickServiceSubscribe.fromJson({'plan_id': 0});
  }
}

// Deliberately isolate page orchestration from native core/file side effects.
// The existing flow test covers real ProfilesAction.deleteProfile separately.
class _Actions extends ProfilesAction {
  _Actions(this.beforeDelete);
  final void Function(int) beforeDelete;
  final deleted = <int>[];
  final release = Completer<void>();

  @override
  Future<void> deleteProfile(int id) async {
    beforeDelete(id);
    deleted.add(id);
    await release.future;
    await ref.read(profilesProvider.notifier).del(id);
  }
}

Profile _profile(int id, String url) =>
    Profile(id: id, url: url, autoUpdateDuration: const Duration(days: 1));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Initialize the singleton outside a widget test's FakeAsync zone. Restoring
  // a future created in the first scenario would otherwise strand callbacks
  // in that scenario's already-disposed clock when the next scenario awaits it.
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.sharedPreferencesCompleter.future;
  });

  final scenarios =
      <
        ({
          String name,
          Map<String, dynamic>? data,
          bool fails,
          String? auth,
          List<int> removed,
        })
      >[
        (
          name: 'exact URL deletes both duplicates, not marker or near match',
          data: {'subscribe_url': _url},
          fails: false,
          auth: _savedToken,
          removed: [2, 4],
        ),
        (
          name: 'nested resolver fallback still deletes only its exact URL',
          data: {
            'nested': {'clash_url': _url},
          },
          fails: false,
          auth: _savedToken,
          removed: [2, 4],
        ),
        (
          name: 'rotated URL does not delete old URL or static marker',
          data: {'subscribe_url': 'https://subscription.invalid/rotated.yaml'},
          fails: false,
          auth: _savedToken,
          removed: [],
        ),
        (
          name: 'no URL retains every profile',
          data: {},
          fails: false,
          auth: _savedToken,
          removed: [],
        ),
        (
          name: 'resolver failure still clears session and retains profiles',
          data: null,
          fails: true,
          auth: _savedToken,
          removed: [],
        ),
        (
          name: 'missing saved auth does not resolve display token',
          data: null,
          fails: false,
          auth: null,
          removed: [],
        ),
        (
          name: 'empty saved auth does not resolve display token',
          data: null,
          fails: false,
          auth: '',
          removed: [],
        ),
        (
          name: 'marker is removable only when resolver returns that exact URL',
          data: {'subscribe_url': kDickServiceBoundSubscribeUrl},
          fails: false,
          auth: _savedToken,
          removed: [1],
        ),
      ];

  for (final scenario in scenarios) {
    testWidgets(scenario.name, (tester) async {
      SharedPreferences.setMockInitialValues({
        if (scenario.auth != null) kDickServiceAuthDataKey: scenario.auth!,
        'dick_service_last_account_alert': 'fixture alert',
        DickServiceExpiryCacheStore.kBootstrapDone: true,
        DickServiceExpiryCacheStore.kCachedExpiredAt: 4102444800,
        DickServiceExpiryCacheStore.kCachedHasActivePlan: true,
        DickServiceExpiryCacheStore.kCachedPlanName: 'fixture',
        DickServiceExpiryCacheStore.kLastSubscribeSyncAt: 1,
        DickServiceExpiryCacheStore.kLastLocalCheckAt: 1,
        DickServiceExpiryCacheStore.kSubscribeCacheSignature: 'fixture',
        DickServiceExpiryCacheStore.kExpiredLock: true,
      });
      final oldPreferences = preferences.sharedPreferencesCompleter;
      final prefs = (await tester.runAsync(SharedPreferences.getInstance))!;
      preferences.sharedPreferencesCompleter = Completer()..complete(prefs);
      final api = _Api();
      final profiles = [
        _profile(1, kDickServiceBoundSubscribeUrl),
        _profile(2, _url),
        _profile(3, _oldUrl),
        _profile(4, _url),
        _profile(5, '$_url?different=1'),
        _profile(6, ''),
      ];
      void expectCleared() {
        expect(prefs.containsKey(kDickServiceAuthDataKey), isFalse);
        expect(prefs.containsKey('dick_service_last_account_alert'), isFalse);
        expect(
          prefs.getBool(DickServiceExpiryCacheStore.kBootstrapDone),
          isFalse,
        );
        for (final key in _cacheKeys) {
          expect(prefs.containsKey(key), isFalse, reason: key);
        }
        expect(
          prefs.getBool(DickServiceExpiryCacheStore.kExpiredLock),
          isFalse,
        );
      }

      final actions = _Actions((_) {
        expectCleared();
        expect(
          find.byType(DickServiceLoginPage),
          findsNothing,
          reason: 'Navigation must wait for deletion completion',
        );
      });
      final container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles(profiles)),
          profilesActionProvider.overrideWith(() => actions),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        api.dio.close();
        preferences.sharedPreferencesCompleter = oldPreferences;
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TestApp(
            includeNavigatorKey: false,
            child: DickServiceMinePage(token: _displayToken, api: api),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.displayTokens, [_displayToken]);

      // Cancellation must be completely inert, even before a later confirm.
      await tester.tap(find.byTooltip('退出登录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(api.resolverTokens, isEmpty);
      expect(actions.deleted, isEmpty);
      expect(prefs.getBool(DickServiceExpiryCacheStore.kBootstrapDone), isTrue);
      expect(prefs.getString(kDickServiceAuthDataKey), scenario.auth);
      expect(container.read(profilesProvider), profiles);

      await tester.tap(find.byTooltip('退出登录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('退出'));
      await tester.pumpAndSettle();
      final resolves = scenario.auth != null && scenario.auth!.isNotEmpty;
      expect(api.resolverTokens, resolves ? [_savedToken] : <String>[]);
      if (resolves) {
        // While resolution is pending, no session or profile mutation occurs.
        expect(prefs.getString(kDickServiceAuthDataKey), scenario.auth);
        expect(
          prefs.getBool(DickServiceExpiryCacheStore.kBootstrapDone),
          isTrue,
        );
        expect(actions.deleted, isEmpty);
        expect(find.byType(DickServiceLoginPage), findsNothing);
        if (scenario.fails) {
          api.response.completeError(StateError('offline fixture failure'));
        } else {
          api.response.complete({'data': scenario.data});
        }
        await tester.pumpAndSettle();
      }
      expectCleared();
      if (scenario.removed.isNotEmpty) {
        expect(actions.deleted, [scenario.removed.first]);
        expect(container.read(profilesProvider), profiles);
        expect(find.byType(DickServiceLoginPage), findsNothing);
      }
      actions.release.complete();
      await tester.pumpAndSettle();
      expect(actions.deleted, scenario.removed);
      expect(
        container.read(profilesProvider).map((p) => p.id),
        profiles
            .where((p) => !scenario.removed.contains(p.id))
            .map((p) => p.id),
      );
      expect(find.byType(DickServiceLoginPage), findsOneWidget);
      expect(find.byType(DickServiceMinePage), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
