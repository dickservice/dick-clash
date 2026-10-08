import 'dart:async';

import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import 'package:fl_clash/common/dick_service_profile.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/pages/dick_service/gates.dart';
import 'package:fl_clash/pages/dick_service/login.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_profiles.dart';

class _Api extends DickServiceApi {
  final subscribe = Completer<DickServiceSubscribe>();
  int logins = 0;
  final fetching = Completer<void>();
  Exception? loginError;
  Object? subscribeError;

  @override
  Future<AuthSession> login(String email, String password) async {
    logins++;
    if (loginError case final error?) throw error;
    return const AuthSession(token: 'test-token');
  }

  @override
  Future<DickServiceSubscribe> fetchSubscribe(String token) {
    if (!fetching.isCompleted) fetching.complete();
    if (subscribeError case final error?) return Future.error(error);
    return subscribe.future;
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

  Future<void> mountLogin(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: DickServiceLoginPage(api: api)),
      ),
    );
    await tester.enterText(find.byType(TextField).at(0), 'test@example.com');
    await tester.enterText(find.byType(TextField).at(1), 'password');
  }

  testWidgets('no active plan persists auth but refuses profile import', (
    tester,
  ) async {
    await mountLogin(tester);
    await tester.tap(find.text('登录并导入订阅'));
    await tester.pump();
    api.subscribe.complete(DickServiceSubscribe.fromJson({'expired_at': 0}));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(find.text('您的套餐已到期，请先续费后再使用'), findsOneWidget);
    expect(prefs.getString(kDickServiceAuthDataKey), 'test-token');
    expect(tester.takeException(), isNull);
  });

  testWidgets('login error removes the original Exception prefix', (
    tester,
  ) async {
    api.loginError = Exception('server rejected login');
    await mountLogin(tester);
    await tester.tap(find.text('登录并导入订阅'));
    await tester.pumpAndSettle();
    expect(find.text('server rejected login'), findsOneWidget);
  });

  testWidgets('password submission logs in and busy guard suppresses repeats', (
    tester,
  ) async {
    await mountLogin(tester);
    final password = tester.widget<TextField>(find.byType(TextField).at(1));
    password.onSubmitted!('password');
    password.onSubmitted!('password');
    await tester.pump();
    expect(api.logins, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    api.subscribe.complete(DickServiceSubscribe.fromJson({'plan_id': 1}));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('bootstrap account refresh failure does not escape its future', (
    tester,
  ) async {
    api.subscribeError = Exception('offline');
    await prefs.setString(kDickServiceAuthDataKey, 'test-token');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [profilesProvider.overrideWith(() => TestProfiles([]))],
        child: MaterialApp(
          home: DickServiceBootstrapGate(
            api: api,
            child: const SizedBox.shrink(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pump();
    expect(api.fetching.isCompleted, isTrue);

    await tester.pumpAndSettle();
    expect(find.byType(DickServiceLoginPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
