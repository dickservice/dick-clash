import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'proxy_speed_test.dart';

class ProxySpeedText extends ConsumerWidget {
  const ProxySpeedText({super.key, required this.proxyName});

  final String proxyName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final realName = ref.watch(
      realSelectedProxyStateProvider(
        proxyName,
      ).select((state) => state.proxyName),
    );
    final store = ref.watch(proxySpeedStoreProvider);
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final speed = store.speedOf(realName);
        final pending = store.isTesting(realName);
        final scheme = context.colorScheme;
        return HoverTooltip(
          message: context.appLocalizations.downloadSpeedTest,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: pending ? null : () => store.test(realName),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                if (pending)
                  const ActivityIndicator(size: 14)
                else
                  const GlyphIcon(AppGlyphs.speed, size: 14),
                if (!pending && speed != null)
                  Flexible(
                    child: Text(
                      speed > 0
                          ? formatProxySpeed(speed)
                          : context.appLocalizations.downloadTestFailed,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(
                            color: speed < 0
                                ? scheme.error
                                : scheme.onSurfaceVariant,
                          ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class ProxyGroupSpeedMenu extends ConsumerStatefulWidget {
  const ProxyGroupSpeedMenu({
    super.key,
    required this.group,
    required this.child,
  });

  final Group group;
  final Widget child;

  @override
  ConsumerState<ProxyGroupSpeedMenu> createState() =>
      _ProxyGroupSpeedMenuState();
}

class _ProxyGroupSpeedMenuState extends ConsumerState<ProxyGroupSpeedMenu> {
  bool _autoSelecting = false;

  Future<void> _autoSelect() async {
    if (_autoSelecting) return;
    setState(() => _autoSelecting = true);
    try {
      await autoSelectProxy(ref, widget.group);
    } finally {
      if (mounted) setState(() => _autoSelecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(proxySpeedStoreProvider);
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => ContextMenuRegion(
        menuItems: [
          PopupMenuItem(
            glyph: AppGlyphs.speed,
            label: context.appLocalizations.batchDownloadSpeedTest,
            onPressed: store.batchTesting
                ? null
                : () => store.testBatch(
                    downloadTestTargets(ref, widget.group.all),
                  ),
          ),
          if (canAutoSelectProxy(widget.group))
            PopupMenuItem(
              glyph: AppGlyphs.sparkle,
              label: context.appLocalizations.autoSelectSpeedLatency,
              onPressed: _autoSelecting ? null : _autoSelect,
            ),
        ],
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: context.appLocalizations.batchDownloadSpeedTest,
              onPressed: store.batchTesting
                  ? null
                  : () => store.testBatch(
                      downloadTestTargets(ref, widget.group.all),
                    ),
              icon: store.batchTesting
                  ? const ActivityIndicator(size: 19)
                  : const GlyphIcon(AppGlyphs.speed, size: 19),
            ),
            widget.child,
          ],
        ),
      ),
    );
  }
}
