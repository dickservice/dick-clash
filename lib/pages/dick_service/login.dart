import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '_common.dart';

class DickServiceLoginPage extends ConsumerStatefulWidget {
  const DickServiceLoginPage({super.key, this.onComplete, this.api});

  final VoidCallback? onComplete;
  final DickServiceApi? api;

  @override
  ConsumerState<DickServiceLoginPage> createState() =>
      _DickServiceLoginPageState();
}

class _DickServiceLoginPageState extends ConsumerState<DickServiceLoginPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final email = _email.text.trim();
    final password = _password.text;
    if (email.isEmpty || password.isEmpty) {
      setState(() => _error = '请输入账号和密码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final api = widget.api ?? DickServiceApi();
    try {
      final session = await api.login(email, password);
      final subscribe = await api.fetchSubscribe(session.token);
      final prefs = await preferences.sharedPreferencesCompleter.future;
      if (prefs == null) throw Exception('本地存储不可用');
      await prefs.setBool(DickServiceExpiryCacheStore.kBootstrapDone, true);
      await prefs.setString(kDickServiceAuthDataKey, session.token);
      await DickServiceExpiryCacheStore(prefs).saveSubscribe(
        DickServiceSubscribeCompat(
          planName: subscribe.planName,
          hasActivePlan: subscribe.hasActivePlan,
          expiredAtMs: subscribe.normalizedExpiredAt(),
          isExpired: subscribe.isExpired(),
        ),
      );
      if (subscribe.isExpired()) {
        if (mounted) setState(() => _error = '您的套餐已到期，请先续费后再使用');
        return;
      }
      if (!mounted) return;
      await ref
          .read(profilesActionProvider.notifier)
          .addDickServiceBoundProfile();
      if (mounted) widget.onComplete?.call();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error.toString().replaceFirst('Exception: ', ''),
        );
      }
    } finally {
      if (widget.api == null) api.dio.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return DickServiceScaffold(
      title: '登录 Dick Service',
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const _LoginBrandHeader(),
          const SizedBox(height: 24),
          TextField(
            controller: _email,
            autofillHints: const [AutofillHints.username, AutofillHints.email],
            decoration: const InputDecoration(
              labelText: '邮箱',
              prefixIcon: Icon(Icons.alternate_email),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _password,
            keyboardType: TextInputType.text,
            obscureText: true,
            autofillHints: const [AutofillHints.password],
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(
              labelText: '密码',
              prefixIcon: Icon(Icons.lock_outline),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _busy ? null : _submit,
            icon: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.login),
            label: Text(_busy ? '正在导入...' : '登录并导入订阅'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
    );
  }
}

class _LoginBrandHeader extends StatelessWidget {
  const _LoginBrandHeader();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final onPrimary = theme.colorScheme.onPrimary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: BoxDecoration(
            color: primary,
            borderRadius: BorderRadius.circular(22),
          ),
          child: Icon(Icons.hub_outlined, size: 38, color: onPrimary),
        ),
        const SizedBox(height: 18),
        Text(
          'Dick Service',
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        const Text('安全连接你的全球网络'),
      ],
    );
  }
}
