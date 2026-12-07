// Port of Dick Service v1.0.15 AOT evidence.
// Evidence source: work/flclash-diff/aot-dick-full/asm/fl_clash/common/dick_service_api.dart

import 'dart:convert';
import 'dart:math';
import 'dick_service_models.dart';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

/// Verified from AOT:
/// baseUrl, UA, client id, signing key, header names, join("\n") HMAC.
class DickServiceApi {
  static const String baseUrl = 'https://airport.dicksupport.top';
  static const String userAgent =
      'AuroraDeck/7.4.2 (Android; ndk-aurora-74; rv:20260630)';
  static const String clientId = 'ndk-aurora-74';
  // utf8 bytes of this hex-like string are the HMAC key — from AOT pp+0x23428
  static const String hmacKeyHexLike =
      'c9f1f637772c44f72f6914d02db94f5e4e0d3d9a833af0d6c70ba0a6e56bb7a4';

  // Endpoints confirmed as string literals in AOT
  static const String epLogin = '/api/v1/passport/auth/login';
  static const String epGetSubscribe = '/api/v1/user/getSubscribe';
  static const String epUserInfo = '/api/v1/user/info';
  static const String epPlanFetch = '/api/v1/guest/plan/fetch';
  static const String epOrderFetch = '/api/v1/user/order/fetch';
  static const String epOrderSave = '/api/v1/user/order/save';
  static const String epOrderCheckout = '/api/v1/user/order/checkout';
  static const String epOrderCancel = '/api/v1/user/order/cancel';
  static const String epTicketFetch = '/api/v1/user/ticket/fetch';
  static const String epTicketSave = '/api/v1/user/ticket/save';
  static const String epGiftCardRedeem = '/api/v1/user/gift-card/redeem';
  static const String epResetSecurity = '/api/v1/user/resetSecurity';
  static const String _invalidCredentials = '账号或密码错误';

  final Dio dio;

  DickServiceApi({Dio? dio})
    : dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: baseUrl,
              headers: {'User-Agent': userAgent},
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 25),
              validateStatus: (status) => status != null && status < 500,
            ),
          ) {
    this.dio.interceptors.add(_ClientSignatureInterceptor());
  }

  // Verified verbs, bodies, headers, and response handling from AOT call sites.
  Future<List<DickServicePlan>> fetchPlans() async {
    final res = await dio.get<dynamic>(
      epPlanFetch,
      options: Options(
        responseType: ResponseType.json,
        headers: {'Accept': 'application/json'},
      ),
    );
    final response = _asMap(res.data);
    final data = response['data'];
    if (data is! List) throw Exception('套餐列表返回格式异常');
    return data
        .whereType<Map>()
        .map((e) => DickServicePlan.fromJson(Map<String, dynamic>.from(e)))
        .where((plan) => plan.show)
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> fetchUserInfo(String token) async {
    final res = await dio.get<dynamic>(
      epUserInfo,
      options: Options(
        responseType: ResponseType.json,
        headers: {'Authorization': token, 'Accept': 'application/json'},
      ),
    );
    return _unwrap(_asMap(res.data));
  }

  Future<Map<String, dynamic>> getSubscribe(String token) async {
    final res = await dio.get<dynamic>(
      epGetSubscribe,
      options: Options(
        responseType: ResponseType.json,
        headers: {'Authorization': token, 'Accept': 'application/json'},
      ),
    );
    final m = _asMap(res.data);
    _throwIfFailed(m);
    return m;
  }

  /// AOT fetchSubscribe combines subscription and account fields.
  Future<DickServiceSubscribe> fetchSubscribe(String token) async {
    final subscribe = _unwrap(await getSubscribe(token));
    Map<String, dynamic>? info;
    try {
      info = await fetchUserInfo(token);
    } catch (_) {
      info = null;
    }
    return DickServiceSubscribe.fromJson(subscribe, info);
  }

  /// GET /api/v1/user/getSubscribe then unwrap+findUrl (AOT fetchSubscribeUrlFromAuthData)
  Future<String?> fetchSubscribeUrlFromAuthData(String? token) async {
    if (token == null || token.isEmpty) return null;
    try {
      final m = await getSubscribe(token);
      final data = _unwrap(m);
      return _findUrl(data);
    } catch (_) {
      return null;
    }
  }

  Future<AuthSession> login(String email, String password) async {
    final endpoints = await _resolveEndpointCandidates();
    Object? lastError;
    for (final endpoint in endpoints) {
      try {
        return await _loginWithEndpoint(endpoint, email, password);
      } on DioException catch (error) {
        final status = error.response?.statusCode;
        if (status == 401 || status == 422) {
          throw Exception(_invalidCredentials);
        }
        lastError = error;
      } catch (error) {
        lastError = error;
      }
    }
    throw Exception('没有可用的 Dick Service 登录入口，请稍后重试：$lastError');
  }

  Future<List<DickServiceUserOrder>> fetchOrders(String token) async {
    final res = await dio.get<dynamic>(
      epOrderFetch,
      options: Options(
        responseType: ResponseType.json,
        headers: {'Authorization': token, 'Accept': 'application/json'},
      ),
    );
    final response = _asMap(res.data);
    _throwIfFailed(response);
    final data = response['data'];
    final raw = data is Map ? (data['data'] ?? data['orders']) : data;
    if (raw is! List) throw Exception('订单列表返回格式异常');
    return raw
        .whereType<Map>()
        .map((e) => DickServiceUserOrder.fromJson(Map<String, dynamic>.from(e)))
        .toList(growable: false);
  }

  Future<List<DickServiceTicket>> fetchTickets(String token) async {
    final res = await dio.get<dynamic>(
      epTicketFetch,
      options: Options(
        responseType: ResponseType.json,
        headers: {'Authorization': token, 'Accept': 'application/json'},
      ),
    );
    final response = _asMap(res.data);
    _throwIfFailed(response);
    final data = response['data'];
    final raw = data is Map ? (data['data'] ?? data['tickets']) : data;
    if (raw is! List) throw Exception('工单列表返回格式异常');
    return raw
        .whereType<Map>()
        .map((e) => DickServiceTicket.fromJson(Map<String, dynamic>.from(e)))
        .toList(growable: false);
  }

  Future<DickServiceOrder> createOrder(
    String token,
    String period,
    int planId, {
    String? couponCode,
  }) async {
    final body = <String, Object>{'plan_id': planId, 'period': period};
    if (couponCode != null && couponCode.isNotEmpty) {
      body['coupon_code'] = couponCode;
    }
    final res = await dio.post<dynamic>(
      epOrderSave,
      data: body,
      options: Options(
        responseType: ResponseType.json,
        headers: {'Authorization': token, 'Accept': 'application/json'},
      ),
    );
    return DickServiceOrder.fromJson(_unwrap(_asMap(res.data)));
  }

  /// AOT reset flow creates an order using the special `reset_price` period.
  Future<DickServiceOrder> createTrafficResetOrder(String token, int planId) =>
      createOrder(token, 'reset_price', planId);

  Future<DickServiceCheckout> checkoutOrder(
    String token,
    String tradeNo,
    int method,
  ) async {
    final res = await dio.post<dynamic>(
      epOrderCheckout,
      data: {'trade_no': tradeNo, 'method': method},
      options: Options(
        responseType: ResponseType.json,
        headers: {'Authorization': token, 'Accept': 'application/json'},
      ),
    );
    final parsed = parseCheckoutResponse(_asMap(res.data));
    final url = parsed['url'];
    if (url is String) return DickServiceCheckout.url(url);
    final html = parsed['html'];
    if (html is String) return DickServiceCheckout.html(html);
    throw Exception('支付链接返回为空');
  }

  Future<DickServiceGiftCardRedeemResult> redeemGiftCard(
    String token,
    String code,
  ) async {
    final res = await dio.post<dynamic>(
      epGiftCardRedeem,
      data: {'code': code},
      options: Options(
        responseType: ResponseType.json,
        headers: {'Authorization': token, 'Accept': 'application/json'},
      ),
    );
    final response = _asMap(res.data);
    _throwIfFailed(response);
    final data = response['data'];
    return DickServiceGiftCardRedeemResult.fromJson(
      data is Map ? Map<String, dynamic>.from(data) : response,
    );
  }

  Future<void> createTicket(
    String token, {
    required int level,
    required String message,
    required String subject,
  }) async {
    final res = await dio.post<dynamic>(
      epTicketSave,
      data: {'subject': subject, 'message': message, 'level': level},
      options: Options(
        responseType: ResponseType.json,
        headers: {'Authorization': token, 'Accept': 'application/json'},
      ),
    );
    _throwIfFailed(_asMap(res.data));
  }

  Future<void> cancelOrder(String token, String tradeNo) async {
    final res = await dio.post<dynamic>(
      epOrderCancel,
      data: {'trade_no': tradeNo},
      options: Options(
        responseType: ResponseType.json,
        headers: {'Authorization': token, 'Accept': 'application/json'},
      ),
    );
    _throwIfFailed(_asMap(res.data));
  }

  Future<String> resetSecurity(String token) async {
    final res = await dio.get<dynamic>(
      epResetSecurity,
      options: Options(
        responseType: ResponseType.json,
        headers: {'Authorization': token, 'Accept': 'application/json'},
      ),
    );
    final response = _asMap(res.data);
    _throwIfFailed(response);
    final data = response['data'];
    if (data is String) {
      final directUrl = _extractUrl(data);
      if (directUrl != null) return directUrl;
    }
    final url = _findUrl(
      data is Map ? Map<String, dynamic>.from(data) : response,
    );
    if (url == null) throw Exception('重置成功，但新订阅链接返回为空');
    return url;
  }

  /// Response-only parser; does not issue an unverified payment request.
  static Map<String, dynamic> parseCheckoutResponse(Map<String, dynamic> m) {
    _throwIfFailed(m);
    final data = m['data'];
    if (data is String) {
      final u = _extractUrl(data);
      if (u != null) return {'url': u};
      if (_looksLikeHtml(data)) return {'html': data};
    }
    // AOT 0x8b35bc uses the outer envelope only for non-Map data.
    final payment = data is Map ? Map<String, dynamic>.from(data) : m;
    final u = _findUrl(payment);
    if (u != null) return {'url': u};
    final h = _findHtml(payment);
    if (h != null) return {'html': h};
    throw Exception('支付链接返回为空');
  }

  Future<List<_LoginEndpoint>> _resolveEndpointCandidates() async => [
    const _LoginEndpoint('https://airport.dicksupport.top'),
  ];

  Future<AuthSession> _loginWithEndpoint(
    _LoginEndpoint endpoint,
    String email,
    String password,
  ) async {
    final res = await dio.post<dynamic>(
      endpoint.uri(epLogin).toString(),
      data: {'email': email, 'password': password},
      options: Options(
        responseType: ResponseType.json,
        headers: {'Accept': 'application/json'},
      ),
    );
    final response = _asMap(res.data);
    final data = _unwrap(response);
    final token = _findAuthData(data);
    if (token == null || token.isEmpty) {
      throw Exception('Login succeeded but auth data is missing');
    }
    final subscribe = await dio.get<dynamic>(
      endpoint.uri(epGetSubscribe).toString(),
      options: Options(
        responseType: ResponseType.json,
        headers: {'Authorization': token, 'Accept': 'application/json'},
      ),
    );
    if (_findUrl(_unwrap(_asMap(subscribe.data))) == null) {
      throw Exception('Subscription URL is missing');
    }
    return AuthSession(token: token);
  }

  // --- helpers mirroring AOT ---

  static Map<String, dynamic> _asMap(dynamic v) {
    if (v is Map<String, dynamic>) return v;
    if (v is Map) return Map<String, dynamic>.from(v);
    throw Exception('入口 ${v is String ? '返回了验证页面' : '返回格式异常'}，继续尝试下一个入口');
  }

  static void _throwIfFailed(Map<String, dynamic> m) {
    final status = m['status']?.toString().toLowerCase();
    if (status == 'fail' || status == 'error') {
      final msg = m['message']?.toString() ?? '请求失败';
      throw Exception(msg);
    }
  }

  static Map<String, dynamic> _unwrap(Map<String, dynamic> m) {
    _throwIfFailed(m);
    final d = m['data'];
    if (d is Map<String, dynamic>) return d;
    return m;
  }

  static String? _extractUrl(String s) {
    s = s.trim();
    if (s.startsWith('http://') || s.startsWith('https://')) return s;
    final m = RegExp(
      r'''https?://[^\s"'<>]+''',
      caseSensitive: false,
    ).firstMatch(s);
    return m?.group(0);
  }

  static bool _looksLikeHtml(String s) {
    final t = s.trimLeft().toLowerCase();
    return t.startsWith('<!doctype html') ||
        t.startsWith('<html') ||
        t.startsWith('<form') ||
        t.startsWith('<script');
  }

  static const _urlKeys = [
    'subscribe_url',
    'subscribeUrl',
    'payment_url',
    'paymentUrl',
    'checkout_url',
    'checkoutUrl',
    'pay_url',
    'payUrl',
    'payurl',
    'url',
    'qrcode',
    'qr_code',
    'clash',
    'clash_url',
  ];

  static String? _findUrl(dynamic v) {
    if (v is String) return _extractUrl(v);
    if (v is Map) {
      for (final k in _urlKeys) {
        final val = v[k];
        if (val is String) {
          final u = _extractUrl(val);
          if (u != null) return u;
        }
      }
      for (final val in v.values) {
        if (val is Map) {
          final nested = val is Map<String, dynamic>
              ? val
              : Map<String, dynamic>.from(val);
          final u = _findUrl(nested);
          if (u != null) return u;
        } else if (val is String) {
          final u = _extractUrl(val);
          if (u != null) return u;
        }
      }
    }
    return null;
  }

  static const _htmlKeys = ['html', 'form', 'content', 'data'];

  static const _authKeys = [
    'auth_data',
    'authData',
    'authorization',
    'Authorization',
    'token',
    'access_token',
    'accessToken',
  ];

  static String? _findAuthData(dynamic value) {
    if (value is Map) {
      for (final key in _authKeys) {
        final candidate = value[key];
        if (candidate is String && candidate.isNotEmpty) return candidate;
      }
      for (final candidate in value.values) {
        if (candidate is Map) {
          final nested = candidate is Map<String, dynamic>
              ? candidate
              : Map<String, dynamic>.from(candidate);
          final result = _findAuthData(nested);
          if (result != null) return result;
        }
      }
    }
    return null;
  }

  static String? _findHtml(dynamic v) {
    if (v is String && _looksLikeHtml(v)) return v;
    if (v is Map) {
      for (final k in _htmlKeys) {
        final val = v[k];
        if (val is String && _looksLikeHtml(val)) return val;
      }
      for (final val in v.values) {
        final nested = val is Map && val is! Map<String, dynamic>
            ? Map<String, dynamic>.from(val)
            : val;
        final h = _findHtml(nested);
        if (h != null) return h;
      }
    }
    return null;
  }
}

class _ClientSignatureInterceptor extends Interceptor {
  final Random _secure = Random.secure();

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final tsSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final ts = tsSec.toString();
    final nonce = _nonce();
    final bodyBytes = _canonicalBody(options.data);
    final bodyHash = _sha256Hex(bodyBytes);
    final pathWithQuery = options.uri.query.isEmpty
        ? options.uri.path
        : '${options.uri.path}?${options.uri.query}';
    final method = (options.method.isEmpty
        ? '/'
        : options.method.toUpperCase());
    // AOT joins 5 parts with "\n": [method, pathWithQuery, ts, nonce, bodyHash]
    // order derived from GrowableList join("\n") with 5 slots.
    final stringToSign = [
      method,
      pathWithQuery,
      ts,
      nonce,
      bodyHash,
    ].join('\n');
    final keyBytes = utf8.encode(DickServiceApi.hmacKeyHexLike);
    final hmac = Hmac(sha256, keyBytes);
    final sign = hmac.convert(utf8.encode(stringToSign)).toString();
    options.headers['User-Agent'] = DickServiceApi.userAgent;
    options.headers['X-Client-Id'] = DickServiceApi.clientId;
    options.headers['X-Client-Ts'] = ts;
    options.headers['X-Client-Nonce'] = nonce;
    options.headers['X-Client-Sign-Version'] = 'v1';
    options.headers['X-Client-Sign'] = sign;
    handler.next(options);
  }

  String _sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

  List<int> _canonicalBody(dynamic data) {
    if (data == null) return const [];
    if (data is Map) return utf8.encode(jsonEncode(data));
    return utf8.encode(data.toString());
  }

  String _nonce() {
    final bytes = List<int>.generate(16, (_) => _secure.nextInt(256));
    // AOT _nonce (0xc14c20..0xc14d48) joins 16 secure random bytes as
    // padded hex directly; the shared hex closure is not a uuidV4 call.
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

class _LoginEndpoint {
  final String baseUrl;
  const _LoginEndpoint(this.baseUrl);

  Uri uri(String path) => Uri.parse('$baseUrl$path');
  @override
  String toString() => baseUrl;
}
