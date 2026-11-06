import 'dart:convert';

import 'package:fl_clash/common/exception.dart';
import 'package:fl_clash/common/javascript.dart';
import 'package:fl_clash/common/javascript_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final savedEvaluator = scriptEvaluator;

  tearDown(() => scriptEvaluator = savedEvaluator);

  test(
    'mocked non-Map roots fail instead of falling back to the input',
    () async {
      for (final result in [
        'null',
        'true',
        'false',
        '0',
        '1.5',
        '"profile"',
        '[]',
        '[["mode", "global"]]',
      ]) {
        scriptEvaluator =
            ({required String script, required String config}) async => result;
        final input = <String, dynamic>{'mode': 'rule'};

        await expectLater(
          handleEvaluate('', input),
          throwsA(isA<MessageException>()),
          reason: result,
        );
        expect(input['mode'], 'rule');
      }
    },
  );

  test('mocked empty Map succeeds without merging or falling back', () async {
    scriptEvaluator =
        ({required String script, required String config}) async => '{}';
    final input = <String, dynamic>{'mode': 'rule'};

    final result = await handleEvaluate('', input);

    expect(result, isEmpty);
    expect(identical(result, input), isFalse);
    expect(input['mode'], 'rule');
  });

  test('decoded snapshot Map.from checks outer keys but not nested keys', () {
    final nested =
        decodeJavaScriptTransport(
              json.encode([
                'flclash-js',
                1,
                [
                  'map',
                  [
                    [
                      null,
                      ['int', 7],
                    ],
                  ],
                ],
              ]),
            )
            as Map;

    expect(() => Map<String, dynamic>.from(nested), throwsA(isA<TypeError>()));
    final root = <dynamic, dynamic>{'nested': nested};
    final result = Map<String, dynamic>.from(root);
    expect(identical(result, root), isFalse);
    expect(identical(result['nested'], nested), isTrue);
    expect(result['nested'][null], 7);
  });
}
