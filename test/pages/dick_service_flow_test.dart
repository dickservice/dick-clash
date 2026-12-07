import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/pages/dick_service/login.dart';
import 'package:fl_clash/pages/dick_service/mine.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

const _token = 'offline-flow-token';
const _subscriptionUrl = 'https://subscription.invalid/account.yaml';
const _yaml = 'proxies: []\nproxy-groups: []\nrules: []\n';
const _expiry = 4102444800; // 2100-01-01, Unix seconds (not milliseconds).

class _Core extends Mock implements CoreHandlerInterface {}

class _Client extends Mock implements HttpClient {}

class _Request extends Mock implements HttpClientRequest {}

class _Headers extends Mock implements HttpHeaders {}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.bytes, this.headers);
  final List<int> bytes;
  @override
  final HttpHeaders headers;
  @override
  int get statusCode => 200;
  @override
  String get reasonPhrase => 'OK';
  @override
  bool get isRedirect => false;
  @override
  List<RedirectInfo> get redirects => const [];
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(bytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Exchange {
  _Exchange(this.method, this.uri);
  final String method;
  final Uri uri;
  final headers = <String, Object>{};
  final body = <int>[];
}

/// Intercepts even internally constructed DickServiceApi instances and the
/// private Request._clashDio. No socket, DNS lookup, TLS or real server is used.
class _OfflineHttp extends HttpOverrides {
  final exchanges = <_Exchange>[];
  final unexpected = <String>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = _Client();
    when(() => client.openUrl(any(), any())).thenAnswer((invocation) async {
      final exchange = _Exchange(
        invocation.positionalArguments[0] as String,
        invocation.positionalArguments[1] as Uri,
      );
      exchanges.add(exchange);
      final request = _Request();
      final headers = _Headers();
      when(() => request.headers).thenReturn(headers);
      when(
        () => headers.set(
          any(),
          any(),
          preserveHeaderCase: any(named: 'preserveHeaderCase'),
        ),
      ).thenAnswer((call) {
        exchange.headers[(call.positionalArguments[0] as String)
                .toLowerCase()] =
            call.positionalArguments[1] as Object;
      });
      when(() => request.addStream(any())).thenAnswer((call) async {
        await for (final bytes
            in call.positionalArguments[0] as Stream<List<int>>) {
          exchange.body.addAll(bytes);
        }
      });
      when(() => request.close()).thenAnswer((_) async => _respond(exchange));
      return request;
    });
    return client;
  }

  HttpClientResponse _respond(_Exchange exchange) {
    final uri = exchange.uri;
    final apiHost = Uri.parse(DickServiceApi.baseUrl).host;
    Object? data;
    var isYaml = false;
    if (uri.host == apiHost &&
        uri.path == DickServiceApi.epLogin &&
        exchange.method == 'POST') {
      data = {'token': _token};
    } else if (uri.host == apiHost &&
        exchange.method == 'GET' &&
        uri.path == DickServiceApi.epGetSubscribe) {
      data = {
        'plan_id': 7,
        'plan': {'name': 'Offline E2E plan'},
        'subscribe_url': _subscriptionUrl,
        'transfer_enable': 1000000,
      };
    } else if (uri.host == apiHost &&
        exchange.method == 'GET' &&
        uri.path == DickServiceApi.epUserInfo) {
      data = {'expired_at': _expiry};
    } else if (uri.toString() == _subscriptionUrl && exchange.method == 'GET') {
      isYaml = true;
    } else {
      unexpected.add('${exchange.method} $uri');
      throw StateError('Offline fixture refuses ${exchange.method} $uri');
    }
    final headers = _Headers();
    when(() => headers.forEach(any())).thenAnswer((call) {
      final visit =
          call.positionalArguments[0] as void Function(String, List<String>);
      visit('content-type', [isYaml ? 'text/yaml' : 'application/json']);
      if (isYaml) {
        visit('subscription-userinfo', [
          'upload=10; download=20; total=1000000; expire=$_expiry',
        ]);
      }
    });
    return _Response(
      utf8.encode(isYaml ? _yaml : jsonEncode({'data': data})),
      headers,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  registerFallbackValue(Uri.parse('https://unused.invalid'));
  // Mocktail's any() for Stream<List<int>> in HttpClientRequest.addStream.
  registerFallbackValue(const Stream<List<int>>.empty());

  testWidgets(
    'offline login imports through real action, then exact-URL logout cleans up',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await preferences.sharedPreferencesCompleter.future;
      final prefs = await SharedPreferences.getInstance();
      final oldPreferences = preferences.sharedPreferencesCompleter;
      preferences.sharedPreferencesCompleter = Completer()..complete(prefs);
      final root = Directory.systemTemp.createTempSync('dick_flow_');
      final oldSupportDirectory = AppPath.supportDirectory;
      final oldTemporaryDirectory = AppPath.temporaryDirectory;
      final oldCacheDirectory = AppPath.cacheDirectory;
      final oldDownloadDirectory = AppPath.downloadDirectory;
      AppPath.supportDirectory = () async => root;
      AppPath.temporaryDirectory = () async => root;
      AppPath.cacheDirectory = () async => root;
      AppPath.downloadDirectory = () async => root;
      await appPath.rebind();
      final oldHttp = HttpOverrides.current;
      final http = _OfflineHttp();
      HttpOverrides.global = http;
      final core = _Core();
      final validating = Completer<String>();
      final allowValidation = Completer<String?>();
      when(() => core.validateConfig(any())).thenAnswer((call) async {
        final path = call.positionalArguments.single as String;
        expect(await File(path).readAsString(), _yaml);
        validating.complete(path);
        return allowValidation.future;
      });
      when(
        () => core.convertProxies(any()),
      ).thenAnswer((_) async => const <Map<String, dynamic>>[]);
      when(() => core.clearEffect(any())).thenAnswer((_) async => '');
      final container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles()),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
        ],
      );
      // The real application watches selection through its surrounding
      // scaffold. This minimal page harness does not: keep the auto-dispose
      // provider listened to so its real setter survives subsequent pumps.
      final selectionSubscription = container.listen<int?>(
        currentProfileIdProvider,
        (_, _) {},
        fireImmediately: true,
      );
      globalState.container = container;
      var completions = 0;
      Profile? profileAtCompletion;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        selectionSubscription.close();
        container.dispose();
        HttpOverrides.global = oldHttp;
        // Rebind while every path provider is still a host-safe callback;
        // restoring the platform callbacks first would invoke unavailable
        // path_provider methods during teardown on the test host.
        AppPath.supportDirectory = () async => Directory.systemTemp;
        AppPath.temporaryDirectory = () async => Directory.systemTemp;
        AppPath.cacheDirectory = () async => Directory.systemTemp;
        AppPath.downloadDirectory = () async => Directory.systemTemp;
        await appPath.rebind();
        AppPath.supportDirectory = oldSupportDirectory;
        AppPath.temporaryDirectory = oldTemporaryDirectory;
        AppPath.cacheDirectory = oldCacheDirectory;
        AppPath.downloadDirectory = oldDownloadDirectory;
        preferences.sharedPreferencesCompleter = oldPreferences;
        await root.delete(recursive: true);
      });

      Future<void> drainUntil(bool Function() done) async {
        // Dio schedules interceptor work with Future/zero-duration timers in
        // the zone where the widget event started. runAsync alone does not
        // advance that fake-clock zone; pump alone cannot finish disk I/O.
        // Alternate both clocks so neither kind of continuation is stranded.
        for (var i = 0; i < 200 && !done(); i++) {
          await tester.pump(const Duration(milliseconds: 10));
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          });
        }
        await tester.pump();
        expect(
          done(),
          isTrue,
          reason:
              'Offline flow did not reach its expected checkpoint. '
              'Wire: ${http.exchanges.map((e) => '${e.method} ${e.uri.path} '
                  'bodyBytes=${e.body.length}').join(' -> ')}; '
              'unexpected=${http.unexpected}; '
              'UI=${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).toList()}',
        );
      }

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TestApp(
            child: DickServiceLoginPage(
              onComplete: () {
                completions++;
                profileAtCompletion = container.read(profilesProvider).single;
                expect(prefs.getString(kDickServiceAuthDataKey), _token);
                expect(
                  prefs.getString(
                    DickServiceExpiryCacheStore.kSubscribeCacheSignature,
                  ),
                  isNotEmpty,
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).at(0),
        '  offline@example.invalid  ',
      );
      await tester.enterText(
        find.byType(TextField).at(1),
        'not-a-real-password',
      );
      await tester.tap(find.text('登录并导入订阅'));
      await tester.pump();
      await drainUntil(() => validating.isCompleted);
      expect(
        completions,
        0,
        reason: 'Completion must wait for validation and file persistence',
      );
      expect(container.read(profilesProvider), isEmpty);
      expect(find.text('正在导入...'), findsOneWidget);
      expect(prefs.getBool(DickServiceExpiryCacheStore.kBootstrapDone), isTrue);
      final cache = await tester.runAsync(
        () => DickServiceExpiryCacheStore(prefs).load(),
      );
      expect(cache!.signatureValid, isTrue);
      expect(cache.cachedHasActivePlan, isTrue);
      expect(cache.cachedPlanName, 'Offline E2E plan');
      expect(cache.cachedExpiredAt, _expiry);
      expect(cache.isExpired, isFalse);
      expect(cache.lastSubscribeSyncAt, greaterThan(0));
      expect(cache.lastLocalCheckAt, greaterThan(0));

      allowValidation.complete(null);
      await drainUntil(() => completions == 1);
      await tester.pumpAndSettle();
      final bound = profileAtCompletion!;
      expect(bound.isDickServiceBound, isTrue);
      expect(bound.url, kDickServiceBoundSubscribeUrl);
      expect(bound.label, 'Dick Service');
      expect(bound.lastUpdateDate, isNotNull);
      expect(
        bound.subscriptionInfo,
        const SubscriptionInfo(
          upload: 10,
          download: 20,
          total: 1000000,
          expire: _expiry,
        ),
      );
      expect(container.read(currentProfileIdProvider), bound.id);
      expect(container.read(currentPageLabelProvider), PageLabel.profiles);
      final saved = await tester.runAsync(
        () async => (await bound.file).readAsString(),
      );
      expect(saved, _yaml);
      verify(() => core.validateConfig(any())).called(1);
      verifyNever(() => core.convertProxies(any()));
      expect(http.exchanges.map((e) => e.uri.path), [
        DickServiceApi.epLogin,
        DickServiceApi.epGetSubscribe, // login validates URL
        DickServiceApi.epGetSubscribe, // login page account refresh
        DickServiceApi.epUserInfo,
        DickServiceApi.epGetSubscribe, // Profile.update resolves bound URL
        '/account.yaml',
      ]);
      expect(jsonDecode(utf8.decode(http.exchanges.first.body)), {
        'email': 'offline@example.invalid',
        'password': 'not-a-real-password',
      });

      // APK-compatible logout removes exact resolved URLs, NOT the static marker.
      // Keep that distinction explicit rather than pretending the bound profile
      // is removed by the current implementation.
      // Explicit IDs avoid generating a Snowflake under the widget fake clock
      // after the real-async import generated one under the wall clock.
      final legacy = bound.copyWith(
        id: bound.id + 1,
        label: 'Resolved URL profile',
        url: _subscriptionUrl,
      );
      final unrelated = bound.copyWith(
        id: bound.id + 2,
        label: 'Unrelated',
        url: 'https://unrelated.invalid/sub',
      );
      container.read(profilesActionProvider.notifier).putProfile(legacy);
      container.read(profilesActionProvider.notifier).putProfile(unrelated);
      container.read(currentProfileIdProvider.notifier).value = legacy.id;
      final legacyPath = await tester.runAsync(() async {
        final file = await legacy.file;
        await file.writeAsString(_yaml);
        return file.path;
      });
      await prefs.setString('dick_service_last_account_alert', 'stale-alert');
      await tester.runAsync(() => DickServiceExpiryCacheStore(prefs).clear());
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TestApp(child: DickServiceMinePage()),
        ),
      );
      await drainUntil(() => http.exchanges.length == 8);
      await tester.pumpAndSettle();
      final mineCache = await tester.runAsync(
        () => DickServiceExpiryCacheStore(prefs).load(),
      );
      expect(mineCache!.signatureValid, isTrue);
      expect(mineCache.cachedHasActivePlan, isTrue);
      expect(mineCache.cachedPlanName, 'Offline E2E plan');
      expect(mineCache.cachedExpiredAt, _expiry);
      expect(mineCache.lastSubscribeSyncAt, greaterThan(0));
      await tester.tap(find.byTooltip('退出登录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(prefs.getString(kDickServiceAuthDataKey), _token);
      expect(container.read(profilesProvider), hasLength(3));
      await tester.tap(find.byTooltip('退出登录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('退出'));
      await tester.pump();
      // del() updates the list before deleteProfile finishes real file I/O,
      // Core cleanup and selection fallback. The replacement route is the
      // observable end of that chain, not merely disappearance from the list.
      await drainUntil(
        () =>
            !container.read(profilesProvider).any((p) => p.id == legacy.id) &&
            find.byType(DickServiceLoginPage).evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(find.byType(DickServiceLoginPage), findsOneWidget);
      expect(prefs.containsKey(kDickServiceAuthDataKey), isFalse);
      expect(prefs.containsKey('dick_service_last_account_alert'), isFalse);
      expect(
        prefs.getBool(DickServiceExpiryCacheStore.kBootstrapDone),
        isFalse,
      );
      for (final key in [
        DickServiceExpiryCacheStore.kCachedExpiredAt,
        DickServiceExpiryCacheStore.kCachedHasActivePlan,
        DickServiceExpiryCacheStore.kCachedPlanName,
        DickServiceExpiryCacheStore.kLastSubscribeSyncAt,
        DickServiceExpiryCacheStore.kLastLocalCheckAt,
        DickServiceExpiryCacheStore.kSubscribeCacheSignature,
      ]) {
        expect(prefs.containsKey(key), isFalse, reason: '$key must be cleared');
      }
      expect(prefs.getBool(DickServiceExpiryCacheStore.kExpiredLock), isFalse);
      expect(container.read(profilesProvider).map((p) => p.id), [
        bound.id,
        unrelated.id,
      ]);
      expect(container.read(currentProfileIdProvider), bound.id);
      expect(await tester.runAsync(() => File(legacyPath!).exists()), isFalse);
      verify(() => core.clearEffect(legacy.id)).called(1);
      expect(completions, 1);
      expect(http.exchanges, hasLength(9));
      expect(http.exchanges.last.uri.path, DickServiceApi.epGetSubscribe);
      expect(http.unexpected, isEmpty);
      for (final exchange in http.exchanges.where(
        (e) => e.uri.host == Uri.parse(DickServiceApi.baseUrl).host,
      )) {
        if (exchange.uri.path != DickServiceApi.epLogin) {
          expect(exchange.headers['authorization'], _token);
        }
        final canonical = [
          exchange.method,
          exchange.uri.path,
          exchange.headers['x-client-ts'],
          exchange.headers['x-client-nonce'],
          sha256.convert(exchange.body).toString(),
        ].join('\n');
        expect(
          exchange.headers['x-client-sign'],
          Hmac(
            sha256,
            utf8.encode(DickServiceApi.hmacKeyHexLike),
          ).convert(utf8.encode(canonical)).toString(),
        );
      }
      expect(tester.takeException(), isNull);
    },
  );
}
