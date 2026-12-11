import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/cloudflare_profile.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yaml/yaml.dart';

import '../helpers/app_paths.dart';
import '../helpers/test_profiles.dart';

class _Core extends Mock implements CoreHandlerInterface {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory home;
  late _Core core;
  late ProviderContainer container;
  late Profile profile;

  setUpAll(() async {
    home = Directory.systemTemp.createTempSync('cf-profile-action');
    await useAppPaths(home);
  });
  tearDownAll(() => home.deleteSync(recursive: true));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.rebind();
    core = _Core();
    when(() => core.validateConfig(any())).thenAnswer((_) async => null);
    profile = Profile.normal(url: kDickServiceBoundSubscribeUrl);
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles([profile])),
        coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
      ],
    );
    addTearDown(container.dispose);
    final file = await profile.file;
    await file.writeAsString(
      'proxies: [{name: 看片王香港, server: original.example.com, port: 443}]',
    );
  });

  test(
    'apply updates bound profile and persists exact selected domain',
    () async {
      await container
          .read(profilesActionProvider.notifier)
          .applyCloudflareEndpoint('edge.example.com');
      final saved = loadYaml(await (await profile.file).readAsString());
      expect(saved['proxies'][0]['server'], 'edge.example.com');
      expect(saved['proxies'][0]['port'], 443);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(cloudflareEndpointKey(profile.id)),
        'edge.example.com',
      );
    },
  );

  test(
    'validation failure saves neither file nor persistent override',
    () async {
      when(() => core.validateConfig(any())).thenAnswer((_) async => 'invalid');
      await expectLater(
        container
            .read(profilesActionProvider.notifier)
            .applyCloudflareEndpoint('192.0.2.1'),
        throwsA(isA<MessageException>()),
      );
      final saved = loadYaml(await (await profile.file).readAsString());
      expect(saved['proxies'][0]['server'], 'original.example.com');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(cloudflareEndpointKey(profile.id)), isFalse);
    },
  );

  test('unbound profile is not used as an implicit fallback', () async {
    container
        .read(profilesProvider.notifier)
        .put(Profile.normal(label: 'Other'));
    await container.read(profilesProvider.notifier).del(profile.id);
    await expectLater(
      container
          .read(profilesActionProvider.notifier)
          .applyCloudflareEndpoint('192.0.2.1'),
      throwsA(isA<MessageException>()),
    );
    verifyNever(() => core.validateConfig(any()));
  });
}
