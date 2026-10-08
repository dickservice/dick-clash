import 'dart:async';

import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/pages/dick_service/mine.dart';
import 'package:fl_clash/pages/dick_service/orders.dart';
import 'package:fl_clash/pages/dick_service/shop.dart';
import 'package:fl_clash/pages/dick_service/tickets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

// No transport calls: the supplied client is owned and closed by the test.
class _Api extends DickServiceApi {
  int loads = 0;
  bool fail = true;
  bool populated = false;
  Completer<void>? pending;
  late Completer<void> ticketSubmission;
  int submissions = 0;

  Future<void> _load() async {
    loads++;
    await pending?.future;
    if (fail) throw Exception('offline');
  }

  @override
  Future<List<DickServicePlan>> fetchPlans() async {
    await _load();
    return populated
        ? [
            DickServicePlan.fromJson({'id': 1, 'name': 'test plan'}),
          ]
        : [];
  }

  @override
  Future<List<DickServiceUserOrder>> fetchOrders(String token) async {
    await _load();
    return populated
        ? [
            DickServiceUserOrder.fromJson({
              'trade_no': 'test order',
              'status': 2,
            }),
          ]
        : [];
  }

  @override
  Future<List<DickServiceTicket>> fetchTickets(String token) async {
    await _load();
    return populated
        ? [
            DickServiceTicket.fromJson({'subject': 'test ticket'}),
          ]
        : [];
  }

  @override
  Future<DickServiceSubscribe> fetchSubscribe(String token) async {
    await _load();
    return DickServiceSubscribe.fromJson({'plan_id': 1, 'expired_at': 0});
  }

  @override
  Future<void> createTicket(
    String token, {
    required int level,
    required String message,
    required String subject,
  }) {
    submissions++;
    return ticketSubmission.future;
  }
}

void main() {
  late _Api api;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.sharedPreferencesCompleter.future;
    final prefs = await SharedPreferences.getInstance();
    preferences.sharedPreferencesCompleter = Completer()..complete(prefs);
    api = _Api();
  });
  tearDown(() => api.dio.close());

  final pages = <({String name, Widget Function(_Api) build, String error})>[
    (
      name: 'Mine',
      build: (api) => DickServiceMinePage(api: api, token: 'test'),
      error: '我的信息加载失败',
    ),
    (
      name: 'Orders',
      build: (api) => DickServiceOrdersPage(api: api, token: 'test'),
      error: '订单加载失败',
    ),
    (
      name: 'Shop',
      build: (api) => DickServiceShopPage(api: api),
      error: '套餐加载失败',
    ),
    (
      name: 'Tickets',
      build: (api) => DickServiceTicketsPage(api: api, token: 'test'),
      error: '工单加载失败',
    ),
  ];

  // Preferences' completed future was created in setUp's real async zone.
  // Pumping fake time alone does not drain that zone (Shop does not await it).
  Future<void> flushAsync(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
  }

  Future<void> settle(WidgetTester tester) async {
    // Refresh starts on a later frame: the first pump schedules the snap
    // animation, and its completion starts the preference-backed callback.
    // Drain real async work after each staged frame, not just before settling.
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
      await flushAsync(tester);
    }
    await tester.pumpAndSettle();
  }

  Future<void> mount(WidgetTester tester, Widget page) async {
    // A tall viewport proves refresh works when the content cannot scroll.
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(child: MaterialApp(home: page)));
    await settle(tester);
  }

  Future<void> pull(WidgetTester tester) async {
    final bounds = tester.getRect(find.byType(ListView));
    await tester.dragFrom(
      Offset(bounds.center.dx, bounds.top + 100),
      const Offset(0, 450),
    );
    await settle(tester);
  }

  for (final page in pages) {
    testWidgets('${page.name}: initial failure is displayed, not uncaught', (
      tester,
    ) async {
      await mount(tester, page.build(api));
      expect(api.loads, 1);
      expect(find.text(page.error), findsOneWidget);
      expect(find.text('offline'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('${page.name}: retry and toolbar failures stay in error view', (
      tester,
    ) async {
      await mount(tester, page.build(api));
      await tester.tap(find.text('重试'));
      await settle(tester);
      expect(api.loads, 2);
      expect(find.text(page.error), findsOneWidget);
      await tester.tap(find.widgetWithIcon(IconButton, Icons.refresh));
      await settle(tester);
      expect(api.loads, 3);
      expect(find.text(page.error), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      '${page.name}: short error and empty/success states can refresh',
      (tester) async {
        await mount(tester, page.build(api));
        await pull(tester);
        expect(api.loads, 2);
        expect(find.text(page.error), findsOneWidget);
        expect(tester.takeException(), isNull);
        api.fail = false;
        await pull(tester);
        expect(api.loads, 3);
        expect(find.text(page.error), findsNothing);
        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable),
        );
        expect(scrollable.position.maxScrollExtent, 0);
        await pull(tester);
        expect(api.loads, 4);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${page.name}: refresh waits for load and resolves on failure',
      (tester) async {
        api.fail = false;
        await mount(tester, page.build(api));
        api.pending = Completer<void>();
        api.fail = true;
        var finished = false;
        final refresh = tester
            .widget<RefreshIndicator>(find.byType(RefreshIndicator))
            .onRefresh()
            .then((_) => finished = true);
        await tester.pump();
        await flushAsync(tester);
        expect(api.loads, 2);
        expect(finished, isFalse);
        api.pending!.complete();
        await settle(tester);
        await refresh;
        expect(finished, isTrue);
        expect(find.text(page.error), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('${page.name}: one-row content remains refreshable', (
      tester,
    ) async {
      api.fail = false;
      api.populated = true;
      await mount(tester, page.build(api));
      final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
      expect(scrollable.position.maxScrollExtent, 0);
      await pull(tester);
      expect(api.loads, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      '${page.name}: late initial failure after disposal is handled',
      (tester) async {
        api.pending = Completer<void>();
        await tester.pumpWidget(
          ProviderScope(child: MaterialApp(home: page.build(api))),
        );
        await tester.pump();
        await flushAsync(tester);
        expect(api.loads, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        api.pending!.complete();
        await settle(tester);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('ticket creation scrolls above keyboard and retains busy guard', (
    tester,
  ) async {
    api.fail = false;
    // Error futures must originate in the test's fake-async error zone, not
    // setUp's real zone: otherwise completeError cannot reach the sheet catch.
    api.ticketSubmission = Completer<void>();
    await mount(tester, DickServiceTicketsPage(api: api, token: 'test'));
    tester.view.physicalSize = const Size(800, 600);
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await tester.tap(find.byTooltip('创建工单'));
    await settle(tester);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.enterText(find.byType(TextField).at(0), 'subject');
    await tester.enterText(find.byType(TextField).at(1), 'message');
    final button = find.widgetWithText(FilledButton, '提交工单');
    await tester.ensureVisible(button);
    final submit = tester.widget<FilledButton>(button).onPressed!;
    submit();
    submit();
    await tester.pump();
    await flushAsync(tester);
    expect(api.submissions, 1);
    api.ticketSubmission.completeError(Exception('ticket rejected'));
    await settle(tester);
    expect(find.text('ticket rejected'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
