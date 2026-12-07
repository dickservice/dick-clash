import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'dart:async';

import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import 'package:fl_clash/common/dick_service_profile.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/pages/dick_service/payment_webview.dart';
import 'package:fl_clash/pages/dick_service/shop.dart';
import 'package:fl_clash/pages/dick_service/_common.dart';
import 'package:flutter/widgets.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Platform test double uses the existing transitive plugin interface; no fetch.
// ignore: depend_on_referenced_packages
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../helpers/test_app.dart';

class _Controller extends PlatformWebViewController {
  _Controller(super.params) : super.implementation();
  bool history = false;
  int backCalls = 0;
  int historyQueries = 0;
  int reloadCalls = 0;
  String? html;
  Uri? url;
  @override
  Future<void> setJavaScriptMode(JavaScriptMode mode) async {}
  @override
  Future<void> setPlatformNavigationDelegate(
    PlatformNavigationDelegate delegate,
  ) async {}
  @override
  Future<void> loadHtmlString(String value, {String? baseUrl}) async {
    html = value;
  }

  @override
  Future<void> loadRequest(LoadRequestParams params) async {
    url = params.uri;
  }

  @override
  Future<bool> canGoBack() async {
    historyQueries++;
    return history;
  }

  @override
  Future<void> goBack() async {
    backCalls++;
    history = false;
  }

  @override
  Future<void> reload() async {
    reloadCalls++;
  }
}

class _Delegate extends PlatformNavigationDelegate {
  _Delegate(super.params) : super.implementation();
  PageEventCallback? finished;
  NavigationRequestCallback? navigation;
  ProgressCallback? progress;
  @override
  Future<void> setOnNavigationRequest(
    NavigationRequestCallback callback,
  ) async {
    navigation = callback;
  }

  @override
  Future<void> setOnProgress(ProgressCallback callback) async {
    progress = callback;
  }

  @override
  Future<void> setOnPageFinished(PageEventCallback callback) async {
    finished = callback;
  }
}

class _Widget extends PlatformWebViewWidget {
  _Widget(super.params) : super.implementation();
  @override
  Widget build(BuildContext context) => const SizedBox();
}

class _Platform extends WebViewPlatform {
  late _Controller controller;
  late _Delegate delegate;
  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) => controller = _Controller(params);
  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
    PlatformNavigationDelegateCreationParams params,
  ) => delegate = _Delegate(params);
  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
    PlatformWebViewWidgetCreationParams params,
  ) => _Widget(params);
}

class _PurchaseApi extends DickServiceApi {
  @override
  Future<List<DickServicePlan>> fetchPlans() async => [
    DickServicePlan.fromJson({'id': 7, 'name': 'Fixture', 'month_price': 100}),
  ];

  @override
  Future<DickServiceOrder> createOrder(
    String token,
    String period,
    int planId, {
    String? couponCode,
  }) async => DickServiceOrder.fromJson({'trade_no': 'fixture-trade'});

  @override
  Future<DickServiceCheckout> checkoutOrder(
    String token,
    String tradeNo,
    int method,
  ) async => DickServiceCheckout.html('<p>offline fixture</p>');
}

void main() {
  late _Platform platform;
  setUp(() {
    platform = _Platform();
    WebViewPlatform.instance = platform;
  });

  testWidgets('purchase sheet remains below payment until payment returns', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      kDickServiceAuthDataKey: 'fixture-auth',
    });
    await preferences.sharedPreferencesCompleter.future;
    final prefs = await SharedPreferences.getInstance();
    preferences.sharedPreferencesCompleter = Completer()..complete(prefs);
    final api = _PurchaseApi();
    addTearDown(api.dio.close);
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Future<void> settle() async {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(
      TestApp(wrapInProviderScope: true, child: DickServiceShopPage(api: api)),
    );
    await settle();
    await tester.tap(find.text('创建订单并打开支付'));
    await settle();
    await settle();
    await tester.tap(find.widgetWithText(FilledButton, '创建订单并打开支付').last);
    await settle();
    expect(find.text('订单支付'), findsOneWidget);
    expect(find.textContaining('当前选择：', skipOffstage: false), findsOneWidget);
    expect(platform.controller.html, '<p>offline fixture</p>');
    await tester.pageBack();
    await settle();
    expect(find.text('订单支付'), findsNothing);
    expect(find.textContaining('当前选择：', skipOffstage: false), findsNothing);
    expect(find.widgetWithText(FilledButton, '创建订单并打开支付'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  Future<void> open(WidgetTester tester, {bool html = false}) async {
    await tester.pumpWidget(
      ProviderScope(
        child: HostApp(
          builder: (context, child) => wrapAppScopes(context, child!),
          home: Builder(
            builder: (context) => DickServiceScaffold(
              title: 'Fixture',
              body: TextButton(
                onPressed: () => openDickServicePaymentPage(
                  context,
                  checkout: html
                      ? DickServiceCheckout.html('<p>fixture</p>')
                      : DickServiceCheckout.url('https://fixture.invalid/pay'),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'payment navigation accepts HTTP schemes and rejects malformed URI',
    (tester) async {
      await open(tester);
      for (final url in [
        'http://fixture.invalid/pay',
        'https://fixture.invalid/pay?status=success',
        'HTTPS://fixture.invalid/return',
      ]) {
        expect(
          await platform.delegate.navigation!(
            NavigationRequest(url: url, isMainFrame: true),
          ),
          NavigationDecision.navigate,
        );
      }
      expect(
        await platform.delegate.navigation!(
          const NavigationRequest(url: 'http://[', isMainFrame: true),
        ),
        NavigationDecision.prevent,
      );
      expect(find.text('订单支付'), findsOneWidget);
    },
  );

  testWidgets('payment progress updates and ignores callbacks after disposal', (
    tester,
  ) async {
    await open(tester);
    platform.delegate.progress!(37);
    await tester.pump();
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.37,
    );
    platform.delegate.progress!(100);
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    final callback = platform.delegate.progress!;
    await tester.pageBack();
    await tester.pumpAndSettle();
    callback(50);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('back queries live history before any page-finished event', (
    tester,
  ) async {
    await open(tester);
    expect(platform.controller.url.toString(), 'https://fixture.invalid/pay');
    platform.controller.history = true; // cached flag still false
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(platform.controller.backCalls, 1);
    expect(platform.controller.historyQueries, 2);
    expect(find.text('订单支付'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('refresh reloads while close bypasses WebView history', (
    tester,
  ) async {
    await open(tester, html: true);
    expect(platform.controller.html, '<p>fixture</p>');
    expect(platform.controller.url, isNull);
    platform.controller.history = true;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    expect(platform.controller.reloadCalls, 1);
    expect(find.text('订单支付'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭支付'));
    await tester.pumpAndSettle();
    expect(platform.controller.backCalls, 0);
    expect(platform.controller.historyQueries, 0);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('toolbar back invokes goBack even when cached history is stale', (
    tester,
  ) async {
    await open(tester);
    platform.controller.history = true;
    platform.delegate.finished!('https://fixture.invalid/pay');
    await tester.pumpAndSettle();
    expect(find.text('返回'), findsOneWidget);
    platform.controller.history = false;
    final queries = platform.controller.historyQueries;
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(platform.controller.backCalls, 1);
    expect(platform.controller.historyQueries, queries + 1);
    expect(find.text('返回'), findsNothing);
    expect(find.text('订单支付'), findsOneWidget);
  });

  testWidgets('stale cached history cannot trap the payment route', (
    tester,
  ) async {
    await open(tester, html: true);
    expect(platform.controller.html, '<p>fixture</p>');
    platform.controller.history = true;
    platform.delegate.finished!('https://fixture.invalid/pay');
    await tester.pumpAndSettle();
    expect(find.text('返回'), findsOneWidget);
    platform.controller.history = false; // no page-finished notification
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(platform.controller.backCalls, 0);
    expect(find.text('open'), findsOneWidget);
  });
}
