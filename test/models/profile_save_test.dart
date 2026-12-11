import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yaml/yaml.dart';
import 'package:fl_clash/common/cloudflare_profile.dart';

import '../helpers/app_paths.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('profile_save_test');
    await useAppPaths(tempDir);
  });

  tearDownAll(() {
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('Profile.saveFile', () {
    // EditProfileView relies on this throwing rather than silently
    // succeeding, so a caller-level try/catch can surface the failure.
    test('rejects an invalid config without touching the saved file', () async {
      final profile = Profile.normal(label: 'p');
      final bytes = Uint8List.fromList(utf8.encode('bad: ['));

      await expectLater(
        profile.saveFile(bytes, validate: (_, _) async => 'invalid config'),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            'invalid config',
          ),
        ),
      );

      final savedFile = await profile.file;
      expect(await savedFile.length(), 0);
    });

    test('copies validated bytes and stamps the update time', () async {
      final profile = Profile.normal(label: 'p');
      final bytes = Uint8List.fromList(utf8.encode('proxies: []'));

      final saved = await profile.saveFile(
        bytes,
        validate: (_, _) async => null,
      );

      expect(saved.lastUpdateDate, isNotNull);
      final savedFile = await profile.file;
      expect(await savedFile.readAsString(), 'proxies: []');
    });

    for (final endpoint in ['192.0.2.10', 'edge.example.com']) {
      test('subscription refresh keeps manual endpoint $endpoint', () async {
        SharedPreferences.setMockInitialValues({});
        await preferences.rebind();
        final prefs = await SharedPreferences.getInstance();
        final profile = Profile.normal(url: kDickServiceBoundSubscribeUrl);
        await prefs.setString(cloudflareEndpointKey(profile.id), endpoint);
        for (final original in ['old.example.com', 'new.example.com']) {
          final bytes = Uint8List.fromList(
            utf8.encode('''proxies:
  - {name: 看片王香港, type: trojan, server: $original, port: 443, password: secret, sni: origin.example.com}
  - {name: 看片王美国, type: vmess, server: $original, port: 8443, uuid: example}
  - {name: 普通节点, type: trojan, server: other.example.com, port: 443}
'''),
          );
          await profile.saveFile(bytes, validate: (_, _) async => null);
          final saved = loadYaml(await (await profile.file).readAsString());
          final proxies = saved['proxies'] as List;
          expect(proxies[0]['server'], endpoint);
          expect(proxies[1]['server'], endpoint);
          expect(proxies[0]['sni'], 'origin.example.com');
          expect(proxies[1]['port'], 8443);
          expect(proxies[2]['server'], 'other.example.com');
        }
        SharedPreferences.setMockInitialValues({});
        await preferences.rebind();
      });
    }

    test('override validation failure preserves old configuration', () async {
      SharedPreferences.setMockInitialValues({});
      await preferences.rebind();
      final prefs = await SharedPreferences.getInstance();
      final profile = Profile.normal(url: kDickServiceBoundSubscribeUrl);
      final file = await profile.file;
      await file.writeAsString('original');
      await prefs.setString(
        cloudflareEndpointKey(profile.id),
        'edge.example.com',
      );
      var validations = 0;
      await expectLater(
        profile.saveFile(
          Uint8List.fromList(
            utf8.encode('proxies: [{name: 看片王, server: old.example.com}]'),
          ),
          validate: (_, _) async =>
              ++validations == 2 ? 'invalid override' : null,
        ),
        throwsA(isA<MessageException>()),
      );
      expect(await file.readAsString(), 'original');
      SharedPreferences.setMockInitialValues({});
      await preferences.rebind();
    });

    test('validates with the profile age key', () async {
      final profile = Profile.normal(
        label: 'p',
      ).copyWith(ageSecretKey: 'AGE-SECRET-KEY-1A');
      final bytes = Uint8List.fromList(utf8.encode('proxies: []'));
      String? ageSecretKey;

      await profile.saveFile(
        bytes,
        validate: (_, key) async {
          ageSecretKey = key;
          return null;
        },
      );

      expect(ageSecretKey, 'AGE-SECRET-KEY-1A');
    });
  });
}
