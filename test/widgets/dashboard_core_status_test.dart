import 'dart:io';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/mitm.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/dashboard/dashboard.dart';
import 'package:fl_clash/views/dashboard/widgets/live_status.dart';
import 'package:flutter/widgets.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/ui/icons/app_glyphs.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

void main() {
  test('dashboard status visibility is independent of the native library', () {
    // Host widget tests cannot override dart:io Platform.isAndroid. Guard the
    // visibility expression as well, since the old gate passed on Linux while
    // hiding the status action on Android, where coreLib is always non-null.
    final source = File(
      'lib/views/dashboard/dashboard.dart',
    ).readAsStringSync();
    expect(source, contains('if (!editing) const LiveStatusButton(),'));
    expect(source, isNot(contains('coreLib')));
  });

  for (final status in CoreStatus.values) {
    testWidgets('dashboard keeps the $status action outside edit mode', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          mitmModulesToAgreeProvider.overrideWith((ref) => const []),
          viewSizeProvider.overrideWithValue(const Size(600, 1000)),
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
      expect(find.byType(LiveStatusButton), findsOneWidget);

      await tester.tap(find.byTooltip('Edit dashboard'));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byType(LiveStatusButton), findsNothing);
      expect(
        tester
            .widget<Scaffold>(find.byType(Scaffold))
            .confirmationAction
            ?.glyph,
        AppGlyphs.check,
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }
}
