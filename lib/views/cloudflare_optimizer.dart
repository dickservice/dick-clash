import 'dart:math';
import 'dart:async';
import 'dart:io';

import 'cloudflare_domains.dart';

import 'package:fl_clash/common/cloudflare_optimizer.dart';
import 'package:fl_clash/common/cloudflare_profile.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter/widgets.dart';

const _scanCount = 300;
const _requiredDomain = 'saas.sin.fan';

class CloudflareOptimizerView extends ConsumerStatefulWidget {
  const CloudflareOptimizerView({super.key});

  @override
  ConsumerState<CloudflareOptimizerView> createState() =>
      CloudflareOptimizerViewState();
}

class CloudflareOptimizerViewState
    extends ConsumerState<CloudflareOptimizerView> {
  final _results = <CloudflareSpeedResult>[];
  bool _testing = false;
  String _status = '';
  CloudflareScanControl? _control;
  int _generation = 0;
  String? _selected;
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    unawaited(_restoreSelection());
  }

  Future<void> _restoreSelection() async {
    final profile = ref.read(profilesProvider).dickServiceBoundProfile;
    if (profile == null) return;
    final prefs = await preferences.sharedPreferencesCompleter.future;
    if (mounted && !_applying && _selected == null) {
      setState(
        () => _selected = prefs?.getString(cloudflareEndpointKey(profile.id)),
      );
    }
  }

  @override
  void dispose() {
    _control?.cancel();
    super.dispose();
  }

  static String _resultKey(String ip, String? domain) => domain ?? ip;

  void _setStatus(String text) {
    if (mounted) setState(() => _status = text);
  }

  @visibleForTesting
  void recordResult(CloudflareSpeedResult result) {
    if (!mounted) return;
    setState(() {
      _results.removeWhere(
        (item) =>
            _resultKey(item.ip, item.domain) ==
            _resultKey(result.ip, result.domain),
      );
      _results.add(result);
      final sorted = sortCloudflareResults(_results);
      _results
        ..clear()
        ..addAll(sorted);
    });
  }

  void _pause() {
    _control?.cancel();
    _generation++;
    setState(() {
      _testing = false;
      _status = '已暂停';
    });
  }

  Future<void> _run() async {
    if (_testing) return;
    final control = CloudflareScanControl();
    _control = control;
    final generation = ++_generation;
    bool active() => mounted && !control.cancelled && generation == _generation;
    Future<T> guarded<T>(Future<T> task) => Future.any<T>([
      task,
      control.whenCancelled.then<T>((_) => throw const _ScanPaused()),
    ]);
    void candidate(CloudflareCandidate item) {
      if (active()) {
        recordResult(
          CloudflareSpeedResult(
            ip: item.ip,
            latencyMs: item.latencyMs,
            domain: item.domain,
            error: '待下载测速',
          ),
        );
      }
    }

    final domains = parseCloudflareDomains(
      cloudflareDomainCandidates.join('\n'),
    ).where((domain) => domain != _requiredDomain).toList();
    setState(() {
      _testing = true;
      _results.clear();
    });
    try {
      _setStatus('测速：$_requiredDomain');
      final requiredResult = await guarded(_measureRequiredDomain(control));
      if (!active()) return;
      recordResult(requiredResult);
      _setStatus('获取 IPv4 段…');
      final ranges = await guarded(fetchCloudflareIpv4Ranges());
      if (!active()) return;
      final ips = sampleCloudflareIpv4(
        ranges,
        count: _scanCount,
        random: Random(),
      );
      final ipResults = await guarded(
        probeCloudflareTcp(
          ips,
          control: control,
          onCandidate: candidate,
          onProgress: (done, total) {
            if (active()) _setStatus('IP $done/$total');
          },
        ),
      );
      if (!active()) return;
      final domainResults = await guarded(
        probeCloudflareDomains(
          domains,
          control: control,
          onCandidate: candidate,
          onProgress: (done, total) {
            if (active()) _setStatus('域名 $done/$total');
          },
        ),
      );
      if (!active()) return;
      final tiers = [
        ...pickCloudflareTiers(ipResults),
        ...pickCloudflareTiers(domainResults),
      ];
      for (var i = 0; i < tiers.length; i++) {
        if (!active()) return;
        _setStatus('下载测速 ${i + 1}/${tiers.length}');
        final result = await guarded(
          measureCloudflareDownload(tiers[i], control: control),
        );
        if (!active()) return;
        recordResult(result);
      }
      _setStatus('已完成');
    } on _ScanPaused {
      return;
    } catch (error) {
      if (active()) _setStatus('优选失败：$error');
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _testing = false);
      }
    }
  }

  Future<CloudflareSpeedResult> _measureRequiredDomain(
    CloudflareScanControl control,
  ) async {
    try {
      final addresses = await InternetAddress.lookup(
        _requiredDomain,
        type: InternetAddressType.IPv4,
      ).timeout(const Duration(seconds: 10));
      if (addresses.isEmpty) throw const SocketException('无 IPv4 地址');
      if (control.cancelled) throw const _ScanPaused();
      return await measureCloudflareDownload(
        CloudflareCandidate(
          addresses.first.address,
          0,
          domain: _requiredDomain,
        ),
        control: control,
      );
    } on Object {
      return const CloudflareSpeedResult(
        ip: _requiredDomain,
        latencyMs: 0,
        domain: _requiredDomain,
        error: '必测域名解析或测速失败',
      );
    }
  }

  Future<void> _select(CloudflareSpeedResult result) async {
    if (_applying) return;
    final endpoint = result.domain ?? result.ip;
    setState(() => _applying = true);
    try {
      final confirmed = await dialogs.showMessage(
        context: context,
        title: result.domain == null ? '应用优选 IP' : '应用优选域名',
        message: TextSpan(
          text: '是否应用 $endpoint？\n将覆盖 Dick Service 配置中全部看片王节点入口，更新订阅后仍保留。',
        ),
        confirmText: '应用',
        cancelText: '取消',
      );
      if (confirmed != true || !mounted) return;
      await ref
          .read(profilesActionProvider.notifier)
          .applyCloudflareEndpoint(endpoint);
      if (mounted) {
        setState(() => _selected = endpoint);
        dialogs.showBanner('已应用 $endpoint');
      }
    } catch (error) {
      if (mounted) dialogs.showBanner('应用失败：$error');
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  String _resultSubtitle(CloudflareSpeedResult result) {
    final ipPart = result.domain == null ? '' : '${result.ip} · ';
    final speed = result.ok
        ? '${result.mbps!.toStringAsFixed(2)} MB/s'
        : (result.error ?? '失败');
    final latency = result.domain == _requiredDomain
        ? '必测'
        : '延迟 ${result.latencyMs} ms';
    return '$ipPart$speed · $latency';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      title: 'CF 优选',
      body: ListView(
        padding: context.listInsets.page().copyWith(
          top: context.sectionsTopPadding,
          bottom: 16 + context.bottomInset,
        ),
        children: [
          generateSection(
            items: [
              ListItem(
                leading: const GlyphIcon(AppGlyphs.cloudDownload),
                title: Text(_status.isEmpty ? '优选' : _status),
                trailing: TonalButton(
                  glyph: AppGlyphs.speed,
                  label: _testing ? '暂停' : '开始优选',
                  onPressed: _testing ? _pause : _run,
                ),
              ),
            ],
          ),
          if (_results.isNotEmpty)
            generateSection(
              title: '测速结果（按下载速度排序）',
              items: [
                for (final result in _results)
                  ListItem(
                    leading: GlyphIcon(
                      result.ok ? AppGlyphs.bolt : AppGlyphs.close,
                    ),
                    title: Text(result.domain ?? result.ip),
                    subtitle: Text(_resultSubtitle(result)),
                    trailing: _resultKey(result.ip, result.domain) == _selected
                        ? const Text('已选')
                        : TonalButton(
                            size: TonalButtonSize.compact,
                            label: '选择',
                            onPressed: result.ok && !_applying
                                ? () => _select(result)
                                : null,
                          ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Tools-page entry that opens [CloudflareOptimizerView].
class CloudflareOptimizerItem extends StatelessWidget {
  const CloudflareOptimizerItem({super.key});

  @override
  Widget build(BuildContext context) {
    return ListItem.open(
      leading: const GlyphIcon(AppGlyphs.cloudDownload),
      title: const Text('CF 优选'),
      widget: const CloudflareOptimizerView(),
    );
  }
}

class _ScanPaused implements Exception {
  const _ScanPaused();
}
