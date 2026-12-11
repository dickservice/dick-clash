import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/ui.dart' show AlertDialog, TextField;
import 'package:fl_clash/widgets/widgets.dart' show ListItem;
import '../helpers/test_profiles.dart';
import 'package:fl_clash/views/cloudflare_optimizer.dart';
import 'package:flutter/widgets.dart';
import '../helpers/test_app.dart';
import 'package:fl_clash/common/cloudflare_optimizer.dart';
import 'package:flutter_test/flutter_test.dart';

class _ApplyAction extends ProfilesAction {
  final applied = <String>[];
  bool fail = false;

  @override
  Future<void> applyCloudflareEndpoint(String endpoint) async {
    if (fail) throw StateError('test failure');
    applied.add(endpoint);
  }
}

void main() {
  for (final domain in [null, 'edge.example.com']) {
    testWidgets('manual selection confirms exact endpoint $domain', (
      tester,
    ) async {
      final action = _ApplyAction();
      await tester.pumpWidget(
        TestApp(
          overrides: [
            profilesProvider.overrideWith(TestProfiles.new),
            profilesActionProvider.overrideWith(() => action),
          ],
          child: const CloudflareOptimizerView(),
        ),
      );
      final state = tester.state<CloudflareOptimizerViewState>(
        find.byType(CloudflareOptimizerView),
      );
      expect(find.text('域名列表'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      state.recordResult(
        CloudflareSpeedResult(
          ip: '192.0.2.1',
          latencyMs: 10,
          mbps: 2,
          domain: domain,
        ),
      );
      await tester.pump();
      expect(find.text('已选'), findsNothing);
      await tester.tap(find.text('选择'));
      await tester.pumpAndSettle();
      final endpoint = domain ?? '192.0.2.1';
      expect(find.textContaining('是否应用 $endpoint？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(action.applied, isEmpty);
      await tester.tap(find.text('选择'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(action.applied, [endpoint]);
      expect(find.text('已选'), findsOneWidget);
      state.recordResult(
        const CloudflareSpeedResult(ip: '192.0.2.2', latencyMs: 1, mbps: 20),
      );
      await tester.pump();
      expect(find.text('已选'), findsOneWidget);
      expect(action.applied, [endpoint]);
      final selectedRow = find.ancestor(
        of: find.text('已选'),
        matching: find.byType(ListItem),
      );
      expect(
        find.descendant(of: selectedRow, matching: find.text(endpoint)),
        findsOneWidget,
      );
      action.fail = true;
      await tester.tap(find.text('选择'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('选择'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(action.applied, [endpoint]);
    });
  }

  testWidgets('start changes to pause and pause keeps the view usable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const TestApp(
        wrapInProviderScope: true,
        child: CloudflareOptimizerView(),
      ),
    );
    expect(find.text('Cloudflare 优选'), findsNothing);
    expect(find.textContaining('每次从 Cloudflare'), findsNothing);
    await tester.tap(find.text('开始优选'));
    await tester.pump();
    expect(find.text('暂停'), findsOneWidget);
    await tester.tap(find.text('暂停'));
    await tester.pump();
    expect(find.text('已暂停'), findsOneWidget);
    expect(find.text('开始优选'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 11));
  });

  test('pause is idempotent and wakes pending work', () async {
    final control = CloudflareScanControl();
    expect(control.cancelled, isFalse);
    control.cancel();
    control.cancel();
    await control.whenCancelled;
    expect(control.cancelled, isTrue);
  });

  test('paused scans schedule no new probes', () async {
    final control = CloudflareScanControl()..cancel();
    var progress = 0;
    final ips = await probeCloudflareTcp(
      ['192.0.2.1'],
      control: control,
      onProgress: (_, _) => progress++,
    );
    final domains = await probeCloudflareDomains(
      ['example.invalid'],
      control: control,
      onProgress: (_, _) => progress++,
    );
    expect(ips, isEmpty);
    expect(domains, isEmpty);
    expect(progress, 0);
  });

  test('paused download retains endpoint without opening a socket', () async {
    final control = CloudflareScanControl()..cancel();
    final result = await measureCloudflareDownload(
      const CloudflareCandidate('192.0.2.1', 12, domain: 'example.invalid'),
      control: control,
    );
    expect(result.ok, isFalse);
    expect(result.domain, 'example.invalid');
    expect(result.latencyMs, 12);
  });
}
