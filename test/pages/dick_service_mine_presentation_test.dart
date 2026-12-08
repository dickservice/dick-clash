import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/pages/dick_service/mine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fl_clash/pages/dick_service/_common.dart';
import 'package:flutter/widgets.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/ui/icons/app_glyphs.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

const _token = 'offline-mine-presentation';

class _NoNetworkAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  bool closed = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    throw StateError('Unexpected transport request in Mine presentation test');
  }

  @override
  void close({bool force = false}) {
    closed = true;
  }
}

class _OfflineApi extends DickServiceApi {
  _OfflineApi(_NoNetworkAdapter adapter)
    : super(
        dio: Dio(BaseOptions(baseUrl: 'https://mine-presentation.invalid'))
          ..httpClientAdapter = adapter,
      );

  final requests = <Completer<DickServiceSubscribe>>[];
  final tokens = <String>[];

  @override
  Future<DickServiceSubscribe> fetchSubscribe(String token) {
    tokens.add(token);
    final request = Completer<DickServiceSubscribe>();
    requests.add(request);
    return request.future;
  }
}

DickServiceSubscribe _plan({int? resetDay, int quota = 1000, int used = 250}) =>
    DickServiceSubscribe(
      planName: '离线套餐',
      hasActivePlan: true,
      expiredAt: 0,
      transferEnable: quota,
      u: used,
      d: 0,
      resetDay: resetDay,
      planId: 1,
    );

// The model has no clock seam; pin only its time-dependent presentation inputs.
class _RenewingPlan extends DickServiceSubscribe {
  const _RenewingPlan({int used = 950})
    : super(
        planName: '离线套餐',
        hasActivePlan: true,
        expiredAt: 0,
        transferEnable: 1000,
        u: used,
        d: 0,
        resetDay: 3,
        planId: 1,
      );

  @override
  bool shouldWarnRenewal() => true;

  @override
  String remainingTimeText() => '剩余 2 天';
}

Finder _cardFor(String label) =>
    find.ancestor(of: find.text(label), matching: find.byType(Card)).last;

Column _cardColumn(WidgetTester tester, String label) {
  final card = tester.widget<Card>(_cardFor(label));
  return (card.child as Padding).child! as Column;
}

Finder _infoRow(String label) => find.byWidgetPredicate(
  (widget) =>
      widget is Row &&
      widget.children.any((child) => child is Text && child.data == label),
);

void _expectInfoRow(
  WidgetTester tester, {
  required String label,
  required String value,
  required Glyph icon,
}) {
  final finder = _infoRow(label);
  final row = tester.widget<Row>(finder);
  final theme = Theme.of(tester.element(finder));
  expect(row.mainAxisSize, MainAxisSize.max);
  expect(row.children, hasLength(5));
  final rowIcon = row.children[0] as GlyphIcon;
  expect(rowIcon.glyph, icon);
  expect(rowIcon.color, theme.colorScheme.onSurfaceVariant);
  expect((row.children[1] as SizedBox).width, 10);
  final rowLabel = row.children[2] as Text;
  expect(rowLabel.data, label);
  expect(
    rowLabel.style,
    AppTextStyle.body
        .of(tester.element(find.byType(Scaffold).last))
        .copyWith(color: theme.colorScheme.onSurfaceVariant),
  );
  expect(row.children[3], isA<Spacer>());
  final rowValue = row.children[4] as Text;
  expect(rowValue.data, value);
  expect(
    rowValue.style,
    AppTextStyle.body.of(
      tester.element(find.byType(Scaffold).last),
      emphasized: true,
    ),
  );
}

void _expectFilledCard(
  WidgetTester tester,
  String label, {
  bool alert = false,
}) {
  final cardFinder = _cardFor(label);
  final theme = Theme.of(tester.element(cardFinder));
  final card = tester.widget<Card>(cardFinder);
  expect(card.fill, alert ? theme.colorScheme.tertiaryContainer : isNull);
  expect(card.onPressed, isNull);
}

Future<void> _flushAsync(WidgetTester tester) async {
  // Preferences futures originate outside FakeAsync; drain both zones.
  for (var frame = 0; frame < 8; frame++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }
}

Future<void> _mount(
  WidgetTester tester,
  _OfflineApi api, {
  Brightness brightness = Brightness.light,
  Size size = const Size(800, 1600),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  await tester.pumpWidget(
    TestApp(
      wrapInProviderScope: true,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xff3f51b5),
          brightness: brightness,
        ),
      ),
      child: DickServiceMinePage(token: _token, api: api),
    ),
  );
  await _flushAsync(tester);
  expect(api.requests, hasLength(1));
  expect(api.tokens, [_token]);
}

Future<void> _succeed(
  WidgetTester tester,
  _OfflineApi api,
  DickServiceSubscribe subscribe,
) async {
  api.requests.last.complete(subscribe);
  await _flushAsync(tester);
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

Future<void> _fail(WidgetTester tester, _OfflineApi api) async {
  api.requests.last.completeError(Exception('offline presentation failure'));
  await _flushAsync(tester);
  await tester.pumpAndSettle();
  expect(find.text('我的信息加载失败'), findsOneWidget);
  expect(find.text('offline presentation failure'), findsOneWidget);
  expect(tester.takeException(), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Completer<SharedPreferences?> oldPreferences;
  late _NoNetworkAdapter adapter;
  late _OfflineApi api;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.sharedPreferencesCompleter.future;
  });

  setUp(() async {
    oldPreferences = preferences.sharedPreferencesCompleter;
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    preferences.sharedPreferencesCompleter = Completer<SharedPreferences?>()
      ..complete(prefs);
    adapter = _NoNetworkAdapter();
    api = _OfflineApi(adapter);
  });

  tearDown(() {
    preferences.sharedPreferencesCompleter = oldPreferences;
    api.dio.close();
    expect(adapter.requests, isEmpty);
  });

  testWidgets(
    'toolbar keeps outlined gift, logout, refresh order while loading',
    (tester) async {
      await _mount(tester, api);
      final toolbar = tester.widget<Scaffold>(find.byType(Scaffold));
      final actions = toolbar.iconActions;
      expect(actions.map((action) => action.tooltip), ['兑换码', '退出登录', '刷新']);
      expect(actions.map((action) => action.glyph), [
        AppGlyphs.sparkle,
        AppGlyphs.export,
        AppGlyphs.refresh,
      ]);
      expect(actions.every((action) => action.onPressed != null), isTrue);
      expect(find.byType(ActivityIndicator), findsOneWidget);
      expect(
        find.descendant(of: find.byType(ListView), matching: find.byType(Card)),
        findsNothing,
      );
      await _succeed(tester, api, _plan());
      expect(find.byType(ActivityIndicator), findsNothing);
      expect(find.text('我的'), findsOneWidget);
    },
  );

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets('summary and info rows follow $brightness theme contracts', (
      tester,
    ) async {
      await _mount(
        tester,
        api,
        brightness: brightness,
        size: Size(brightness == Brightness.dark ? 320 : 800, 1800),
      );
      await _succeed(tester, api, _plan(resetDay: 3));
      final titleFinder = find.text('当前套餐');
      final theme = Theme.of(tester.element(titleFinder));
      expect(theme.brightness, brightness);
      expect(
        tester.widget<Text>(titleFinder).style,
        AppTextStyle.footnote
            .of(tester.element(find.byType(Scaffold).last))
            .copyWith(color: theme.colorScheme.onSurfaceVariant),
      );
      expect(
        tester.widget<Text>(find.text('离线套餐')).style,
        AppTextStyle.title2.of(
          tester.element(find.byType(Scaffold).last),
          emphasized: true,
        ),
      );
      final column = _cardColumn(tester, '当前套餐');
      expect(column.crossAxisAlignment, CrossAxisAlignment.start);
      expect(column.children, hasLength(5));
      expect(column.children[0], isA<Row>());
      expect((column.children[1] as SizedBox).height, 18);
      expect((column.children[3] as SizedBox).height, 10);
      expect(
        tester.getTopLeft(_infoRow('剩余时间')).dy -
            tester.getBottomLeft(find.byWidget(column.children[0])).dy,
        closeTo(18, 0.001),
      );
      expect(
        find.descendant(of: _cardFor('当前套餐'), matching: find.byType(Wrap)),
        findsNothing,
      );
      _expectInfoRow(
        tester,
        label: '剩余时间',
        value: '长期有效',
        icon: AppGlyphs.clock,
      );
      _expectInfoRow(
        tester,
        label: '重置流量',
        value: '3 天后',
        icon: AppGlyphs.reset,
      );
      final remaining = tester.getRect(_infoRow('剩余时间'));
      final reset = tester.getRect(_infoRow('重置流量'));
      expect(remaining.left, reset.left);
      expect(remaining.right, reset.right);
      expect(reset.top - remaining.bottom, closeTo(10, 0.001));
      final summary = tester.widget<Card>(_cardFor('当前套餐'));
      expect(
        remaining.width,
        closeTo(tester.getSize(find.byWidget(column)).width, 0.001),
      );
      expect((summary.child as Padding).padding, const EdgeInsets.all(18));
      _expectFilledCard(tester, '当前套餐');
      expect(findGlyph(AppGlyphs.clock), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final resetDay in <int?>[null, 0, -1]) {
    testWidgets('reset info is present for every non-null day: $resetDay', (
      tester,
    ) async {
      await _mount(tester, api);
      await _succeed(tester, api, _plan(resetDay: resetDay));
      final column = _cardColumn(tester, '当前套餐');
      expect(column.children, hasLength(resetDay == null ? 3 : 5));
      expect(
        _infoRow('重置流量'),
        resetDay == null ? findsNothing : findsOneWidget,
      );
      if (resetDay != null) {
        expect(find.text('$resetDay 天后'), findsOneWidget);
        expect((column.children[3] as SizedBox).height, 10);
      }
      expect(find.text('账号提醒'), findsNothing);
      expect(_cardFor('当前套餐'), findsOneWidget);
      expect(_cardFor('剩余流量'), findsOneWidget);
      expect(_cardFor('兑换码兑换'), findsOneWidget);
    });
  }

  testWidgets('four filled cards preserve body order, typography and spacing', (
    tester,
  ) async {
    await _mount(tester, api);
    await _succeed(tester, api, const _RenewingPlan());
    for (final label in ['当前套餐', '账号提醒', '剩余流量', '兑换码兑换']) {
      expect(_cardFor(label), findsOneWidget);
    }
    for (final label in ['当前套餐', '账号提醒', '剩余流量', '兑换码兑换']) {
      _expectFilledCard(tester, label, alert: label == '账号提醒');
    }
    final list = tester.widget<ListView>(find.byType(ListView));
    expect(list.padding, const EdgeInsets.fromLTRB(16, 12, 16, 24));
    final topPositions = [
      '当前套餐',
      '账号提醒',
      '剩余流量',
      '兑换码兑换',
    ].map((label) => tester.getTopLeft(_cardFor(label)).dy).toList();
    for (var index = 1; index < topPositions.length; index++) {
      expect(topPositions[index], greaterThan(topPositions[index - 1]));
    }
    final theme = Theme.of(tester.element(find.text('剩余流量')));
    final traffic = _cardColumn(tester, '剩余流量');
    final heading = traffic.children[0] as Text;
    expect(
      heading.style,
      AppTextStyle.headline.of(
        tester.element(find.byType(Scaffold).last),
        emphasized: true,
      ),
    );
    expect((traffic.children[1] as SizedBox).height, 12);
    final remaining = traffic.children[2] as Text;
    expect(remaining.data, '50B');
    expect(
      remaining.style,
      AppTextStyle.largeTitle.of(
        tester.element(find.byType(Scaffold).last),
        emphasized: true,
      ),
    );
    expect((traffic.children[3] as SizedBox).height, 12);
    expect((traffic.children[5] as SizedBox).height, 12);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.95,
    );
    final chipWrap = traffic.children[6] as Wrap;
    expect(chipWrap.spacing, 12);
    expect(chipWrap.runSpacing, 8);
    expect(find.text('已用 950B'), findsOneWidget);
    expect(find.text('总量 1000B'), findsOneWidget);
    for (final chip in tester.widgetList<Chip>(find.byType(Chip))) {
      expect(chip.selected, isFalse);
      expect(chip.onDeleted, isNull);
    }
    final alert = _cardColumn(tester, '账号提醒');
    expect(alert.children, hasLength(5));
    final alertHeading = (alert.children[0] as Row).children.last as Text;
    expect(
      alertHeading.style,
      AppTextStyle.headline
          .of(tester.element(find.byType(Scaffold).last))
          .copyWith(color: theme.colorScheme.onTertiaryContainer),
    );
    expect((alert.children[1] as SizedBox).height, 10);
    expect(find.textContaining('套餐即将到期：'), findsNothing);
    expect((alert.children[2] as Text).data, startsWith('流量剩余不足 10%：剩余 50B'));
    expect((alert.children[3] as SizedBox).height, 12);
    final reset = alert.children[4] as Align;
    expect(reset.alignment, Alignment.centerRight);
    expect(find.widgetWithText(FilledButton, '重置流量'), findsOneWidget);
    final actionColumn = _cardColumn(tester, '兑换码兑换');
    expect(
      actionColumn.children
          .where((child) => child.runtimeType.toString() == '_MineActionRow')
          .map((row) => ((row as dynamic).title as Text).data),
      ['兑换码兑换', '重置订阅', '退出登录'],
    );
  });

  for (final fixture in [
    (name: 'renewal only', plan: const _RenewingPlan(used: 250), renewal: true),
    (name: 'traffic only', plan: _plan(used: 900), renewal: false),
  ]) {
    testWidgets('single alert branch uses its 10 dp gap: ${fixture.name}', (
      tester,
    ) async {
      await _mount(tester, api);
      await _succeed(tester, api, fixture.plan);
      if (fixture.renewal) {
        expect(find.text('账号提醒'), findsNothing);
        expect(find.textContaining('套餐即将到期：'), findsNothing);
        return;
      }
      final alert = _cardColumn(tester, '账号提醒');
      expect(alert.children, hasLength(5));
      expect((alert.children[1] as SizedBox).height, 10);
      expect(
        find.textContaining('套餐即将到期：'),
        fixture.renewal ? findsOneWidget : findsNothing,
      );
      expect(
        find.textContaining('流量剩余不足 10%：'),
        fixture.renewal ? findsNothing : findsOneWidget,
      );
      expect(
        find.widgetWithText(FilledButton, '重置流量'),
        fixture.renewal ? findsNothing : findsOneWidget,
      );
    });
  }

  testWidgets('real FutureBuilder builder spins for every non-done snapshot', (
    tester,
  ) async {
    await _mount(tester, api);
    final finder = find.byType(FutureBuilder<DickServiceSubscribe>);
    final builder = tester.widget<FutureBuilder<DickServiceSubscribe>>(finder);
    final context = tester.element(finder);
    for (final state in [
      ConnectionState.none,
      ConnectionState.waiting,
      ConnectionState.active,
    ]) {
      for (final snapshot in [
        const AsyncSnapshot<DickServiceSubscribe>.nothing().inState(state),
        AsyncSnapshot<DickServiceSubscribe>.withData(state, _plan()),
        AsyncSnapshot<DickServiceSubscribe>.withError(
          state,
          StateError('stale error'),
        ),
      ]) {
        final result = builder.builder(context, snapshot);
        expect(result, isA<Center>());
        expect((result as Center).child, isA<ActivityIndicator>());
      }
    }
    await _succeed(tester, api, _plan());
    expect(find.byType(ListView), findsOneWidget);
  });

  testWidgets('initial, toolbar, retry and refresh failures stay observed', (
    tester,
  ) async {
    await _mount(tester, api);
    await _fail(tester, api);
    final errorList = tester.widget<ListView>(find.byType(ListView));
    expect(errorList.physics, isA<AlwaysScrollableScrollPhysics>());
    expect(errorList.padding, const EdgeInsets.all(24));
    final icon = tester.widget<GlyphIcon>(findGlyph(AppGlyphs.account));
    final theme = Theme.of(tester.element(find.text('我的信息加载失败')));
    expect(icon.size, 56);
    expect(icon.color, theme.colorScheme.error);
    expect(
      tester.widget<Text>(find.text('offline presentation failure')).style,
      AppTextStyle.body
          .of(tester.element(find.byType(Scaffold).last))
          .copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
    await tester.tap(find.byTooltip('刷新'));
    await _flushAsync(tester);
    expect(api.requests, hasLength(2));
    expect(find.byType(ActivityIndicator), findsOneWidget);
    await _fail(tester, api);
    await tester.tap(find.widgetWithText(FilledButton, '重试'));
    await _flushAsync(tester);
    expect(api.requests, hasLength(3));
    await _fail(tester, api);
    var finished = false;
    final refresh = tester
        .widget<DickServiceRefresh>(find.byType(DickServiceRefresh))
        .onRefresh()
        .then((_) => finished = true);
    await _flushAsync(tester);
    expect(api.requests, hasLength(4));
    expect(finished, isFalse);
    await _fail(tester, api);
    await refresh;
    expect(finished, isTrue);
    await tester.tap(find.widgetWithText(FilledButton, '重试'));
    await _flushAsync(tester);
    expect(api.requests, hasLength(5));
    await _succeed(tester, api, _plan());
    expect(find.text('我的信息加载失败'), findsNothing);
    expect(api.tokens, everyElement(_token));
  });

  testWidgets('short error keeps pull-to-retry usable', (tester) async {
    await _mount(tester, api);
    await _fail(tester, api);
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.maxScrollExtent, 0);
    final bounds = tester.getRect(find.byType(ListView));
    await tester.dragFrom(
      Offset(bounds.center.dx, bounds.top + 100),
      const Offset(0, 450),
    );
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
      await _flushAsync(tester);
    }
    expect(api.requests, hasLength(2));
    await _fail(tester, api);
  });

  testWidgets('late initial failure after disposal leaves caller API open', (
    tester,
  ) async {
    await _mount(tester, api);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(adapter.closed, isFalse);
    api.requests.single.completeError(Exception('late offline failure'));
    await _flushAsync(tester);
    expect(tester.takeException(), isNull);
    expect(adapter.requests, isEmpty);
  });

  testWidgets('pending refresh failure is observed even after disposal', (
    tester,
  ) async {
    await _mount(tester, api);
    await _succeed(tester, api, _plan());
    var finished = false;
    final refresh = tester
        .widget<DickServiceRefresh>(find.byType(DickServiceRefresh))
        .onRefresh()
        .then((_) => finished = true);
    await _flushAsync(tester);
    expect(api.requests, hasLength(2));
    expect(finished, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    api.requests.last.completeError(Exception('late refresh failure'));
    await _flushAsync(tester);
    await refresh;
    expect(finished, isTrue);
    expect(adapter.closed, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'presentation changes retain reset guard and confirmation gates',
    (tester) async {
      await _mount(tester, api);
      await _succeed(tester, api, _plan(used: 950));
      await tester.tap(find.widgetWithText(FilledButton, '重置流量'));
      await tester.pumpAndSettle();
      expect(find.text('当前套餐没有可用的重置流量价格，请到官网处理'), findsOneWidget);
      await tester.tap(find.text('重置订阅'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '继续'));
      await tester.pumpAndSettle();
      expect(find.text('再次确认'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('退出登录'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(find.byType(DickServiceMinePage), findsOneWidget);
      expect(api.requests, hasLength(1));
      expect(adapter.requests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}

Finder findGlyph(Glyph glyph) => find.byWidgetPredicate(
  (widget) => widget is GlyphIcon && widget.glyph == glyph,
);
