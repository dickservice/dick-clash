import 'package:material_ui/material_ui.dart';
import 'package:fl_clash/common/dick_service_api.dart';
import 'package:fl_clash/common/dick_service_models.dart';
import '_common.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/common/dick_service_profile.dart';

class DickServiceTicketsPage extends StatefulWidget {
  const DickServiceTicketsPage({super.key, this.token, this.api});
  final String? token;

  /// Optional caller-owned client for offline tests.
  final DickServiceApi? api;
  @override
  State<DickServiceTicketsPage> createState() => _DickServiceTicketsPageState();
}

class _DickServiceTicketsPageState extends State<DickServiceTicketsPage> {
  late final _api = widget.api ?? DickServiceApi();
  late Future<List<DickServiceTicket>> _future;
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

  Future<List<DickServiceTicket>> _loadRows() async {
    return _api.fetchTickets(await _authData());
  }

  Future<String> _authData() async {
    final prefs = await preferences.sharedPreferencesCompleter.future;
    final token = widget.token ?? prefs?.getString(kDickServiceAuthDataKey);
    if (token == null || token.isEmpty) {
      throw Exception('请先在商城登录/购买一次，再查看工单');
    }
    return token;
  }

  @override
  void dispose() {
    if (widget.api == null) _api.dio.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DickServiceScaffold(
    title: '工单',
    actions: [
      IconButton(
        onPressed: _openCreate,
        tooltip: '创建工单',
        icon: const Icon(Icons.add),
      ),
      IconButton(
        onPressed: _refresh,
        tooltip: '刷新',
        icon: const Icon(Icons.refresh),
      ),
    ],
    body: RefreshIndicator(
      onRefresh: _refresh,
      child: FutureBuilder<List<DickServiceTicket>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return DickServiceStateView(
              icon: Icons.support_agent,
              title: '工单加载失败',
              iconSize: 56,
              useLargeTitle: true,
              detail: '${snapshot.error}',
              onRetry: _refresh,
              retryLabel: '重试',
            );
          }
          if (snapshot.data!.isEmpty) {
            return DickServiceEmptyView(
              icon: Icons.support_agent,
              title: '暂无工单',
              onAction: _openCreate,
              actionLabel: '新建工单',
            );
          }
          final tickets = snapshot.data!;
          return ListView.separated(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            itemCount: tickets.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (_, index) {
              final ticket = tickets[index];
              return _TicketCard(ticket: ticket);
            },
          );
        },
      ),
    ),
  );

  Future<void> _openCreate() async {
    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _CreateTicketSheet(api: _api, authData: _authData),
    );
    if (created == true && mounted) await _refresh();
  }
}

class _TicketCard extends StatelessWidget {
  const _TicketCard({required this.ticket});

  final DickServiceTicket ticket;

  @override
  Widget build(BuildContext context) {
    final titleStyle = Theme.of(
      context,
    ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold);
    final metadata = <Widget>[
      _TicketMeta(icon: Icons.reply_outlined, text: ticket.replyStatusText),
      _TicketMeta(
        icon: Icons.low_priority_outlined,
        text: '等级 ${ticket.level}',
      ),
      if (ticket.updatedAt.isNotEmpty)
        _TicketMeta(icon: Icons.schedule_outlined, text: ticket.updatedAt),
    ];
    return DickServicePanel(
      margin: null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.support_agent_outlined,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(ticket.subject, style: titleStyle)),
              Chip(
                label: Text(ticket.status == 0 ? '处理中' : '已关闭'),
                clipBehavior: Clip.none,
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 12, runSpacing: 8, children: metadata),
        ],
      ),
    );
  }
}

class _TicketMeta extends StatelessWidget {
  const _TicketMeta({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    final style = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: color);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Text(text, style: style),
      ],
    );
  }
}

class _CreateTicketSheet extends StatefulWidget {
  const _CreateTicketSheet({required this.api, required this.authData});
  final DickServiceApi api;
  final Future<String> Function() authData;

  @override
  State<_CreateTicketSheet> createState() => _CreateTicketSheetState();
}

class _CreateTicketSheetState extends State<_CreateTicketSheet> {
  final _subject = TextEditingController();
  final _message = TextEditingController();
  int _level = 1;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _subject.dispose();
    _message.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    // Match the AOT submit guard: a second invocation while submitting is a
    // no-op even if it arrives before the button rebuilds.
    if (_busy) return;
    final subject = _subject.text.trim();
    final message = _message.text.trim();
    if (subject.isEmpty || message.isEmpty) {
      setState(() => _error = '请填写工单标题和内容');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.createTicket(
        await widget.authData(),
        level: _level,
        message: message,
        subject: subject,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() => _error = '$error'.replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        20,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '新建工单',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _subject,
              enabled: !_busy,
              decoration: const InputDecoration(labelText: '工单标题'),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              initialValue: _level,
              decoration: const InputDecoration(labelText: '优先级'),
              items: const [
                DropdownMenuItem(value: 0, child: Text('低')),
                DropdownMenuItem(value: 1, child: Text('中')),
                DropdownMenuItem(value: 2, child: Text('高')),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _level = value ?? 0),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _message,
              enabled: !_busy,
              minLines: 8,
              maxLines: 8,
              decoration: const InputDecoration(labelText: '工单内容'),
            ),
            if (_error != null) ...[const SizedBox(height: 12), Text(_error!)],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _busy ? null : _submit,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send_outlined),
              label: Text(_busy ? '提交中...' : '提交工单'),
            ),
          ],
        ),
      ),
    ),
  );
}
