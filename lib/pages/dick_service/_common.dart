import 'package:fl_clash/features/form/form_row.dart';
import 'package:flutter/widgets.dart';
import 'package:fl_clash/ui/scaffold/scaffold.dart';
import 'package:fl_clash/common/dialog.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:fl_clash/ui/icons/app_glyphs.dart';

class DickServiceScaffold extends StatelessWidget {
  const DickServiceScaffold({
    super.key,
    required this.title,
    required this.body,
    this.actions,
  });
  final String title;
  final Widget body;
  final List<IconButtonData>? actions;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      title: title,
      iconActions: actions ?? const [],
      body: SafeArea(child: body),
    );
  }
}

class DickServicePanel extends StatelessWidget {
  const DickServicePanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin = const EdgeInsets.only(bottom: 12),
    this.clipBehavior,
    this.filled = false,
  });
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final Clip? clipBehavior;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: margin ?? EdgeInsets.zero,
      child: Card(
        radius: AppCorner.xl,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

class DickServiceStateView extends StatelessWidget {
  const DickServiceStateView({
    super.key,
    required this.icon,
    required this.title,
    this.detail,
    this.onRetry,
    this.retryLabel,
    this.iconSize = 48,
    this.useLargeTitle = false,
  });
  final Glyph icon;
  final String title;
  final String? detail;
  final VoidCallback? onRetry;
  final String? retryLabel;
  final double iconSize;
  final bool useLargeTitle;

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 32),
        GlyphIcon(
          icon,
          size: iconSize,
          color: Theme.of(context).colorScheme.outline,
        ),
        const SizedBox(height: 12),
        Text(
          title,
          textAlign: TextAlign.center,
          style: useLargeTitle
              ? AppTextStyle.title2.of(context)
              : AppTextStyle.headline.of(context),
        ),
        if (detail != null) ...[
          const SizedBox(height: 8),
          Text(
            detail!.replaceFirst('Exception: ', ''),
            textAlign: TextAlign.center,
          ),
        ],
        if (onRetry != null) ...[
          const SizedBox(height: 16),
          Center(
            child: FilledButton.icon(
              onPressed: onRetry,
              icon: const GlyphIcon(AppGlyphs.refresh, fill: 1),
              label: Text(retryLabel ?? '刷新'),
            ),
          ),
        ],
      ],
    );
  }
}

class DickServiceEmptyView extends StatelessWidget {
  const DickServiceEmptyView({
    super.key,
    required this.icon,
    required this.title,
    required this.onAction,
    required this.actionLabel,
  });

  final Glyph icon;
  final String title;
  final VoidCallback onAction;
  final String actionLabel;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 32),
        GlyphIcon(icon),
        const SizedBox(height: 12),
        Text(
          title,
          textAlign: TextAlign.center,
          style: AppTextStyle.body.of(context),
        ),
        const SizedBox(height: 12),
        Center(
          child: FilledButton(onPressed: onAction, child: Text(actionLabel)),
        ),
      ],
    );
  }
}

void showDickServiceMessage(BuildContext context, String message) {
  dialogs.showBanner(message);
}

class DickServicePickerItem<T> {
  const DickServicePickerItem({required this.value, required this.child});
  final T value;
  final Text child;
}

class DickServicePicker<T> extends StatelessWidget {
  const DickServicePicker({
    super.key,
    required this.initialValue,
    required this.decoration,
    required this.items,
    required this.onChanged,
  });

  final T initialValue;
  final InputDecoration decoration;
  final List<DickServicePickerItem<T>> items;
  final ValueChanged<T?>? onChanged;

  @override
  Widget build(BuildContext context) {
    final selected = items.firstWhere((item) => item.value == initialValue);
    return PopupAnchor(
      popupBuilder: (_) => PopupMenu(
        items: [
          for (final item in items)
            PopupMenuItem(
              label: item.child.data ?? '',
              checked: item.value == initialValue,
              onPressed: onChanged == null
                  ? null
                  : () => onChanged!(item.value),
            ),
        ],
      ),
      targetBuilder: (open) => FormRow(
        title: decoration.hintText ?? '',
        trailing: OutlinedButton.icon(
          onPressed: onChanged == null ? null : open,
          icon: const GlyphIcon(Glyphs.picker),
          label: Text(selected.child.data ?? ''),
        ),
      ),
    );
  }
}

class DickServiceRefresh extends StatefulWidget {
  const DickServiceRefresh({
    super.key,
    required this.onRefresh,
    required this.child,
  });
  final Future<void> Function() onRefresh;
  final Widget child;

  @override
  State<DickServiceRefresh> createState() => _DickServiceRefreshState();
}

class _DickServiceRefreshState extends State<DickServiceRefresh> {
  bool _busy = false;
  double _overscroll = 0;

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onRefresh();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification) _overscroll = 0;
    if (notification is OverscrollNotification && notification.overscroll < 0) {
      _overscroll -= notification.overscroll;
    }
    if (notification is ScrollUpdateNotification &&
        notification.metrics.pixels < 0) {
      _overscroll = -notification.metrics.pixels;
    }
    if (notification is ScrollEndNotification) {
      if (_overscroll >= 64) _refresh();
      _overscroll = 0;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: Stack(
          children: [
            widget.child,
            if (_busy)
              const Positioned(
                top: 8,
                left: 0,
                right: 0,
                child: Center(child: ActivityIndicator()),
              ),
          ],
        ),
      );
}
