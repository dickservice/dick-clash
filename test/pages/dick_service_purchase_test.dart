import 'dart:async';

import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import 'package:fl_clash/features/form/form_row.dart';
import 'package:fl_clash/common/dick_service_profile.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/pages/dick_service/shop.dart';
import 'package:fl_clash/pages/dick_service/_common.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/ui/icons/app_glyphs.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

// In-memory API double: never creates a network request or payment WebView.
class _Api extends DickServiceApi {
  final calls = <String>[];
  Completer<DickServiceOrder>? pendingOrder;
  bool withoutPrices = false;
  List<DickServiceUserOrder>? recoveryOrders;
  @override
  Future<List<DickServicePlan>> fetchPlans() async => [
    DickServicePlan.fromJson({
      'id': 7,
      'name': 'Fixture plan',
      if (!withoutPrices) 'month_price': 1000,
    }),
  ];
  @override
  Future<AuthSession> login(String email, String password) async {
    calls.add('login:$email:$password');
    return const AuthSession(token: 'fixture-auth');
  }

  @override
  Future<DickServiceOrder> createOrder(
    String token,
    String period,
    int planId, {
    String? couponCode,
  }) {
    calls.add('order:$token:$period:$planId:$couponCode');
    if (recoveryOrders != null) {
      return Future.value(DickServiceOrder.fromJson({'trade_no': ''}));
    }
    return pendingOrder?.future ??
        Future.error(Exception('fixture order stopped'));
  }

  @override
  Future<List<DickServiceUserOrder>> fetchOrders(String token) async {
    calls.add('recover:$token');
    return recoveryOrders!;
  }

  @override
  Future<DickServiceCheckout> checkoutOrder(
    String token,
    String tradeNo,
    int method,
  ) async {
    calls.add('checkout:$token:$tradeNo:$method');
    throw Exception('fixture checkout stopped');
  }
}

void main() {
  late _Api api;
  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.sharedPreferencesCompleter.future;
    prefs = await SharedPreferences.getInstance();
    preferences.sharedPreferencesCompleter = Completer()..complete(prefs);
    api = _Api();
  });
  tearDown(() => api.dio.close());

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      TestApp(
        locale: const Locale('zh'),
        wrapInProviderScope: true,
        child: DickServiceShopPage(api: api),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('创建订单并打开支付'));
    await settle(tester);
    // Modal construction occurs during the first animation pumps; its auth
    // lookup crosses the real setUp zone and needs a second async drain.
    await settle(tester);
  }

  Finder submit() => find.widgetWithText(FilledButton, '创建订单并打开支付').last;

  for (final method in [1, 3, 4]) {
    testWidgets('payment channel $method uses its website method ID', (
      tester,
    ) async {
      await prefs.setString(kDickServiceAuthDataKey, 'saved-auth');
      api.recoveryOrders = [
        DickServiceUserOrder.fromJson({
          'trade_no': 'fixture-channel',
          'plan_name': 'Fixture plan',
          'status': 0,
        }),
      ];
      await open(tester);
      final picker = tester.widget<DickServicePicker<int>>(
        find.byType(DickServicePicker<int>),
      );
      expect(picker.items.map((item) => item.value), [1, 3, 4]);
      expect(picker.items.map((item) => item.child.data), [
        '支付通道1',
        '备用支付通道',
        'usdt',
      ]);
      picker.onChanged!(method);
      await tester.pumpAndSettle();
      await tester.tap(submit());
      await settle(tester);
      expect(api.calls.last, 'checkout:saved-auth:fixture-channel:$method');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('plan without prices keeps the AOT purchase action enabled', (
    tester,
  ) async {
    api.withoutPrices = true;
    await tester.pumpWidget(
      TestApp(
        locale: const Locale('zh'),
        wrapInProviderScope: true,
        child: DickServiceShopPage(api: api),
      ),
    );
    await settle(tester);
    final button = find.widgetWithText(FilledButton, '创建订单并打开支付');
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    expect(api.calls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saved authorization hides first-purchase credential controls', (
    tester,
  ) async {
    await prefs.setString(kDickServiceAuthDataKey, 'saved-auth');
    await open(tester);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.widgetWithText(FormRow, '优惠码（可选）'), findsOneWidget);
    await tester.tap(submit());
    await settle(tester);
    expect(api.calls, ['order:saved-auth:month_price:7:null']);
    expect(find.text('fixture order stopped'), findsOneWidget);
  });

  testWidgets('purchase inputs match AOT labels and autofill behavior', (
    tester,
  ) async {
    await open(tester);
    final fields = tester
        .widgetList<TextField>(find.byType(TextField))
        .toList();
    expect(fields, hasLength(3));
    final account = fields[0];
    final password = fields[1];
    final coupon = fields[2];
    final selectedSummaryFinder = find.textContaining('当前选择：');
    final selectedSummary = tester.widget<Text>(selectedSummaryFinder);
    final sheetTheme = Theme.of(tester.element(selectedSummaryFinder));
    expect(
      selectedSummary.style,
      AppTextStyle.subheadline
          .of(tester.element(find.byType(Scaffold).last), emphasized: true)
          .copyWith(color: sheetTheme.colorScheme.primary),
    );
    expect(find.widgetWithText(FormRow, '官网账号邮箱'), findsOneWidget);
    expect(find.widgetWithText(FormRow, '官网密码'), findsOneWidget);
    expect(find.widgetWithText(FormRow, '优惠码（可选）'), findsOneWidget);
    expect(account.decoration?.prefixIcon, isA<GlyphIcon>());
    expect(
      (account.decoration?.prefixIcon as GlyphIcon).glyph,
      AppGlyphs.account,
    );
    expect(
      (password.decoration?.prefixIcon as GlyphIcon).glyph,
      AppGlyphs.lock,
    );
    expect(account.keyboardType, TextInputType.emailAddress);
    expect(account.autofillHints, [
      AutofillHints.username,
      AutofillHints.email,
    ]);
    expect(password.keyboardType, TextInputType.text);
    expect(password.autofillHints, [AutofillHints.password]);
    expect(coupon.decoration?.hintText, isEmpty);
    expect((coupon.decoration?.prefixIcon as GlyphIcon).glyph, AppGlyphs.key);
    expect(coupon.obscureText, isFalse);
    expect(coupon.textAlign, TextAlign.start);
  });

  testWidgets(
    'first purchase validates credentials and saves login before ordering',
    (tester) async {
      await open(tester);
      await tester.tap(submit());
      await settle(tester);
      expect(api.calls, isEmpty);
      expect(find.textContaining('请输入官网账号和密码'), findsOneWidget);
      expect(find.textContaining('Bad state:'), findsNothing);
      final fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .toList();
      await tester.enterText(
        find.byWidget(fields[0]),
        '  fixture@example.invalid  ',
      );
      await tester.enterText(find.byWidget(fields[1]), 'fixture-password');
      await tester.enterText(find.byWidget(fields[2]), '  fixture-coupon  ');
      await tester.tap(submit());
      await settle(tester);
      expect(api.calls, [
        'login:fixture@example.invalid:fixture-password',
        'order:fixture-auth:month_price:7:fixture-coupon',
      ]);
      expect(prefs.getString(kDickServiceAuthDataKey), 'fixture-auth');
    },
  );

  testWidgets('recovery prefers matching plan with absent period', (
    tester,
  ) async {
    await prefs.setString(kDickServiceAuthDataKey, 'saved-auth');
    api.recoveryOrders = [
      DickServiceUserOrder.fromJson({
        'trade_no': 'broad',
        'plan_name': 'Other',
        'status': 0,
      }),
      DickServiceUserOrder.fromJson({
        'trade_no': ' preferred ',
        'plan_name': 'Fixture plan',
        'status': 0,
      }),
    ];
    await open(tester);
    await tester.tap(submit());
    await settle(tester);
    expect(api.calls.last, 'checkout:saved-auth: preferred :1');
    expect(find.text('fixture checkout stopped'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('recovery falls back to first nonempty unpaid order', (
    tester,
  ) async {
    await prefs.setString(kDickServiceAuthDataKey, 'saved-auth');
    api.recoveryOrders = [
      DickServiceUserOrder.fromJson({'trade_no': 'paid', 'status': 1}),
      DickServiceUserOrder.fromJson({'trade_no': '', 'status': 0}),
      DickServiceUserOrder.fromJson({
        'trade_no': 'broad',
        'period': 'year_price',
        'status': 0,
      }),
    ];
    await open(tester);
    await tester.tap(submit());
    await settle(tester);
    expect(api.calls.last, 'checkout:saved-auth:broad:1');
    expect(find.text('fixture checkout stopped'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pending order disables submit and sheet disposal is safe', (
    tester,
  ) async {
    await prefs.setString(kDickServiceAuthDataKey, 'saved-auth');
    api.pendingOrder = Completer();
    await open(tester);
    await tester.tap(submit());
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
    expect(api.calls.length, 1);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '正在创建订单...'))
          .onPressed,
      isNull,
    );
    await tester.pumpWidget(const SizedBox());
    api.pendingOrder!.completeError(Exception('fixture cancelled'));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });
}
