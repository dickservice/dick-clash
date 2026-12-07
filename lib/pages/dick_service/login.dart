import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:fl_clash/ui/icons/app_glyphs.dart';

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
            keyboardType: TextInputType.text,
            autofillHints: const [AutofillHints.username, AutofillHints.email],
            decoration: const InputDecoration(
              hintText: '邮箱',
              prefixIcon: GlyphIcon(AppGlyphs.account),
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
              hintText: '密码',
              prefixIcon: GlyphIcon(AppGlyphs.lock),
            ),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _busy ? null : _submit,
            icon: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: ActivityIndicator(size: 18),
                  )
                : const GlyphIcon(AppGlyphs.arrowBack, fill: 1),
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
          decoration: ShapeDecoration(color: primary, shape: AppShape.xl),
          child: GlyphIcon(AppGlyphs.nodeGroup, size: 38, color: onPrimary),
        ),
        const SizedBox(height: 18),
        Text(
          'Dick Service',
          style: AppTextStyle.title1.of(context, emphasized: true),
        ),
        const SizedBox(height: 8),
        const Text('安全连接你的全球网络'),
      ],
    );
  }
}
