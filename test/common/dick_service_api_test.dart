import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import 'package:flutter_test/flutter_test.dart';

class _Adapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final Map<String, Object?> responses;
  final Map<String, int> statusCodes;
  final Map<String, Object?> rawResponses;

  _Adapter({
    this.responses = const {},
    this.statusCodes = const {},
    this.rawResponses = const {},
  });

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final data =
        responses[options.path] ??
        responses[options.uri.path] ??
        (options.uri.path == DickServiceApi.epGetSubscribe
            ? {
                'plan_id': 3,
                'plan': {'name': 'Example', 'reset_price': 600},
                'subscribe_url': 'https://example.com/sub',
              }
            : {
                'plan': {'name': 'Example'},
                'expired_at': 2000000000,
              });
    final statusCode =
        statusCodes[options.path] ?? statusCodes[options.uri.path] ?? 200;
    return ResponseBody.fromString(
      jsonEncode(
        rawResponses.containsKey(options.uri.path)
            ? rawResponses[options.uri.path]
            : {'data': data},
      ),
      statusCode,
      headers: {
        'content-type': ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('default transport settings preserve the AOT behavior', () {
    final api = DickServiceApi();
    addTearDown(api.dio.close);

    expect(DickServiceApi.baseUrl, 'https://apiapi.dicksupport.top');
    expect(api.dio.options.baseUrl, DickServiceApi.baseUrl);
    expect(api.dio.options.connectTimeout, const Duration(seconds: 8));
    expect(api.dio.options.receiveTimeout, const Duration(seconds: 25));
    final validateStatus = api.dio.options.validateStatus;
    expect(validateStatus(401), isTrue);
    expect(validateStatus(499), isTrue);
    expect(validateStatus(500), isFalse);
    expect(validateStatus(null), isFalse);
  });

  test(
    'subscription URL resolution returns null for request and parse errors',
    () async {
      final requestFailureAdapter = _Adapter(
        statusCodes: {DickServiceApi.epGetSubscribe: 500},
      );
      final requestFailureDio = Dio(
        BaseOptions(baseUrl: DickServiceApi.baseUrl),
      )..httpClientAdapter = requestFailureAdapter;
      final requestFailureApi = DickServiceApi(dio: requestFailureDio);
      expect(
        await requestFailureApi.fetchSubscribeUrlFromAuthData('fixture'),
        isNull,
      );
      requestFailureDio.close();

      final parseFailureAdapter = _Adapter(
        rawResponses: {DickServiceApi.epGetSubscribe: 'verification page'},
      );
      final parseFailureDio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
        ..httpClientAdapter = parseFailureAdapter;
      final parseFailureApi = DickServiceApi(dio: parseFailureDio);
      expect(
        await parseFailureApi.fetchSubscribeUrlFromAuthData('fixture'),
        isNull,
      );
      expect(await parseFailureApi.fetchSubscribeUrlFromAuthData(null), isNull);
      expect(parseFailureAdapter.requests, hasLength(1));
      parseFailureDio.close();
    },
  );

  test(
    '4xx API envelopes reach response parsing instead of Dio errors',
    () async {
      final adapter = _Adapter(
        statusCodes: {DickServiceApi.epGetSubscribe: 401},
        rawResponses: {
          DickServiceApi.epGetSubscribe: {
            'status': 'fail',
            'message': 'authorization expired',
          },
        },
      );
      final api = DickServiceApi()..dio.httpClientAdapter = adapter;
      addTearDown(api.dio.close);

      await expectLater(
        api.getSubscribe('fixture'),
        throwsA(
          predicate(
            (error) =>
                error is Exception &&
                error is! DioException &&
                error.toString().contains('authorization expired'),
          ),
        ),
      );
      expect(adapter.requests, hasLength(1));
    },
  );

  test('user info unwrap preserves the AOT map type boundary', () async {
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl));
    addTearDown(dio.close);
    final api = DickServiceApi(dio: dio);
    Object? payload;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.resolve(
          Response<dynamic>(requestOptions: options, data: payload),
        ),
      ),
    );

    final typed = <String, dynamic>{'name': 'nested'};
    payload = <String, dynamic>{'name': 'outer', 'data': typed};
    expect(await api.fetchUserInfo('fixture'), same(typed));

    for (final nested in <Map<dynamic, dynamic>>[
      <dynamic, dynamic>{'name': 'nested'},
      <int, dynamic>{1: 'nested'},
    ]) {
      final outer = <String, dynamic>{'name': 'outer', 'data': nested};
      payload = outer;
      expect(await api.fetchUserInfo('fixture'), same(outer));
    }
  });

  test(
    'remaining JSON requests preserve non-map validation branches',
    () async {
      for (final payload in ['verification page', <Object?>[], 7, null]) {
        final adapter = _Adapter(
          rawResponses: {
            for (final path in [
              DickServiceApi.epUserInfo,
              DickServiceApi.epGetSubscribe,
              DickServiceApi.epOrderFetch,
              DickServiceApi.epTicketFetch,
              DickServiceApi.epOrderSave,
              DickServiceApi.epOrderCheckout,
              DickServiceApi.epOrderCancel,
              DickServiceApi.epResetSecurity,
            ])
              path: payload,
          },
        );
        final dio = Dio(
          BaseOptions(
            baseUrl: DickServiceApi.baseUrl,
            responseType: ResponseType.plain,
          ),
        )..httpClientAdapter = adapter;
        final api = DickServiceApi(dio: dio);
        final message = payload is String ? '返回了验证页面' : '返回格式异常';
        for (final call in <Future<Object?> Function()>[
          () => api.fetchUserInfo('fixture'),
          () => api.getSubscribe('fixture'),
          () => api.fetchOrders('fixture'),
          () => api.fetchTickets('fixture'),
          () => api.createOrder('fixture', 'month_price', 1),
          () => api.checkoutOrder('fixture', 'fixture', 1),
          () async {
            await api.cancelOrder('fixture', 'fixture');
            return null;
          },
          () => api.resetSecurity('fixture'),
        ]) {
          await expectLater(
            call(),
            throwsA(
              predicate(
                (error) =>
                    error is Exception &&
                    error is! DioException &&
                    error.toString().contains(message),
              ),
            ),
          );
        }
        expect(adapter.requests, hasLength(8));
        expect(
          adapter.requests.every(
            (request) => request.responseType == ResponseType.json,
          ),
          isTrue,
        );
        dio.close();
      }
    },
  );

  test('order and ticket results are fixed-length but writable', () async {
    for (final rows in [
      <Object?>[],
      <Object?>[
        {'id': 1},
      ],
    ]) {
      final adapter = _Adapter(
        responses: {
          DickServiceApi.epOrderFetch: rows,
          DickServiceApi.epTicketFetch: rows,
        },
      );
      final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
        ..httpClientAdapter = adapter;
      final api = DickServiceApi(dio: dio);
      final orders = await api.fetchOrders('fixture');
      final tickets = await api.fetchTickets('fixture');
      expect(
        () => orders.add(DickServiceUserOrder.fromJson({'id': 2})),
        throwsUnsupportedError,
      );
      expect(
        () => tickets.add(DickServiceTicket.fromJson({'id': 2})),
        throwsUnsupportedError,
      );
      if (rows.isNotEmpty) {
        final order = DickServiceUserOrder.fromJson({'id': 3});
        final ticket = DickServiceTicket.fromJson({'id': 3});
        orders[0] = order;
        tickets[0] = ticket;
        expect(orders.single, same(order));
        expect(tickets.single, same(ticket));
        expect(() => orders.removeLast(), throwsUnsupportedError);
        expect(() => tickets.removeLast(), throwsUnsupportedError);
      }
      dio.close();
    }
  });

  test(
    'reset prefers String data before outer URL and preserves gates',
    () async {
      for (final entry in [
        (
          {'data': 'https://new.example/sub', 'url': 'https://old.example/sub'},
          'https://new.example/sub',
        ),
        (
          {'data': 'no URL', 'url': 'https://old.example/sub'},
          'https://old.example/sub',
        ),
        (
          {
            'data': {'url': 'https://new.example/sub'},
            'url': 'https://old.example/sub',
          },
          'https://new.example/sub',
        ),
      ]) {
        final adapter = _Adapter(
          rawResponses: {DickServiceApi.epResetSecurity: entry.$1},
        );
        final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
          ..httpClientAdapter = adapter;
        expect(
          await DickServiceApi(dio: dio).resetSecurity('fixture'),
          entry.$2,
        );
        dio.close();
      }
      for (final envelope in [
        {'data': <String, Object?>{}, 'url': 'https://old.example/sub'},
        {'status': 'fail', 'data': 'https://new.example/sub'},
      ]) {
        final adapter = _Adapter(
          rawResponses: {DickServiceApi.epResetSecurity: envelope},
        );
        final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
          ..httpClientAdapter = adapter;
        await expectLater(
          DickServiceApi(dio: dio).resetSecurity('fixture'),
          throwsException,
        );
        dio.close();
      }
    },
  );

  test('empty subscription token returns null without requesting', () async {
    final adapter = _Adapter();
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
      ..httpClientAdapter = adapter;
    expect(
      await DickServiceApi(dio: dio).fetchSubscribeUrlFromAuthData(''),
      isNull,
    );
    expect(adapter.requests, isEmpty);
    dio.close();
  });

  test('list APIs filter non-Map rows before AOT mapping', () async {
    final adapter = _Adapter(
      responses: {
        DickServiceApi.epPlanFetch: [
          null,
          7,
          'junk',
          [],
          {'id': 1, 'name': 'Plan'},
          {'id': 2, 'show': false},
        ],
        DickServiceApi.epOrderFetch: {
          'orders': [
            null,
            'junk',
            {'trade_no': 'T1'},
          ],
        },
        DickServiceApi.epTicketFetch: {
          'tickets': [
            7,
            [],
            {'id': 2, 'subject': 'Help'},
          ],
        },
      },
    );
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
      ..httpClientAdapter = adapter;
    final api = DickServiceApi(dio: dio);
    expect((await api.fetchPlans()).single.name, 'Plan');
    expect((await api.fetchOrders('auth')).single.tradeNo, 'T1');
    expect((await api.fetchTickets('auth')).single.subject, 'Help');
    dio.close();
  });

  test('ticket reply status recognizes one, not two, as replied', () {
    for (final entry in {
      0: '等待回复',
      1: '已回复',
      2: '回复状态 2',
      -1: '回复状态 -1',
    }.entries) {
      expect(
        DickServiceTicket.fromJson({'reply_status': entry.key}).replyStatusText,
        entry.value,
      );
    }
  });

  test('audited JSON requests preserve non-map validation branches', () async {
    for (final payload in ['verification page', <Object?>[], 7, null]) {
      final adapter = _Adapter(
        rawResponses: {
          for (final path in [
            DickServiceApi.epPlanFetch,
            DickServiceApi.epLogin,
            DickServiceApi.epGiftCardRedeem,
            DickServiceApi.epTicketSave,
          ])
            path: payload,
        },
      );
      final dio = Dio(
        BaseOptions(
          baseUrl: DickServiceApi.baseUrl,
          responseType: ResponseType.plain,
        ),
      )..httpClientAdapter = adapter;
      final api = DickServiceApi(dio: dio);
      final message = payload is String ? '返回了验证页面' : '返回格式异常';
      for (final call in <Future<Object?> Function()>[
        () => api.fetchPlans(),
        () => api.login('fixture', 'fixture'),
        () => api.redeemGiftCard('fixture', 'fixture'),
        () async {
          await api.createTicket(
            'fixture',
            level: 1,
            message: 'fixture',
            subject: 'fixture',
          );
          return null;
        },
      ]) {
        await expectLater(
          call(),
          throwsA(
            predicate(
              (error) =>
                  error is Exception &&
                  error is! DioException &&
                  error.toString().contains(message),
            ),
          ),
        );
      }
      expect(
        adapter.requests.every(
          (request) => request.responseType == ResponseType.json,
        ),
        isTrue,
      );
      dio.close();
    }
  });

  test(
    'login subscription JSON request preserves non-map validation',
    () async {
      final adapter = _Adapter(
        responses: {
          DickServiceApi.epLogin: {'token': 'fixture'},
        },
        rawResponses: {DickServiceApi.epGetSubscribe: 'verification page'},
      );
      final dio = Dio(
        BaseOptions(
          baseUrl: DickServiceApi.baseUrl,
          responseType: ResponseType.plain,
        ),
      )..httpClientAdapter = adapter;
      await expectLater(
        DickServiceApi(dio: dio).login('fixture', 'fixture'),
        throwsA(predicate((error) => error.toString().contains('返回了验证页面'))),
      );
      expect(adapter.requests, hasLength(2));
      expect(
        adapter.requests.every(
          (request) => request.responseType == ResponseType.json,
        ),
        isTrue,
      );
      dio.close();
    },
  );

  test('checkout preserves AOT outer fallback only for non-Map data', () {
    for (final data in [null, 7, 'not payment']) {
      expect(
        DickServiceApi.parseCheckoutResponse({
          'data': data,
          'payment_url': 'https://pay.example/x',
        }),
        {'url': 'https://pay.example/x'},
      );
    }
    expect(
      DickServiceApi.parseCheckoutResponse({'html': '<form>fixture</form>'}),
      {'html': '<form>fixture</form>'},
    );
    expect(
      () => DickServiceApi.parseCheckoutResponse({
        'data': <String, dynamic>{},
        'url': 'https://pay.example/x',
      }),
      throwsException,
    );
    expect(
      () => DickServiceApi.parseCheckoutResponse({
        'status': 'fail',
        'url': 'https://pay.example/x',
      }),
      throwsException,
    );
  });

  test('recursive payment maps retain the AOT key conversion boundary', () {
    for (final field in ['url', 'html']) {
      final value = field == 'url'
          ? 'https://pay.example/fixture'
          : '<form>fixture</form>';
      expect(
        DickServiceApi.parseCheckoutResponse({
          'nested': <dynamic, dynamic>{field: value},
        }),
        {field: value},
      );
      expect(
        () => DickServiceApi.parseCheckoutResponse({
          'nested': <dynamic, dynamic>{field: value, 1: 'invalid key'},
        }),
        throwsA(isA<TypeError>()),
      );
    }
  });

  test('recursive auth maps retain the AOT key conversion boundary', () async {
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl));
    addTearDown(dio.close);
    final api = DickServiceApi(dio: dio);
    var invalidKey = false;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.resolve(
          Response<dynamic>(
            requestOptions: options,
            data: options.uri.path == DickServiceApi.epLogin
                ? <String, dynamic>{
                    'nested': <dynamic, dynamic>{
                      'token': 'fixture',
                      if (invalidKey) 1: 'invalid key',
                    },
                  }
                : <String, dynamic>{'url': 'https://example.com/sub'},
          ),
        ),
      ),
    );
    expect((await api.login('fixture', 'fixture')).token, 'fixture');
    invalidKey = true;
    await expectLater(
      api.login('fixture', 'fixture'),
      throwsA(
        predicate(
          (error) =>
              error is Exception &&
              error.toString().contains('is not a subtype of type'),
        ),
      ),
    );
  });

  test('embedded URL matching ignores case and excludes apostrophes', () {
    expect(
      DickServiceApi.parseCheckoutResponse({
        'data': "go 'HTTPS://pay.example/x' now",
      }),
      {'url': 'HTTPS://pay.example/x'},
    );
    // Original prefix shortcut still returns the entire trimmed input.
    expect(
      DickServiceApi.parseCheckoutResponse({
        'data': " https://pay.example/x' trailing ",
      }),
      {'url': "https://pay.example/x' trailing"},
    );
  });

  test('ticket updated timestamp does not fall back to created timestamp', () {
    expect(DickServiceTicket.fromJson({'created_at': 123}).updatedAt, '');
    expect(DickServiceTicket.fromJson({'updated_at': 456}).updatedAt, '456');
  });

  test('nested lists prefer inner data', () async {
    final adapter = _Adapter(
      responses: {
        DickServiceApi.epOrderFetch: {
          'data': [
            {'trade_no': 'inner'},
          ],
          'orders': [
            {'trade_no': 'outer'},
          ],
        },
        DickServiceApi.epTicketFetch: {
          'data': [
            {'subject': 'inner'},
          ],
          'tickets': [
            {'subject': 'outer'},
          ],
        },
      },
    );
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
      ..httpClientAdapter = adapter;
    final api = DickServiceApi(dio: dio);
    expect((await api.fetchOrders('fixture')).single.tradeNo, 'inner');
    expect((await api.fetchTickets('fixture')).single.subject, 'inner');
    dio.close();
  });

  test('non-list inner data does not fall back to valid lists', () async {
    final adapter = _Adapter(
      responses: {
        DickServiceApi.epOrderFetch: {'data': false, 'orders': []},
        DickServiceApi.epTicketFetch: {'data': 1, 'tickets': []},
      },
    );
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
      ..httpClientAdapter = adapter;
    final api = DickServiceApi(dio: dio);
    await expectLater(api.fetchOrders('fixture'), throwsException);
    await expectLater(api.fetchTickets('fixture'), throwsException);
    dio.close();
  });

  test(
    'signature canonical body follows the AOT non-Map string path',
    () async {
      final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl));
      addTearDown(dio.close);
      DickServiceApi(dio: dio);
      final requests = <RequestOptions>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            handler.resolve(Response<void>(requestOptions: options));
          },
        ),
      );
      for (final body in <Object?>[
        null,
        {'amount': 1},
        <int>[65, 66],
        Uint8List.fromList([65, 66]),
        <int>[],
        'fixture',
        12,
      ]) {
        await dio.post<void>('/fixture?mode=offline', data: body);
        final request = requests.last;
        final bytes = body == null
            ? const <int>[]
            : utf8.encode(body is Map ? jsonEncode(body) : body.toString());
        final canonical = [
          'POST',
          '/fixture?mode=offline',
          request.headers['X-Client-Ts'],
          request.headers['X-Client-Nonce'],
          sha256.convert(bytes).toString(),
        ].join('\n');
        expect(
          request.headers['X-Client-Sign'],
          Hmac(
            sha256,
            utf8.encode(DickServiceApi.hmacKeyHexLike),
          ).convert(utf8.encode(canonical)).toString(),
          reason: 'body type: ${body.runtimeType}',
        );
      }
    },
  );

  test(
    'subscription joins both observed GET payloads and signs the requests',
    () async {
      final adapter = _Adapter();
      final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
        ..httpClientAdapter = adapter;
      final api = DickServiceApi(dio: dio);
      final result = await api.fetchSubscribe('example-token');
      expect(result.planId, 3);
      expect(result.planName, 'Example');
      expect(result.expiredAt, 2000000000);
      expect(result.resetPrice, 600);
      expect(adapter.requests.map((r) => r.uri.path), [
        DickServiceApi.epGetSubscribe,
        DickServiceApi.epUserInfo,
      ]);
      for (final request in adapter.requests) {
        expect(request.method, 'GET');
        expect(request.headers['Authorization'], 'example-token');
        final canonical = [
          'GET',
          request.uri.path,
          request.headers['X-Client-Ts'],
          request.headers['X-Client-Nonce'],
          sha256.convert(const <int>[]).toString(),
        ].join('\n');
        expect(
          request.headers['X-Client-Sign'],
          Hmac(
            sha256,
            utf8.encode(DickServiceApi.hmacKeyHexLike),
          ).convert(utf8.encode(canonical)).toString(),
        );
      }
      dio.close();
    },
  );

  test(
    'subscription tolerates user-info failure like the AOT catch path',
    () async {
      final adapter = _Adapter(statusCodes: {DickServiceApi.epUserInfo: 500});
      final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
        ..httpClientAdapter = adapter;
      final api = DickServiceApi(dio: dio);

      final result = await api.fetchSubscribe('example-token');

      expect(result.planId, 3);
      expect(result.planName, 'Example');
      expect(result.expiredAt, 0);
      expect(adapter.requests.map((request) => request.uri.path), [
        DickServiceApi.epGetSubscribe,
        DickServiceApi.epUserInfo,
      ]);
      dio.close();
    },
  );

  test('AOT plan prices are label-keyed positive cents', () {
    final plan = DickServicePlan.fromJson({
      'id': 7,
      'name': 'Example',
      'month_price': 100,
      'quarter_price': '250',
      'half_year_price': 0,
      'year_price': -1,
      'two_year_price': '1.5',
    });
    expect(plan.prices, {'月付': 100, '季付': 250});
    expect(plan.priceOptions.map((option) => option.id), ['月付', '季付']);
    expect(plan.priceOptions.map((option) => option.period), [
      'month_price',
      'quarter_price',
    ]);
    expect(plan.priceOptions.map((option) => option.price), [100, 250]);
    expect(plan.priceOptions.first.formattedPrice, '¥1');
    expect(plan.priceOptions[1].formattedPrice, '¥2.50');
  });

  test(
    'plan options resolve labels in insertion order and reject unknowns',
    () {
      final plan = DickServicePlan.fromJson({});
      plan.prices.addAll({'年付': 900, '月付': 100});
      final options = plan.priceOptions;
      expect(options.map((option) => option.id), ['年付', '月付']);
      expect(options.map((option) => option.period), [
        'year_price',
        'month_price',
      ]);
      expect(() => options.add(options.first), throwsUnsupportedError);
      plan.prices['unknown'] = 1;
      expect(() => plan.priceOptions, throwsStateError);
    },
  );

  test('typed list methods unwrap AOT response shapes', () async {
    final adapter = _Adapter(
      responses: {
        DickServiceApi.epPlanFetch: [
          {'id': 1, 'name': 'Plan', 'month_price': 100},
        ],
        DickServiceApi.epOrderFetch: {
          'orders': [
            {'trade_no': 'T1', 'plan_name': 'Plan', 'status': 3},
          ],
        },
        DickServiceApi.epTicketFetch: [
          {'id': 2, 'subject': 'Help', 'status': 0},
        ],
      },
    );
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
      ..httpClientAdapter = adapter;
    final api = DickServiceApi(dio: dio);

    final plans = await api.fetchPlans();
    final orders = await api.fetchOrders('auth');
    final tickets = await api.fetchTickets('auth');
    expect(plans.single.priceOptions.single.id, '月付');
    expect(plans.single.priceOptions.single.period, 'month_price');
    expect(orders.single.planName, 'Plan');
    expect(orders.single.statusText, '已关闭');
    expect(tickets.single.subject, 'Help');
    dio.close();
  });

  test('order status text maps the AOT closed code and fallback code', () {
    for (final entry in {3: '已关闭', 6: '状态 6'}.entries) {
      final order = DickServiceUserOrder.fromJson({
        'trade_no': 'T${entry.key}',
        'status': entry.key,
      });
      expect(order.statusText, entry.value);
    }
  });

  test('list APIs still convert retained Maps to string-keyed maps', () async {
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl));
    final invalid = <dynamic, dynamic>{1: 'invalid key'};
    final payloads = <String, Object?>{
      DickServiceApi.epPlanFetch: {
        'data': [invalid],
      },
      DickServiceApi.epOrderFetch: {
        'data': {
          'orders': [invalid],
        },
      },
      DickServiceApi.epTicketFetch: {
        'data': {
          'tickets': [invalid],
        },
      },
    };
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.resolve(
          Response<dynamic>(
            requestOptions: options,
            data: payloads[options.uri.path],
          ),
        ),
      ),
    );
    final api = DickServiceApi(dio: dio);

    await expectLater(api.fetchPlans(), throwsA(isA<Error>()));
    await expectLater(api.fetchOrders('auth'), throwsA(isA<Error>()));
    await expectLater(api.fetchTickets('auth'), throwsA(isA<Error>()));
    dio.close();
  });

  test(
    'fetchPlans keeps the AOT list-shape error for failed envelopes',
    () async {
      final adapter = _Adapter(
        rawResponses: {
          DickServiceApi.epPlanFetch: {
            'status': 'fail',
            'message': 'server-side failure',
          },
        },
      );
      final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
        ..httpClientAdapter = adapter;
      final api = DickServiceApi(dio: dio);

      await expectLater(
        api.fetchPlans(),
        throwsA(
          predicate(
            (error) =>
                error is Exception &&
                error.toString() == 'Exception: 套餐列表返回格式异常',
          ),
        ),
      );
      dio.close();
    },
  );

  test('subscribe derived values follow AOT semantics', () {
    final subscribe = DickServiceSubscribe.fromJson({
      'plan_id': 1,
      'transfer_enable': 0,
      'prices': {'reset_traffic': 4096},
    });
    expect(
      subscribe.resetPrice,
      isNull,
      reason: 'AOT 0x686cf4 skips reset-price extraction without a plan map',
    );
    expect(
      DickServiceSubscribe.fromJson({
        'plan_id': 1,
        'reset_price': 700,
      }).resetPrice,
      isNull,
      reason: 'root reset_price is ignored when AOT has no selected plan',
    );
    expect(
      DickServiceSubscribe.fromJson({
        'plan_id': 1,
        'plan': <String, dynamic>{},
      }).resetPrice,
      0,
      reason: 'AOT _intValue(null) is reached when a plan map exists',
    );
    final selectedPlan = DickServiceSubscribe.fromJson({
      'plan_id': 1,
      'plan': {
        'prices': {'reset_traffic': 4096, 'reset_price': 600},
        'reset_price': 700,
      },
    });
    expect(
      selectedPlan.resetPrice,
      4096,
      reason:
          'AOT 0x686e28 prefers plan.prices.reset_traffic even though Mine '
          'uses the resulting field as the reset order price',
    );
    expect(
      DickServiceSubscribe.fromJson({
        'plan_id': 1,
        'plan': {
          'prices': {'reset_price': 600},
          'reset_price': 700,
        },
      }).resetPrice,
      700,
      reason:
          'AOT 0x686e54 falls back to plan.reset_price, not '
          'plan.prices.reset_price',
    );
    expect(subscribe.remainingTrafficRatio(), 1.0);
    expect(subscribe.shouldWarnTrafficReset(), isFalse);
    expect(
      const DickServiceSubscribe(
        planName: 'Threshold',
        hasActivePlan: true,
        expiredAt: 0,
        transferEnable: 100,
        u: 90,
        d: 0,
        planId: 1,
      ).shouldWarnTrafficReset(),
      isTrue,
      reason: 'AOT 0x88c8fc and 0xab13f0 include the exact 10% boundary',
    );
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    expect(
      DickServiceSubscribe(
        planName: 'Expires now',
        hasActivePlan: true,
        expiredAt: nowSeconds,
        transferEnable: 0,
        u: 0,
        d: 0,
        planId: 1,
      ).isTimeBasedExpired(),
      isTrue,
      reason: 'AOT 0x685fa0 negates expireTime.isAfter(now)',
    );
    expect(
      const DickServiceSubscribe(
        planName: 'Negative expiry',
        hasActivePlan: false,
        expiredAt: -1,
        transferEnable: 0,
        u: 0,
        d: 0,
        planId: 0,
      ).expireTime().millisecondsSinceEpoch,
      0,
      reason: 'AOT 0x685ff8 clamps negative expiry seconds to the epoch',
    );
    expect(
      DickServiceSubscribe(
        planName: 'Renewal threshold',
        hasActivePlan: true,
        expiredAt: nowSeconds + 3 * 24 * 3600 + 12 * 3600,
        transferEnable: 0,
        u: 0,
        d: 0,
        planId: 1,
      ).shouldWarnRenewal(),
      isTrue,
      reason: 'AOT 0x88cdb8 compares truncated inDays <= 3',
    );
    expect(
      DickServiceSubscribe(
        planName: 'Outside renewal threshold',
        hasActivePlan: true,
        expiredAt: nowSeconds + 4 * 24 * 3600 + 3600,
        transferEnable: 0,
        u: 0,
        d: 0,
        planId: 1,
      ).shouldWarnRenewal(),
      isFalse,
    );
    expect(
      const DickServiceSubscribe(
        planName: 'Traffic formatting',
        hasActivePlan: true,
        expiredAt: 0,
        transferEnable: 102912,
        u: 0,
        d: 0,
        planId: 1,
      ).formattedTotalTraffic,
      '101KB',
      reason: 'AOT 0xab0bf8 uses zero decimals from 100 units upward',
    );
    expect(subscribe.remainingTimeText(), '长期有效');
    expect(
      DickServiceSubscribe(
        planName: 'Recently expired',
        hasActivePlan: true,
        expiredAt: nowSeconds - 3600,
        transferEnable: 0,
        u: 0,
        d: 0,
        planId: 1,
      ).remainingTimeText(),
      '今天到期',
      reason: 'AOT truncates duration to whole days before checking sign',
    );
    expect(
      subscribe.normalizedExpiredAt(),
      -1,
      reason: 'AOT 0x6865f8 normalizes an active plan without expiry',
    );
    expect(
      const DickServiceSubscribe(
        planName: 'No plan',
        hasActivePlan: false,
        expiredAt: 0,
        transferEnable: 0,
        u: 0,
        d: 0,
        planId: 0,
      ).normalizedExpiredAt(),
      0,
      reason: 'AOT preserves non-positive expiry when no plan is active',
    );
    expect(
      const DickServiceSubscribe(
        planName: 'No plan',
        hasActivePlan: false,
        expiredAt: -7,
        transferEnable: 0,
        u: 0,
        d: 0,
        planId: 0,
      ).normalizedExpiredAt(),
      -7,
      reason: 'AOT preserves negative expiry when no plan is active',
    );
    expect(
      const DickServiceSubscribe(
        planName: 'Plan',
        hasActivePlan: true,
        expiredAt: 0,
        transferEnable: 1024 * 1024 * 1024 * 1024 * 1024 * 2,
        u: 0,
        d: 0,
        planId: 1,
      ).formattedTotalTraffic,
      '2PB',
    );
  });

  test('gift summary includes invite rewards using AOT delimiters', () {
    final result = DickServiceGiftCardRedeemResult.fromJson({
      'message': '兑换成功',
      'template_name': '会员礼品卡',
      'rewards': {'套餐': '月付', '空值': ''},
      'invite_rewards': {'余额': 100},
    });
    expect(result.summary, '兑换成功：会员礼品卡；套餐: 月付；邀请奖励：余额: 100');
  });

  test('gift rewards copy maps shallowly and preserve insertion order', () {
    final nested = <String, dynamic>{'days': 30};
    final rewards = <dynamic, dynamic>{'second': nested, 'first': 0};
    final invite = <dynamic, dynamic>{'bonus': false};
    final result = DickServiceGiftCardRedeemResult.fromJson({
      'rewards': rewards,
      'invite_rewards': invite,
    });
    rewards['later'] = 1;
    invite.clear();
    expect(result.rewards.keys, ['second', 'first']);
    expect(result.rewards['second'], same(nested));
    expect(result.inviteRewards, {'bonus': false});
    result.rewards['writable'] = true;
    expect(rewards.containsKey('writable'), isFalse);
    expect(
      () => DickServiceGiftCardRedeemResult.fromJson({
        'rewards': <dynamic, dynamic>{1: 'invalid key'},
      }),
      throwsA(isA<TypeError>()),
    );
    expect(
      () => DickServiceGiftCardRedeemResult.fromJson({
        'invite_rewards': <dynamic, dynamic>{1: 'invalid key'},
      }),
      throwsA(isA<TypeError>()),
    );
  });

  test('gift non-Map rewards use immutable empty maps', () {
    final result = DickServiceGiftCardRedeemResult.fromJson({
      'message': 7,
      'template_name': false,
      'rewards': [],
      'invite_rewards': 'invalid',
    });
    expect(result.message, '7');
    expect(result.templateName, 'false');
    expect(result.summary, '7：false');
    expect(() => result.rewards['x'] = 1, throwsUnsupportedError);
    expect(() => result.inviteRewards['x'] = 1, throwsUnsupportedError);
    expect(DickServiceGiftCardRedeemResult.fromJson({}).summary, '兑换成功');
  });

  test('gift summary filters only null and empty reward text', () {
    final result = DickServiceGiftCardRedeemResult.fromJson({
      'rewards': {
        'null': null,
        'empty': '',
        'zero': 0,
        'false': false,
        'space': ' ',
      },
      'invite_rewards': {'empty': ''},
    });
    expect(result.summary, '兑换成功：zero: 0，false: false，space:  ；邀请奖励：');
    expect(
      DickServiceGiftCardRedeemResult.fromJson({
        'rewards': {'empty': ''},
      }).summary,
      '兑换成功：',
    );
  });

  test('order model exposes fields needed by APK payable-order fallback', () {
    final orders = [
      DickServiceUserOrder.fromJson({
        'trade_no': '',
        'plan_name': 'Plan',
        'period': 'month_price',
        'status': 0,
      }),
      DickServiceUserOrder.fromJson({
        'trade_no': 'closed',
        'plan_name': 'Plan',
        'period': 'month_price',
        'status': 6,
      }),
      DickServiceUserOrder.fromJson({
        'trade_no': 'other-period',
        'plan_name': 'Plan',
        'period': 'year_price',
        'status': 0,
      }),
      DickServiceUserOrder.fromJson({
        'trade_no': 'payable',
        'plan_name': 'Plan',
        'period': 'month_price',
        'status': 0,
      }),
    ];
    final payable = orders
        .where(
          (order) =>
              order.tradeNo.trim().isNotEmpty &&
              order.status == 0 &&
              order.planName.trim() == 'Plan' &&
              order.period?.trim() == 'month_price',
        )
        .first;
    expect(payable.tradeNo, 'payable');
  });

  test('plan parsing preserves APK root price keys and visibility', () {
    final plan = DickServicePlan.fromJson({
      'id': 7,
      'name': ' Plan ',
      'content': '* line one *\n\n line two ',
      'transfer_enable': '4096',
      'show': false,
      'month_price': '100',
      'quarter_price': 0,
      'prices': {'month_price': 999},
    });
    expect(plan.name, ' Plan ');
    expect(plan.transferEnable, 4096);
    expect(plan.show, isFalse);
    expect(plan.contentPreview, 'line one\nline two');
    expect(plan.priceOptions.single.id, '月付');
    expect(plan.priceOptions.single.period, 'month_price');
    expect(plan.priceOptions.single.price, 100);
  });

  test(
    'plan tags and content preview follow AOT string and line boundaries',
    () {
      final plan = DickServicePlan.fromJson({
        'tags': [null, 1, false],
        'content': ' **line one** \n\n *line two* \n',
      });
      expect(plan.tags, ['null', '1', 'false']);
      expect(plan.contentPreview, 'line one\nline two');
      expect(DickServicePlan.fromJson({'tags': 'invalid'}).tags, isEmpty);
    },
  );

  test('model string and order fallbacks preserve AOT behavior', () {
    expect(
      DickServiceTicket.fromJson({'subject': ' Ticket '}).subject,
      ' Ticket ',
    );
    expect(DickServiceTicket.fromJson({'subject': ''}).subject, '');
    expect(DickServiceTicket.fromJson({'subject': 42}).subject, '42');
    // AOT 0x920a08 discards created_at before updated_at lookup.
    expect(DickServiceTicket.fromJson({'created_at': 123}).updatedAt, '');
    expect(
      DickServiceTicket.fromJson({
        'created_at': 'old',
        'updated_at': 'new',
      }).updatedAt,
      'new',
    );
    expect(
      DickServiceSubscribe.fromJson({
        'plan': {'name': ' Plan '},
      }).planName,
      ' Plan ',
    );
    final userOrder = DickServiceUserOrder.fromJson({
      'id': 42,
      'plan': {'name': 'Nested plan'},
    });
    expect(userOrder.tradeNo, '42');
    expect(userOrder.planName, 'Nested plan');
    expect(userOrder.period, isNull);
    expect(DickServiceUserOrder.fromJson({'period': 30}).period, '30');
    expect(DickServiceOrder.fromJson({'id': 43}).tradeNo, '43');
    expect(
      DickServiceUserOrder.fromJson({'status': '1.5'}).status,
      0,
      reason: 'AOT _intValue at 0x686ff0 uses int.tryParse only',
    );
    expect(
      DickServiceSubscribe.fromJson({'plan_id': -7}).planId,
      -7,
      reason:
          'AOT _firstPositiveInt at 0x6872b8 preserves the first non-null '
          'value when neither candidate is positive',
    );
    expect(
      DickServiceSubscribe.fromJson({'plan_id': -7}, {'plan_id': 9}).planId,
      9,
    );
  });

  test('checkout rejects malformed payload with service error', () {
    expect(
      () => DickServiceApi.parseCheckoutResponse({
        'data': {'html': null},
      }),
      throwsA(predicate((error) => error.toString().contains('支付链接返回为空'))),
    );
    expect(
      () => DickServiceApi.parseCheckoutResponse({
        'data': {
          'nested': [
            {'url': 'https://pay.example/must-not-be-found'},
          ],
        },
      }),
      throwsA(predicate((error) => error.toString().contains('支付链接返回为空'))),
      reason: 'AOT map recursion does not descend into list values',
    );
  });

  test('signature nonce is 16 secure random bytes encoded as hex', () async {
    final adapter = _Adapter();
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
      ..httpClientAdapter = adapter;
    final api = DickServiceApi(dio: dio);
    await api.fetchUserInfo('auth');
    await api.fetchUserInfo('auth');
    final nonces = adapter.requests
        .map((request) => request.headers['X-Client-Nonce'] as String)
        .toList();
    for (final nonce in nonces) {
      expect(
        nonce,
        matches(RegExp(r'^[0-9a-f]{32}$')),
        reason: 'AOT 0xc14c20 uses secure bytes + padded hex + join, not UUID',
      );
    }
    expect(nonces[0], isNot(nonces[1]));
    dio.close();
  });

  test(
    'login uses the observed body and validates the subscription URL',
    () async {
      final adapter = _Adapter(
        responses: {
          DickServiceApi.epLogin: {'token': 'auth-token'},
        },
      );
      final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
        ..httpClientAdapter = adapter;
      final api = DickServiceApi(dio: dio);
      final session = await api.login('mail@example.com', 'secret');
      expect(session.token, 'auth-token');
      expect(adapter.requests.map((request) => request.uri.path), [
        DickServiceApi.epLogin,
        DickServiceApi.epGetSubscribe,
      ]);
      expect(adapter.requests.first.data, {
        'email': 'mail@example.com',
        'password': 'secret',
      });
      expect(adapter.requests.last.headers['Authorization'], 'auth-token');
      dio.close();
    },
  );

  test('login maps HTTP 422 to the AOT credential error', () async {
    final adapter = _Adapter(statusCodes: {DickServiceApi.epLogin: 422});
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
      ..httpClientAdapter = adapter;
    final api = DickServiceApi(dio: dio);
    await expectLater(
      api.login('mail@example.com', 'secret'),
      throwsA(predicate((error) => error.toString() == 'Exception: 账号或密码错误')),
    );
    dio.close();
  });

  test(
    'login wraps non-credential failures after exhausting endpoints',
    () async {
      final adapter = _Adapter(
        responses: {DickServiceApi.epLogin: const <String, Object?>{}},
      );
      final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
        ..httpClientAdapter = adapter;
      final api = DickServiceApi(dio: dio);
      await expectLater(
        api.login('mail@example.com', 'secret'),
        throwsA(
          predicate(
            (error) =>
                error.toString() ==
                'Exception: 没有可用的 Dick Service 登录入口，请稍后重试：'
                    'Exception: Login succeeded but auth data is missing',
          ),
        ),
      );
      dio.close();
    },
  );

  test('login does not search list values for auth data', () async {
    final adapter = _Adapter(
      responses: {
        DickServiceApi.epLogin: {
          'nested': [
            {'token': 'must-not-be-found'},
          ],
        },
      },
    );
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
      ..httpClientAdapter = adapter;
    final api = DickServiceApi(dio: dio);
    await expectLater(
      api.login('mail@example.com', 'secret'),
      throwsA(
        predicate(
          (error) => error.toString().contains(
            'Login succeeded but auth data is missing',
          ),
        ),
      ),
    );
    expect(adapter.requests, hasLength(1));
    dio.close();
  });

  test('order coupon omission checks emptiness without trimming', () async {
    final adapter = _Adapter(
      responses: {
        DickServiceApi.epOrderSave: {'trade_no': 'T1'},
      },
    );
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
      ..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final api = DickServiceApi(dio: dio);

    for (final coupon in <String?>[null, '', '   ']) {
      final order = await api.createOrder(
        'auth',
        'month_price',
        7,
        couponCode: coupon,
      );
      expect(order.tradeNo, 'T1');
    }
    expect(adapter.requests, hasLength(3));
    for (final request in adapter.requests.take(2)) {
      expect(request.data, {'plan_id': 7, 'period': 'month_price'});
    }
    expect(adapter.requests.last.data, {
      'plan_id': 7,
      'period': 'month_price',
      'coupon_code': '   ',
    });
  });

  test('write methods use the AOT-observed bodies', () async {
    final adapter = _Adapter(
      responses: {
        DickServiceApi.epOrderSave: {'trade_no': 'T1'},
        DickServiceApi.epOrderCheckout: {'url': 'https://pay.example/T1'},
        DickServiceApi.epGiftCardRedeem: {'message': '兑换成功'},
        DickServiceApi.epTicketSave: const <String, Object?>{},
        DickServiceApi.epOrderCancel: const <String, Object?>{},
      },
    );
    final dio = Dio(BaseOptions(baseUrl: DickServiceApi.baseUrl))
      ..httpClientAdapter = adapter;
    final api = DickServiceApi(dio: dio);

    final order = await api.createOrder(
      'auth',
      'month_price',
      7,
      couponCode: 'SAVE',
    );
    expect(order.tradeNo, 'T1');
    final resetOrder = await api.createTrafficResetOrder('auth', 7);
    expect(resetOrder.tradeNo, 'T1');
    final checkout = await api.checkoutOrder('auth', 'T1', 3);
    expect(checkout.url, 'https://pay.example/T1');
    await api.redeemGiftCard('auth', 'GIFT');
    await api.createTicket(
      'auth',
      level: 2,
      message: 'body',
      subject: 'subject',
    );
    await api.cancelOrder('auth', 'T1');

    expect(adapter.requests[0].data, {
      'plan_id': 7,
      'period': 'month_price',
      'coupon_code': 'SAVE',
    });
    expect(adapter.requests[1].data, {'plan_id': 7, 'period': 'reset_price'});
    expect(adapter.requests[1].method, 'POST');
    expect(adapter.requests[1].path, DickServiceApi.epOrderSave);
    expect(adapter.requests[1].responseType, ResponseType.json);
    expect(adapter.requests[1].headers['Accept'], 'application/json');
    expect(adapter.requests[2].data, {'trade_no': 'T1', 'method': 3});
    expect(adapter.requests[3].data, {'code': 'GIFT'});
    expect(adapter.requests[4].data, {
      'subject': 'subject',
      'message': 'body',
      'level': 2,
    });
    expect(adapter.requests[5].data, {'trade_no': 'T1'});
    for (final request in adapter.requests) {
      expect(request.headers['Authorization'], 'auth');
    }
    dio.close();
  });
}
