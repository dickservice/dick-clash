import 'dart:async';

import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:mocktail/mocktail.dart';
import 'package:fl_clash/models/clash_config.dart';
import 'package:fl_clash/views/proxies/proxy_speed_test.dart';
import 'package:flutter_test/flutter_test.dart';

class _Core extends Mock implements CoreHandlerInterface {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
