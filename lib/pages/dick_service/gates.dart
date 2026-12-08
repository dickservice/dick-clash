import 'dart:async';

import 'package:fl_clash/common/common.dart';

import '_common.dart';

import 'package:fl_clash/providers/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import 'login.dart';

/// AOT login.dart: 0x889464 build, 0x97abd8 load, 0x889558 complete.
class DickServiceBootstrapGate extends ConsumerStatefulWidget {
  const DickServiceBootstrapGate({super.key, required this.child, this.api});
  final Widget child;
  final DickServiceApi? api;

  @override
  ConsumerState<DickServiceBootstrapGate> createState() =>
      _BootstrapGateState();
}

class _BootstrapGateState extends ConsumerState<DickServiceBootstrapGate> {
  bool? _complete;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final prefs = await preferences.sharedPreferencesCompleter.future;
    if (!mounted) return;
    final profiles = ref.read(profilesProvider);
    setState(() {
      final bootstrapDone =
          prefs?.getBool(DickServiceExpiryCacheStore.kBootstrapDone) ?? false;
      _complete = bootstrapDone || profiles.hasDickServiceBound;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_complete == null) {
      return const DickServiceScaffold(
        title: 'Dick Service',
        body: Center(child: ActivityIndicator()),
      );
    }
    if (_complete == false) {
      return DickServiceLoginPage(
        onComplete: () {
          if (mounted) setState(() => _complete = true);
        },
      );
    }
    return widget.child;
  }
}
