import 'dart:async';

import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_expiry_cache.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import 'package:fl_clash/common/dick_service_profile.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/pages/dick_service/gates.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _Api extends DickServiceApi {
  int calls = 0;

  @override
  Future<DickServiceSubscribe> fetchSubscribe(String token) async {
    calls++;
    throw Exception('offline');
  }
}

void main() {
  testWidgets('expired cached plan never blocks, polls, or checks on resume', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await preferences.sharedPreferencesCompleter.future;
    final prefs = await SharedPreferences.getInstance();
    preferences.sharedPreferencesCompleter = Completer()..complete(prefs);
    await prefs.setBool(DickServiceExpiryCacheStore.kBootstrapDone, true);
    await prefs.setString(kDickServiceAuthDataKey, 'fixture-token');
    await DickServiceExpiryCacheStore(prefs).saveSubscribe(
      const DickServiceSubscribeCompat(
        hasActivePlan: false,
        expiredAtMs: 1,
        isExpired: true,
      ),
    );
    final api = _Api();
    addTearDown(api.dio.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [profilesProvider.overrideWith(() => TestProfiles([]))],
        child: TestApp(
          child: DickServiceBootstrapGate(
            api: api,
            child: const Text('fixture-home'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('fixture-home'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(minutes: 31));
    expect(find.text('fixture-home'), findsOneWidget);
    expect(find.text('套餐已到期'), findsNothing);
    expect(find.text('账号状态提醒'), findsNothing);
    expect(api.calls, 0);
    expect(tester.takeException(), isNull);
  });
}
