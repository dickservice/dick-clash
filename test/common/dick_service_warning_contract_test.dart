import 'package:fl_clash/common/dick_service_models.dart';
import 'package:flutter_test/flutter_test.dart';

DickServiceSubscribe subscription({
  int quota = 1000,
  int upload = 0,
  int download = 0,
  int expiry = 0,
  bool active = true,
}) => DickServiceSubscribe(
  planName: 'fixture',
  hasActivePlan: active,
  expiredAt: expiry,
  transferEnable: quota,
  u: upload,
  d: download,
  planId: active ? 1 : 0,
);

void main() {
  // Original 0x88cc14 compares 0.1 with ratio; csel ge includes equality.
  test('traffic warning includes exactly ten percent, not values above it', () {
    expect(subscription(upload: 899).shouldWarnTrafficReset(), isFalse);
    expect(subscription(upload: 900).shouldWarnTrafficReset(), isTrue);
    expect(subscription(upload: 901).shouldWarnTrafficReset(), isTrue);
    expect(
      subscription(upload: 600, download: 300).shouldWarnTrafficReset(),
      isTrue,
    );
  });

  test(
    'traffic ratio clamps overspend and negative usage; nonpositive quota does not warn',
    () {
      expect(subscription(upload: 1200).remainingTraffic(), 0);
      expect(subscription(upload: 1200).remainingTrafficRatio(), 0);
      expect(subscription(upload: -100).remainingTrafficRatio(), 1);
      for (final quota in [0, -1]) {
        expect(subscription(quota: quota).remainingTrafficRatio(), 1);
        expect(subscription(quota: quota).shouldWarnTrafficReset(), isFalse);
      }
    },
  );

  // Original 0x88cdac rejects negative duration before integer division;
  // 0x88cdb8..0x88cdc8 divides by one day, then compares whole days <= 3.
  // Half-day margins avoid wall-clock/seconds rounding boundary flakes.
  test('renewal warning uses truncated days, not a strict 72-hour window', () {
    final now = DateTime.now();
    int expiry(Duration delta) => now.add(delta).millisecondsSinceEpoch ~/ 1000;
    expect(
      subscription(
        expiry: expiry(const Duration(hours: 84)),
      ).shouldWarnRenewal(),
      isTrue,
    );
    expect(
      subscription(
        expiry: expiry(const Duration(hours: 108)),
      ).shouldWarnRenewal(),
      isFalse,
    );
    expect(
      subscription(
        expiry: expiry(const Duration(hours: 12)),
      ).shouldWarnRenewal(),
      isTrue,
    );
    expect(
      subscription(
        expiry: expiry(const Duration(hours: -12)),
      ).shouldWarnRenewal(),
      isFalse,
    );
    expect(subscription(expiry: 0).shouldWarnRenewal(), isFalse);
    expect(subscription(expiry: -1).shouldWarnRenewal(), isFalse);
  });

  test('remaining time truncates recent expiry to whole days like AOT', () {
    final now = DateTime.now();
    int expiry(Duration delta) => now.add(delta).millisecondsSinceEpoch ~/ 1000;
    expect(subscription(active: false).remainingTimeText(), '未开通/已过期');
    expect(subscription().remainingTimeText(), '长期有效');
    expect(
      subscription(
        expiry: expiry(const Duration(hours: -36)),
      ).remainingTimeText(),
      '已过期',
    );
    expect(
      subscription(
        expiry: expiry(const Duration(hours: -12)),
      ).remainingTimeText(),
      '今天到期',
    );
    expect(
      subscription(
        expiry: expiry(const Duration(hours: 12)),
      ).remainingTimeText(),
      '今天到期',
    );
    expect(
      subscription(
        expiry: expiry(const Duration(hours: 84)),
      ).remainingTimeText(),
      '剩余 3 天',
    );
  });
}
