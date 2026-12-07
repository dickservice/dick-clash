import 'dart:async';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/enum/enum.dart';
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
import 'package:riverpod/riverpod.dart';

class _MockCoreInterface extends Mock implements CoreHandlerInterface {}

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
  profileType: ProfileType.file,
  rules: [],
  proxyGroups: [],
  addedRules: [],
  script: null,
  overrides: ProfileOverrides(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory fixtureDirectory;
  late Future<Directory> Function() originalSupportDirectory;
  late Future<Directory> Function() originalTemporaryDirectory;
  late Future<Directory> Function() originalCacheDirectory;
  late Future<Directory?> Function() originalDownloadDirectory;
  late _MockCoreInterface core;
  late ProviderContainer container;
  late SetupAction action;
  late List<String> events;
  late String? originalLastConfigMd5;
  Future<void> Function()? onGroups;

  setUpAll(() async {
    registerFallbackValue(
      const SetupParams(
        selectedMap: {},
        options: CoreOptions(testUrl: ''),
      ),
    );
    originalSupportDirectory = AppPath.supportDirectory;
    originalTemporaryDirectory = AppPath.temporaryDirectory;
    originalCacheDirectory = AppPath.cacheDirectory;
    originalDownloadDirectory = AppPath.downloadDirectory;
    fixtureDirectory = Directory.systemTemp.createTempSync(
      'native_setup_result_',
    );
    AppPath.supportDirectory = () async => fixtureDirectory;
    AppPath.temporaryDirectory = () async => fixtureDirectory;
    AppPath.cacheDirectory = () async => fixtureDirectory;
    AppPath.downloadDirectory = () async => fixtureDirectory;
    await appPath.rebind();
    loadAppLocalizations(const Locale('en'));
  });

  tearDownAll(() async {
    AppPath.supportDirectory = originalSupportDirectory;
    AppPath.temporaryDirectory = originalTemporaryDirectory;
    AppPath.cacheDirectory = originalCacheDirectory;
    AppPath.downloadDirectory = originalDownloadDirectory;
    AppPath.supportDirectory = () async => Directory.systemTemp;
    AppPath.temporaryDirectory = () async => Directory.systemTemp;
    AppPath.cacheDirectory = () async => Directory.systemTemp;
    AppPath.downloadDirectory = () async => Directory.systemTemp;
    await appPath.rebind();
    AppPath.supportDirectory = originalSupportDirectory;
    AppPath.temporaryDirectory = originalTemporaryDirectory;
    AppPath.cacheDirectory = originalCacheDirectory;
    AppPath.downloadDirectory = originalDownloadDirectory;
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
            events.add('groups');
            await onGroups?.call();
          }),
        ),
        providersProvider.overrideWith(
          () => _RecordingProviders(() async {
            events.add('providers');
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
      if (message.isNotEmpty && !message.endsWith('is empty')) {
        throw CoreMethodException(code: 'config_rejected', message: message);
      }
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
        expect(events, ['setup', 'groups', 'providers']);

        expect(globalState.lastConfigMd5, isNotNull);
        expect(
          await File(await appPath.configFilePath).readAsString(),
          contains('mixed-port:'),
        );
        verify(() => core.setupConfig(any())).called(1);
      });
    }

    test(
      'waits for native result, preload and ordered onUpdated work',
      () async {
        final setupStarted = Completer<void>();
        final nativeResult = Completer<void>();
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

          expect(completed, isFalse);

          nativeResult.complete();
          await Future<void>.delayed(Duration.zero);
          expect(events, ['setup', 'preload']);

          expect(completed, isFalse);

          preloadFinished.complete();
          await Future.any([
            groupsStarted.future,
            applying.then((_) => fail('onUpdated was not reached')),
          ]);
          expect(events, ['setup', 'preload', 'groups']);
          expect(completed, isFalse);

          groupsFinished.complete();
          expect(await applying, isTrue);
          expect(events, ['setup', 'preload', 'groups', 'providers']);
        } finally {
          if (!nativeResult.isCompleted) nativeResult.complete();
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
      test('${entry.key} fails after update callbacks', () async {
        returnNativeMessage(entry.value);

        final succeeded = await action.applyProfile(force: true, silence: true);

        expect(succeeded, isFalse);
        expect(events, ['setup', 'groups', 'providers']);

        expect(globalState.lastConfigMd5, isNull);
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

        expect(events, ['setup', 'preload', 'groups', 'providers']);

        expect(globalState.lastConfigMd5, isNull);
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

        expect(globalState.lastConfigMd5, isNull);
      },
    );
  });
}
