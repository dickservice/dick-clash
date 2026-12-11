import 'package:fl_clash/ui/ui.dart' show BannerLevel;

import 'dart:math';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/event.dart';
import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const downloadTestSizes = [1, 5, 10, 50, 100];
const defaultDownloadTestSize = 10;
const _sizeKey = 'proxy_download_speed_test_size_mb';

enum DownloadTestSource {
  cf('CF'),
  google('Google'),
  apple('Apple'),
  speedtest('Speedtest');

  const DownloadTestSource(this.label);

  final String label;
}

const defaultDownloadTestSource = DownloadTestSource.cf;
const _sourceKey = 'proxy_download_speed_test_source';

Future<DownloadTestSource> getDownloadTestSource() async {
  final storage = await preferences.sharedPreferencesCompleter.future;
  final name = storage?.getString(_sourceKey);
  return DownloadTestSource.values.firstWhere(
    (source) => source.name == name,
    orElse: () => defaultDownloadTestSource,
  );
}

Future<void> setDownloadTestSource(DownloadTestSource value) async {
  final storage = await preferences.sharedPreferencesCompleter.future;
  await storage?.setString(_sourceKey, value.name);
}

Future<int> getDownloadTestSize() async {
  final storage = await preferences.sharedPreferencesCompleter.future;
  final value = storage?.getInt(_sizeKey);
  return downloadTestSizes.contains(value) ? value! : defaultDownloadTestSize;
}

Future<void> setDownloadTestSize(int value) async {
  final storage = await preferences.sharedPreferencesCompleter.future;
  await storage?.setInt(
    _sizeKey,
    downloadTestSizes.contains(value) ? value : defaultDownloadTestSize,
  );
}

Future<String> _downloadTestUrl() async {
  final source = await getDownloadTestSource();
  final bytes = await getDownloadTestSize() * 1000000;
  return switch (source) {
    DownloadTestSource.cf => 'https://speed.cloudflare.com/__down?bytes=$bytes',
    DownloadTestSource.google => _googleSpeedTestUrl(bytes),
    DownloadTestSource.apple =>
      'https://mensura.cdn-apple.com/api/v1/gm/large#range=bytes%3D0-${bytes - 1}',
    DownloadTestSource.speedtest => await _speedtestUrl(bytes),
  };
}

String _googleSpeedTestUrl(int bytes) =>
    'https://storage.googleapis.com/chrome-for-testing-public/131.0.6778.69/linux64/chrome-linux64.zip'
    '#range=bytes%3D0-${bytes - 1}';

Future<String> _speedtestUrl(int bytes) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final request = await client.getUrl(
      Uri.parse(
        'https://www.speedtest.net/api/js/servers'
        '?engine=js&https_functional=true&limit=1',
      ),
    );
    final response = await request.close().timeout(const Duration(seconds: 10));
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException(
        'Speedtest server list returned ${response.statusCode}',
      );
    }
    final servers = jsonDecode(
      await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 10)),
    );
    if (servers is! List || servers.isEmpty || servers.first is! Map) {
      throw const FormatException('Speedtest server list is empty');
    }
    final host = (servers.first as Map)['host'];
    if (host is! String || host.isEmpty) {
      throw const FormatException('Speedtest server host is missing');
    }
    return speedtestDownloadUrl(host, bytes);
  } finally {
    client.close(force: true);
  }
}

String speedtestDownloadUrl(String host, int bytes, {int? cacheBust}) {
  final megabytes = (bytes / 1000000).ceil().clamp(1, 100);
  final dimension = switch (megabytes) {
    <= 1 => 1000,
    <= 5 => 1500,
    <= 10 => 2000,
    <= 50 => 3000,
    _ => 4000,
  };
  final random = cacheBust ?? Random().nextInt(1 << 31);
  return 'https://$host/speedtest/random${dimension}x$dimension.jpg?x=$random';
}

const _concurrencyKey = 'proxy_download_speed_test_concurrency';
const defaultDownloadTestConcurrency = 6;
const maxDownloadTestConcurrency = 16;

Future<int> getDownloadTestConcurrency() async {
  final storage = await preferences.sharedPreferencesCompleter.future;
  return (storage?.getInt(_concurrencyKey) ?? defaultDownloadTestConcurrency)
      .clamp(1, maxDownloadTestConcurrency);
}

Future<void> setDownloadTestConcurrency(int value) async {
  final storage = await preferences.sharedPreferencesCompleter.future;
  await storage?.setInt(
    _concurrencyKey,
    value.clamp(1, maxDownloadTestConcurrency),
  );
}

final proxySpeedStoreProvider = Provider<ProxySpeedStore>((ref) {
  ref.watch(currentProfileIdProvider);
  ref.watch(coreStatusProvider);
  final store = ProxySpeedStore(ref.watch(coreHandlerProvider));
  ref.onDispose(store.dispose);
  return store;
});

class ProxySpeedStore extends ChangeNotifier with CoreEventListener {
  final CoreController _core;
  final _results = <String, int>{};
  final _pending = <String>{};
  final _batchPending = <String>{};
  final _batchResults = <String, int>{};
  static int _nextBatch = 0;
  String? _batchId;
  bool _disposed = false;

  ProxySpeedStore(this._core) {
    coreEventManager.addListener(this);
  }

  bool get batchTesting => _batchId != null;

  bool get disposed => _disposed;

  bool isTesting(String name) => _pending.contains(name);

  int? speedOf(String name) => _results[name];

  Future<void> test(String name) async {
    if (_disposed || name.isEmpty || !_pending.add(name)) return;
    notifyListeners();
    var speed = -1;
    try {
      final url = await _downloadTestUrl();
      if (_disposed) return;
      speed = await _core.getDownloadSpeed(url, name);
    } catch (error) {
      _logError(error);
    } finally {
      _record(name, speed);
    }
  }

  Future<void> testBatch(Iterable<String> names) async {
    if (_disposed || batchTesting) return;
    final targets = names
        .where((name) => name.isNotEmpty && !isTesting(name))
        .toSet();
    if (targets.isEmpty) return;
    final batchId = '${++_nextBatch}';
    _batchId = batchId;
    _batchPending.addAll(targets);
    _batchResults.clear();
    _pending.addAll(targets);
    notifyListeners();
    var results = <String, int>{};
    try {
      final concurrency = await getDownloadTestConcurrency();
      if (_disposed) return;
      final url = await _downloadTestUrl();
      if (_disposed) return;
      results = await _core.getDownloadSpeedBatch(
        url: url,
        proxyNames: targets.toList(),
        concurrency: concurrency,
        requestId: batchId,
      );
    } catch (error) {
      _logError(error);
    } finally {
      if (!_disposed) {
        for (final name in _batchPending) {
          _pending.remove(name);
          _results[name] = results[name] ?? _batchResults[name] ?? -1;
        }
        _batchPending.clear();
        _batchId = null;
        notifyListeners();
      }
    }
  }

  void _record(String name, int speed) {
    if (_disposed || !_pending.remove(name)) return;
    _results[name] = speed;
    notifyListeners();
  }

  void _logError(Object error) {
    commonPrint.log(
      'Download speed test failed: $error',
      logLevel: coreFailureLogLevel(error),
    );
  }

  @override
  void onSpeed(Map<String, dynamic> speed) {
    if (_batchId == null || speed['request-id'] != _batchId) return;
    final name = speed['name'];
    final value = speed['value'];
    if (name is String && value is num && _batchPending.remove(name)) {
      _batchResults[name] = value.toInt();
      _record(name, value.toInt());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    coreEventManager.removeListener(this);
    super.dispose();
  }
}

Iterable<String> downloadTestTargets(WidgetRef ref, Iterable<Proxy> proxies) {
  final groups = ref.read(groupsProvider);
  final selectedMap = ref.read(selectedMapProvider);
  return proxies.map(
    (proxy) => computeRealSelectedProxyState(
      proxy.name,
      groups: groups,
      selectedMap: selectedMap,
    ).proxyName,
  );
}

bool canAutoSelectProxy(Group group) =>
    group.type == GroupType.Selector || group.type.isComputedSelected;

Future<void> autoSelectProxy(WidgetRef ref, Group group) async {
  final store = ref.read(proxySpeedStoreProvider);
  final actions = ref.read(proxiesActionProvider.notifier);
  int? delayOf(Proxy proxy) =>
      ref.read(delayProvider(proxyName: proxy.name, testUrl: group.testUrl));
  final unmeasured = group.all
      .where((proxy) => (delayOf(proxy) ?? 0) <= 0)
      .toList();
  if (unmeasured.isNotEmpty) {
    await actions.delayTest(unmeasured, group.testUrl);
  }
  if (!ref.context.mounted || store.disposed) return;
  final candidates = <({Proxy proxy, int speed, int delay})>[];
  for (final proxy in group.all) {
    final delay = delayOf(proxy) ?? 0;
    final realName = ref
        .read(realSelectedProxyStateProvider(proxy.name))
        .proxyName;
    final speed = store.speedOf(realName) ?? store.speedOf(proxy.name) ?? 0;
    if (speed > 0 || delay > 0) {
      candidates.add((proxy: proxy, speed: speed, delay: delay));
    }
  }
  final best = fastestProxy(candidates);
  if (best != null) {
    actions.changeProxyDebounce(group.name, best.name);
  } else {
    dialogs.showBanner(
      currentAppLocalizations.noData,
      level: BannerLevel.warning,
    );
  }
}

String formatProxySpeed(int bytesPerSecond) {
  final mbps = bytesPerSecond * 8 / 1000000;
  final digits = mbps >= 100 ? 0 : (mbps >= 10 ? 1 : 2);
  return '${mbps.toStringAsFixed(digits)} Mbps';
}

Proxy? fastestProxy(List<({Proxy proxy, int speed, int delay})> metrics) {
  final candidates = metrics.where(
    (metric) => metric.speed > 0 || metric.delay > 0,
  );
  final eligible = candidates.toList();
  if (eligible.isEmpty) return null;
  final maxSpeed = eligible.fold(0, (best, metric) => max(best, metric.speed));
  final minDelay = eligible
      .map((metric) => metric.delay)
      .where((delay) => delay > 0)
      .fold<int?>(
        null,
        (best, delay) => best == null ? delay : min(best, delay),
      );
  Proxy? best;
  var bestScore = 0.0;
  for (final (:proxy, :speed, :delay) in eligible) {
    final speedScore = maxSpeed > 0 ? max(speed, 0) / maxSpeed : 0.0;
    final delayScore = minDelay != null && delay > 0 ? minDelay / delay : 0.0;
    final score = 0.9 * speedScore + 0.1 * delayScore;
    if (score > bestScore) {
      bestScore = score;
      best = proxy;
    }
  }
  return best;
}
