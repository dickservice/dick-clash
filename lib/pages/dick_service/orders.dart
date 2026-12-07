import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:fl_clash/ui/icons/app_glyphs.dart';
import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_models.dart';

import '_common.dart';

import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/common/dick_service_profile.dart';

import 'payment_webview.dart';

class DickServiceOrdersPage extends StatefulWidget {
  const DickServiceOrdersPage({super.key, this.token, this.api});
  final String? token;

  /// Optional caller-owned client for offline tests.
  final DickServiceApi? api;
  @override
  State<DickServiceOrdersPage> createState() => _DickServiceOrdersPageState();
}

class _DickServiceOrdersPageState extends State<DickServiceOrdersPage> {
  late final _api = widget.api ?? DickServiceApi();
  late Future<List<DickServiceUserOrder>> _future;
  bool _paying = false;
  bool _cancelling = false;
  @override
  void initState() {
    super.initState();
    // The original initState stores the loader future directly. Calling the
    // async reload here creates an unobserved second error future.
    _future = _loadRows();
  }

  Future<void> _reload() async {
    if (!mounted) return;
    setState(() {
      _future = _loadRows();
    });
    await _future;
  }

  Future<void> _refresh() async {
    try {
      await _reload();
    } catch (_) {
      // FutureBuilder owns the error presentation. UI callbacks must not
      // leak the duplicate reload future's error into the root zone.
    }
  }

  Future<List<DickServiceUserOrder>> _loadRows() async {
    final prefs = await preferences.sharedPreferencesCompleter.future;
    final token = widget.token ?? prefs?.getString(kDickServiceAuthDataKey);
    if (token == null || token.isEmpty) {
      throw Exception('请先在商城登录/下单一次，再查看订单');
    }
    return _api.fetchOrders(token);
  }

  @override
  void dispose() {
    if (widget.api == null) _api.dio.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DickServiceScaffold(
    title: '我的订单',
    actions: [
      IconButtonData(
        onPressed: _refresh,
        tooltip: '刷新订单',
        glyph: AppGlyphs.refresh,
      ),
    ],
    body: DickServiceRefresh(
      onRefresh: _refresh,
      child: FutureBuilder<List<DickServiceUserOrder>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: ActivityIndicator());
          }
          if (snapshot.hasError) {
            return DickServiceStateView(
              icon: AppGlyphs.logs,
              title: '订单加载失败',
              iconSize: 56,
              useLargeTitle: true,
              detail: '${snapshot.error}',
              onRetry: _refresh,
              retryLabel: '重试',
            );
          }
          if (snapshot.data!.isEmpty) {
            return DickServiceEmptyView(
              icon: AppGlyphs.logs,
              title: '暂无订单',
              onAction: _refresh,
              actionLabel: '刷新',
            );
          }
          final orders = snapshot.data!;
          return PrismListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            itemCount: orders.length,
            gap: 12,
            itemBuilder: (_, index) {
              final order = orders[index];
              return _OrderCard(
                order: order,
                paying: _paying,
                cancelling: _cancelling,
                onPay: _paying ? null : () => _pay(order),
                onCancel: _cancelling ? null : () => _cancel(order),
              );
            },
          );
        },
      ),
    ),
  );
  Future<String> _token() async {
    final prefs = await preferences.sharedPreferencesCompleter.future;
    final token = widget.token ?? prefs?.getString(kDickServiceAuthDataKey);
    if (token == null || token.isEmpty) {
      throw Exception('登录已过期，请回到商城重新登录');
    }
    return token;
  }

  Future<void> _pay(DickServiceUserOrder order) async {
    if (_paying) return;
    setState(() => _paying = true);
    try {
      final checkout = await _api.checkoutOrder(
        await _token(),
        order.tradeNo,
        1,
      );
      if (mounted) {
        await openDickServicePaymentPage(
          context,
          checkout: checkout,
          tradeNo: order.tradeNo,
        );
        if (mounted) await _reload();
      }
    } catch (error) {
      if (mounted) {
        showDickServiceMessage(
          context,
          '$error'.replaceFirst('Exception: ', ''),
        );
      }
    } finally {
      if (mounted) setState(() => _paying = false);
    }
  }

  Future<void> _cancel(DickServiceUserOrder order) async {
    if (_cancelling) return;
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '取消订单',
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确定'),
          ),
        ],

        child: Text('确定取消订单 ${order.tradeNo}？'),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _cancelling = true);
    try {
      await _api.cancelOrder(await _token(), order.tradeNo);
      if (mounted) {
        showDickServiceMessage(context, '订单已取消');
        await _reload();
      }
    } catch (error) {
      if (mounted) {
        showDickServiceMessage(
          context,
          '$error'.replaceFirst('Exception: ', ''),
        );
      }
    } finally {
      if (mounted) setState(() => _cancelling = false);
    }
  }
}

class _OrderCard extends StatelessWidget {
  const _OrderCard({
    required this.order,
    required this.paying,
    required this.cancelling,
    required this.onPay,
    required this.onCancel,
  });
  final DickServiceUserOrder order;
  final bool paying;
  final bool cancelling;
  final VoidCallback? onPay;
  final VoidCallback? onCancel;
  @override
  Widget build(BuildContext context) => DickServicePanel(
    margin: null,
    clipBehavior: Clip.antiAlias,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: ShapeDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                shape: AppShape.md,
              ),
              child: GlyphIcon(
                AppGlyphs.logs,
                color: Theme.of(context).colorScheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                order.planName,
                style: AppTextStyle.headline.of(context, emphasized: true),
              ),
            ),
            Chip(label: order.statusText),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '订单号：${order.tradeNo}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            _MetaText(icon: AppGlyphs.exchanges, text: order.formattedAmount),
            if (order.period case final period? when period.isNotEmpty)
              _MetaText(icon: AppGlyphs.clock, text: period),
            if (order.createdAt.isNotEmpty)
              _MetaText(icon: AppGlyphs.clock, text: order.createdAt),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            if (order.status == 0)
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: onCancel,
                  icon: cancelling
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: ActivityIndicator(size: 18),
                        )
                      : const GlyphIcon(AppGlyphs.close),
                  label: Text(cancelling ? '取消中...' : '取消支付'),
                ),
              ),
            if (order.status == 0) const SizedBox(width: 12),
            if (order.status == 0)
              Expanded(
                child: FilledButton.icon(
                  onPressed: onPay,
                  icon: paying
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: ActivityIndicator(size: 18),
                        )
                      : const GlyphIcon(AppGlyphs.exchanges, fill: 1),
                  label: Text(paying ? '正在打开...' : '继续支付'),
                ),
              ),
          ],
        ),
      ],
    ),
  );
}

class _MetaText extends StatelessWidget {
  const _MetaText({required this.icon, required this.text});
  final Glyph icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      GlyphIcon(icon),
      const SizedBox(width: 4),
      Flexible(
        child: Text(
          text,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
    ],
  );
}
