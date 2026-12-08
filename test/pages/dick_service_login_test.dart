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
import 'package:flutter/widgets.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/ui/icons/app_glyphs.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_profiles.dart';

import '../helpers/test_app.dart';

class _Api extends DickServiceApi {
  final subscribe = Completer<DickServiceSubscribe>();
  int logins = 0;
  int subscribeCalls = 0;
  final fetching = Completer<void>();
  Exception? loginError;
  Object? subscribeError;
  DickServiceSubscribe? subscribeResult;

  @override
  Future<AuthSession> login(String email, String password) async {
    logins++;
    if (loginError case final error?) throw error;
    return const AuthSession(token: 'test-token');
  }

  @override
  Future<DickServiceSubscribe> fetchSubscribe(String token) {
    subscribeCalls++;
    if (!fetching.isCompleted) fetching.complete();
    if (subscribeError case final error?) return Future.error(error);
    if (subscribeResult case final result?) return Future.value(result);
    return subscribe.future;
  }
}

class _ProfilesAction extends ProfilesAction {
  int imports = 0;

  @override
  void build() {}

  @override
  Future<void> addDickServiceBoundProfile() async {
    imports++;
  }
}

void main() {
  late SharedPreferences prefs;
  late _Api api;
  late _ProfilesAction profilesAction;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.sharedPreferencesCompleter.future;
    prefs = await SharedPreferences.getInstance();
    preferences.sharedPreferencesCompleter = Completer()..complete(prefs);
    api = _Api();
    profilesAction = _ProfilesAction();
  });

  tearDown(() => api.dio.close());

  Future<void> mountLogin(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [profilesActionProvider.overrideWith(() => profilesAction)],
        child: TestApp(child: DickServiceLoginPage(api: api)),
      ),
    );
    await tester.enterText(find.byType(TextField).at(0), 'test@example.com');
    await tester.enterText(find.byType(TextField).at(1), 'password');
  }

  testWidgets('login fields expose the AOT autofill hints', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [profilesActionProvider.overrideWith(() => profilesAction)],
        child: TestApp(child: DickServiceLoginPage(api: api)),
      ),
    );
    final fields = tester
        .widgetList<TextField>(find.byType(TextField))
        .toList();
    expect(fields, hasLength(2));
    expect(fields[0].keyboardType, TextInputType.text);
    expect(fields[0].autofillHints, ['username', 'email']);
    expect(fields[1].keyboardType, TextInputType.text);
    expect(fields[1].autofillHints, ['password']);
    final emailDecoration = fields[0].decoration!;
    expect(emailDecoration.hintText, '邮箱');
    expect(emailDecoration.prefixIcon, isA<GlyphIcon>());
    expect((emailDecoration.prefixIcon! as GlyphIcon).glyph, AppGlyphs.account);
    final passwordDecoration = fields[1].decoration!;
    expect(passwordDecoration.hintText, '密码');
    expect(passwordDecoration.prefixIcon, isA<GlyphIcon>());
    expect((passwordDecoration.prefixIcon! as GlyphIcon).glyph, AppGlyphs.lock);
  });

  testWidgets('login page shows the AOT Dick Service brand header', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [profilesActionProvider.overrideWith(() => profilesAction)],
        child: TestApp(child: DickServiceLoginPage(api: api)),
      ),
    );
    expect(find.text('安全连接你的全球网络'), findsOneWidget);
    final brandIcon = findGlyph(AppGlyphs.nodeGroup);
    expect(brandIcon, findsOneWidget);
    expect(tester.widget<GlyphIcon>(brandIcon).size, 38);
    expect(
      find.ancestor(of: brandIcon, matching: find.byType(Container)),
      findsWidgets,
    );
  });

  testWidgets('expired plan persists auth and does not block profile import', (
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
    expect(find.text('您的套餐已到期，请先续费后再使用'), findsNothing);
    expect(profilesAction.imports, 1);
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

  testWidgets('login submit shows the AOT busy progress icon', (tester) async {
    await mountLogin(tester);
    await tester.tap(find.text('登录并导入订阅'));
    await tester.pump();
    expect(find.text('正在导入...'), findsOneWidget);
    final button = find.widgetWithText(FilledButton, '正在导入...');
    final progress = find.descendant(
      of: button,
      matching: find.byType(ActivityIndicator),
    );
    expect(progress, findsOneWidget);
    final spinnerBox = find.ancestor(
      of: progress,
      matching: find.byType(SizedBox),
    );
    expect(spinnerBox, findsOneWidget);
    expect(tester.widget<SizedBox>(spinnerBox).width, 18);
    expect(tester.widget<SizedBox>(spinnerBox).height, 18);
    expect(api.logins, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    api.subscribe.complete(DickServiceSubscribe.fromJson({'plan_id': 1}));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('bootstrap does not fetch account status', (tester) async {
    api.subscribeError = Exception('offline');
    await prefs.setString(kDickServiceAuthDataKey, 'test-token');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [profilesProvider.overrideWith(() => TestProfiles([]))],
        child: HostApp(
          builder: (context, child) => wrapAppScopes(context, child!),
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
    expect(api.fetching.isCompleted, isFalse);

    await tester.pumpAndSettle();
    expect(find.byType(DickServiceLoginPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Finder findGlyph(Glyph glyph) => find.byWidgetPredicate(
  (widget) => widget is GlyphIcon && widget.glyph == glyph,
);
