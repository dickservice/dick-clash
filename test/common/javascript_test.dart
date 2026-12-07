import 'dart:convert';

import 'package:fl_clash/common/exception.dart';
import 'package:fl_clash/common/javascript.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<({String script, String config})> calls;
  final engine = scriptEvaluator;

  setUp(() {
    calls = [];
  });

  tearDown(() {
    scriptEvaluator = engine;
  });

  void answerWith(String result) {
    scriptEvaluator = ({required String script, required String config}) async {
      calls.add((script: script, config: config));
      return result;
    };
  }

  test(
    'passes the profile as JSON and returns what the script produced',
    () async {
      answerWith(json.encode({'mode': 'global'}));

      final result = await handleEvaluate('main', {'mode': 'rule'});

      expect(result, {'mode': 'global'});
      expect(json.decode(calls.single.config)['mode'], 'rule');
      expect(calls.single.script, 'main');
    },
  );

  test('gives the script an empty proxy-providers map to work with', () async {
    answerWith(json.encode({'mode': 'rule'}));

    await handleEvaluate('main', {'mode': 'rule'});

    expect(json.decode(calls.single.config)['proxy-providers'], isEmpty);
  });

  test('reports what the engine threw', () async {
    scriptEvaluator = ({required String script, required String config}) async {
      throw Exception('ReferenceError: proxies is not defined');
    };

    await expectLater(
      handleEvaluate('main', {}),
      throwsA(
        isA<MessageException>().having(
          (error) => error.message,
          'message',
          contains('ReferenceError'),
        ),
      ),
    );
  });

  test('rejects a result that is not a configuration object', () async {
    answerWith(json.encode([1, 2, 3]));

    await expectLater(
      handleEvaluate('main', {}),
      throwsA(isA<MessageException>()),
    );
  });

  test('rejects null from an undefined or null JS result', () async {
    answerWith('null');
    final input = <String, dynamic>{'mode': 'rule'};
    await expectLater(
      handleEvaluate('main', input),
      throwsA(isA<MessageException>()),
    );
    expect(input['mode'], 'rule');
    expect(calls, hasLength(1));
  });

  test('projects outbound names and types and only MATCH rules', () async {
    answerWith(
      json.encode({
        'proxies': [
          {'name': 'node', 'type': 'ss', 'server': 'example.invalid'},
          7,
        ],
        'proxy-groups': [
          {
            'name': 'group',
            'type': 'select',
            'proxies': ['node'],
          },
        ],
        'rules': ['DOMAIN,example.invalid,node', ' match ,group', 7],
      }),
    );
    final input = <String, dynamic>{'mode': 'rule'};

    final result = await evaluateOutbounds('main', input);

    expect(result.proxies.single.name, 'node');
    expect(result.proxies.single.type, 'ss');
    expect(result.proxyGroups.single.name, 'group');
    expect(result.rules.single.ruleTarget, 'group');
    expect(input.containsKey('proxy-providers'), isFalse);
    expect(json.decode(calls.single.config)['proxy-providers'], isEmpty);
  });

  test(
    'outbound projection does not interpret user maps as transport',
    () async {
      answerWith(json.encode({'flclash-js': 1, 'proxies': [], 'rules': []}));
      final result = await evaluateOutbounds('main', {});
      expect(result.proxies, isEmpty);
      expect(result.rules, isEmpty);
    },
  );

  test('outbound projection rejects non-map roots and engine errors', () async {
    answerWith('null');
    await expectLater(
      evaluateOutbounds('main', {}),
      throwsA(isA<MessageException>()),
    );
    scriptEvaluator = ({required String script, required String config}) async {
      throw Exception('outbound failure');
    };
    await expectLater(
      evaluateOutbounds('main', {}),
      throwsA(
        isA<MessageException>().having(
          (error) => error.message,
          'message',
          contains('outbound failure'),
        ),
      ),
    );
  });
}
