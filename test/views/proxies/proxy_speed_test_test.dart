import 'package:fl_clash/models/clash_config.dart';
import 'package:fl_clash/views/proxies/proxy_speed_test.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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

  test('formats bytes per second as megabits per second', () {
    expect(formatProxySpeed(1250000), '10.0 Mbps');
    expect(formatProxySpeed(0), '0.00 Mbps');
  });
}
