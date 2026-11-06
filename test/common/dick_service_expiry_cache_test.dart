import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:fl_clash/common/dick_service_expiry_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'a saved active subscription round-trips without an expiry lock',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final store = DickServiceExpiryCacheStore(prefs);
      final future = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;

      await store.saveSubscribe(
        DickServiceSubscribeCompat(
          planName: 'Example',
          hasActivePlan: true,
          expiredAtMs: future,
          isExpired: false,
        ),
      );

      final cache = await store.load();
      expect(cache.signatureValid, isTrue);
      expect(cache.expiredLock, isFalse);
      expect(cache.isExpired, isFalse);
      expect(cache.shouldRefresh(), isFalse);
    },
  );

  test('refresh interval uses the AOT one-day duration', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final fresh = DickServiceExpiryCache(
      cachedExpiredAt: 0,
      lastSubscribeSyncAt: now - const Duration(hours: 23).inMilliseconds,
      lastLocalCheckAt: now,
      cachedHasActivePlan: true,
      cachedPlanName: 'Example',
      expiredLock: false,
      signatureValid: true,
      isPastLocalCheckWindow: false,
    );
    final stale = DickServiceExpiryCache(
      cachedExpiredAt: 0,
      lastSubscribeSyncAt: now - const Duration(hours: 25).inMilliseconds,
      lastLocalCheckAt: now,
      cachedHasActivePlan: true,
      cachedPlanName: 'Example',
      expiredLock: false,
      signatureValid: true,
      isPastLocalCheckWindow: false,
    );

    expect(fresh.shouldRefresh(), isFalse);
    expect(stale.shouldRefresh(), isTrue);
  });

  test('tampering with signed cache data locks the cache', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = DickServiceExpiryCacheStore(prefs);
    final future = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    await store.saveSubscribe(
      DickServiceSubscribeCompat(
        planName: 'Example',
        hasActivePlan: true,
        expiredAtMs: future,
        isExpired: false,
      ),
    );

    await prefs.setString(
      DickServiceExpiryCacheStore.kCachedPlanName,
      'Changed',
    );
    final cache = await store.load();
    expect(cache.signatureValid, isFalse);
    expect(cache.expiredLock, isTrue);
    expect(cache.isExpired, isTrue);
  });

  test('partial timestamp state is treated as tampered', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = DickServiceExpiryCacheStore(prefs);
    await prefs.setInt(DickServiceExpiryCacheStore.kLastLocalCheckAt, 1);

    final cache = await store.load();
    expect(cache.signatureValid, isFalse);
    expect(cache.expiredLock, isTrue);
    expect(cache.isExpired, isTrue);
  });

  test('clock rollback locks an otherwise valid cache', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = DickServiceExpiryCacheStore(prefs);
    final future = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    await store.saveSubscribe(
      DickServiceSubscribeCompat(
        planName: 'Example',
        hasActivePlan: true,
        expiredAtMs: future,
        isExpired: false,
      ),
    );
    await prefs.setInt(
      DickServiceExpiryCacheStore.kLastLocalCheckAt,
      DateTime.now().millisecondsSinceEpoch + 120000,
    );

    final cache = await store.load();
    expect(cache.isPastLocalCheckWindow, isTrue);
    expect(cache.expiredLock, isTrue);
    expect(cache.isExpired, isTrue);
    expect(prefs.getBool(DickServiceExpiryCacheStore.kExpiredLock), isTrue);
  });

  test(
    'empty cache is locally signed without persisting an expiry lock',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final store = DickServiceExpiryCacheStore(prefs);
      final cache = await store.load();
      expect(cache.signatureValid, isTrue);
      expect(cache.expiredLock, isFalse);
      expect(cache.isExpired, isTrue);
      expect(prefs.getBool(DickServiceExpiryCacheStore.kExpiredLock), isNull);
      expect(
        prefs.getInt(DickServiceExpiryCacheStore.kLastLocalCheckAt),
        greaterThan(0),
      );
      expect(
        prefs.getString(DickServiceExpiryCacheStore.kSubscribeCacheSignature),
        isNotEmpty,
      );
      expect((await store.load()).signatureValid, isTrue);
    },
  );

  test('valid load advances and resigns the local clock watermark', () async {
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now().millisecondsSinceEpoch;
    final sync = now - const Duration(hours: 2).inMilliseconds;
    final local = now - const Duration(hours: 1).inMilliseconds;
    final digest = sha256
        .convert(
          utf8.encode(
            jsonEncode({
              'v': DickServiceExpiryCacheStore.kCacheVersion,
              'expired_at': -1,
              'has_active_plan': true,
              'plan_name': 'fixture',
              'last_sync_at': sync,
              'last_local_check_at': local,
              'client': DickServiceExpiryCacheStore.kCacheVersion,
            }),
          ),
        )
        .toString();
    await prefs.setInt(DickServiceExpiryCacheStore.kCachedExpiredAt, -1);
    await prefs.setBool(DickServiceExpiryCacheStore.kCachedHasActivePlan, true);
    await prefs.setString(
      DickServiceExpiryCacheStore.kCachedPlanName,
      'fixture',
    );
    await prefs.setInt(DickServiceExpiryCacheStore.kLastSubscribeSyncAt, sync);
    await prefs.setInt(DickServiceExpiryCacheStore.kLastLocalCheckAt, local);
    await prefs.setString(
      DickServiceExpiryCacheStore.kSubscribeCacheSignature,
      digest,
    );
    final store = DickServiceExpiryCacheStore(prefs);
    expect((await store.load()).signatureValid, isTrue);
    expect(
      prefs.getInt(DickServiceExpiryCacheStore.kLastLocalCheckAt),
      greaterThanOrEqualTo(now),
    );
    expect(
      prefs.getString(DickServiceExpiryCacheStore.kSubscribeCacheSignature),
      isNot(digest),
    );
    expect(
      prefs.getInt(DickServiceExpiryCacheStore.kLastSubscribeSyncAt),
      sync,
    );
    expect((await store.load()).signatureValid, isTrue);
  });

  test('clear removes signed state and resets the persisted lock', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = DickServiceExpiryCacheStore(prefs);
    await prefs.setBool(DickServiceExpiryCacheStore.kExpiredLock, true);
    await prefs.setInt(DickServiceExpiryCacheStore.kCachedExpiredAt, 123);

    await store.clear();

    expect(
      prefs.containsKey(DickServiceExpiryCacheStore.kCachedExpiredAt),
      isFalse,
    );
    expect(prefs.getBool(DickServiceExpiryCacheStore.kExpiredLock), isFalse);
  });
}
