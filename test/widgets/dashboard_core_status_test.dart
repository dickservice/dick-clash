import 'dart:io';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/dashboard/dashboard.dart';
import 'package:fl_clash/views/dashboard/widgets/core_status_button.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

void main() {
  test('dashboard status visibility is independent of the native library', () {
    // Host widget tests cannot override dart:io Platform.isAndroid. Guard the
    // visibility expression as well, since the old gate passed on Linux while
    // hiding the status action on Android, where coreLib is always non-null.
    final source = File(
      'lib/views/dashboard/dashboard.dart',
    ).readAsStringSync();
    expect(source, contains('if (!isEdit) const CoreStatusButton(),'));
    expect(source, isNot(contains('coreLib')));
  });

  for (final status in CoreStatus.values) {
    testWidgets('dashboard keeps the $status action outside edit mode', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [
          dashboardStateProvider.overrideWithValue(
            const DashboardState(dashboardWidgets: []),
          ),
        ],
      );
      addTearDown(container.dispose);
      globalState.container = container;
      container.read(coreStatusProvider.notifier).value = status;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TestApp(child: DashboardView()),
        ),
      );
      await tester.pump();
      expect(find.byType(CoreStatusButton), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('edit-icon')));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byType(CoreStatusButton), findsNothing);
      expect(find.byKey(const ValueKey('save-icon')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
