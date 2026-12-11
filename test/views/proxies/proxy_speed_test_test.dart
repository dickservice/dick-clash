import 'dart:async';

import 'package:fl_clash/common/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:mocktail/mocktail.dart';
import 'package:fl_clash/models/clash_config.dart';
import 'package:fl_clash/views/proxies/proxy_speed_test.dart';
import 'package:flutter_test/flutter_test.dart';

class _Core extends Mock implements CoreHandlerInterface {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final storage = await SharedPreferences.getInstance();
    preferences.sharedPreferencesCompleter = Completer()..complete(storage);
  });

  test(
    'download size defaults, persists all options and rejects invalid sizes',
    () async {
      expect(await getDownloadTestSize(), 10);
      for (final size in [1, 5, 10, 50, 100]) {
        await setDownloadTestSize(size);
        expect(await getDownloadTestSize(), size);
      }
      await setDownloadTestSize(2);
      expect(await getDownloadTestSize(), 10);
      final storage = await preferences.sharedPreferencesCompleter.future;
      await storage!.setInt('proxy_download_speed_test_size_mb', -1);
      expect(await getDownloadTestSize(), 10);
    },
  );

  test('download source defaults to CF and persists every source', () async {
    expect(await getDownloadTestSource(), DownloadTestSource.cf);
    for (final source in DownloadTestSource.values) {
      await setDownloadTestSource(source);
      expect(await getDownloadTestSource(), source);
    }
    final storage = await preferences.sharedPreferencesCompleter.future;
    await storage!.setString('proxy_download_speed_test_source', 'invalid');
    expect(await getDownloadTestSource(), DownloadTestSource.cf);
  });

  group('fastestProxy', () {
    const slow = Proxy(name: 'slow', type: 'ss');
    const fast = Proxy(name: 'fast', type: 'ss');
    const ping = Proxy(name: 'ping', type: 'ss');

    test('weights throughput at 90% and latency at 10%', () {
      expect(
        fastestProxy([
          (proxy: slow, speed: 100, delay: 10),
          (proxy: fast, speed: 95, delay: 500),
        ]),
        slow,
      );
      expect(
        fastestProxy([
          (proxy: slow, speed: 100, delay: 200),
          (proxy: fast, speed: 95, delay: 100),
        ]),
        fast,
      );
    });

    test('excludes failed and wholly unmeasured proxies', () {
      expect(
        fastestProxy([
          (proxy: slow, speed: -1, delay: 0),
          (proxy: fast, speed: 0, delay: 0),
          (proxy: ping, speed: -1, delay: 80),
        ]),
        ping,
      );
      expect(
        fastestProxy([
          (proxy: slow, speed: -1, delay: 0),
          (proxy: fast, speed: 0, delay: 0),
        ]),
        isNull,
      );
    });
  });

  group('ProxySpeedStore', () {
    late _Core core;
    late ProxySpeedStore store;

    setUp(() {
      core = _Core();
      store = ProxySpeedStore(CoreController.scoped(core));
    });

    tearDown(() {
      if (!store.disposed) store.dispose();
    });

    test('deduplicates pending single tests and records the result', () async {
      final result = Completer<int>();
      when(
        () => core.getDownloadSpeed(any(), any()),
      ).thenAnswer((_) => result.future);
      final pending = store.test('node');
      await store.test('node');
      expect(store.isTesting('node'), isTrue);
      result.complete(1250000);
      await pending;
      expect(store.isTesting('node'), isFalse);
      expect(store.speedOf('node'), 1250000);
      verify(() => core.getDownloadSpeed(any(), 'node')).called(1);
    });

    test('single and batch requests use the selected download bytes', () async {
      when(
        () => core.getDownloadSpeed(any(), any()),
      ).thenAnswer((_) async => 42);
      when(
        () => core.getDownloadSpeedBatch(
          url: any(named: 'url'),
          proxyNames: any(named: 'proxyNames'),
          concurrency: any(named: 'concurrency'),
          requestId: any(named: 'requestId'),
        ),
      ).thenAnswer((_) async => {'node': 42});
      for (final size in [1, 5, 10, 50, 100]) {
        await setDownloadTestSource(DownloadTestSource.cf);
        await setDownloadTestSize(size);
        final url =
            'https://speed.cloudflare.com/__down?bytes=${size * 1000000}';
        await store.test('node');
        verify(() => core.getDownloadSpeed(url, 'node')).called(1);
        await store.testBatch(['node']);
        verify(
          () => core.getDownloadSpeedBatch(
            url: url,
            proxyNames: ['node'],
            concurrency: 6,
            requestId: any(named: 'requestId'),
          ),
        ).called(1);
      }
    });

    test('selected source controls the speed test URL', () async {
      when(
        () => core.getDownloadSpeed(any(), any()),
      ).thenAnswer((_) async => 42);
      await setDownloadTestSize(10);
      await setDownloadTestSource(DownloadTestSource.cf);
      await store.test('cf');
      verify(
        () => core.getDownloadSpeed(
          'https://speed.cloudflare.com/__down?bytes=10000000',
          'cf',
        ),
      ).called(1);

      await setDownloadTestSource(DownloadTestSource.apple);
      await store.test('apple');
      verify(
        () => core.getDownloadSpeed(
          'https://mensura.cdn-apple.com/api/v1/gm/large#range=bytes%3D0-9999999',
          'apple',
        ),
      ).called(1);

      await setDownloadTestSource(DownloadTestSource.google);
      await store.test('google');
      verify(
        () => core.getDownloadSpeed(
          'https://storage.googleapis.com/chrome-for-testing-public/131.0.6778.69/linux64/chrome-linux64.zip'
              '#range=bytes%3D0-9999999',
          'google',
        ),
      ).called(1);

      expect(
        speedtestDownloadUrl('test-node.example:443', 1000000, cacheBust: 1),
        'https://test-node.example:443/speedtest/random1000x1000.jpg?x=1',
      );
      expect(
        speedtestDownloadUrl('test-node.example:443', 10000000, cacheBust: 2),
        'https://test-node.example:443/speedtest/random2000x2000.jpg?x=2',
      );
      expect(
        speedtestDownloadUrl('test-node.example:443', 100000000, cacheBust: 3),
        'https://test-node.example:443/speedtest/random4000x4000.jpg?x=3',
      );
    });

    test('failed tests clear pending state and allow retry', () async {
      when(
        () => core.getDownloadSpeed(any(), any()),
      ).thenThrow(StateError('offline'));
      await store.test('node');
      expect(store.isTesting('node'), isFalse);
      expect(store.speedOf('node'), -1);
      when(
        () => core.getDownloadSpeed(any(), any()),
      ).thenAnswer((_) async => 42);
      await store.test('node');
      expect(store.speedOf('node'), 42);
    });

    test('in-flight completion after disposal does not notify', () async {
      final result = Completer<int>();
      when(
        () => core.getDownloadSpeed(any(), any()),
      ).thenAnswer((_) => result.future);
      final pending = store.test('node');
      store.dispose();
      result.complete(42);
      await pending;
      expect(store.disposed, isTrue);
    });
  });

  test('formats bytes per second as megabits per second', () {
    expect(formatProxySpeed(1250000), '10.0 Mbps');
    expect(formatProxySpeed(0), '0.00 Mbps');
  });
}
