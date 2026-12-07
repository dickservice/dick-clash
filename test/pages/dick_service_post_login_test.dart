import 'dart:async';

import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/pages/dick_service/mine.dart';
import 'package:fl_clash/pages/dick_service/_common.dart';
import 'package:fl_clash/pages/dick_service/orders.dart';
import 'package:fl_clash/pages/dick_service/shop.dart';
import 'package:fl_clash/pages/dick_service/tickets.dart';
import 'package:fl_clash/pages/dick_service/gift_card.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/ui/icons/app_glyphs.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

// No transport calls: the supplied client is owned and closed by the test.
class _Api extends DickServiceApi {
  int loads = 0;
  bool fail = true;
  bool populated = false;
  Map<String, dynamic> planJson = const {
    'id': 1,
    'name': 'test plan',
    'content': 'line one\nline two',
    'transfer_enable': 1073741824,
    'month_price': 1000,
  };
  int orderStatus = 2;
  String orderCreatedAt = '';
  String orderPlanName = 'test plan';
  String? orderPeriod;
  String ticketUpdatedAt = '';
  Map<String, dynamic> subscribeData = {'plan_id': 1, 'expired_at': 0};
  int cancellations = 0;
  Completer<void>? cancellation;
  Completer<void>? pending;
  late Completer<void> ticketSubmission;
  int submissions = 0;
  String? submittedSubject;
  String? submittedMessage;
  int? submittedLevel;

  Future<void> _load() async {
    loads++;
    await pending?.future;
    if (fail) throw Exception('offline');
  }

  @override
  Future<List<DickServicePlan>> fetchPlans() async {
    await _load();
    return populated ? [DickServicePlan.fromJson(planJson)] : [];
  }

  @override
  Future<List<DickServiceUserOrder>> fetchOrders(String token) async {
    await _load();
    return populated
        ? [
            DickServiceUserOrder.fromJson({
              'trade_no': 'test order',
              'status': orderStatus,
              'created_at': orderCreatedAt,
              'plan_name': orderPlanName,
              'period': orderPeriod,
            }),
          ]
        : [];
  }

  @override
  Future<List<DickServiceTicket>> fetchTickets(String token) async {
    await _load();
    return populated
        ? [
            DickServiceTicket.fromJson({
              'subject': 'test ticket',
              'level': 2,
              'updated_at': ticketUpdatedAt,
            }),
          ]
        : [];
  }

  @override
  Future<void> cancelOrder(String token, String tradeNo) async {
    cancellations++;
    await cancellation?.future;
  }

  @override
  Future<DickServiceSubscribe> fetchSubscribe(String token) async {
    await _load();
    return DickServiceSubscribe.fromJson(subscribeData);
  }

  @override
  Future<void> createTicket(
    String token, {
    required int level,
    required String message,
    required String subject,
  }) {
    submissions++;
    submittedSubject = subject;
    submittedMessage = message;
    submittedLevel = level;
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

  final pages = [
    (
      name: 'Mine',
      build: (_Api api) => DickServiceMinePage(api: api, token: 'test'),
      error: '我的信息加载失败',
      refreshTooltip: '刷新',
    ),
    (
      name: 'Orders',
      build: (_Api api) => DickServiceOrdersPage(api: api, token: 'test'),
      error: '订单加载失败',
      refreshTooltip: '刷新订单',
    ),
    (
      name: 'Shop',
      build: (_Api api) => DickServiceShopPage(api: api),
      error: '套餐加载失败',
      refreshTooltip: '刷新套餐',
    ),
    (
      name: 'Tickets',
      build: (_Api api) => DickServiceTicketsPage(api: api, token: 'test'),
      error: '工单加载失败',
      refreshTooltip: '刷新',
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
    await tester.pumpWidget(ProviderScope(child: TestApp(child: page)));
    await settle(tester);
  }

  testWidgets(
    'unpaid orders expose pay and cancel but paid orders expose neither',
    (tester) async {
      api
        ..fail = false
        ..populated = true
        ..orderStatus = 0;
      await mount(tester, DickServiceOrdersPage(api: api, token: 'test'));
      expect(find.text('继续支付'), findsOneWidget);
      expect(find.text('取消支付'), findsOneWidget);
      final actionRow = tester.widget<Row>(
        find.ancestor(of: find.text('取消支付'), matching: find.byType(Row)).last,
      );
      expect(actionRow.children, hasLength(3));
      expect(
        find.descendant(
          of: find.byWidget(actionRow.children.first),
          matching: find.widgetWithText(OutlinedButton, '取消支付'),
        ),
        findsOneWidget,
      );
      expect(actionRow.children[1], isA<SizedBox>());
      expect((actionRow.children[1] as SizedBox).width, 12);
      expect(
        find.descendant(
          of: find.byWidget(actionRow.children.last),
          matching: find.widgetWithText(FilledButton, '继续支付'),
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      api.orderStatus = 1;
      await mount(tester, DickServiceOrdersPage(api: api, token: 'test'));
      expect(find.text('继续支付'), findsNothing);
      expect(find.text('取消支付'), findsNothing);
    },
  );

  testWidgets(
    'order cancellation confirms, guards pending work and retries failure',
    (tester) async {
      api
        ..fail = false
        ..populated = true
        ..orderStatus = 0
        ..cancellation = Completer<void>();
      await mount(tester, DickServiceOrdersPage(api: api, token: 'test'));
      await tester.tap(find.text('取消支付'));
      await tester.pumpAndSettle();
      expect(api.cancellations, 0);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(api.cancellations, 0);
      await tester.tap(find.text('取消支付'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await tester.pump();
      await flushAsync(tester);
      await tester.pump();
      expect(api.cancellations, 1);
      expect(find.text('取消中...'), findsOneWidget);
      api.cancellation!.completeError(Exception('cancel fixture failure'));
      await settle(tester);
      expect(find.text('cancel fixture failure'), findsOneWidget);
      expect(find.text('取消支付'), findsOneWidget);
      expect(api.loads, 1);
      api.cancellation = null;
      await tester.tap(find.text('取消支付'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await settle(tester);
      expect(api.cancellations, 2);
      expect(api.loads, 2);
    },
  );

  testWidgets('ticket metadata labels level and omits empty update time', (
    tester,
  ) async {
    api
      ..fail = false
      ..populated = true;
    await mount(tester, DickServiceTicketsPage(api: api, token: 'test'));
    expect(find.text('等级 2'), findsOneWidget);
    expect(find.text('等待回复'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    api.ticketUpdatedAt = 'fixture time';
    await mount(tester, DickServiceTicketsPage(api: api, token: 'test'));
    expect(find.text('等待回复'), findsOneWidget);
    expect(find.text('fixture time'), findsOneWidget);
  });

  testWidgets(
    'redemption form uses all-sided SafeArea and a single-line field',
    (tester) async {
      await mount(
        tester,
        const DickServiceScaffold(
          title: 'Fixture',
          body: DickServiceGiftCardPage(),
        ),
      );
      final safeArea = tester.widget<SafeArea>(
        find.descendant(
          of: find.byType(DickServiceGiftCardPage),
          matching: find.byType(SafeArea),
        ),
      );
      expect(safeArea.top, isTrue);
      expect(safeArea.bottom, isTrue);
      expect(safeArea.left, isTrue);
      expect(safeArea.right, isTrue);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.maxLines, 1);
      expect(findGlyph(AppGlyphs.sparkle), findsOneWidget);
      expect(findGlyph(AppGlyphs.check), findsOneWidget);
      expect(findGlyph(AppGlyphs.key), findsNothing);
      final descriptionFinder = find.text('输入官网兑换码，兑换成功后会刷新当前套餐与流量信息。');
      final description = tester.widget<Text>(descriptionFinder);
      final theme = Theme.of(tester.element(descriptionFinder));
      expect(
        description.style?.fontSize,
        AppTextStyle.body
            .of(tester.element(find.byType(Scaffold).last))
            .fontSize,
      );
      expect(description.style?.color, theme.colorScheme.onSurfaceVariant);
    },
  );

  testWidgets('ticket card uses a status chip and separate metadata items', (
    tester,
  ) async {
    api
      ..fail = false
      ..populated = true
      ..ticketUpdatedAt = 'fixture time';
    await mount(tester, DickServiceTicketsPage(api: api, token: 'test'));
    expect(find.byType(Chip), findsOneWidget);
    expect(findGlyph(AppGlyphs.compose), findsOneWidget);
    expect(find.text('处理中'), findsOneWidget);
    final statusChip = tester.widget<Chip>(find.byType(Chip));
    expect(statusChip.onDeleted, isNull);
    expect(statusChip.selected, isFalse);
    expect(find.text('等待回复'), findsOneWidget);
    expect(find.text('等级 2'), findsOneWidget);
    expect(find.text('fixture time'), findsOneWidget);
    expect(
      tester
          .widget<Card>(
            find.ancestor(
              of: find.text('test ticket'),
              matching: find.byType(Card),
            ),
          )
          .radius,
      AppCorner.xl,
    );
  });

  testWidgets('shop plan card matches AOT display structure', (tester) async {
    api
      ..fail = false
      ..populated = true
      ..planJson = {
        'id': 1,
        'name': 'test plan',
        'content': 'line one\nline two',
        'tags': ['热门', '高速'],
        'transfer_enable': 1073741824,
        'month_price': 1000,
        'prices': {
          'month_price': {'price': 1000, 'period': 'month_price'},
        },
      };
    await mount(tester, DickServiceShopPage(api: api));
    expect(findGlyph(AppGlyphs.resources), findsOneWidget);
    final iconBox = tester.widget<Container>(
      find
          .ancestor(
            of: findGlyph(AppGlyphs.resources),
            matching: find.byType(Container),
          )
          .first,
    );
    expect(iconBox.constraints?.minWidth, 44);
    expect(iconBox.constraints?.minHeight, 44);
    final planCard = tester.widget<Card>(
      find.ancestor(of: find.text('test plan'), matching: find.byType(Card)),
    );
    expect(planCard.radius, AppCorner.xl);
    expect(planCard.onPressed, isNull);
    expect(planCard.fill, isNull);
    expect(find.text('1073741824 GB / 月'), findsOneWidget);
    final cardColumnFinder = find.descendant(
      of: find.byWidget(planCard),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Column && widget.children.any((child) => child is Row),
      ),
    );
    expect(cardColumnFinder, findsOneWidget);
    final cardColumn = tester.widget<Column>(cardColumnFinder);
    expect(cardColumn.children, hasLength(9));
    final headerRow = cardColumn.children.first as Row;
    expect(headerRow.crossAxisAlignment, CrossAxisAlignment.start);
    expect(headerRow.children, hasLength(3));
    expect(headerRow.children[0], isA<Container>());
    expect(headerRow.children[1], isA<SizedBox>());
    expect((headerRow.children[1] as SizedBox).width, 12);
    final headerColumn = (headerRow.children[2] as Expanded).child as Column;
    expect(headerColumn.children, hasLength(3));
    expect(headerColumn.children[1], isA<SizedBox>());
    expect((headerColumn.children[1] as SizedBox).height, 4);
    for (final index in [1, 3, 5]) {
      expect(cardColumn.children[index], isA<SizedBox>());
      expect((cardColumn.children[index] as SizedBox).height, 12);
    }
    expect(cardColumn.children[2], isA<Wrap>());
    expect(cardColumn.children[4], isA<Wrap>());
    expect(cardColumn.children[6], isA<Text>());
    expect((cardColumn.children[6] as Text).data, 'line one\nline two');
    expect(cardColumn.children[7], isA<SizedBox>());
    expect((cardColumn.children[7] as SizedBox).height, 16);
    final fullWidthButton = cardColumn.children[8] as SizedBox;
    expect(fullWidthButton.width, double.infinity);
    expect(fullWidthButton.child, isA<FilledButton>());
    final tagChips = tester.widgetList<Chip>(find.byType(Chip)).toList();
    expect(tagChips, hasLength(2));
    expect(find.text('热门'), findsOneWidget);
    expect(find.text('高速'), findsOneWidget);
    for (final chip in tagChips) {
      expect(chip.onDeleted, isNull);
      expect(chip.selected, isFalse);
    }
    final priceChipText = tester.widget<Text>(find.text('月付 ¥10'));
    expect(
      priceChipText.style?.fontSize,
      AppTextStyle.caption1
          .of(tester.element(find.byType(Scaffold).last))
          .fontSize,
    );
    final preview = tester.widget<Text>(find.text('line one\nline two'));
    expect(preview.maxLines, 12);
    expect(preview.overflow, TextOverflow.ellipsis);
    final buyButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '创建订单并打开支付').first,
    );
    expect(buyButton, isNotNull);
    expect(
      find.ancestor(
        of: find.widgetWithText(FilledButton, '创建订单并打开支付').first,
        matching: find.byType(SizedBox),
      ),
      findsOneWidget,
    );
  });

  testWidgets('shop plan card always builds the AOT content preview slot', (
    tester,
  ) async {
    api
      ..fail = false
      ..populated = true
      ..planJson = {
        'id': 1,
        'name': 'empty preview plan',
        'content': '',
        'transfer_enable': 1,
        'month_price': 100,
      };
    await mount(tester, DickServiceShopPage(api: api));
    final card = find.ancestor(
      of: find.text('empty preview plan'),
      matching: find.byType(Card),
    );
    final previews = tester.widgetList<Text>(
      find.descendant(
        of: card,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.data == '' &&
              widget.maxLines == 12 &&
              widget.overflow == TextOverflow.ellipsis,
        ),
      ),
    );
    expect(previews, hasLength(1));
  });

  testWidgets('ticket form uses AOT line counts', (tester) async {
    api.fail = false;
    await mount(tester, DickServiceTicketsPage(api: api, token: 'test'));
    await tester.tap(find.byTooltip('创建工单'));
    await settle(tester);
    final fields = tester
        .widgetList<TextField>(find.byType(TextField))
        .toList();
    expect(fields, hasLength(2));
    expect(fields[0].maxLines, 1);
    expect(fields[1].minLines, 8);
    expect(fields[1].maxLines, 8);
  });

  testWidgets('ticket form orders priority before content and bolds title', (
    tester,
  ) async {
    api.fail = false;
    await mount(tester, DickServiceTicketsPage(api: api, token: 'test'));
    await tester.tap(find.byTooltip('创建工单'));
    await settle(tester);
    final title = find.descendant(
      of: find.byType(SingleChildScrollView),
      matching: find.text('新建工单'),
    );
    final subject = find.byType(TextField).first;
    final priority = find.byType(DickServicePicker<int>);
    final message = find.byType(TextField).last;
    final priorityTop = tester.getTopLeft(priority).dy;
    expect(priorityTop, greaterThanOrEqualTo(tester.getBottomLeft(subject).dy));
    expect(
      tester.getTopLeft(message).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(priority).dy),
    );
    expect(
      tester.widget<Text>(title).style?.fontWeight,
      AppTextStyle.title2
          .of(tester.element(title), emphasized: true)
          .fontWeight,
    );
  });

  testWidgets('ticket submit uses the AOT send icon', (tester) async {
    api.fail = false;
    await mount(tester, DickServiceTicketsPage(api: api, token: 'test'));
    await tester.tap(find.byTooltip('创建工单'));
    await settle(tester);
    final button = find.widgetWithText(FilledButton, '提交工单');
    expect(
      find.descendant(of: button, matching: findGlyph(AppGlyphs.send)),
      findsOneWidget,
    );
  });

  testWidgets('ticket submit shows the AOT busy placeholder', (tester) async {
    api
      ..fail = false
      ..ticketSubmission = Completer<void>();
    await mount(tester, DickServiceTicketsPage(api: api, token: 'test'));
    await tester.tap(find.byTooltip('创建工单'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).at(0), 'subject');
    await tester.enterText(find.byType(TextField).at(1), 'message');
    await tester.tap(find.text('提交工单'));
    await tester.pump();
    await flushAsync(tester);
    final button = find.widgetWithText(FilledButton, '提交中...');
    final indicator = find.descendant(
      of: button,
      matching: find.byType(ActivityIndicator),
    );
    expect(indicator, findsOneWidget);
    expect(
      find.ancestor(of: indicator, matching: find.byType(SizedBox)),
      findsOneWidget,
    );
    api.ticketSubmission.completeError(Exception('busy fixture'));
    await settle(tester);
  });

  testWidgets('order card displays nonempty creation time', (tester) async {
    api
      ..fail = false
      ..populated = true
      ..orderCreatedAt = 'fixture creation time'
      ..orderPeriod = 'month_price';
    await mount(tester, DickServiceOrdersPage(api: api, token: 'test'));
    expect(findGlyph(AppGlyphs.logs), findsOneWidget);
    final orderIconBox = tester.widget<Container>(
      find
          .ancestor(
            of: findGlyph(AppGlyphs.logs),
            matching: find.byType(Container),
          )
          .first,
    );
    expect(orderIconBox.constraints?.minWidth, 44);
    expect(orderIconBox.constraints?.minHeight, 44);
    expect(find.text('fixture creation time'), findsOneWidget);
    expect(findGlyph(AppGlyphs.exchanges), findsOneWidget);
    for (final label in ['month_price', 'fixture creation time']) {
      final metadataRow = find
          .ancestor(of: find.text(label), matching: find.byType(Row))
          .first;
      expect(
        find.descendant(of: metadataRow, matching: findGlyph(AppGlyphs.clock)),
        findsOneWidget,
      );
    }
    final statusChip = tester.widget<Chip>(
      find.ancestor(of: find.text('已取消'), matching: find.byType(Chip)),
    );
    expect(statusChip.onDeleted, isNull);
    expect(statusChip.selected, isFalse);
    final metadataWrap = tester.widget<Wrap>(
      find.ancestor(
        of: findGlyph(AppGlyphs.exchanges),
        matching: find.byType(Wrap),
      ),
    );
    expect(metadataWrap.spacing, 12);
    expect(metadataWrap.runSpacing, 8);
    expect(metadataWrap.children, hasLength(3));
    final orderCard = tester.widget<Card>(
      find.ancestor(
        of: find.text('fixture creation time'),
        matching: find.byType(Card),
      ),
    );
    expect(orderCard.radius, AppCorner.xl);
    expect(
      tester
          .widget<Card>(
            find.ancestor(
              of: find.text('test plan'),
              matching: find.byType(Card),
            ),
          )
          .radius,
      AppCorner.xl,
    );
  });

  testWidgets('order title preserves an explicitly empty plan name', (
    tester,
  ) async {
    api
      ..fail = false
      ..populated = true
      ..orderPlanName = '';
    await mount(tester, DickServiceOrdersPage(api: api, token: 'test'));
    expect(find.text('未命名套餐'), findsNothing);
    expect(find.text('订单号：test order'), findsOneWidget);
  });

  testWidgets('Mine traffic ratio clamps and reset day checks only null', (
    tester,
  ) async {
    api.fail = false;
    for (final fixture in [
      (quota: 0, upload: 50, expected: 0.0, day: 0),
      (quota: 100, upload: 150, expected: 1.0, day: -1),
      (quota: 100, upload: -10, expected: 0.0, day: 2),
      (quota: 100, upload: 25, expected: 0.25, day: 3),
    ]) {
      api.subscribeData = {
        'plan_id': 1,
        'plan': {'name': 'fixture'},
        'transfer_enable': fixture.quota,
        'u': fixture.upload,
        'reset_day': fixture.day,
      };
      await mount(tester, DickServiceMinePage(api: api, token: 'test'));
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        fixture.expected,
      );
      expect(find.text('${fixture.day} 天后'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('Mine plan summary matches AOT icon and title styles', (
    tester,
  ) async {
    api
      ..fail = false
      ..populated = true
      ..subscribeData = {
        'plan_id': 1,
        'plan': {'name': 'test plan', 'transfer_enable': 100},
        'expired_at':
            DateTime.now()
                .add(const Duration(days: 30))
                .millisecondsSinceEpoch ~/
            1000,
      };
    await mount(tester, DickServiceMinePage(api: api, token: 'test'));
    final icon = findGlyph(AppGlyphs.star);
    expect(icon, findsOneWidget);
    final iconBox = tester.widget<Container>(
      find.ancestor(of: icon, matching: find.byType(Container)).first,
    );
    expect(iconBox.constraints?.minWidth, 48);
    expect(iconBox.constraints?.minHeight, 48);
    final titleFinder = find.text('当前套餐');
    final title = tester.widget<Text>(titleFinder);
    expect(
      title.style?.fontSize,
      AppTextStyle.footnote
          .of(tester.element(find.byType(Scaffold).last))
          .fontSize,
    );
    expect(title.style?.fontWeight, isNot(FontWeight.bold));
    final planFinder = find.text('test plan');
    final plan = tester.widget<Text>(planFinder);
    expect(
      plan.style?.fontWeight,
      AppTextStyle.title2
          .of(tester.element(planFinder), emphasized: true)
          .fontWeight,
    );
  });

  testWidgets('Mine info tiles use the AOT body-medium text slot', (
    tester,
  ) async {
    api
      ..fail = false
      ..populated = true
      ..subscribeData = {
        'plan_id': 1,
        'transfer_enable': 100,
        'u': 10,
        'd': 0,
        'reset_day': 3,
      };
    await mount(tester, DickServiceMinePage(api: api, token: 'test'));
    final labelFinder = find.text('剩余时间');
    final valueFinder = find.text('长期有效');
    final label = tester.widget<Text>(labelFinder);
    final value = tester.widget<Text>(valueFinder);
    expect(
      label.style?.fontSize,
      AppTextStyle.body.of(tester.element(find.byType(Scaffold).last)).fontSize,
    );
    expect(
      value.style?.fontSize,
      AppTextStyle.body.of(tester.element(find.byType(Scaffold).last)).fontSize,
    );
    expect(
      value.style?.fontWeight,
      AppTextStyle.body
          .of(tester.element(valueFinder), emphasized: true)
          .fontWeight,
    );
  });

  testWidgets('Mine info tiles use the AOT spacer before the value', (
    tester,
  ) async {
    api
      ..fail = false
      ..populated = true
      ..subscribeData = {'plan_id': 1, 'transfer_enable': 100, 'u': 10, 'd': 0};
    await mount(tester, DickServiceMinePage(api: api, token: 'test'));
    final rowFinder = find.byWidgetPredicate(
      (widget) =>
          widget is Row &&
          widget.children.any((child) => child is Text && child.data == '剩余时间'),
    );
    final row = tester.widget<Row>(rowFinder);
    expect(row.children, hasLength(5));
    expect(row.children[3], isA<Spacer>());
  });

  testWidgets('Mine traffic chips use the AOT compact density', (tester) async {
    api
      ..fail = false
      ..populated = true
      ..subscribeData = {'plan_id': 1, 'transfer_enable': 100, 'u': 10, 'd': 5};
    await mount(tester, DickServiceMinePage(api: api, token: 'test'));
    final chips = tester
        .widgetList<Chip>(find.byType(Chip))
        .where((chip) => chip.label.isNotEmpty)
        .toList();
    expect(chips, hasLength(2));
    expect(chips.every((chip) => !chip.selected), isTrue);
    expect(chips.every((chip) => chip.onDeleted == null), isTrue);
  });

  testWidgets('Mine action card uses the AOT action icons', (tester) async {
    api
      ..fail = false
      ..populated = true
      ..subscribeData = {'plan_id': 1, 'expired_at': 0};
    await mount(tester, DickServiceMinePage(api: api, token: 'test'));
    final redeemTile = find.ancestor(
      of: find.text('兑换码兑换'),
      matching: find.byWidgetPredicate(
        (widget) => widget.runtimeType.toString() == '_MineActionRow',
      ),
    );
    final resetTile = find.ancestor(
      of: find.text('重置订阅'),
      matching: find.byWidgetPredicate(
        (widget) => widget.runtimeType.toString() == '_MineActionRow',
      ),
    );
    final logoutTile = find.ancestor(
      of: find.text('退出登录'),
      matching: find.byWidgetPredicate(
        (widget) => widget.runtimeType.toString() == '_MineActionRow',
      ),
    );
    expect(
      find.descendant(of: redeemTile, matching: findGlyph(AppGlyphs.sparkle)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: resetTile, matching: findGlyph(AppGlyphs.link)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: logoutTile, matching: findGlyph(AppGlyphs.export)),
      findsOneWidget,
    );
  });

  testWidgets('Mine action card uses the AOT inner padding', (tester) async {
    api
      ..fail = false
      ..populated = true
      ..subscribeData = {'plan_id': 1, 'expired_at': 0};
    await mount(tester, DickServiceMinePage(api: api, token: 'test'));
    final cardFinder = find.ancestor(
      of: find.text('兑换码兑换'),
      matching: find.byWidgetPredicate(
        (widget) => widget is Card && widget.onPressed == null,
      ),
    );
    final card = tester.widget<Card>(cardFinder);
    expect(card.child, isA<Padding>());
    final padding = card.child as Padding;
    expect(padding.padding, const EdgeInsets.all(12));
    expect(padding.child, isA<Column>());
  });

  testWidgets(
    'Mine summary and traffic cards use AOT 18 physical-pixel padding',
    (tester) async {
      api
        ..fail = false
        ..populated = true
        ..subscribeData = {
          'plan_id': 1,
          'transfer_enable': 1000,
          'u': 900,
          'd': 0,
          'expired_at': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 86400,
        };
      await mount(tester, DickServiceMinePage(api: api, token: 'test'));

      final summaryCard = tester.widget<Card>(
        find.ancestor(of: find.text('当前套餐'), matching: find.byType(Card)),
      );
      final trafficCard = tester.widget<Card>(
        find.ancestor(of: find.text('剩余流量'), matching: find.byType(Card)),
      );
      for (final card in [summaryCard, trafficCard]) {
        expect(card.child, isA<Padding>());
        expect((card.child as Padding).padding, const EdgeInsets.all(18));
      }
      final alertCard = tester.widget<Card>(
        find.ancestor(of: find.text('账号提醒'), matching: find.byType(Card)),
      );
      expect(alertCard.child, isA<Padding>());
      expect((alertCard.child as Padding).padding, const EdgeInsets.all(16));
    },
  );

  testWidgets('Mine success list uses the AOT asymmetric padding', (
    tester,
  ) async {
    api
      ..fail = false
      ..populated = true
      ..subscribeData = {'plan_id': 1, 'transfer_enable': 100, 'u': 10, 'd': 0};
    await mount(tester, DickServiceMinePage(api: api, token: 'test'));

    final list = tester.widget<ListView>(find.byType(ListView));
    expect(list.padding, const EdgeInsets.fromLTRB(16, 12, 16, 24));
    // AOT omits physics. Flutter's vertical ListView constructor resolves
    // that default to AlwaysScrollableScrollPhysics when no controller is
    // supplied.
    expect(list.physics, isA<AlwaysScrollableScrollPhysics>());
  });

  testWidgets(
    'Mine account alerts keep renewal and traffic branches separate',
    (tester) async {
      api.fail = false;
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      for (final fixture in [
        (quota: 1000, upload: 899, expiry: 0, renewal: false, traffic: false),
        (quota: 1000, upload: 900, expiry: 0, renewal: false, traffic: true),
        (
          quota: 0,
          upload: 900,
          expiry: now + 86400,
          renewal: true,
          traffic: false,
        ),
        (
          quota: 1000,
          upload: 901,
          expiry: now + 86400,
          renewal: true,
          traffic: true,
        ),
        (
          quota: 1000,
          upload: 0,
          expiry: now - 86400,
          renewal: false,
          traffic: false,
        ),
      ]) {
        api.subscribeData = {
          'plan_id': 1,
          'transfer_enable': fixture.quota,
          'u': fixture.upload,
          'expired_at': fixture.expiry,
        };
        await mount(tester, DickServiceMinePage(api: api, token: 'test'));
        expect(
          find.text('账号提醒'),
          fixture.renewal || fixture.traffic ? findsOneWidget : findsNothing,
        );
        expect(
          find.textContaining('套餐即将到期：'),
          fixture.renewal ? findsOneWidget : findsNothing,
        );
        expect(
          find.textContaining('流量剩余不足 10%：'),
          fixture.traffic ? findsOneWidget : findsNothing,
        );
        expect(
          find.widgetWithText(FilledButton, '重置流量'),
          fixture.traffic ? findsOneWidget : findsNothing,
        );
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  Future<void> pull(WidgetTester tester) async {
    final bounds = tester.getRect(
      find.descendant(
        of: find.byType(DickServiceRefresh),
        matching: find.byType(Scrollable),
      ),
    );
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
      if (page.name == 'Orders' ||
          page.name == 'Shop' ||
          page.name == 'Tickets') {
        final errorIcon = tester.widget<GlyphIcon>(
          find.descendant(
            of: find.byType(DickServiceStateView),
            matching: find.byWidgetPredicate(
              (widget) => widget is GlyphIcon && widget.size == 56,
            ),
          ),
        );
        final errorTitle = tester.widget<Text>(find.text(page.error));
        expect(errorIcon.size, 56);
        expect(
          errorTitle.style?.fontSize,
          AppTextStyle.title2
              .of(tester.element(find.byType(Scaffold).last))
              .fontSize,
        );
      } else if (page.name == 'Mine') {
        final errorIcon = tester.widget<GlyphIcon>(
          find.byWidgetPredicate(
            (widget) =>
                widget is GlyphIcon && widget.glyph == AppGlyphs.account,
          ),
        );
        final errorTitle = tester.widget<Text>(find.text(page.error));
        final errorDetail = tester.widget<Text>(find.text('offline'));
        final theme = Theme.of(tester.element(find.text(page.error)));
        expect(errorIcon.size, 56);
        expect(
          errorTitle.style?.fontSize,
          AppTextStyle.title2
              .of(tester.element(find.byType(Scaffold).last))
              .fontSize,
        );
        expect(
          errorDetail.style?.fontSize,
          AppTextStyle.body
              .of(tester.element(find.byType(Scaffold).last))
              .fontSize,
        );
        expect(errorDetail.style?.color, theme.colorScheme.onSurfaceVariant);
      }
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
      if (page.name == 'Shop') {
        final context = tester.element(find.byType(DickServiceScaffold));
        await tester.tap(find.byTooltip(UiLocalizations.of(context).more));
        await tester.pumpAndSettle();
        await tester.tap(find.text(page.refreshTooltip));
      } else {
        await tester.tap(find.byTooltip(page.refreshTooltip));
      }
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
            .widget<DickServiceRefresh>(find.byType(DickServiceRefresh))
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
          ProviderScope(child: TestApp(child: page.build(api))),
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

  for (final page in [
    (
      name: 'Orders',
      build: (api) => DickServiceOrdersPage(api: api, token: 'test'),
      title: '暂无订单',
      action: '刷新',
      icon: AppGlyphs.logs,
    ),
    (
      name: 'Shop',
      build: (api) => DickServiceShopPage(api: api),
      title: '暂无可购买套餐',
      action: '刷新',
      icon: AppGlyphs.resources,
    ),
    (
      name: 'Tickets',
      build: (api) => DickServiceTicketsPage(api: api, token: 'test'),
      title: '暂无工单',
      action: '新建工单',
      icon: AppGlyphs.compose,
    ),
  ]) {
    testWidgets('${page.name}: empty state matches AOT child order and sizes', (
      tester,
    ) async {
      api.fail = false;
      await mount(tester, page.build(api));
      final empty = tester.widget<ListView>(find.byType(ListView).last);
      expect(empty.padding, const EdgeInsets.all(24));
      final icon = tester.widget<GlyphIcon>(findGlyph(page.icon));
      expect(icon.size, isNull);
      final title = tester.widget<Text>(find.text(page.title));
      expect(title.textAlign, TextAlign.center);
      expect(
        title.style?.fontSize,
        AppTextStyle.body.of(tester.element(find.text(page.title))).fontSize,
      );
      expect(find.widgetWithText(FilledButton, page.action), findsOneWidget);
      final initialSpacer = find.byWidgetPredicate(
        (widget) => widget is SizedBox && widget.height == 32,
      );
      expect(initialSpacer, findsOneWidget);
      final iconFinder = findGlyph(page.icon);
      final titleFinder = find.text(page.title);
      final buttonFinder = find.widgetWithText(FilledButton, page.action);
      expect(
        tester.getTopLeft(initialSpacer).dy,
        lessThan(tester.getTopLeft(iconFinder).dy),
      );
      expect(
        tester.getTopLeft(iconFinder).dy,
        lessThan(tester.getTopLeft(titleFinder).dy),
      );
      expect(
        tester.getTopLeft(titleFinder).dy,
        lessThan(tester.getTopLeft(buttonFinder).dy),
      );
    });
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
    for (final field in tester.widgetList<TextField>(find.byType(TextField))) {
      expect(field.enabled, isFalse);
    }
    api.ticketSubmission.completeError(Exception('ticket rejected'));
    await settle(tester);
    expect(find.text('ticket rejected'), findsOneWidget);
    for (final field in tester.widgetList<TextField>(find.byType(TextField))) {
      expect(field.enabled, isTrue);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('ticket priority selection falls back to zero for null', (
    tester,
  ) async {
    api.fail = false;
    api.ticketSubmission = Completer<void>();
    await mount(tester, DickServiceTicketsPage(api: api, token: 'test'));
    await tester.tap(find.byTooltip('创建工单'));
    await settle(tester);
    final dropdown = find.byType(DickServicePicker<int>);
    tester.widget<DickServicePicker<int>>(dropdown).onChanged!(2);
    await tester.pump();
    expect(tester.widget<DickServicePicker<int>>(dropdown).initialValue, 2);
    tester.widget<DickServicePicker<int>>(dropdown).onChanged!(null);
    await tester.pump();
    expect(tester.widget<DickServicePicker<int>>(dropdown).initialValue, 0);
    await tester.enterText(find.byType(TextField).at(0), 'subject');
    await tester.enterText(find.byType(TextField).at(1), 'message');
    await tester.tap(find.text('提交工单'));
    await tester.pump();
    await flushAsync(tester);
    expect(api.submittedLevel, 0);
    expect(tester.widget<DickServicePicker<int>>(dropdown).onChanged, isNull);
    api.ticketSubmission.completeError(Exception('selection fixture'));
    await settle(tester);
    expect(
      tester.widget<DickServicePicker<int>>(dropdown).onChanged,
      isNotNull,
    );
  });

  testWidgets('ticket priority defaults to zero when submitted unchanged', (
    tester,
  ) async {
    api
      ..fail = false
      ..ticketSubmission = Completer<void>();
    await mount(tester, DickServiceTicketsPage(api: api, token: 'test'));
    await tester.tap(find.byTooltip('创建工单'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).at(0), 'subject');
    await tester.enterText(find.byType(TextField).at(1), 'message');
    await tester.tap(find.text('提交工单'));
    await tester.pump();
    await flushAsync(tester);

    expect(api.submittedLevel, 0);
    api.ticketSubmission.completeError(Exception('default fixture'));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'ticket validation trims fields and failure allows a successful retry',
    (tester) async {
      api.fail = false;
      api.ticketSubmission = Completer<void>();
      await mount(tester, DickServiceTicketsPage(api: api, token: 'test'));
      await tester.tap(find.byTooltip('创建工单'));
      await settle(tester);
      await tester.enterText(find.byType(TextField).at(0), '   ');
      await tester.enterText(find.byType(TextField).at(1), ' message ');
      await tester.tap(find.text('提交工单'));
      await tester.pump();
      expect(find.text('请填写工单标题和内容'), findsOneWidget);
      expect(api.submissions, 0);
      await tester.enterText(find.byType(TextField).at(0), ' subject ');
      await tester.tap(find.text('提交工单'));
      await tester.pump();
      await flushAsync(tester);
      expect(api.submissions, 1);
      expect(api.submittedSubject, 'subject');
      expect(api.submittedMessage, 'message');
      expect(api.submittedLevel, 0);
      api.ticketSubmission.completeError(Exception('retry fixture'));
      await settle(tester);
      expect(find.text('retry fixture'), findsOneWidget);
      api.ticketSubmission = Completer<void>();
      await tester.tap(find.text('提交工单'));
      await tester.pump();
      await flushAsync(tester);
      expect(api.submissions, 2);
      expect(api.submittedLevel, 0);
      api.ticketSubmission.complete();
      await settle(tester);
      expect(find.text('提交工单'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(api.loads, 2);
    },
  );
}

Finder findGlyph(Glyph glyph) => find.byWidgetPredicate(
  (widget) => widget is GlyphIcon && widget.glyph == glyph,
);
