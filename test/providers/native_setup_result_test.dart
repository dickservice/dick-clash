import 'dart:async';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/core.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:riverpod/riverpod.dart';

class _MockCoreInterface extends Mock implements CoreHandlerInterface {}

class _FixturePathProvider extends PathProviderPlatform {
  final String root;

  _FixturePathProvider(this.root);

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationCachePath() async => root;
}

class _RecordingProxiesAction extends ProxiesAction {
  final Future<void> Function() onUpdate;

  _RecordingProxiesAction(this.onUpdate);

  @override
  Future<void> updateGroups() => onUpdate();
}

class _RecordingProviders extends Providers {
  final Future<void> Function() onSync;

  _RecordingProviders(this.onSync);

  @override
  Future<void> syncProviders() => onSync();
}

const _emptyProfileState = SetupState(
  profileId: null,
  profileLastUpdateDate: null,
  overwriteType: OverwriteType.standard,
  rules: [],
  proxyGroups: [],
  addedRules: [],
  script: null,
  overrideDns: false,
  dns: Dns(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory fixtureDirectory;
  late PathProviderPlatform originalPathProvider;
  late _MockCoreInterface core;
  late ProviderContainer container;
  late SetupAction action;
  late List<String> events;
  late String? originalLastConfigMd5;
  Future<void> Function()? onGroups;

  setUpAll(() async {
    registerFallbackValue(const SetupParams(selectedMap: {}, testUrl: ''));
    originalPathProvider = PathProviderPlatform.instance;
    fixtureDirectory = Directory.systemTemp.createTempSync(
      'native_setup_result_',
    );
    PathProviderPlatform.instance = _FixturePathProvider(fixtureDirectory.path);
    await AppLocalizations.load(const Locale('en'));
  });

  tearDownAll(() async {
    PathProviderPlatform.instance = originalPathProvider;
    await fixtureDirectory.delete(recursive: true);
  });

  setUp(() {
    originalLastConfigMd5 = globalState.lastConfigMd5;
    globalState.lastConfigMd5 = 'previous-profile';
    core = _MockCoreInterface();
    events = [];
    onGroups = null;
    container = ProviderContainer(
      overrides: [
        currentProfileIdProvider.overrideWithBuild((_, _) => null),
        currentProfileProvider.overrideWithValue(null),
        setupStateProvider.overrideWith((_, _) => _emptyProfileState),
        patchClashConfigProvider.overrideWithBuild(
          (_, _) => const PatchClashConfig().copyWith.tun(enable: false),
        ),
        coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
        setupActionProvider.overrideWith(SetupAction.new),
        proxiesActionProvider.overrideWith(
          () => _RecordingProxiesAction(() async {
            events.add('groups:${container.read(checkIpNumProvider)}');
            await onGroups?.call();
          }),
        ),
        providersProvider.overrideWith(
          () => _RecordingProviders(() async {
            events.add('providers:${container.read(checkIpNumProvider)}');
          }),
        ),
      ],
    );
    globalState.container = container;
    action = container.read(setupActionProvider.notifier);
  });

  tearDown(() {
    container.dispose();
    globalState.lastConfigMd5 = originalLastConfigMd5;
  });

  void returnNativeMessage(String message) {
    when(() => core.setupConfig(any())).thenAnswer((_) async {
      events.add('setup');
      return message;
    });
  }

  group('native setup successful results', () {
    const cases = {
      'empty result': '',
      'suffix alone': 'is empty',
      'zero-byte config diagnostic':
          'configuration file /data/user/0/com.dick/files/config.yaml is empty',
      'arbitrary prefix with the exact suffix': 'another diagnostic is empty',
      'no separator before the exact suffix': 'prefixis empty',
      'Unicode and newline before the exact suffix':
          'configuration file /配置/🦀/config.yaml\nis empty',
    };

    for (final entry in cases.entries) {
      test('${entry.key} continues IP check and onUpdated', () async {
        returnNativeMessage(entry.value);

        final succeeded = await action.applyProfile(force: true, silence: true);

        expect(succeeded, isTrue);
        expect(events, ['setup', 'groups:1', 'providers:1']);
        expect(container.read(checkIpNumProvider), 1);
        expect(globalState.lastConfigMd5, '');
        expect(await File(await appPath.configFilePath).readAsString(), '');
        verify(() => core.setupConfig(any())).called(1);
      });
    }

    test(
      'waits for native result, preload and ordered onUpdated work',
      () async {
        const message = 'configuration file /fixture/config.yaml is empty';
        final setupStarted = Completer<void>();
        final nativeResult = Completer<String>();
        final preloadFinished = Completer<void>();
        final groupsStarted = Completer<void>();
        final groupsFinished = Completer<void>();
        var completed = false;
        when(() => core.setupConfig(any())).thenAnswer((_) {
          events.add('setup');
          setupStarted.complete();
          return nativeResult.future;
        });
        onGroups = () async {
          groupsStarted.complete();
          await groupsFinished.future;
        };

        final applying = action
            .applyProfile(
              force: true,
              silence: true,
              preloadInvoke: () async {
                events.add('preload');
                await preloadFinished.future;
              },
            )
            .then((value) {
              completed = true;
              return value;
            });

        try {
          await Future.any([
            setupStarted.future,
            applying.then((_) => fail('native setup was not reached')),
          ]);
          expect(events, ['setup', 'preload']);
          expect(container.read(checkIpNumProvider), 0);
          expect(completed, isFalse);

          nativeResult.complete(message);
          await Future<void>.delayed(Duration.zero);
          expect(events, ['setup', 'preload']);
          expect(container.read(checkIpNumProvider), 0);
          expect(completed, isFalse);

          preloadFinished.complete();
          await Future.any([
            groupsStarted.future,
            applying.then((_) => fail('onUpdated was not reached')),
          ]);
          expect(events, ['setup', 'preload', 'groups:1']);
          expect(completed, isFalse);

          groupsFinished.complete();
          expect(await applying, isTrue);
          expect(events, ['setup', 'preload', 'groups:1', 'providers:1']);
          expect(container.read(checkIpNumProvider), 1);
        } finally {
          if (!nativeResult.isCompleted) nativeResult.complete(message);
          if (!preloadFinished.isCompleted) preloadFinished.complete();
          if (!groupsFinished.isCompleted) groupsFinished.complete();
          await applying;
        }
      },
    );
  });

  group('native setup rejected results', () {
    const cases = {
      'ordinary error': 'config rejected',
      'whitespace only': ' ',
      'short nonmatching result': 'empty',
      'case mismatch': 'configuration file /fixture/config.yaml is Empty',
      'suffix followed by newline':
          'configuration file /fixture/config.yaml is empty\n',
      'suffix followed by CRLF':
          'configuration file /fixture/config.yaml is empty\r\n',
      'suffix followed by space':
          'configuration file /fixture/config.yaml is empty ',
      'suffix followed by more text':
          'configuration file /fixture/config.yaml is empty; invalid',
      'suffix followed by NUL':
          'configuration file /fixture/config.yaml is empty\u0000',
    };

    for (final entry in cases.entries) {
      test('${entry.key} fails without callbacks', () async {
        returnNativeMessage(entry.value);

        final succeeded = await action.applyProfile(force: true, silence: true);

        expect(succeeded, isFalse);
        expect(events, ['setup']);
        expect(container.read(checkIpNumProvider), 0);
        expect(globalState.lastConfigMd5, 'previous-profile');
        verify(() => core.setupConfig(any())).called(1);
      });

      test('${entry.key} preserves MessageException on handoff', () async {
        returnNativeMessage(entry.value);

        await expectLater(
          action.applyProfile(
            force: true,
            silence: true,
            preloadInvoke: () async => events.add('preload'),
          ),
          throwsA(
            isA<MessageException>()
                .having((error) => error.message, 'message', entry.value)
                .having((error) => error.toString(), 'toString', entry.value),
          ),
        );

        expect(events, ['setup', 'preload']);
        expect(container.read(checkIpNumProvider), 0);
        expect(globalState.lastConfigMd5, 'previous-profile');
        verify(() => core.setupConfig(any())).called(1);
      });
    }

    test(
      'a thrown native failure is not reclassified as a returned result',
      () async {
        const failure = MessageException(
          'configuration file /fixture/config.yaml is empty',
        );
        when(() => core.setupConfig(any())).thenAnswer((_) async {
          events.add('setup');
          throw failure;
        });

        final succeeded = await action.applyProfile(force: true, silence: true);

        expect(succeeded, isFalse);
        expect(events, ['setup']);
        expect(container.read(checkIpNumProvider), 0);
        expect(globalState.lastConfigMd5, 'previous-profile');
      },
    );
  });
}
