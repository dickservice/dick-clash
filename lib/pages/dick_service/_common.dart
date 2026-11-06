import 'package:material_ui/material_ui.dart';

class DickServiceScaffold extends StatelessWidget {
  const DickServiceScaffold({
    super.key,
    required this.title,
    required this.body,
    this.actions,
  });
  final String title;
  final Widget body;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: actions),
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
    final content = Padding(padding: padding, child: child);
    return filled
        ? Card.filled(
            margin: margin,
            clipBehavior: clipBehavior,
            child: content,
          )
        : Card(margin: margin, clipBehavior: clipBehavior, child: content);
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
  final IconData icon;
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
        Icon(
          icon,
          size: iconSize,
          color: Theme.of(context).colorScheme.outline,
        ),
        const SizedBox(height: 12),
        Text(
          title,
          textAlign: TextAlign.center,
          style: useLargeTitle
              ? Theme.of(context).textTheme.titleLarge
              : Theme.of(context).textTheme.titleMedium,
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
              icon: const Icon(Icons.refresh),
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

  final IconData icon;
  final String title;
  final VoidCallback onAction;
  final String actionLabel;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 32),
        Icon(icon),
        const SizedBox(height: 12),
        Text(
          title,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        Center(
          child: FilledButton(onPressed: onAction, child: Text(actionLabel)),
        ),
      ],
    );
  }
}
