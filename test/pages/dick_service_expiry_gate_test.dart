import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_expiry_cache.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import 'package:fl_clash/common/dick_service_profile.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/pages/dick_service/gates.dart';
import 'package:fl_clash/pages/dick_service/_common.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

class _Api extends DickServiceApi {
  int calls = 0;
  Exception? error;
  Completer<DickServiceSubscribe>? pending;

  @override
  Future<DickServiceSubscribe> fetchSubscribe(String token) async {
    calls++;
    if (error case final failure?) throw failure;
    if (pending case final response?) return response.future;
    return DickServiceSubscribe.fromJson({'plan_id': 1, 'expired_at': 0});
  }
}

void main() {
  late SharedPreferences prefs;
  late _Api api;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.sharedPreferencesCompleter.future;
    prefs = await SharedPreferences.getInstance();
    preferences.sharedPreferencesCompleter = Completer()..complete(prefs);
    api = _Api();
  });
  tearDown(() => api.dio.close());

  Future<void> cache({bool active = true}) async {
    await prefs.setString(kDickServiceAuthDataKey, 'fixture-token');
    await DickServiceExpiryCacheStore(prefs).saveSubscribe(
      DickServiceSubscribeCompat(
        hasActivePlan: active,
        expiredAtMs: 0,
        isExpired: !active,
      ),
    );
  }

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: HostApp(
          builder: (context, child) => wrapAppScopes(context, child!),
          home: DickServiceExpiryGate(
            api: api,
            child: const DickServiceScaffold(
              title: 'Fixture',
              body: Text('fixture-home'),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
  }

  testWidgets('fresh valid cache avoids network until forced resume', (
    tester,
  ) async {
    await cache();
    await mount(tester);
    expect(api.calls, 0);
    expect(find.text('套餐已到期'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(api.calls, 1);
    expect(find.text('套餐已到期'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('offline forced refresh retains valid signed cache', (
    tester,
  ) async {
    await cache();
    api.error = Exception('fixture-offline');
    await mount(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(api.calls, 1);
    expect(find.text('套餐已到期'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('tampered signed cache locks while offline', (tester) async {
    await cache();
    await prefs.setString(
      DickServiceExpiryCacheStore.kSubscribeCacheSignature,
      'tampered',
    );
    api.error = Exception('fixture-offline');
    await mount(tester);
    expect(find.text('套餐已到期'), findsOneWidget);
    expect(find.text('账号状态校验异常，请联网重新登录或续费后再使用'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('expired presentation latches until a no-auth reset', (
    tester,
  ) async {
    await cache(active: false);
    api.error = Exception('fixture-offline');
    await mount(tester);
    expect(find.text('您的套餐已到期，请续费以继续使用'), findsOneWidget);

    await prefs.setString(
      DickServiceExpiryCacheStore.kSubscribeCacheSignature,
      'tampered',
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    // AOT _showExpired ignores later messages while field_27 is true.
    expect(find.text('您的套餐已到期，请续费以继续使用'), findsOneWidget);
    expect(find.text('账号状态校验异常，请联网重新登录或续费后再使用'), findsNothing);

    await prefs.remove(kDickServiceAuthDataKey);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(find.text('套餐已到期'), findsNothing);

    await cache();
    await prefs.setString(
      DickServiceExpiryCacheStore.kSubscribeCacheSignature,
      'tampered',
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(find.text('账号状态校验异常，请联网重新登录或续费后再使用'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'periodic and resumed checks coalesce while a request is pending',
    (tester) async {
      await prefs.setString(kDickServiceAuthDataKey, 'fixture-token');
      api.pending = Completer<DickServiceSubscribe>();
      await mount(tester);
      expect(api.calls, 1);

      await tester.pump(const Duration(minutes: 30));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(api.calls, 1);

      api.pending!.completeError(Exception('fixture-offline'));
      api.pending = null;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(minutes: 30));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pumpAndSettle();
      expect(api.calls, 2);
      expect(find.text('套餐已到期'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('fresh expired cache skips normal but not forced refresh', (
    tester,
  ) async {
    await cache(active: false);
    api.error = Exception('fixture-offline');
    await mount(tester);
    expect(api.calls, 0);
    expect(find.text('您的套餐已到期，请续费以继续使用'), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(api.calls, 1);
    expect(find.text('您的套餐已到期，请续费以继续使用'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('stale expired cache refreshes during a normal check', (
    tester,
  ) async {
    await cache(active: false);
    final expiredAt = prefs.getInt(
      DickServiceExpiryCacheStore.kCachedExpiredAt,
    )!;
    final hasActivePlan = prefs.getBool(
      DickServiceExpiryCacheStore.kCachedHasActivePlan,
    )!;
    final planName = prefs.getString(
      DickServiceExpiryCacheStore.kCachedPlanName,
    )!;
    final lastSyncAt = DateTime.now()
        .subtract(const Duration(days: 2))
        .millisecondsSinceEpoch;
    final lastLocalCheckAt = prefs.getInt(
      DickServiceExpiryCacheStore.kLastLocalCheckAt,
    )!;
    await prefs.setInt(
      DickServiceExpiryCacheStore.kLastSubscribeSyncAt,
      lastSyncAt,
    );
    final signature = sha256
        .convert(
          utf8.encode(
            jsonEncode({
              'v': DickServiceExpiryCacheStore.kCacheVersion,
              'expired_at': expiredAt,
              'has_active_plan': hasActivePlan,
              'plan_name': planName,
              'last_sync_at': lastSyncAt,
              'last_local_check_at': lastLocalCheckAt,
              'client': DickServiceExpiryCacheStore.kCacheVersion,
            }),
          ),
        )
        .toString();
    await prefs.setString(
      DickServiceExpiryCacheStore.kSubscribeCacheSignature,
      signature,
    );
    api.error = Exception('fixture-offline');
    await mount(tester);
    expect(api.calls, 1);
    expect(find.text('您的套餐已到期，请续费以继续使用'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'dispose cancels periodic checks and tolerates pending completion',
    (tester) async {
      await prefs.setString(kDickServiceAuthDataKey, 'fixture-token');
      api.pending = Completer<DickServiceSubscribe>();
      await mount(tester);
      expect(api.calls, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      api.pending!.complete(DickServiceSubscribe.fromJson({'plan_id': 1}));
      await tester.pump();
      await tester.pump(const Duration(minutes: 31));
      expect(api.calls, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
