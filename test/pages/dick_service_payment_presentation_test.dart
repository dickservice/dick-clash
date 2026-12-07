import 'package:fl_clash/common/dick_service_models.dart';
import 'package:fl_clash/pages/dick_service/payment_webview.dart';
import 'package:fl_clash/pages/dick_service/_common.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/ui/icons/app_glyphs.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewWidget;
// ignore: depend_on_referenced_packages
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../helpers/test_app.dart';

const _webViewKey = ValueKey('offline payment webview');

class _PaymentController extends PlatformWebViewController {
  _PaymentController(super.params) : super.implementation();

  bool history = false;
  int historyQueries = 0;
  int backCalls = 0;
  int reloadCalls = 0;
  String? html;
  Uri? url;
  JavaScriptMode? javaScriptMode;

  @override
  Future<void> setJavaScriptMode(JavaScriptMode mode) async {
    javaScriptMode = mode;
  }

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

class _PaymentDelegate extends PlatformNavigationDelegate {
  _PaymentDelegate(super.params) : super.implementation();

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

class _PaymentWidget extends PlatformWebViewWidget {
  _PaymentWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand(key: _webViewKey);
}

class _PaymentPlatform extends WebViewPlatform {
  final controllers = <_PaymentController>[];
  late _PaymentDelegate delegate;

  _PaymentController get controller => controllers.single;

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) {
    final controller = _PaymentController(params);
    controllers.add(controller);
    return controller;
  }

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
    PlatformNavigationDelegateCreationParams params,
  ) => delegate = _PaymentDelegate(params);

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
    PlatformWebViewWidgetCreationParams params,
  ) => _PaymentWidget(params);
}

class _PaymentObserver extends NavigatorObserver {
  final pushes = <Route<dynamic>>[];
  final pops = <Route<dynamic>>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes.add(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pops.add(route);
  }
}

Future<void> _openPayment(
  WidgetTester tester, {
  String? tradeNo = 'fixture-trade',
  DickServiceCheckout? checkout,
  ThemeData? theme,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      child: HostApp(
        builder: (context, child) => wrapAppScopes(context, child!),
        theme: theme,
        home: Builder(
          builder: (context) => DickServiceScaffold(
            title: 'Fixture',
            body: TextButton(
              onPressed: () => openDickServicePaymentPage(
                context,
                checkout:
                    checkout ??
                    DickServiceCheckout.url('https://fixture.invalid/pay'),
                tradeNo: tradeNo,
              ),
              child: const Text('open payment'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open payment'));
  await tester.pumpAndSettle();
}

ThemeData _headerTheme(Brightness brightness) {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff3f51b5),
        brightness: brightness,
      ).copyWith(
        surface: const Color(0xff16213a),
        onSurface: const Color(0xfffdedc6),
        surfaceContainerHigh: const Color(0xff59473c),
        surfaceContainerHighest: const Color(0xff213f35),
        onSurfaceVariant: const Color(0xffb1d4ef),
      );
  return ThemeData(colorScheme: scheme);
}

void _expectHeader(
  WidgetTester tester, {
  required String order,
  required Color foreground,
  required Color background,
}) {
  final orderFinder = find.text(order);
  expect(orderFinder, findsOneWidget);
  final text = tester.widget<Text>(orderFinder);
  expect(
    text.style,
    AppTextStyle.footnote
        .of(tester.element(find.byType(Scaffold).last))
        .copyWith(color: foreground),
  );
  expect(text.overflow, TextOverflow.ellipsis);
  expect(text.maxLines, 1);

  final iconFinder = findGlyph(AppGlyphs.logs);
  expect(iconFinder, findsOneWidget);
  final icon = tester.widget<GlyphIcon>(iconFinder);
  expect(icon.size, 18);
  expect(icon.color, foreground);
  expect(tester.getSize(iconFinder), const Size(18, 18));

  final rowFinder = find
      .ancestor(of: orderFinder, matching: find.byType(Row))
      .first;
  final row = tester.widget<Row>(rowFinder);
  expect(row.children, hasLength(3));
  expect(row.children[0], same(icon));
  expect(
    row.children[1],
    isA<SizedBox>().having((box) => box.width, 'width', 8),
  );
  expect(
    row.children[2],
    isA<Expanded>().having((box) => box.child, 'child', text),
  );

  final paddingFinder = find
      .ancestor(of: rowFinder, matching: find.byType(Padding))
      .first;
  final padding = tester.widget<Padding>(paddingFinder);
  expect(
    padding.padding,
    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
  );
  final materialFinder = find
      .ancestor(of: paddingFinder, matching: find.byType(ColoredBox))
      .first;
  final material = tester.widget<ColoredBox>(materialFinder);
  expect(material.child, same(padding));
  expect(material.color, background);

  final headerRect = tester.getRect(materialFinder);
  final rowRect = tester.getRect(rowFinder);
  expect(rowRect.left - headerRect.left, 16);
  expect(headerRect.right - rowRect.right, 16);
  expect(rowRect.top - headerRect.top, 8);
  expect(headerRect.bottom - rowRect.bottom, 8);
  expect(
    tester.getTopLeft(orderFinder).dx - tester.getTopRight(iconFinder).dx,
    8,
  );
}

void main() {
  late _PaymentPlatform platform;

  setUp(() {
    platform = _PaymentPlatform();
    WebViewPlatform.instance = platform;
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'order header restores exact roles and spacing in $brightness',
      (tester) async {
        final theme = _headerTheme(brightness);
        await _openPayment(tester, theme: theme);

        _expectHeader(
          tester,
          order: '订单号：fixture-trade',
          foreground: theme.colorScheme.onSurfaceVariant,
          background: theme.colorScheme.surfaceContainerHighest,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('unset variant roles fall back to onSurface and surface', (
    tester,
  ) async {
    const scheme = ColorScheme(
      brightness: Brightness.light,
      primary: Color(0xff3f51b5),
      onPrimary: Colors.white,
      secondary: Color(0xff009688),
      onSecondary: Colors.white,
      error: Color(0xfff44336),
      onError: Colors.white,
      surface: Color(0xfff1e8d3),
      onSurface: Color(0xff273448),
    );
    await _openPayment(tester, theme: ThemeData(colorScheme: scheme));

    _expectHeader(
      tester,
      order: '订单号：fixture-trade',
      foreground: scheme.onSurface,
      background: scheme.surface,
    );
    expect(tester.takeException(), isNull);
  });

  for (final entry in const <String?, String>{
    'AB123': '订单号：AB123',
    '': '订单号：',
    null: '订单号：null',
  }.entries) {
    testWidgets('order text always interpolates tradeNo ${entry.key}', (
      tester,
    ) async {
      await _openPayment(tester, tradeNo: entry.key);
      expect(find.text(entry.value), findsOneWidget);
      expect(findGlyph(AppGlyphs.logs), findsOneWidget);
      final row = tester.widget<Row>(
        find
            .ancestor(of: find.text(entry.value), matching: find.byType(Row))
            .first,
      );
      expect(row.children[2], isA<Expanded>());
      expect(row.children.whereType<Spacer>(), isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'long order ellipsizes beside cached toolbar back on narrow view',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final tradeNo = List.filled(20, '0123456789').join();
      await _openPayment(tester, tradeNo: tradeNo);
      expect(find.text('返回'), findsNothing);

      platform.controller.history = true;
      platform.delegate.finished!('https://fixture.invalid/pay');
      await tester.pumpAndSettle();

      final orderFinder = find.text('订单号：$tradeNo');
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: orderFinder, matching: find.byType(RichText)),
      );
      expect(paragraph.maxLines, 1);
      expect(paragraph.overflow, TextOverflow.ellipsis);
      expect(paragraph.didExceedMaxLines, isTrue);
      expect(paragraph.size.width, greaterThan(0));
      expect(find.text('返回'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Prism scaffold preserves ordered refresh and close actions', (
    tester,
  ) async {
    await _openPayment(tester);
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.title, '订单支付');
    final actions = scaffold.iconActions;
    expect(actions.map((action) => action.tooltip), ['刷新', '关闭支付']);
    expect(actions.map((action) => action.glyph), [
      AppGlyphs.refresh,
      AppGlyphs.close,
    ]);
    expect(actions.every((action) => action.onPressed != null), isTrue);
    expect(find.byTooltip('刷新'), findsOneWidget);
    expect(find.byTooltip('关闭支付'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('presentation keeps HTML init, refresh and unconditional close', (
    tester,
  ) async {
    await _openPayment(
      tester,
      checkout: DickServiceCheckout.html('<p>offline presentation fixture</p>'),
    );
    expect(platform.controller.html, '<p>offline presentation fixture</p>');
    expect(platform.controller.url, isNull);
    expect(platform.controller.javaScriptMode, JavaScriptMode.unrestricted);
    platform.controller.history = true;

    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    expect(platform.controller.reloadCalls, 1);
    expect(find.text('订单支付'), findsOneWidget);
    expect(find.text('订单号：fixture-trade'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭支付'));
    await tester.pumpAndSettle();
    expect(platform.controller.backCalls, 0);
    expect(platform.controller.historyQueries, 0);
    expect(find.text('open payment'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'header progress WebView order and mounted callbacks stay intact',
    (tester) async {
      await _openPayment(tester);
      expect(platform.controller.url, Uri.parse('https://fixture.invalid/pay'));
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      final children = ((scaffold.body as SafeArea).child as Column).children;
      expect(children[0], isA<ColoredBox>());
      expect(
        children[1],
        isA<LinearProgressIndicator>().having((bar) => bar.value, 'value', 0),
      );
      expect(
        children[2],
        isA<Expanded>().having(
          (expanded) => expanded.child,
          'child',
          isA<WebViewWidget>(),
        ),
      );
      expect(find.byKey(_webViewKey), findsOneWidget);
      final progress = platform.delegate.progress!;
      final finished = platform.delegate.finished!;
      progress(37);
      await tester.pump();
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        0.37,
      );
      expect(find.text('订单号：fixture-trade'), findsOneWidget);
      progress(100);
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byKey(_webViewKey), findsOneWidget);

      await tester.tap(find.byTooltip('关闭支付'));
      await tester.pumpAndSettle();
      progress(50);
      finished('https://fixture.invalid/finished-after-disposal');
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('presentation wrapper retains live-history pop interception', (
    tester,
  ) async {
    await _openPayment(tester);
    expect(find.byType(PopGuard), findsOneWidget);
    expect(find.text('返回'), findsNothing);
    platform.controller.history = true;

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(platform.controller.backCalls, 1);
    expect(platform.controller.historyQueries, 2);
    expect(find.text('订单支付'), findsOneWidget);
    expect(find.text('订单号：fixture-trade'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('open payment'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('presentation retains HTTP navigation and malformed URI guard', (
    tester,
  ) async {
    await _openPayment(tester);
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
    expect(tester.takeException(), isNull);
  });

  testWidgets('opener ignores disposed context before Navigator lookup', (
    tester,
  ) async {
    final showCaller = ValueNotifier(true);
    addTearDown(showCaller.dispose);
    final observer = _PaymentObserver();
    late BuildContext callerContext;
    await tester.pumpWidget(
      ProviderScope(
        child: HostApp(
          builder: (context, child) => wrapAppScopes(context, child!),
          home: Navigator(
            observers: [observer],
            onGenerateRoute: (_) => HostPageRoute<void>(
              builder: (_) => ValueListenableBuilder<bool>(
                valueListenable: showCaller,
                builder: (_, show, _) => show
                    ? Builder(
                        builder: (context) {
                          callerContext = context;
                          return const DickServiceScaffold(
                            title: 'Fixture',
                            body: Text('caller'),
                          );
                        },
                      )
                    : const DickServiceScaffold(
                        title: 'Fixture',
                        body: Text('caller disposed'),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final initialPushes = observer.pushes.length;
    showCaller.value = false;
    await tester.pumpAndSettle();
    expect(callerContext.mounted, isFalse);

    await openDickServicePaymentPage(
      callerContext,
      checkout: DickServiceCheckout.url('https://fixture.invalid/pay'),
      tradeNo: 'stale-context',
    );
    await tester.pumpAndSettle();
    expect(observer.pushes, hasLength(initialPushes));
    expect(platform.controllers, isEmpty);
    expect(find.text('caller disposed'), findsOneWidget);
    expect(find.byType(DickServicePaymentWebViewPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mounted opener pushes payment and completes only after close', (
    tester,
  ) async {
    final observer = _PaymentObserver();
    late Future<void> paymentResult;
    var completed = false;
    await tester.pumpWidget(
      ProviderScope(
        child: HostApp(
          builder: (context, child) => wrapAppScopes(context, child!),
          home: Navigator(
            observers: [observer],
            onGenerateRoute: (_) => HostPageRoute<void>(
              builder: (_) => Builder(
                builder: (context) => DickServiceScaffold(
                  title: 'Fixture',
                  body: TextButton(
                    onPressed: () {
                      paymentResult = openDickServicePaymentPage(
                        context,
                        checkout: DickServiceCheckout.html(
                          '<p>offline opener</p>',
                        ),
                        tradeNo: 'live-context',
                      ).then((_) => completed = true);
                    },
                    child: const Text('open payment'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open payment'));
    await tester.pumpAndSettle();
    expect(observer.pushes, hasLength(2));
    expect(observer.pushes.last, isA<CardPageRoute<void>>());
    expect(find.text('订单号：live-context'), findsOneWidget);
    expect(platform.controller.html, '<p>offline opener</p>');
    expect(completed, isFalse);

    await tester.tap(find.byTooltip('关闭支付'));
    await tester.pumpAndSettle();
    await paymentResult;
    expect(completed, isTrue);
    expect(observer.pops.single, same(observer.pushes.last));
    expect(find.text('open payment'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Finder findGlyph(Glyph glyph) => find.byWidgetPredicate(
  (widget) => widget is GlyphIcon && widget.glyph == glyph,
);
