import 'package:material_ui/material_ui.dart';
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
      IconButton(
        onPressed: _refresh,
        tooltip: '刷新订单',
        icon: const Icon(Icons.refresh),
      ),
    ],
    body: RefreshIndicator(
      onRefresh: _refresh,
      child: FutureBuilder<List<DickServiceUserOrder>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return DickServiceStateView(
              icon: Icons.receipt_long_outlined,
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
              icon: Icons.receipt_long_outlined,
              title: '暂无订单',
              onAction: _refresh,
              actionLabel: '刷新',
            );
          }
          final orders = snapshot.data!;
          return ListView.separated(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            itemCount: orders.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$error'.replaceFirst('Exception: ', ''))),
        );
      }
    } finally {
      if (mounted) setState(() => _paying = false);
    }
  }

  Future<void> _cancel(DickServiceUserOrder order) async {
    if (_cancelling) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('取消订单'),
        content: Text('确定取消订单 ${order.tradeNo}？'),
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
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _cancelling = true);
    try {
      await _api.cancelOrder(await _token(), order.tradeNo);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('订单已取消')));
        await _reload();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$error'.replaceFirst('Exception: ', ''))),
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
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(
                Icons.receipt_long_outlined,
                color: Theme.of(context).colorScheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                order.planName,
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            Chip(
              label: Text(order.statusText),
              clipBehavior: Clip.none,
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '订单号：${order.tradeNo}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            _MetaText(
              icon: Icons.payments_outlined,
              text: order.formattedAmount,
            ),
            if (order.period case final period? when period.isNotEmpty)
              _MetaText(icon: Icons.calendar_month_outlined, text: period),
            if (order.createdAt.isNotEmpty)
              _MetaText(icon: Icons.schedule, text: order.createdAt),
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
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.close),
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
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.payment),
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
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon),
      const SizedBox(width: 4),
      Flexible(
        child: Text(
          text,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    ],
  );
}
