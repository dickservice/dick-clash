import 'package:material_ui/material_ui.dart';
import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/common/dick_service_profile.dart';
import '_common.dart';
import 'mine.dart';
import 'orders.dart';
import 'payment_webview.dart';
import 'tickets.dart';

class DickServiceShopPage extends StatefulWidget {
  const DickServiceShopPage({super.key, this.api});

  /// Optional caller-owned client for offline tests.
  final DickServiceApi? api;

  @override
  State<DickServiceShopPage> createState() => _DickServiceShopPageState();
}

class _DickServiceShopPageState extends State<DickServiceShopPage> {
  late final _api = widget.api ?? DickServiceApi();
  late Future<List<DickServicePlan>> _future;
  @override
  void initState() {
    super.initState();
    // The original initState stores the loader future directly. Calling the
    // async reload here creates an unobserved second error future.
    _future = _api.fetchPlans();
  }

  Future<void> _reload() async {
    if (!mounted) return;
    setState(() {
      _future = _api.fetchPlans();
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

  @override
  void dispose() {
    if (widget.api == null) _api.dio.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DickServiceScaffold(
    title: '商城',
    actions: [
      IconButton(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const DickServiceMinePage()),
        ),
        tooltip: '我的',
        icon: const Icon(Icons.person),
      ),
      IconButton(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const DickServiceOrdersPage(),
          ),
        ),
        tooltip: '我的订单',
        icon: const Icon(Icons.receipt_long),
      ),
      IconButton(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const DickServiceTicketsPage(),
          ),
        ),
        tooltip: '工单',
        icon: const Icon(Icons.support_agent),
      ),
      IconButton(
        onPressed: _refresh,
        tooltip: '刷新套餐',
        icon: const Icon(Icons.refresh),
      ),
    ],
    body: RefreshIndicator(
      onRefresh: _refresh,
      child: FutureBuilder<List<DickServicePlan>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return DickServiceStateView(
              icon: Icons.storefront_outlined,
              title: '套餐加载失败',
              iconSize: 56,
              useLargeTitle: true,
              detail: '${snapshot.error}',
              onRetry: _refresh,
              retryLabel: '重试',
            );
          }
          final plans = snapshot.data!;
          if (plans.isEmpty) {
            return DickServiceEmptyView(
              icon: Icons.inventory_2_outlined,
              title: '暂无可购买套餐',
              onAction: _refresh,
              actionLabel: '刷新',
            );
          }
          return ListView.separated(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            itemCount: plans.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (_, i) =>
                _PlanCard(plan: plans[i], onBuy: () => _openPurchase(plans[i])),
          );
        },
      ),
    ),
  );

  Future<void> _openPurchase(DickServicePlan plan) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _PurchaseSheet(api: _api, plan: plan),
    );
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({required this.plan, required this.onBuy});
  final DickServicePlan plan;
  final VoidCallback onBuy;
  @override
  Widget build(BuildContext context) => DickServicePanel(
    margin: null,
    clipBehavior: Clip.antiAlias,
    filled: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(
                Icons.local_mall_outlined,
                color: Theme.of(context).colorScheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    plan.name,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${plan.transferEnable} GB / 月',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (plan.tags.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [for (final tag in plan.tags) _PlanTag(tag: tag)],
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final price in plan.priceOptions) _PriceChip(price: price),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          plan.contentPreview,
          maxLines: 12,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            height: 1.35,
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: onBuy,
            icon: const Icon(Icons.shopping_cart_checkout),
            label: const Text('创建订单并打开支付'),
          ),
        ),
      ],
    ),
  );
}

class _PlanTag extends StatelessWidget {
  const _PlanTag({required this.tag});
  final String tag;

  @override
  Widget build(BuildContext context) => Chip(
    label: Text(tag),
    clipBehavior: Clip.none,
    visualDensity: VisualDensity.compact,
  );
}

class _PriceChip extends StatelessWidget {
  const _PriceChip({required this.price});
  final DickServicePriceOption price;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.secondaryContainer;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text(
          '${price.id} ${price.formattedPrice}',
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: Theme.of(context).colorScheme.onSecondaryContainer,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }
}

class _PurchaseSheet extends StatefulWidget {
  const _PurchaseSheet({required this.api, required this.plan});
  final DickServiceApi api;
  final DickServicePlan plan;

  @override
  State<_PurchaseSheet> createState() => _PurchaseSheetState();
}

class _PurchaseSheetState extends State<_PurchaseSheet> {
  final _coupon = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  late final List<DickServicePriceOption> _prices = widget.plan.priceOptions;
  late DickServicePriceOption _price = _prices.first;
  int _method = 1;
  bool _busy = false;
  String? _error;
  bool _hasAuth = false;

  @override
  void initState() {
    super.initState();
    _loadAuthState();
  }

  Future<void> _loadAuthState() async {
    final prefs = await preferences.sharedPreferencesCompleter.future;
    final token = prefs?.getString(kDickServiceAuthDataKey);
    if (!mounted) return;
    // AOT 0x98a334 / 0x98a448 sets the purchase UI flag from nonempty auth;
    // build 0x91df04 skips the first-purchase guidance and credentials.
    setState(() => _hasAuth = token != null && token.isNotEmpty);
  }

  @override
  void dispose() {
    _coupon.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    // AOT returns immediately while the purchase request is already running.
    if (_busy) return;
    final period = _price.period;
    if (period == null || period.isEmpty) {
      setState(() => _error = '购买周期不可用');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final prefs = await preferences.sharedPreferencesCompleter.future;
      var token = prefs?.getString(kDickServiceAuthDataKey);
      if (token == null || token.isEmpty) {
        final email = _email.text.trim();
        final password = _password.text;
        if (email.isEmpty || password.isEmpty) {
          if (mounted) setState(() => _error = '请输入官网账号和密码');
          return;
        }
        final session = await widget.api.login(email, password);
        token = session.token;
        if (prefs != null) {
          await prefs.setString(kDickServiceAuthDataKey, token);
        }
      }
      final coupon = _coupon.text.trim();
      final order = await widget.api.createOrder(
        token,
        period,
        widget.plan.id,
        couponCode: coupon.isEmpty ? null : coupon,
      );
      var tradeNo = order.tradeNo;
      if (tradeNo.isEmpty) {
        tradeNo = await _findLatestPayableTradeNo(token);
      }
      if (tradeNo.isEmpty) {
        throw Exception('订单已创建，但未找到可支付订单');
      }
      final checkout = await widget.api.checkoutOrder(token, tradeNo, _method);
      if (!mounted) return;
      await openDickServicePaymentPage(
        context,
        checkout: checkout,
        tradeNo: tradeNo,
      );
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) {
        setState(() => _error = '$error'.replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String> _findLatestPayableTradeNo(String token) async {
    // AOT 0x91f380 fetches the orders and first filters unpaid rows with a
    // nonempty trade number, matching the selected plan and period. The
    // period comparison is skipped when the selected period is empty or the
    // candidate period is null. If that
    // subset is empty, the APK falls back to the first unpaid row with a
    // nonempty trade number, without filtering its plan or period. _submit
    // performs the final empty-trade-number check for the preferred result.
    final orders = await widget.api.fetchOrders(token);
    final selectedPlanName = widget.plan.name.trim();
    final selectedPeriod = _price.period!.trim();
    final matching = orders.where(
      (candidate) =>
          candidate.status == 0 &&
          candidate.tradeNo.isNotEmpty &&
          (selectedPeriod.isEmpty ||
              candidate.period == null ||
              candidate.period == selectedPeriod) &&
          (selectedPlanName.isEmpty || candidate.planName == selectedPlanName),
    );
    if (matching.isNotEmpty) return matching.first.tradeNo;

    final fallback = orders.where(
      (candidate) => candidate.status == 0 && candidate.tradeNo.isNotEmpty,
    );
    return fallback.isEmpty ? '' : fallback.first.tradeNo;
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.plan.name,
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            Text(
              '当前选择：${_price.id} · ${_price.formattedPrice}',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<DickServicePriceOption>(
              initialValue: _price,
              decoration: const InputDecoration(labelText: '购买周期'),
              items: [
                for (final price in _prices)
                  DropdownMenuItem(
                    value: price,
                    child: Text('${price.id} ${price.formattedPrice}'),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _price = value!),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              initialValue: _method,
              decoration: const InputDecoration(labelText: '支付方式'),
              items: const [
                DropdownMenuItem(value: 1, child: Text('支付宝')),
                DropdownMenuItem(value: 2, child: Text('微信')),
                DropdownMenuItem(value: 3, child: Text('USDT')),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _method = value!),
            ),
            const SizedBox(height: 12),
            if (!_hasAuth) ...[
              Text(
                '首次购买需要登录官网账号；登录成功后会保存授权，后续购买不再弹账号密码。',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _email,
                enabled: !_busy,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [
                  AutofillHints.username,
                  AutofillHints.email,
                ],
                decoration: const InputDecoration(
                  labelText: '官网账号邮箱',
                  prefixIcon: Icon(Icons.alternate_email),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _password,
                enabled: !_busy,
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                decoration: const InputDecoration(
                  labelText: '官网密码',
                  prefixIcon: Icon(Icons.lock_outline),
                ),
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _coupon,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: '优惠码（可选）',
                prefixIcon: Icon(Icons.confirmation_number_outlined),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _busy ? null : _submit,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.shopping_cart_checkout),
              label: Text(_busy ? '正在创建订单...' : '创建订单并打开支付'),
            ),
          ],
        ),
      ),
    ),
  );
}
