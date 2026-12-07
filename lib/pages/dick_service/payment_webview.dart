import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:fl_clash/ui/icons/app_glyphs.dart';
import 'package:fl_clash/common/dick_service_models.dart';

import '_common.dart';

import 'package:fl_clash/common/dialog.dart';
import 'package:webview_flutter/webview_flutter.dart';

class DickServicePaymentWebViewPage extends StatefulWidget {
  const DickServicePaymentWebViewPage({
    super.key,
    required this.checkout,
    this.tradeNo,
  });
  final DickServiceCheckout checkout;
  final String? tradeNo;

  @override
  State<DickServicePaymentWebViewPage> createState() =>
      _DickServicePaymentWebViewPageState();
}

class _DickServicePaymentWebViewPageState
    extends State<DickServicePaymentWebViewPage> {
  late final WebViewController _controller;
  bool _canGoBack = false;
  int _progress = 0;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            final uri = Uri.tryParse(request.url);
            if (uri == null) return NavigationDecision.prevent;
            if (uri.scheme == 'http' || uri.scheme == 'https') {
              return NavigationDecision.navigate;
            }
            dialogs.openUrl(request.url);
            return NavigationDecision.prevent;
          },
          onProgress: (progress) {
            if (mounted) setState(() => _progress = progress);
          },
          onPageFinished: (_) => _updateCanGoBack(),
        ),
      );
    final html = widget.checkout.html;
    if (html != null && html.isNotEmpty) {
      _controller.loadHtmlString(html);
    } else {
      _controller.loadRequest(Uri.parse(widget.checkout.url!));
    }
  }

  Future<void> _updateCanGoBack() async {
    final value = await _controller.canGoBack();
    if (mounted) setState(() => _canGoBack = value);
  }

  Future<bool> _onPop() async {
    if (await _controller.canGoBack()) {
      await _controller.goBack();
      await _updateCanGoBack();
      return false;
    }
    return true;
  }

  Future<void> _goBack() async {
    await _controller.goBack();
    await _updateCanGoBack();
  }

  @override
  Widget build(BuildContext context) => PopGuard(
    onPop: (_) => _onPop(),
    child: DickServiceScaffold(
      title: '订单支付',
      actions: [
        IconButtonData(
          onPressed: _controller.reload,
          tooltip: '刷新',
          glyph: AppGlyphs.refresh,
        ),
        IconButtonData(
          onPressed: () => Navigator.of(context).pop(),
          tooltip: '关闭支付',
          glyph: AppGlyphs.close,
        ),
      ],
      body: Column(
        children: [
          ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  GlyphIcon(
                    AppGlyphs.logs,
                    size: 18,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '订单号：${widget.tradeNo}',
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ),
                  if (_canGoBack)
                    TextButton.icon(
                      onPressed: _goBack,
                      icon: const GlyphIcon(AppGlyphs.arrowBack),
                      label: const Text('返回'),
                    ),
                ],
              ),
            ),
          ),
          if (_progress < 100) LinearProgressIndicator(value: _progress / 100),
          Expanded(child: WebViewWidget(controller: _controller)),
        ],
      ),
    ),
  );
}

Future<void> openDickServicePaymentPage(
  BuildContext context, {
  required DickServiceCheckout checkout,
  String? tradeNo,
}) async {
  if (!context.mounted) {
    return;
  }
  await Navigator.of(context).push(
    CardPageRoute<void>(
      builder: (_) =>
          DickServicePaymentWebViewPage(checkout: checkout, tradeNo: tradeNo),
    ),
  );
}
