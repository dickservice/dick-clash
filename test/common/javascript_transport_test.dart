import 'dart:convert';
import 'dart:typed_data';

import 'package:fl_clash/common/javascript.dart';
import 'package:fl_clash/common/javascript_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  dynamic decode(dynamic tree) =>
      decodeJavaScriptTransport(json.encode(['flclash-js', 1, tree]));

  test('graph containers retain aliases self and mutual cycles', () {
    final root =
        decode([
              'map-def',
              [
                0,
                [
                  [
                    'self',
                    ['ref', 0],
                  ],
                  [
                    'list',
                    [
                      'list-def',
                      [
                        1,
                        [
                          ['ref', 0],
                          ['ref', 1],
                        ],
                      ],
                    ],
                  ],
                  [
                    'again',
                    ['ref', 1],
                  ],
                ],
              ],
            ])
            as Map;
    expect(identical(root['self'], root), isTrue);
    expect(identical(root['list'], root['again']), isTrue);
    expect(identical(root['list'][0], root), isTrue);
    expect(identical(root['list'][1], root['list']), isTrue);
    final copy = Map<String, dynamic>.from(root);
    expect(identical(copy['self'], root), isTrue);
    expect(identical(copy['self'], copy), isFalse);
  });

  test('graph protocol rejects malformed IDs definitions and forward refs', () {
    for (final tree in [
      ['ref', 0],
      ['ref', -1],
      ['ref', 0.0],
      ['ref', '0'],
      ['list-def', []],
      [
        'map-def',
        [0, {}],
      ],
      for (final id in [-1, 100000, 0.0, '0', null])
        [
          'list-def',
          [id, []],
        ],
      [
        'list-def',
        [
          0,
          [
            ['ref', 1],
            [
              'list-def',
              [1, []],
            ],
          ],
        ],
      ],
      [
        'list-def',
        [
          0,
          [
            [
              'map-def',
              [0, []],
            ],
          ],
        ],
      ],
      [
        'map-def',
        [
          0,
          [
            [
              1,
              ['null'],
            ],
          ],
        ],
      ],
      [
        'list-def',
        [
          0,
          [
            ['ref', 0.0],
          ],
        ],
      ],
    ]) {
      expect(() => decode(tree), throwsFormatException, reason: '$tree');
    }
  });

  test('graph traversal remains bounded including reference nodes', () {
    expect(
      () => decode([
        'list-def',
        [
          0,
          List.generate(100000, (_) => ['ref', 0]),
        ],
      ]),
      throwsFormatException,
    );
    dynamic tree = ['ref', 0];
    for (var id = 255; id >= 0; id--) {
      tree = [
        'list-def',
        [
          id,
          [tree],
        ],
      ];
    }
    expect(() => decode(tree), throwsFormatException);
  });

  test('graph leaves independently copy bytes and Error snapshots', () {
    final result =
        decode([
              'list-def',
              [
                0,
                [
                  ['bytes', 'ff'],
                  ['bytes', 'ff'],
                  [
                    'error',
                    ['m', 's'],
                  ],
                  [
                    'error',
                    ['m', 's'],
                  ],
                ],
              ],
            ])
            as List;
    expect(identical(result[0], result[1]), isFalse);
    expect(identical(result[2], result[3]), isFalse);
  });

  test('error snapshots validate fields and preserve mutable rendering', () {
    final error =
        decode([
              'error',
              ['message', 'trace'],
            ])
            as JavaScriptError;
    expect(error.toString(), 'message\ntrace');
    error.message = 'changed';
    error.stack = '';
    expect(error.toString(), 'changed');
    expect(
      (decode([
                'error',
                ['m', null],
              ])
              as JavaScriptError)
          .stack,
      isNotEmpty,
    );
    for (final payload in [
      null,
      [],
      ['m'],
      ['m', 1],
      [null, 's'],
      ['m', 's', 'extra'],
    ]) {
      expect(() => decode(['error', payload]), throwsFormatException);
    }
  });

  test('decodes every scalar with exact numeric types', () {
    expect(decode(['null']), null);
    expect(decode(['bool', true]), true);
    expect(decode(['string', 'hello']), 'hello');
    expect(decode(['int', -2147483648]), isA<int>());
    expect(decode(['float', '2147483648.0']), isA<double>());
    expect((decode(['float', '-0.0']) as double).isNegative, isTrue);
    expect((decode(['float', 'NaN']) as double).isNaN, isTrue);
    expect(decode(['float', 'inf']), double.infinity);
    expect(decode(['float', '-inf']), double.negativeInfinity);
  });

  test('decodes nested containers and independently copied buffers', () {
    final result =
        decode([
              'map',
              [
                [
                  'x',
                  [
                    'list',
                    [
                      ['bytes', '0080ff'],
                      ['bytes', ''],
                    ],
                  ],
                ],
              ],
            ])
            as Map;
    expect(result['x'], [
      [0, 128, 255],
      [],
    ]);
    expect(result['x'][0], isA<Uint8List>());
    expect(result['x'][1], isA<Uint8List>());
    expect(
      decode([
        'map',
        [
          [
            'x',
            ['int', 1],
          ],
          [
            'x',
            ['int', 2],
          ],
        ],
      ]),
      {'x': 2},
    );
    expect(
      decode([
        'map',
        [
          [
            null,
            ['string', 'symbol value'],
          ],
        ],
      ]),
      {null: 'symbol value'},
    );
  });

  test('rejects invalid envelopes without interpreting plain user JSON', () {
    for (final input in [
      null,
      {},
      [],
      [
        'flclash-js',
        2,
        ['null'],
      ],
      [
        'flclash-js',
        1.0,
        ['null'],
      ],
      [
        'other',
        1,
        ['null'],
      ],
      [
        'flclash-js',
        1,
        ['null'],
        0,
      ],
    ]) {
      expect(
        () => decodeJavaScriptTransport(json.encode(input)),
        throwsFormatException,
      );
    }
    expect(() => decodeJavaScriptTransport('{'), throwsFormatException);
  });

  test('rejects invalid tags shapes scalar types and numeric ranges', () {
    for (final tree in [
      null,
      {},
      [],
      ['unknown'],
      ['null', 0],
      ['bool', 1],
      ['int', 1.0],
      ['int', 2147483648],
      ['int', -2147483649],
      ['float', 1],
      ['float', 'Infinity'],
      ['float', '1e999'],
      ['float', '+1.0'],
      ['string', null],
      ['bytes', 'f'],
      ['bytes', 'gg'],
      ['bytes', 'FF'],
      ['bytes', []],
      ['list', {}],
      ['map', {}],
      [
        'map',
        [
          [
            1,
            ['null'],
          ],
        ],
      ],
      [
        'map',
        [
          ['a'],
        ],
      ],
      [
        'map',
        [
          [
            'a',
            ['null'],
            0,
          ],
        ],
      ],
    ]) {
      expect(() => decode(tree), throwsFormatException, reason: '$tree');
    }
  });

  test('bounds depth and node count', () {
    dynamic tree = ['null'];
    for (var i = 0; i < 256; i++) {
      tree = [
        'list',
        [tree],
      ];
    }
    expect(() => decode(tree), throwsFormatException);
    expect(
      () => decode([
        'list',
        List.generate(100000, (_) => ['null']),
      ]),
      throwsFormatException,
    );
  });

  test('bounds byte payloads before decoding allocations', () {
    expect(
      () => decode(['bytes', '0' * (32 * 1024 * 1024 + 2)]),
      throwsFormatException,
    );
  });

  test(
    'injected ordinary JSON evaluators do not activate native decoding',
    () async {
      final saved = scriptEvaluator;
      addTearDown(() => scriptEvaluator = saved);
      scriptEvaluator = ({required script, required config}) async =>
          json.encode({
            'value': [
              'flclash-js',
              1,
              ['bytes', 'ff'],
            ],
            'tag': 'float',
          });
      expect(await handleEvaluate('', {}), {
        'value': [
          'flclash-js',
          1,
          ['bytes', 'ff'],
        ],
        'tag': 'float',
      });
    },
  );
}
