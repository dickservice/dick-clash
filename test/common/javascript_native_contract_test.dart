import 'dart:io';

import 'package:fl_clash/common/exception.dart';
import 'package:fl_clash/common/javascript.dart';
import 'package:fl_clash/common/javascript_transport.dart';
// The candidate bridge already depends on this package; no dependency fetch.
// ignore: depend_on_referenced_packages
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rust_api/rust_api.dart';

// Uses the hook-built candidate Rust library, without HTTP or device access.
void main() {
  test(
    'nested Error snapshots coerce whole error before stack without caching',
    () async {
      final result = await handleEvaluate(
        "function main() { let n = 0; const e = new Error('ignored'); e.toString = () => 'whole' + (++n); Object.defineProperty(e, 'stack', {get() { return 'trace' + n; }}); return {a:e, b:e}; }",
        {},
      );
      final a = result['a'] as JavaScriptError;
      final b = result['b'] as JavaScriptError;
      expect(a.message, 'whole1');
      expect(a.stack, 'trace1');
      expect(b.message, 'whole2');
      expect(b.stack, 'trace2');
      expect(identical(a, b), isFalse);
      expect(a.toString(), 'whole1\ntrace1');
      a.stack = '';
      expect(a.toString(), 'whole1');
    },
  );

  test('nested Error truncates coerced NUL and supplies absent stack', () async {
    final result = await handleEvaluate(
      r"function main() { const a = new Error(); a.toString = () => 'x\0y'; a.stack = {toString() {return 's\0t';}}; const b = new Error('b'); b.stack = 0; return {a,b}; }",
      {},
    );
    expect((result['a'] as JavaScriptError).message, 'x');
    expect((result['a'] as JavaScriptError).stack, 's');
    expect((result['b'] as JavaScriptError).stack, isNotEmpty);
  });

  test('nested Error stack getter failures propagate', () async {
    await expectLater(
      handleEvaluate(
        "function main() { const e = new Error(); Object.defineProperty(e, 'stack', {get() {throw new Error('stack failed');}}); return {e}; }",
        {},
      ),
      throwsA(isA<MessageException>()),
    );
  });

  setUpAll(() async {
    final candidates =
        Directory('.dart_tool/hooks_runner/shared/rust_api')
            .listSync(recursive: true)
            .whereType<File>()
            .where(
              (file) => file.path.endsWith(
                '/target/x86_64-unknown-linux-gnu/release/librust_api.so',
              ),
            )
            .toList()
          ..sort(
            (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
          );
    if (candidates.isEmpty) {
      throw StateError('Hook-built Linux candidate Rust library is missing');
    }
    await RustLib.init(
      externalLibrary: ExternalLibrary.open(candidates.first.absolute.path),
    );
  });
  tearDownAll(RustLib.dispose);

  test(
    'outbound projection decodes native tagged snapshots in its isolate',
    () async {
      final result = await evaluateOutbounds(
        "function main(c) { return {proxies: [{name: 'node', type: 'ss'}], 'proxy-groups': [{name: 'group', type: 'select'}], rules: ['MATCH,group', 'DOMAIN,example.invalid,node']}; }",
        {},
      );
      expect(result.proxies.single.name, 'node');
      expect(result.proxies.single.type, 'ss');
      expect(result.proxyGroups.single.name, 'group');
      expect(result.rules.single.ruleTarget, 'group');
    },
  );

  test('native engine returns synchronous configuration changes', () async {
    final result = await handleEvaluate(
      "function main(c) { c.mode = 'global'; return c; }",
      {'mode': 'rule'},
    );
    expect(result['mode'], 'global');
  });

  test(
    'thrown Error coerces the whole value and preserves stack whitespace',
    () async {
      await expectLater(
        handleEvaluate(
          "function main() { const e = new Error('ignored'); let n = 0; e.toString = () => 'whole' + (++n); Object.defineProperty(e, 'stack', {get() { return '  trace' + n + '  '; }}); throw e; }",
          {},
        ),
        throwsA(
          isA<MessageException>().having(
            (error) => error.message,
            'message',
            'whole1\n  trace1  ',
          ),
        ),
      );
    },
  );

  test('thrown Error truncates coerced message and stack at NUL', () async {
    await expectLater(
      handleEvaluate(
        r"function main() { const e = new Error('ignored'); e.toString = () => 'whole\0suffix'; e.stack = {toString() { return 'trace\0suffix'; }}; throw e; }",
        {},
      ),
      throwsA(
        isA<MessageException>().having(
          (error) => error.message,
          'message',
          'whole\ntrace',
        ),
      ),
    );
  });

  test('native evaluation uses ordinary global script semantics', () async {
    final result = await handleEvaluate(
      "function main(c) { implicitProfileMode = 'global'; c.mode = implicitProfileMode; c.globalThis = this === globalThis; return c; }",
      {},
    );
    expect(result['mode'], 'global');
    expect(result['globalThis'], isTrue);
  });

  test('native evaluation honors an explicit strict directive', () async {
    await expectLater(
      handleEvaluate(
        "'use strict'; function main(c) { forbiddenImplicitProfileMode = 'global'; return c; }",
        {},
      ),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          contains('forbiddenImplicitProfileMode'),
        ),
      ),
    );
  });

  test(
    'native evaluation embeds config with original literal semantics',
    () async {
      final result = await handleEvaluate(
        "function main(c) { return {inherited: c.inherited, own: Object.prototype.hasOwnProperty.call(c, '__proto__')}; } // trailing comment",
        {
          '__proto__': {'inherited': 'original literal'},
        },
      );
      expect(result, {'inherited': 'original literal', 'own': false});
    },
  );

  test('native evaluation does not run Promise jobs before transport', () async {
    final result = await handleEvaluate(
      "function main() { const result = {mode: 'rule'}; Promise.resolve().then(() => { result.mode = 'global'; }); return result; }",
      {},
    );
    expect(result, {'mode': 'rule'});
  });

  test(
    'native evaluation does not pump an infinite queued Promise chain',
    () async {
      final result = await handleEvaluate(
        "function main() { function spin() { Promise.resolve().then(spin); } spin(); return {mode: 'rule'}; }",
        {},
      );
      expect(result, {'mode': 'rule'});
    },
  );

  test('native evaluation isolates globals between profile calls', () async {
    await handleEvaluate(
      "function main(c) { globalThis.previousProfileMarker = 'private'; return c; }",
      {},
    );
    final result = await handleEvaluate(
      'function main() { return {previous: typeof previousProfileMarker}; }',
      {},
    );
    expect(result, {'previous': 'undefined'});
  });

  test('native console passes array index keys to toJSON', () async {
    final result = await handleEvaluate(
      "function main() { let key; console.log({toJSON(k) { key = k; return 'logged'; }}); return {key}; }",
      {},
    );
    expect(result, {'key': '1'});
  });

  test('native transport retains undefined properties and array holes', () async {
    final result = await handleEvaluate(
      'function main(c) { return {x: undefined, nested: {y: undefined}, list: [, undefined, 3]}; }',
      {},
    );
    expect(result, {
      'x': null,
      'nested': {'y': null},
      'list': [null, null, 3],
    });
  });

  test('native console exposes only original console methods', () async {
    final result = await handleEvaluate(
      'function main() { return {keys: Object.keys(console), info: typeof console.info, debug: typeof console.debug, trace: typeof console.trace}; }',
      {},
    );
    expect(result, {
      'keys': ['log', 'warn', 'error'],
      'info': 'undefined',
      'debug': 'undefined',
      'trace': 'undefined',
    });
  });

  test('native console propagates serialization failures into script', () async {
    for (final expression in [
      '1n',
      'Object.assign({}, {toJSON() { throw new Error("console JSON failed"); }})',
      '(() => { const c = {}; c.self = c; return c; })()',
    ]) {
      final result = await handleEvaluate(
        'function main() { try { console.log($expression); } catch (e) { return {caught: true}; } return {caught: false}; }',
        {},
      );
      expect(result, {'caught': true}, reason: expression);
    }
  });

  test('native console serializes all arguments together at call time', () async {
    final result = await handleEvaluate(
      "function main() { const seen = []; const stringify = JSON.stringify; JSON.stringify = function(args) { seen.push(args[0]); seen.push(args.length); return stringify(args); }; sendMessage = (channel, message) => { seen.push(channel); seen.push(message); }; console.log(1, 2); console.warn('w'); console.error(); return {seen}; }",
      {},
    );
    expect(result, {
      'seen': [
        'log',
        3,
        'ConsoleLog',
        '["log",1,2]',
        'info',
        2,
        'ConsoleLog',
        '["info","w"]',
        'error',
        1,
        'ConsoleLog',
        '["error"]',
      ],
    });
  });

  test(
    'native console resolves the public sendMessage hook at call time',
    () async {
      final result = await handleEvaluate(
        "function main() { const seen = []; sendMessage = (channel, message) => seen.push([channel, message]); console.log('a'); console.warn('b'); console.error('c'); return {seen}; }",
        {},
      );
      expect(result, {
        'seen': [
          ['ConsoleLog', '["log","a"]'],
          ['ConsoleLog', '["info","b"]'],
          ['ConsoleLog', '["error","c"]'],
        ],
      });
    },
  );

  test('native sendMessage parses through the installed host decoder', () async {
    final result = await handleEvaluate(
      "function main() { const seen = []; const parse = JSON.parse; JSON.parse = () => { throw new Error('script parser'); }; sendMessage = (channel, message) => seen.push([channel, message]); console.log('a'); return {seen}; }",
      {},
    );
    expect(result, {
      'seen': [
        ['ConsoleLog', '["log","a"]'],
      ],
    });
  });

  test(
    'native sendMessage returns JS undefined for registered and unknown channels',
    () async {
      final result = await handleEvaluate(
        "function main() { const registered = sendMessage('ConsoleLog', '[\"log\",\"a\"]'); const unknown = sendMessage('Other', '{}'); return {registeredType: typeof registered, registeredIsNull: registered === null, unknownType: typeof unknown, unknownIsNull: unknown === null}; }",
        {},
      );
      expect(result, {
        'registeredType': 'undefined',
        'registeredIsNull': false,
        'unknownType': 'undefined',
        'unknownIsNull': false,
      });
    },
  );

  test('native sendMessage rejects non-string channel arguments', () async {
    final result = await handleEvaluate(
      "function main() { try { sendMessage(1, '{}'); return {caught: false}; } catch (e) { return {error: e instanceof Error, typeError: e instanceof TypeError}; } }",
      {},
    );
    expect(result, {'error': true, 'typeError': false});
  });

  test('native sendMessage rejects non-string message arguments', () async {
    final result = await handleEvaluate(
      "function main() { try { sendMessage('ConsoleLog', 1); return {caught: false}; } catch (e) { return {error: e instanceof Error, typeError: e instanceof TypeError}; } }",
      {},
    );
    expect(result, {'error': true, 'typeError': false});
  });

  test('native sendMessage truncates channel strings at NUL', () async {
    final result = await handleEvaluate(
      "function main() { try { sendMessage('ConsoleLog\\u0000ignored', '[\\\"log\\\",\\\"ok\\\"]'); return {ok: true}; } catch (e) { return {ok: false}; } }",
      {},
    );
    expect(result, {'ok': true});
  });

  test('native sendMessage truncates message strings at NUL', () async {
    final result = await handleEvaluate(
      "function main() { try { sendMessage('ConsoleLog', '[\\\"log\\\",\\\"ok\\\"]\\u0000not-json'); return {ok: true}; } catch (e) { return {ok: false}; } }",
      {},
    );
    expect(result, {'ok': true});
  });

  test('native ConsoleLog decoder requires a non-empty JSON array', () async {
    for (final message in ['{}', 'null', '[]']) {
      final result = await handleEvaluate(
        "function main() { try { sendMessage('ConsoleLog', '$message'); return {caught: false}; } catch (e) { return {caught: true}; } }",
        {},
      );
      expect(result, {'caught': true}, reason: message);
    }
  });

  test(
    'native ConsoleLog wraps malformed JSON strings as generic Error',
    () async {
      final result = await handleEvaluate(r'''function main() {
        const messages = ['["log","\\q"]', '["log","\\uZZZZ"]', '["log","a\nb"]'];
        return {errors: messages.map(message => {
          try { sendMessage('ConsoleLog', message); return {caught: false}; }
          catch (e) { return {caught: true, error: e instanceof Error, syntax: e instanceof SyntaxError}; }
        })};
      }''', {});
      expect(
        result['errors'],
        List.filled(3, {'caught': true, 'error': true, 'syntax': false}),
      );
    },
  );

  test('native transport does not invoke inherited toJSON', () async {
    final result = await handleEvaluate(
      "function main(c) { return Object.assign(Object.create({toJSON() { throw new Error('must not serialize'); }}), {mode: 'global'}); }",
      {},
    );
    expect(result, {'mode': 'global'});
  });

  test('native transport converts BigInt and Symbol values to null', () async {
    final result = await handleEvaluate(
      "function main() { return {big: 9007199254740993n, symbol: Symbol('x'), nested: [1n, Symbol.iterator]}; }",
      {},
    );
    expect(result, {
      'big': null,
      'symbol': null,
      'nested': [null, null],
    });
  });

  test(
    'native transport converts Symbol and private keys to null keys',
    () async {
      final result = await handleEvaluate(
        "function main() { const nested = {plain: 1}; nested[Symbol('key')] = 2; class Box { #private = 3; } return {nested, box: new Box()}; }",
        {},
      );
      expect(result, {
        'nested': {'plain': 1, null: 2},
        'box': {null: 3},
      });
      expect(result['nested'] is Map<String, dynamic>, isFalse);
      expect(result['box'] is Map<String, dynamic>, isFalse);
    },
  );

  test('native special-key collisions keep property getter order', () async {
    final result = await handleEvaluate(
      "function main() { const order = []; const values = {}; const first = Symbol('first'); const second = Symbol('second'); Object.defineProperty(values, first, {enumerable: true, get() { order.push('first'); return 1; }}); Object.defineProperty(values, second, {enumerable: true, get() { order.push('second'); return 2; }}); return {values, order}; }",
      {},
    );
    expect(result, {
      'order': ['first', 'second'],
      'values': {null: 2},
    });
  });

  test('native root Map.from boundary rejects a null-converted key', () async {
    await expectLater(
      handleEvaluate(
        "function main() { const result = {}; result[Symbol('root')] = 1; return result; }",
        {},
      ),
      throwsA(isA<TypeError>()),
    );
  });

  test('native root Error coercion happens before the Map boundary', () async {
    await expectLater(
      handleEvaluate(
        "function main() { const error = new Error('root'); error.toString = function() { throw new Error('root coercion ran'); }; return error; }",
        {},
      ),
      throwsA(
        isA<MessageException>().having(
          (error) => error.message,
          'message',
          contains('root coercion ran'),
        ),
      ),
    );
  });

  test(
    'native C strings truncate before validating a malformed suffix',
    () async {
      final result = await handleEvaluate(
        r"function main() { return {value: 'prefix\0\ud800', ['key\0\udfff']: 2}; }",
        {},
      );
      expect(result, {'value': 'prefix', 'key': 2});
    },
  );

  test(
    'native failed own-key enumeration returns null without caching',
    () async {
      final result = await handleEvaluate(
        "function main() { let calls = 0; const value = new Proxy({}, {ownKeys() { calls++; throw new Error('enumeration'); }}); return {first: value, second: value, get calls() { return calls; }}; }",
        {},
      );
      expect(result, {'first': null, 'second': null, 'calls': 2});
    },
  );

  test('native enumeration retry registers only the successful map', () async {
    final result = await handleEvaluate(
      "function main() { let calls = 0; const value = new Proxy({key: 3}, {ownKeys(target) { if (++calls === 1) throw new Error('first'); return Reflect.ownKeys(target); }}); return {first: value, second: value, third: value, get calls() { return calls; }}; }",
      {},
    );
    expect(result['first'], isNull);
    expect(result['second'], {'key': 3});
    expect(identical(result['second'], result['third']), isTrue);
    expect(result['calls'], 2);
  });

  test('native failed root enumeration reaches the non-Map boundary', () async {
    await expectLater(
      handleEvaluate(
        "function main() { return new Proxy({}, {ownKeys() { throw new Error('root enumeration'); }}); }",
        {},
      ),
      throwsA(
        isA<MessageException>().having(
          (error) => error.message,
          'message',
          'script did not return a configuration object',
        ),
      ),
    );
  });

  test('native throwing Symbol getter does not stop later collision', () async {
    final result = await handleEvaluate(
      "function main() { const value = {}; Object.defineProperty(value, Symbol('first'), {enumerable: true, get() { throw new Error('first'); }}); value[Symbol('second')] = 4; return {value}; }",
      {},
    );
    expect(result, {
      'value': {null: 4},
    });
  });

  test('native failed descriptor enumeration returns null', () async {
    final result = await handleEvaluate(
      "function main() { const value = new Proxy({key: 1}, {getOwnPropertyDescriptor() { throw new Error('descriptor'); }}); return {value, after: 2}; }",
      {},
    );
    expect(result, {'value': null, 'after': 2});
  });

  test('native non-enumerable Symbol getters are excluded', () async {
    final result = await handleEvaluate(
      "function main() { const values = {plain: 1}; Object.defineProperty(values, Symbol('hidden'), {get() { throw new Error('must not run'); }}); return {values}; }",
      {},
    );
    expect(result, {
      'values': {'plain': 1},
    });
    expect(result['values'] is Map<String, dynamic>, isFalse);
  });

  test('native special-key collisions preserve graph identity', () async {
    final result = await handleEvaluate(
      "function main() { class Box { #first = 1; #second = 2; } const box = new Box(); const values = {}; values[Symbol('first')] = box; values[Symbol('second')] = values; return {values, again: values, box}; }",
      {},
    );
    final values = result['values'] as Map;
    expect(identical(values, result['again']), isTrue);
    expect(identical(values[null], values), isTrue);
    expect(result['box'], {null: 2});
  });

  test('native transport rejects special nonconfiguration roots', () async {
    for (final expression in [
      '1n',
      "Symbol('root')",
      "new Error('returned, not thrown')",
      "Object.assign(new TypeError('returned'), {mode: 'global'})",
    ]) {
      await expectLater(
        handleEvaluate('function main() { return $expression; }', {}),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            'script did not return a configuration object',
          ),
        ),
        reason: expression,
      );
    }
  });

  test('native transport rejects empty and populated root buffers', () async {
    for (final expression in [
      'new ArrayBuffer(0)',
      'new ArrayBuffer(3)',
      "Object.assign(new ArrayBuffer(1), {mode: 'global'})",
      'new SharedArrayBuffer(0)',
      'new SharedArrayBuffer(3)',
    ]) {
      await expectLater(
        handleEvaluate('function main() { return $expression; }', {}),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            'script did not return a configuration object',
          ),
        ),
        reason: expression,
      );
    }
  });

  test(
    'native buffer detection does not trust prototypes or user tags',
    () async {
      final result = await handleEvaluate(
        "function main() { const fake = Object.create(ArrayBuffer.prototype); fake.mode = 'global'; Object.defineProperty(fake, Symbol.toStringTag, {value: 'ArrayBuffer'}); return fake; }",
        {},
      );
      expect(result, {'mode': 'global'});
    },
  );

  test(
    'native transport preserves negative zero and floating number tags',
    () async {
      final result = await handleEvaluate(
        'function main() { return {negative: -0, integer: 1, wide: 2147483648, fraction: 1.5, nested: [-0, 4294967296]}; }',
        {},
      );
      expect(result['integer'], isA<int>());
      expect(result['wide'], isA<double>());
      expect(result['fraction'], 1.5);
      final negative = result['negative'] as double;
      expect(negative, 0);
      expect(negative.isNegative, isTrue);
      final nested = result['nested'] as List<dynamic>;
      expect((nested[0] as double).isNegative, isTrue);
      expect(nested[1], isA<double>());
    },
  );

  test(
    'native transport copies nested genuine buffers including shared buffers',
    () async {
      final result = await handleEvaluate(
        'function main() { const buffer = new ArrayBuffer(3); new Uint8Array(buffer).set([0,128,255]); const shared = new SharedArrayBuffer(2); new Uint8Array(shared).set([7,9]); return {buffer, nested: [buffer, new ArrayBuffer(0), shared, new SharedArrayBuffer(0)]}; }',
        {},
      );
      expect(result['buffer'], isA<Uint8List>());
      expect(result['buffer'], [0, 128, 255]);
      final nested = result['nested'] as List;
      expect(nested.every((value) => value is Uint8List), isTrue);
      expect(nested, [
        [0, 128, 255],
        [],
        [7, 9],
        [],
      ]);
      expect(identical(result['buffer'], nested[0]), isFalse);
      (result['buffer'] as Uint8List)[0] = 42;
      expect((nested[0] as Uint8List)[0], 0);
    },
  );

  test('native typed views and buffer proxies remain ordinary maps', () async {
    final result = await handleEvaluate(
      'function main() { return {view: new Uint8Array([3,255]), data: new DataView(new ArrayBuffer(2)), proxy: new Proxy(new ArrayBuffer(2), {}), fake: Object.assign(Object.create(SharedArrayBuffer.prototype), {x: 1})}; }',
      {},
    );
    expect(result, {
      'view': {'0': 3, '1': 255},
      'data': {},
      'proxy': {},
      'fake': {'x': 1},
    });
  });

  test(
    'native transport retains nonfinite float values at every depth',
    () async {
      final result = await handleEvaluate(
        'function main() { return {nan: NaN, positive: Infinity, nested: [-Infinity, {negative: -0}]}; }',
        {},
      );
      expect((result['nan'] as double).isNaN, isTrue);
      expect(result['positive'], double.infinity);
      expect((result['nested'] as List)[0], double.negativeInfinity);
      expect(
        ((result['nested'] as List)[1]['negative'] as double).isNegative,
        isTrue,
      );
      await expectLater(
        handleEvaluate('function main() { return NaN; }', {}),
        throwsA(isA<MessageException>()),
      );
    },
  );

  test(
    'native transport bounds oversized and repeated buffer payloads',
    () async {
      for (final expression in [
        '{buffer: new ArrayBuffer(16777217)}',
        '{buffers: Array(33).fill(new ArrayBuffer(1048576))}',
      ]) {
        await expectLater(
          handleEvaluate('function main() { return $expression; }', {}),
          throwsA(
            isA<MessageException>().having(
              (e) => e.message,
              'message',
              contains('transport'),
            ),
          ),
        );
      }
    },
  );

  test('native transport leaves protocol-looking user data unchanged', () async {
    final result = await handleEvaluate(
      'function main() { return {tag: "bytes", value: ["flclash-js", 1, ["bytes", "ff"]], graph: ["map-def", [0, [["self", ["ref", 0]]]]], nested: {version: 1, type: "float", value: "NaN"}}; }',
      {},
    );
    expect(result, {
      'tag': 'bytes',
      'value': [
        'flclash-js',
        1,
        ['bytes', 'ff'],
      ],
      'graph': [
        'map-def',
        [
          0,
          [
            [
              'self',
              ['ref', 0],
            ],
          ],
        ],
      ],
      'nested': {'version': 1, 'type': 'float', 'value': 'NaN'},
    });
  });

  test(
    'native transport still rejects nested functions and Promises',
    () async {
      for (final expression in ['{x: () => 1}', '{x: Promise.resolve(1)}']) {
        await expectLater(
          handleEvaluate('function main() { return $expression; }', {}),
          throwsA(isA<MessageException>()),
        );
      }
    },
  );

  test(
    'native transport truncates embedded NUL strings like original FFI',
    () async {
      final result = await handleEvaluate(
        r"function main() { return {'a\u0000b': 'c\u0000d', a: 2}; }",
        {},
      );
      expect(result, {'a': 2});
    },
  );

  test('native transport reads full keys before NUL truncation', () async {
    final result = await handleEvaluate(
      r"function main() { return {a: 2, 'a\u0000b': 'c\u0000d', nested: ['\u0000tail', 'x\u0000y', '中文']}; }",
      {},
    );
    expect(result, {
      'a': 'c',
      'nested': ['', 'x', '中文'],
    });
  });

  test('native NUL key collisions retain property getter order', () async {
    final result = await handleEvaluate(
      r"function main() { let reads = ''; return {get ['a\u0000b']() { reads += 'first'; return 1; }, get a() { return reads + '-second'; }}; }",
      {},
    );
    expect(result, {'a': 'first-second'});
  });

  test(
    'native transport reads inherited array indices but not extra keys',
    () async {
      final result = await handleEvaluate(
        'function main() { const list = [, 3]; const proto = Object.create(Array.prototype); proto[0] = 7; Object.setPrototypeOf(list, proto); list.extra = 9; return {list}; }',
        {},
      );
      expect(result, {
        'list': [7, 3],
      });
    },
  );

  test(
    'native transport converts throwing array length to an empty list',
    () async {
      final result = await handleEvaluate(
        "function main() { return {list: new Proxy([], {get(t, k) { if (k === 'length') throw new Error('length failed'); return Reflect.get(t, k); }})}; }",
        {},
      );
      expect(result, {'list': []});
    },
  );

  test(
    'native transport bounds unsigned array length without panicking',
    () async {
      await expectLater(
        handleEvaluate(
          'function main() { return {list: new Array(4294967295)}; }',
          {},
        ),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            contains('traversal limit'),
          ),
        ),
      );
    },
  );

  test(
    'native array length rejects BigInt like the original jsToInt64 helper',
    () async {
      final result = await handleEvaluate(
        "function main() { return {list: new Proxy([], {get(t, k) { if (k === 'length') return 1n; return Reflect.get(t, k); }})}; }",
        {},
      );
      expect(result, {'list': []});
    },
  );

  test('native transport preserves shared acyclic objects', () async {
    final result = await handleEvaluate(
      'function main(c) { const shared = {x: undefined}; return {a: shared, b: shared}; }',
      {},
    );
    expect(result, {
      'a': {'x': null},
      'b': {'x': null},
    });
    expect(identical(result['a'], result['b']), isTrue);
  });

  test('native ordinary graph preserves cycles and root shallow copy', () async {
    final result = await handleEvaluate(
      'function main() { const root = {}; const list = []; const peer = {root, list}; root.self = root; root.list = list; root.again = list; root.peer = peer; list.push(list, root, peer); return root; }',
      {},
    );
    final raw = result['self'] as Map;
    final list = result['list'] as List;
    expect(identical(raw, result), isFalse);
    expect(identical(raw['self'], raw), isTrue);
    expect(identical(result['again'], list), isTrue);
    expect(identical(list[0], list), isTrue);
    expect(identical(list[1], raw), isTrue);
    expect(identical(list[2], result['peer']), isTrue);
    expect(identical(result['peer']['root'], raw), isTrue);
    expect(identical(result['peer']['list'], list), isTrue);
    // Transport identity alone does not establish downstream YAML support.
  });

  test('native cached ordinary containers run child getters only once', () async {
    final result = await handleEvaluate(
      'function main() { let n = 0; const shared = {get x() { return ++n; }}; return {a:shared, b:shared, get count() { return n; }}; }',
      {},
    );
    expect(identical(result['a'], result['b']), isTrue);
    expect(result['a']['x'], 1);
    expect(result['count'], 1);
  });

  test('native graph transport bounds depth and repeated references', () async {
    for (final script in [
      'function main() { const root = {}; let next = root; for (let i = 0; i < 256; i++) { next.child = {}; next = next.child; } next.root = root; return root; }',
      'function main() { const root = {}; root.list = Array(100000).fill(root); return root; }',
    ]) {
      await expectLater(
        handleEvaluate(script, {}),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            contains('traversal limit'),
          ),
        ),
      );
    }
  });

  test(
    'native property getter exceptions convert to null and continue',
    () async {
      final result = await handleEvaluate(
        "function main() { return {get x() { throw new Error('property failed'); }, after: 2}; }",
        {},
      );
      expect(result, {'x': null, 'after': 2});
    },
  );

  test('native array getter exceptions convert to null and continue', () async {
    final result = await handleEvaluate(
      "function main() { const values = [1, 2]; Object.defineProperty(values, 0, {get() { throw new Error('array failed'); }}); return {values}; }",
      {},
    );
    expect(result, {
      'values': [null, 2],
    });
  });

  test('native transport omits non-enumerable own properties', () async {
    final result = await handleEvaluate(
      "function main(c) { const result = {visible: 3}; Object.defineProperty(result, 'hidden', { value: 7 }); return result; }",
      {},
    );
    expect(result, {'visible': 3});
  });

  for (final script in [
    'function main(c) {}',
    'function main(c) { return null; }',
    'async function main(c) { return c; }',
    'function main(c) { return Promise.resolve(c); }',
    'function main(c) { return new Promise(() => {}); }',
  ]) {
    test('native adapter rejects non-Map root: $script', () async {
      await expectLater(
        handleEvaluate(script, {'mode': 'rule'}),
        throwsA(isA<MessageException>()),
      );
    });
  }

  test('native entry lookup preserves throwing getter error', () async {
    await expectLater(
      handleEvaluate(
        "Object.defineProperty(globalThis, 'main', { get() { throw new Error('entry lookup failed'); } });",
        {},
      ),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          contains('entry lookup failed'),
        ),
      ),
    );
  });
}
