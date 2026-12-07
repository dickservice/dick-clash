import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import 'package:fl_clash/features/form/form_row.dart';
import 'package:fl_clash/common/dick_service_profile.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/pages/dick_service/shop.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fl_clash/pages/dick_service/_common.dart';
import 'package:flutter/widgets.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/ui/icons/app_glyphs.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

const _guidance = '首次购买需要登录官网账号；登录成功后会保存授权，后续购买不再弹账号密码。';

class _NoNetworkAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    throw StateError('Unexpected transport request in purchase-sheet test');
  }

  @override
  void close({bool force = false}) {}
}

class _OfflineApi extends DickServiceApi {
  _OfflineApi(_NoNetworkAdapter adapter)
    : super(
        dio: Dio(BaseOptions(baseUrl: 'https://purchase-sheet.invalid'))
          ..httpClientAdapter = adapter,
      );

  final logins = <Completer<AuthSession>>[];
  final orders = <Completer<DickServiceOrder>>[];
  final loginCalls = <({String email, String password})>[];
  final orderCalls =
      <({String token, String period, int planId, String? coupon})>[];
  final unexpectedCalls = <String>[];

  @override
  Future<List<DickServicePlan>> fetchPlans() async => [
    DickServicePlan.fromJson({
      'id': 7,
      'name': 'Offline purchase plan',
      'month_price': 1000,
      'quarter_price': 2500,
    }),
  ];

  @override
  Future<AuthSession> login(String email, String password) {
    loginCalls.add((email: email, password: password));
    final request = Completer<AuthSession>();
    logins.add(request);
    return request.future;
  }

  @override
  Future<DickServiceOrder> createOrder(
    String token,
    String period,
    int planId, {
    String? couponCode,
  }) {
    orderCalls.add((
      token: token,
      period: period,
      planId: planId,
      coupon: couponCode,
    ));
    final request = Completer<DickServiceOrder>();
    orders.add(request);
    return request.future;
  }

  @override
  Future<List<DickServiceUserOrder>> fetchOrders(String token) async {
    unexpectedCalls.add('history');
    throw StateError('Order history must not run in purchase-sheet test');
  }

  @override
  Future<DickServiceCheckout> checkoutOrder(
    String token,
    String tradeNo,
    int method,
  ) async {
    unexpectedCalls.add('checkout');
    throw StateError('Checkout must not run in purchase-sheet test');
  }
}

Finder _field(String label) => find.descendant(
  of: find.widgetWithText(FormRow, label),
  matching: find.byType(TextField),
);

Finder _sheetScroll() => find.ancestor(
  of: find.textContaining('当前选择：', skipOffstage: false),
  matching: find.byType(SingleChildScrollView),
);

Finder _submit() => find.descendant(
  of: _sheetScroll(),
  matching: find.byType(FilledButton, skipOffstage: false),
);

Column _sheetColumn(WidgetTester tester) =>
    tester.widget<SingleChildScrollView>(_sheetScroll()).child! as Column;

Future<void> _drain(WidgetTester tester) async {
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  });
  await tester.pump();
}

Future<void> _open(
  WidgetTester tester,
  _OfflineApi api, {
  double bottomInset = 0,
}) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  tester.view.viewInsets = FakeViewPadding(bottom: bottomInset);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);
  await tester.pumpWidget(
    ProviderScope(
      child: HostApp(
        builder: (context, child) => wrapAppScopes(context, child!),
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff256b52))
              .copyWith(
                primary: const Color(0xff12653f),
                error: const Color(0xffae1724),
                onSurfaceVariant: const Color(0xff594465),
                outline: const Color(0xff95821f),
              ),
        ),
        home: DickServiceShopPage(api: api),
      ),
    ),
  );
  await _drain(tester);
  await tester.pumpAndSettle();
  await tester.tap(find.text('创建订单并打开支付'));
  await tester.pumpAndSettle();
  await _drain(tester);
  await tester.pumpAndSettle();
  expect(_sheetScroll(), findsOneWidget);
}

Future<void> _fillCredentials(WidgetTester tester) async {
  await tester.enterText(_field('官网账号邮箱'), '  fixture@example.invalid  ');
  await tester.enterText(_field('官网密码'), 'fixture-password');
  await tester.enterText(_field('优惠码（可选）'), '  fixture-coupon  ');
}

void _expectBusy(
  WidgetTester tester, {
  required bool busy,
  int fieldCount = 3,
}) {
  final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
  expect(fields, hasLength(fieldCount));
  expect(fields.map((field) => field.enabled), everyElement(!busy));
  for (final field in fields) {
    final editable = tester.widget<EditableText>(
      find.descendant(
        of: find.byWidget(field),
        matching: find.byType(EditableText),
      ),
    );
    expect(editable.readOnly, busy);
    expect(editable.focusNode.canRequestFocus, !busy);
  }
  expect(
    tester
        .widget<DickServicePicker<DickServicePriceOption>>(
          find.byType(DickServicePicker<DickServicePriceOption>),
        )
        .onChanged,
    busy ? isNull : isNotNull,
  );
  expect(
    tester
        .widget<DickServicePicker<int>>(find.byType(DickServicePicker<int>))
        .onChanged,
    busy ? isNull : isNotNull,
  );
  expect(
    tester.widget<FilledButton>(_submit()).onPressed,
    busy ? isNull : isNotNull,
  );
  expect(
    find.descendant(
      of: _submit(),
      matching: find.text(busy ? '正在创建订单...' : '创建订单并打开支付'),
    ),
    findsOneWidget,
  );
  final spinner = find.descendant(
    of: _submit(),
    matching: find.byType(ActivityIndicator),
  );
  final submitGlyph = find.descendant(
    of: _submit(),
    matching: findGlyph(AppGlyphs.exchanges),
  );
  expect(spinner, busy ? findsOneWidget : findsNothing);
  expect(submitGlyph, busy ? findsNothing : findsOneWidget);
  if (busy) {
    expect(tester.widget<ActivityIndicator>(spinner).size, 18);
    final box = tester
        .element(spinner)
        .findAncestorWidgetOfExactType<SizedBox>()!;
    expect(box.width, 18);
    expect(box.height, 18);
    expect(tester.getSize(spinner), const Size(18, 18));
  }
}

void _expectError(WidgetTester tester, String message) {
  final error = find.text(message);
  expect(error, findsOneWidget);
  expect(
    tester.widget<Text>(error).style?.color,
    Theme.of(tester.element(error)).colorScheme.error,
  );
  final children = _sheetColumn(tester).children;
  final index = children.indexWhere(
    (child) => child is Text && child.data == message,
  );
  expect(index, greaterThan(0));
  expect((children[index - 1] as SizedBox).height, 12);
  expect((children[index + 1] as SizedBox).height, 20);
}

void main() {
  late _NoNetworkAdapter adapter;
  late _OfflineApi api;
  late SharedPreferences prefs;
  late Completer<SharedPreferences?> oldPreferences;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.sharedPreferencesCompleter.future;
  });

  setUp(() async {
    oldPreferences = preferences.sharedPreferencesCompleter;
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    preferences.sharedPreferencesCompleter = Completer<SharedPreferences?>()
      ..complete(prefs);
    adapter = _NoNetworkAdapter();
    api = _OfflineApi(adapter);
  });

  tearDown(() {
    preferences.sharedPreferencesCompleter = oldPreferences;
    api.dio.close(force: true);
    expect(adapter.requests, isEmpty);
    expect(api.unexpectedCalls, isEmpty);
  });

  testWidgets(
    'login and order gates lock three fields and preserve coupon',
    (tester) async {
      await _open(tester, api);
      await _fillCredentials(tester);
      final coupon = tester.widget<TextField>(_field('优惠码（可选）')).controller!;
      _expectBusy(tester, busy: false);
      await tester.tap(_submit());
      await _drain(tester);
      expect(api.loginCalls, [
        (email: 'fixture@example.invalid', password: 'fixture-password'),
      ]);
      expect(api.orderCalls, isEmpty);
      _expectBusy(tester, busy: true);

      await tester.tap(_field('优惠码（可选）'), warnIfMissed: false);
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isFalse);
      tester.testTextInput.enterText('changed-during-login');
      await tester.pump();
      expect(coupon.text, '  fixture-coupon  ');
      expect(api.orderCalls, isEmpty);

      api.logins.single.complete(const AuthSession(token: 'offline-auth'));
      await _drain(tester);
      expect(prefs.getString(kDickServiceAuthDataKey), 'offline-auth');
      expect(api.orderCalls, [
        (
          token: 'offline-auth',
          period: 'month_price',
          planId: 7,
          coupon: 'fixture-coupon',
        ),
      ]);
      _expectBusy(tester, busy: true);
      await tester.tap(_submit(), warnIfMissed: false);
      await _drain(tester);
      expect(api.logins, hasLength(1));
      expect(api.orders, hasLength(1));

      api.orders.single.completeError(Exception('offline order failed'));
      await _drain(tester);
      await tester.pumpAndSettle();
      _expectBusy(tester, busy: false);
      _expectError(tester, 'offline order failed');
      await tester.enterText(_field('优惠码（可选）'), 'editable-after-failure');
      expect(coupon.text, 'editable-after-failure');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('login failure resets controls and retry clears inline error', (
    tester,
  ) async {
    await _open(tester, api);
    await _fillCredentials(tester);
    await tester.tap(_submit());
    await _drain(tester);
    _expectBusy(tester, busy: true);
    api.logins.single.completeError(Exception('offline login failed'));
    await _drain(tester);
    await tester.pumpAndSettle();
    _expectBusy(tester, busy: false);
    _expectError(tester, 'offline login failed');
    expect(api.orders, isEmpty);
    expect(prefs.getString(kDickServiceAuthDataKey), isNull);

    await tester.enterText(_field('官网密码'), 'retry-password');
    await tester.tap(_submit());
    await _drain(tester);
    _expectBusy(tester, busy: true);
    expect(find.text('offline login failed'), findsNothing);
    expect(api.loginCalls.last.password, 'retry-password');
    expect(api.logins, hasLength(2));
    api.logins.last.completeError(Exception('offline retry stopped'));
    await _drain(tester);
    await tester.pumpAndSettle();
    _expectBusy(tester, busy: false);
    _expectError(tester, 'offline retry stopped');
    expect(api.orders, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'saved authorization locks coupon until order failure resets it',
    (tester) async {
      await prefs.setString(kDickServiceAuthDataKey, 'saved-offline-auth');
      await _open(tester, api);
      expect(find.text(_guidance), findsNothing);
      _expectBusy(tester, busy: false, fieldCount: 1);
      await tester.enterText(_field('优惠码（可选）'), ' saved-coupon ');
      await tester.tap(_submit());
      await _drain(tester);
      _expectBusy(tester, busy: true, fieldCount: 1);
      expect(api.logins, isEmpty);
      expect(api.orderCalls.single, (
        token: 'saved-offline-auth',
        period: 'month_price',
        planId: 7,
        coupon: 'saved-coupon',
      ));
      api.orders.single.completeError(Exception('saved order failed'));
      await _drain(tester);
      await tester.pumpAndSettle();
      _expectBusy(tester, busy: false, fieldCount: 1);
      _expectError(tester, 'saved order failed');
      expect(prefs.getString(kDickServiceAuthDataKey), 'saved-offline-auth');
      expect(tester.takeException(), isNull);
    },
  );

  for (final bottomInset in [0.0, 88.0]) {
    testWidgets('AOT purchase styling and spacing with inset $bottomInset', (
      tester,
    ) async {
      await _open(tester, api, bottomInset: bottomInset);
      final column = _sheetColumn(tester);
      final heading = column.children.first as Text;
      final summaryFinder = find.text('当前选择：月付 · ¥10');
      final summary = tester.widget<Text>(summaryFinder);
      final theme = Theme.of(tester.element(summaryFinder));
      expect(
        heading.style,
        AppTextStyle.title2.of(
          tester.element(find.byType(Scaffold).last),
          emphasized: true,
        ),
      );
      expect(
        summary.style,
        AppTextStyle.subheadline
            .of(tester.element(find.byType(Scaffold).last), emphasized: true)
            .copyWith(color: theme.colorScheme.primary),
      );
      expect(
        tester.widget<Text>(find.text(_guidance)).style,
        AppTextStyle.footnote
            .of(tester.element(find.byType(Scaffold).last))
            .copyWith(color: theme.colorScheme.onSurfaceVariant),
      );
      expect(column.mainAxisSize, MainAxisSize.min);
      expect(column.crossAxisAlignment, CrossAxisAlignment.stretch);
      expect(
        column.children.whereType<SizedBox>().map((gap) => gap.height).toList(),
        [8, 16, 12, 12, 12, 12, 12, 20],
      );
      final padding = tester
          .element(_sheetScroll())
          .findAncestorWidgetOfExactType<Padding>()!;
      // FormSheetRoute applies the keyboard inset outside the sheet and
      // removes it from the sheet's MediaQuery.
      expect(padding.padding, const EdgeInsets.fromLTRB(20, 0, 20, 20));
      expect(
        tester.getSize(find.byWidget(heading)).width,
        tester.getSize(_sheetScroll()).width,
      );
      expect(
        tester.getSize(summaryFinder).width,
        tester.getSize(_sheetScroll()).width,
      );
      expect(
        tester.getSize(_submit()).width,
        tester.getSize(_sheetScroll()).width,
      );
      _expectBusy(tester, busy: false);
      expect(api.loginCalls, isEmpty);
      expect(api.orderCalls, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'period menu uses a space but selected summary keeps middle dot',
    (tester) async {
      await _open(tester, api);
      final periodFinder = find.byType(
        DickServicePicker<DickServicePriceOption>,
      );
      final period = tester.widget<DickServicePicker<DickServicePriceOption>>(
        periodFinder,
      );
      expect(period.items.map((item) => item.child.data).toList(), [
        '月付 ¥10',
        '季付 ¥25',
      ]);
      await tester.tap(find.widgetWithText(OutlinedButton, '月付 ¥10'));
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsOneWidget);
      expect(find.text('季付 · ¥25'), findsNothing);
      final quarter = find.descendant(
        of: find.byType(PopupMenu),
        matching: find.text('季付 ¥25'),
      );
      await tester.tap(quarter);
      await tester.pumpAndSettle();
      expect(find.text('当前选择：季付 · ¥25'), findsOneWidget);
      expect(find.text('当前选择：季付 ¥25'), findsNothing);
      expect(api.loginCalls, isEmpty);
      expect(api.orderCalls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}

Finder findGlyph(Glyph glyph) => find.byWidgetPredicate(
  (widget) => widget is GlyphIcon && widget.glyph == glyph,
);
