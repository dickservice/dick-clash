import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/common/javascript_runtime.dart';
import 'package:fl_clash/common/javascript_transport.dart';
// The candidate bridge already depends on this package; no dependency fetch.
// ignore: depend_on_referenced_packages
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rust_api/rust_api.dart';

void main() {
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
    'failed initialization releases its owner before the next session',
    () async {
      await expectLater(
        JavaScriptRuntimeSession.create(
          script:
              'function main(config) { setTimeout(() => config.count++, 0); throw new Error("initial boom"); }',
          config: '{"count": 0}',
        ),
        throwsA(isA<Object>()),
      );

      final session = await JavaScriptRuntimeSession.create(
        script:
            'function main(config) { config.count = 4; setTimeout(() => config.count++, 0); return config; }',
        config: '{}',
      );
      addTearDown(session.dispose);
      final updated = Completer<String>();
      final subscription = session.snapshots.listen((snapshot) {
        if (!updated.isCompleted) updated.complete(snapshot);
      });
      addTearDown(subscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {'count': 4});
      expect(
        decodeJavaScriptTransport(
          await updated.future.timeout(const Duration(seconds: 2)),
        ),
        {'count': 5},
      );
      await session.dispose();
    },
  );

  test(
    'reclaims a full runtime registry slot without evicting live owners',
    () async {
      final owners = <ScriptRuntimeStart>[];
      addTearDown(() async {
        for (final owner in owners) {
          await disposeOwnedScriptRuntime(handle: owner.handle);
        }
      });
      const script =
          'function main(config) { '
          'setTimeout(() => config.count++, 0); return config; }';
      for (var index = 0; index < 128; index++) {
        owners.add(
          await createOwnedScriptRuntime(
            script: script,
            config: '{"count": $index}',
          ),
        );
      }
      expect(owners.map((owner) => owner.handle).toSet(), hasLength(128));
      await expectLater(
        createOwnedScriptRuntime(script: script, config: '{"count": -1}'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains('script runtime limit reached'),
          ),
        ),
      );

      final retired = owners[64];
      await disposeOwnedScriptRuntime(handle: retired.handle);
      final replacement = await createOwnedScriptRuntime(
        script: script,
        config: '{"count": 1000}',
      );
      expect(
        owners.map((owner) => owner.handle),
        isNot(contains(replacement.handle)),
      );
      owners.add(replacement);
      await expectLater(
        fireOwnedScriptTimer(
          handle: retired.handle,
          timerIndex: retired.timers.single.index,
        ),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'script runtime handle is absent or disposed',
            ),
          ),
        ),
      );
      for (final entry in [
        (owners.first, 1),
        (owners[127], 128),
        (replacement, 1001),
      ]) {
        final event = await fireOwnedScriptTimer(
          handle: entry.$1.handle,
          timerIndex: entry.$1.timers.single.index,
        );
        expect(decodeJavaScriptTransport(event.result), {'count': entry.$2});
        expect(event.errors, isEmpty);
        expect(event.timers, isEmpty);
      }
      await expectLater(
        createOwnedScriptRuntime(script: script, config: '{}'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains('script runtime limit reached'),
          ),
        ),
      );
    },
  );

  test(
    'failed initialization does not consume the final runtime registry slot',
    () async {
      final owners = <ScriptRuntimeStart>[];
      addTearDown(() async {
        for (final owner in owners) {
          await disposeOwnedScriptRuntime(handle: owner.handle);
        }
      });
      const script =
          'function main(config) { '
          'setTimeout(() => config.count++, 0); return config; }';
      for (var index = 0; index < 127; index++) {
        owners.add(
          await createOwnedScriptRuntime(
            script: script,
            config: '{"count": $index}',
          ),
        );
      }
      for (var attempt = 0; attempt < 3; attempt++) {
        await expectLater(
          createOwnedScriptRuntime(
            script:
                'function main(config) { '
                'setTimeout(() => config.count++, 0); '
                'throw new Error("final-slot-failure-$attempt"); }',
            config: '{"count": -100}',
          ),
          throwsA(
            predicate<Object>(
              (error) => '$error'.contains('final-slot-failure-$attempt'),
            ),
          ),
        );
      }
      final last = await createOwnedScriptRuntime(
        script: script,
        config: '{"count": 1000}',
      );
      owners.add(last);
      expect(owners.map((owner) => owner.handle).toSet(), hasLength(128));
      await expectLater(
        createOwnedScriptRuntime(script: script, config: '{}'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains('script runtime limit reached'),
          ),
        ),
      );
      for (final entry in [
        (owners.first, 1),
        (owners[126], 127),
        (last, 1001),
      ]) {
        final event = await fireOwnedScriptTimer(
          handle: entry.$1.handle,
          timerIndex: entry.$1.timers.single.index,
        );
        expect(decodeJavaScriptTransport(event.result), {'count': entry.$2});
        expect(event.errors, isEmpty);
        expect(event.timers, isEmpty);
      }
    },
  );

  test(
    'enforces runtime registry capacity when creations race for final slots',
    () async {
      final owners = <ScriptRuntimeStart>[];
      addTearDown(() async {
        for (final owner in owners) {
          await disposeOwnedScriptRuntime(handle: owner.handle);
        }
      });
      const script = 'function main(config) { return config; }';
      for (var index = 0; index < 120; index++) {
        owners.add(
          await createOwnedScriptRuntime(
            script: script,
            config: '{"count": $index}',
          ),
        );
      }

      final rejected = <Object>[];
      final outcomes = await Future.wait(
        List.generate(16, (index) async {
          try {
            return await createOwnedScriptRuntime(
              script: script,
              config: '{"count": ${120 + index}}',
            );
          } on Object catch (error) {
            rejected.add(error);
            return null;
          }
        }),
      );
      final accepted = outcomes.whereType<ScriptRuntimeStart>().toList();
      expect(accepted, hasLength(8));
      expect(rejected, hasLength(8));
      expect(
        rejected.every(
          (error) => '$error'.contains('script runtime limit reached'),
        ),
        isTrue,
      );
      expect(accepted.map((owner) => owner.handle).toSet(), hasLength(8));
      owners.addAll(accepted);
      final acceptedCounts = accepted
          .map(
            (owner) =>
                (decodeJavaScriptTransport(owner.result) as Map)['count']
                    as int,
          )
          .toSet();
      expect(acceptedCounts, hasLength(8));
      expect(
        acceptedCounts.every((count) => count >= 120 && count < 136),
        isTrue,
      );
      await expectLater(
        createOwnedScriptRuntime(script: script, config: '{"count": 999}'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains('script runtime limit reached'),
          ),
        ),
      );
    },
  );

  test(
    'enforces the assembled UTF-8 source byte limit across the bridge',
    () async {
      const sourceLimit = 1024 * 1024;
      const body =
          'function main(config) { '
          'setTimeout(() => config.count++, 0); return config; }';
      const config = '{"count": 0}';
      const wrapped = '      $body\n      main($config)\n    ';
      final paddingLength = sourceLimit - wrapped.length - 4;
      final boundaryScript = '$body/*${'x' * paddingLength}*/';
      final runtime = await createOwnedScriptRuntime(
        script: boundaryScript,
        config: config,
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));
      expect(decodeJavaScriptTransport(runtime.result), {'count': 0});
      expect(runtime.timers, hasLength(1));

      final overLimitScript = '$body/*é${'x' * (paddingLength - 1)}*/';
      expect(overLimitScript.length, boundaryScript.length);
      await expectLater(
        createOwnedScriptRuntime(script: overLimitScript, config: config),
        throwsA(
          predicate<Object>((error) => '$error'.contains('SourceTooLarge')),
        ),
      );

      final event = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: runtime.timers.single.index,
      );
      expect(decodeJavaScriptTransport(event.result), {'count': 1});
      expect(event.errors, isEmpty);
      expect(event.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: runtime.handle);

      final next = await createOwnedScriptRuntime(script: body, config: config);
      addTearDown(() => disposeOwnedScriptRuntime(handle: next.handle));
      expect(next.handle, isNot(runtime.handle));
      final nextEvent = await fireOwnedScriptTimer(
        handle: next.handle,
        timerIndex: next.timers.single.index,
      );
      expect(decodeJavaScriptTransport(nextEvent.result), {'count': 1});
      expect(nextEvent.errors, isEmpty);
      expect(nextEvent.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: next.handle);
    },
  );

  test(
    'isolates concurrent bridge creation failures from successful owners',
    () async {
      Future<ScriptRuntimeStart> createSuccess(int seed) async {
        final runtime = await createOwnedScriptRuntime(
          script:
              'function main(config) { '
              'setTimeout(() => config.count++, 0); return config; }',
          config: '{"count": $seed}',
        );
        addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));
        return runtime;
      }

      Future<void> createFailure(int seed) async {
        await expectLater(
          createOwnedScriptRuntime(
            script:
                'function main(config) { '
                'setTimeout(() => config.count = -1, 0); '
                'throw new Error("creation failure $seed"); }',
            config: '{}',
          ),
          throwsA(
            predicate<Object>(
              (error) => '$error'.contains('creation failure $seed'),
            ),
          ),
        );
      }

      final successful = <Future<ScriptRuntimeStart>>[];
      final failures = <Future<void>>[];
      for (var index = 0; index < 4; index++) {
        successful.add(createSuccess(index * 10));
        failures.add(createFailure(index));
      }
      final runtimes = await Future.wait(successful);
      await Future.wait(failures);
      expect(runtimes.map((runtime) => runtime.handle).toSet(), hasLength(4));

      for (var index = 0; index < runtimes.length; index++) {
        final runtime = runtimes[index];
        expect(decodeJavaScriptTransport(runtime.result), {
          'count': index * 10,
        });
        expect(runtime.timers, hasLength(1));
        expect(runtime.timers.single.index, '0');
        final event = await fireOwnedScriptTimer(
          handle: runtime.handle,
          timerIndex: runtime.timers.single.index,
        );
        expect(decodeJavaScriptTransport(event.result), {
          'count': index * 10 + 1,
        });
        expect(event.errors, isEmpty);
        expect(event.timers, isEmpty);
        await disposeOwnedScriptRuntime(handle: runtime.handle);
      }
    },
  );

  test(
    'isolates initial snapshot traversal failure from another owner',
    () async {
      final survivor = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => config.count = 1, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(survivor.dispose);
      final updated = Completer<String>();
      final snapshots = <String>[];
      final errors = <String>[];
      final snapshotSubscription = survivor.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (!updated.isCompleted) updated.complete(snapshot);
      });
      final errorSubscription = survivor.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      await expectLater(
        JavaScriptRuntimeSession.create(
          script: '''
function main(config) {
  setTimeout(() => config.count = 1000, 0);
  let child = config;
  for (let i = 0; i < 260; i++) {
    child.next = {};
    child = child.next;
  }
  return config;
}
''',
          config: '{}',
        ),
        throwsA(
          predicate<Object>((error) => '$error'.contains('traversal limit')),
        ),
      );
      expect(
        decodeJavaScriptTransport(
          await updated.future.timeout(const Duration(seconds: 2)),
        ),
        {'count': 1},
      );
      await survivor.dispose();
      expect(snapshots, hasLength(1));
      expect(decodeJavaScriptTransport(survivor.snapshot), {'count': 1});
      expect(errors, isEmpty);

      final next = await JavaScriptRuntimeSession.create(
        script: 'function main(config) { config.count = 2; return config; }',
        config: '{}',
      );
      addTearDown(next.dispose);
      expect(next.handle, isNot(survivor.handle));
      expect(decodeJavaScriptTransport(next.snapshot), {'count': 2});
      await next.dispose();
    },
  );

  test(
    'setTimeout has no return value while its callback stays routable',
    () async {
      final runtime = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.returnType = typeof setTimeout(() => { config.fired = true; }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));

      expect(decodeJavaScriptTransport(runtime.result), {
        'returnType': 'undefined',
      });
      expect(runtime.timers, hasLength(1));
      expect(runtime.timers.single.index, '0');

      final event = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: runtime.timers.single.index,
      );
      expect(decodeJavaScriptTransport(event.result), {
        'returnType': 'undefined',
        'fired': true,
      });
      expect(event.timers, isEmpty);
      expect(event.errors, isEmpty);
    },
  );

  test(
    'invokes a strict timer callback without a receiver or forwarded arguments',
    () async {
      final runtime = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  setTimeout(function() {
    'use strict';
    config.receiverIsUndefined = this === undefined;
    config.argumentCount = arguments.length;
    config.fired = true;
  }, 0, 'not forwarded', 42);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));
      expect(decodeJavaScriptTransport(runtime.result), isEmpty);
      expect(runtime.timers, hasLength(1));

      final event = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: runtime.timers.single.index,
      );
      expect(decodeJavaScriptTransport(event.result), {
        'receiverIsUndefined': true,
        'argumentCount': 0,
        'fired': true,
      });
      expect(event.errors, isEmpty);
      expect(event.timers, isEmpty);
    },
  );

  test(
    'recovers timer routing after a temporary sendMessage override throws',
    () async {
      final runtime = await createOwnedScriptRuntime(
        script: """
function main(config) {
  config.failed = 0;
  config.survived = 0;
  config.intercepted = 0;
  const original = globalThis.sendMessage;
  globalThis.sendMessage = function(channel, message) {
    if (channel !== 'SetTimeout') return original(channel, message);
    config.intercepted++;
    config.channel = channel;
    config.index = JSON.parse(message).timeoutIndex;
    throw new Error('temporary route failure');
  };
  config.returnedUndefined = setTimeout(() => config.failed++, 0) === undefined;
  globalThis.sendMessage = original;
  setTimeout(() => config.survived++, 0);
  return config;
}
""",
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));
      final initial = {
        'failed': 0,
        'survived': 0,
        'intercepted': 1,
        'channel': 'SetTimeout',
        'index': '0',
        'returnedUndefined': true,
      };
      expect(decodeJavaScriptTransport(runtime.result), initial);
      expect(runtime.timers, hasLength(1));
      expect(runtime.timers.single.index, '1');

      final failed = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: '0',
      );
      expect(decodeJavaScriptTransport(failed.result), initial);
      expect(failed.errors, isEmpty);
      expect(failed.timers, isEmpty);

      final survived = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: '1',
      );
      expect(decodeJavaScriptTransport(survived.result), {
        ...initial,
        'survived': 1,
      });
      expect(survived.errors, isEmpty);
      expect(survived.timers, isEmpty);
    },
  );

  test('invokes a proxied timer through its apply trap exactly once', () async {
    final runtime = await createOwnedScriptRuntime(
      script: '''
function main(config) {
  config.applies = 0;
  config.calls = 0;
  const target = function() {
    'use strict';
    config.targetReceiverIsUndefined = this === undefined;
    config.calls++;
  };
  const callback = new Proxy(target, {
    apply(fn, receiver, args) {
      config.applies++;
      config.trapReceiverIsUndefined = receiver === undefined;
      config.argumentCount = args.length;
      return Reflect.apply(fn, receiver, args);
    }
  });
  setTimeout(callback, 0, 'not forwarded');
  return config;
}
''',
      config: '{}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));
    expect(decodeJavaScriptTransport(runtime.result), {
      'applies': 0,
      'calls': 0,
    });
    expect(runtime.timers, hasLength(1));

    final event = await fireOwnedScriptTimer(
      handle: runtime.handle,
      timerIndex: runtime.timers.single.index,
    );
    final expected = {
      'applies': 1,
      'calls': 1,
      'trapReceiverIsUndefined': true,
      'argumentCount': 0,
      'targetReceiverIsUndefined': true,
    };
    expect(decodeJavaScriptTransport(event.result), expected);
    expect(event.errors, isEmpty);
    expect(event.timers, isEmpty);

    final duplicate = await fireOwnedScriptTimer(
      handle: runtime.handle,
      timerIndex: runtime.timers.single.index,
    );
    expect(decodeJavaScriptTransport(duplicate.result), expected);
    expect(duplicate.errors, isEmpty);
    expect(duplicate.timers, isEmpty);
  });

  test(
    'isolates a revoked timer proxy and does not retry its failure',
    () async {
      final runtime = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.calls = 0;
  config.survived = false;
  const revocable = Proxy.revocable(() => config.calls++, {});
  setTimeout(revocable.proxy, 0);
  revocable.revoke();
  setTimeout(() => { config.survived = true; }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));
      expect(runtime.timers, hasLength(2));

      final failed = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: runtime.timers.first.index,
      );
      expect(decodeJavaScriptTransport(failed.result), {
        'calls': 0,
        'survived': false,
      });
      expect(failed.errors, hasLength(1));
      expect(failed.errors.single.toLowerCase(), contains('revoked'));
      expect(failed.timers, isEmpty);

      final duplicate = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: runtime.timers.first.index,
      );
      expect(duplicate.result, failed.result);
      expect(duplicate.errors, isEmpty);
      expect(duplicate.timers, isEmpty);

      final survivor = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: runtime.timers.last.index,
      );
      expect(decodeJavaScriptTransport(survivor.result), {
        'calls': 0,
        'survived': true,
      });
      expect(survivor.errors, isEmpty);
      expect(survivor.timers, isEmpty);
    },
  );

  test('rejects stale timer delivery across the bridge after disposal', () async {
    final stale = await createOwnedScriptRuntime(
      script:
          'function main(config) { setTimeout(() => config.count = 1000, 0); return config; }',
      config: '{"count": 0}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: stale.handle));
    expect(stale.timers, hasLength(1));
    await disposeOwnedScriptRuntime(handle: stale.handle);

    final live = await createOwnedScriptRuntime(
      script:
          'function main(config) { setTimeout(() => config.count++, 0); return config; }',
      config: '{"count": 4}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: live.handle));
    expect(live.handle, isNot(stale.handle));
    expect(live.timers, hasLength(1));
    // Timer IDs are owner-local: rejecting the old handle must not route its
    // event to a new owner that happens to use the same callback index.
    expect(live.timers.single.index, stale.timers.single.index);
    await expectLater(
      fireOwnedScriptTimer(
        handle: stale.handle,
        timerIndex: stale.timers.single.index,
      ),
      throwsA(
        predicate<Object>(
          (error) =>
              '$error'.contains('script runtime handle is absent or disposed'),
        ),
      ),
    );
    await disposeOwnedScriptRuntime(handle: stale.handle);

    final event = await fireOwnedScriptTimer(
      handle: live.handle,
      timerIndex: live.timers.single.index,
    );
    expect(decodeJavaScriptTransport(event.result), {'count': 5});
    expect(event.errors, isEmpty);
    expect(event.timers, isEmpty);
    await disposeOwnedScriptRuntime(handle: live.handle);
  });

  test('defers evaluation Promise jobs until the first timer event', () async {
    final runtime = await createOwnedScriptRuntime(
      script: '''
function main(config) {
  config.jobRan = false;
  config.timerRan = false;
  Promise.resolve().then(() => { config.jobRan = true; });
  setTimeout(() => { config.timerRan = true; }, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));

    expect(runtime.timers, hasLength(1));
    expect(decodeJavaScriptTransport(runtime.result), {
      'jobRan': false,
      'timerRan': false,
    });

    final event = await fireOwnedScriptTimer(
      handle: runtime.handle,
      timerIndex: runtime.timers.single.index,
    );
    expect(decodeJavaScriptTransport(event.result), {
      'jobRan': true,
      'timerRan': true,
    });
    expect(event.errors, isEmpty);
    expect(event.timers, isEmpty);
    await disposeOwnedScriptRuntime(handle: runtime.handle);
  });

  test(
    'keeps root Promise results outside the synchronous session snapshot',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  return Promise.resolve().then(() => {
    config.count = 1;
    return config;
  });
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final snapshots = <String>[];
      final errors = <String>[];
      final snapshotSubscription = session.snapshots.listen(snapshots.add);
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), isNull);
      expect(snapshots, isEmpty);
      expect(errors, isEmpty);
      await session.dispose().timeout(const Duration(seconds: 2));
      expect(snapshots, isEmpty);
      expect(errors, isEmpty);

      final next = await JavaScriptRuntimeSession.create(
        script: 'function main(config) { return config; }',
        config: '{"count": 2}',
      );
      addTearDown(next.dispose);
      expect(decodeJavaScriptTransport(next.snapshot), {'count': 2});
      await next.dispose();
    },
  );

  test('does not read a non-enumerable root thenable getter', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.count = 0;
  config.thenReads = 0;
  const result = {config};
  Object.defineProperty(result, 'then', {
    get() {
      config.thenReads++;
      throw new Error('root thenable must not be assimilated');
    }
  });
  setTimeout(() => { config.count = 1; }, 0);
  return result;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final updated = Completer<void>();
    final errors = <String>[];
    final errorSubscription = session.errors.listen(errors.add);
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      final result = decodeJavaScriptTransport(snapshot) as Map;
      final config = result['config'] as Map;
      if (config['count'] == 1 && !updated.isCompleted) updated.complete();
    });
    addTearDown(errorSubscription.cancel);
    addTearDown(snapshotSubscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), {
      'config': {'count': 0, 'thenReads': 0},
    });
    await updated.future.timeout(const Duration(seconds: 2));
    await session.dispose();
    expect(decodeJavaScriptTransport(session.snapshot), {
      'config': {'count': 1, 'thenReads': 0},
    });
    expect(errors, isEmpty);
  });

  test('does not adopt a root Promise after timer-driven resolution', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.count = 0;
  return new Promise(resolve => {
    setTimeout(() => {
      resolve(config);
      setTimeout(() => {
        if (config.count !== 1) throw new Error('root Promise job was not pumped');
      }, 0);
    }, 0);
  }).then(value => {
    value.count = 1;
    return value;
  });
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final snapshots = <String>[];
    final errors = <String>[];
    final completed = Completer<void>();
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      snapshots.add(snapshot);
      if (snapshots.length == 2 && !completed.isCompleted) {
        completed.complete();
      }
    });
    final errorSubscription = session.errors.listen(errors.add);
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), isNull);
    await completed.future.timeout(const Duration(seconds: 2));
    await session.dispose().timeout(const Duration(seconds: 2));
    expect(snapshots.map(decodeJavaScriptTransport), [null, null]);
    expect(decodeJavaScriptTransport(session.snapshot), isNull);
    expect(errors, isEmpty);
    await expectLater(
      fireOwnedScriptTimer(handle: session.handle, timerIndex: '1'),
      throwsA(
        predicate<Object>(
          (error) =>
              '$error'.contains('script runtime handle is absent or disposed'),
        ),
      ),
    );
  });

  test('keeps a recovered root rejection outside timer errors', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.recovered = false;
  return new Promise((resolve, reject) => {
    setTimeout(() => { reject(new Error('root rejection sentinel')); }, 0);
  }).catch(error => {
    if (error.message !== 'root rejection sentinel') throw error;
    config.recovered = true;
    setTimeout(() => {
      if (!config.recovered) throw new Error('root recovery job was not pumped');
    }, 0);
    return config;
  });
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final snapshots = <String>[];
    final errors = <String>[];
    final completed = Completer<void>();
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      snapshots.add(snapshot);
      if (snapshots.length == 2 && !completed.isCompleted) {
        completed.complete();
      }
    });
    final errorSubscription = session.errors.listen(errors.add);
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), isNull);
    await completed.future.timeout(const Duration(seconds: 2));
    await session.dispose().timeout(const Duration(seconds: 2));
    expect(snapshots.map(decodeJavaScriptTransport), [null, null]);
    expect(decodeJavaScriptTransport(session.snapshot), isNull);
    expect(errors, isEmpty);
    await expectLater(
      fireOwnedScriptTimer(handle: session.handle, timerIndex: '1'),
      throwsA(
        predicate<Object>(
          (error) =>
              '$error'.contains('script runtime handle is absent or disposed'),
        ),
      ),
    );
  });

  test(
    'reports callback failure without adopting its resolved root Promise',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.jobRan = false;
  return new Promise(resolve => {
    setTimeout(() => {
      resolve(config);
      throw new Error('root resolving callback sentinel');
    }, 0);
  }).then(value => {
    value.jobRan = true;
    setTimeout(() => {
      if (!value.jobRan) throw new Error('root fulfillment job was not pumped');
    }, 0);
    return value;
  });
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final snapshots = <String>[];
      final errors = <String>[];
      final completed = Completer<void>();
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (snapshots.length == 2 && !completed.isCompleted) {
          completed.complete();
        }
      });
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), isNull);
      await completed.future.timeout(const Duration(seconds: 2));
      await session.dispose().timeout(const Duration(seconds: 2));
      expect(snapshots.map(decodeJavaScriptTransport), [null, null]);
      expect(decodeJavaScriptTransport(session.snapshot), isNull);
      expect(errors, hasLength(1));
      expect(errors.single, contains('root resolving callback sentinel'));
      await expectLater(
        fireOwnedScriptTimer(handle: session.handle, timerIndex: '1'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'script runtime handle is absent or disposed',
            ),
          ),
        ),
      );
    },
  );

  test(
    'collects timer registrations across the FRB request batch boundary',
    () async {
      final runtime = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.fired = 0;
  for (let i = 0; i < 1025; i++) {
    setTimeout(() => { config.fired++; }, 0);
  }
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));

      expect(runtime.timers, hasLength(1025));
      expect(runtime.timers.map((timer) => timer.index).toList(), [
        for (var index = 0; index < 1025; index++) '$index',
      ]);
      expect(decodeJavaScriptTransport(runtime.result), {'fired': 0});

      final lastBatch = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: '1024',
      );
      expect(decodeJavaScriptTransport(lastBatch.result), {'fired': 1});
      expect(lastBatch.errors, isEmpty);
      expect(lastBatch.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: runtime.handle);
    },
  );

  test(
    'bounds bridge timer collection at the runtime registry capacity',
    () async {
      final runtime = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.attempted = 0;
  for (let i = 0; i < 4097; i++) {
    config.attempted++;
    setTimeout(() => { config.fired = (config.fired || 0) + 1; }, 0);
  }
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));

      expect(runtime.timers, hasLength(4096));
      expect(runtime.timers.first.index, '0');
      expect(runtime.timers.last.index, '4095');
      expect(decodeJavaScriptTransport(runtime.result), {'attempted': 4097});

      final event = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: '4095',
      );
      expect(decodeJavaScriptTransport(event.result), {
        'attempted': 4097,
        'fired': 1,
      });
      expect(event.errors, isEmpty);
      expect(event.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: runtime.handle);
    },
  );

  test(
    'reclaims a successful timer slot without reusing its bridge ID',
    () async {
      final runtime = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.fired = 0;
  config.child = 0;
  setTimeout(() => { config.fired++; }, 0);
  setTimeout(() => {
    config.fired++;
    setTimeout(() => { config.child++; }, 0);
  }, 0);
  for (let i = 2; i < 4096; i++) setTimeout(() => {}, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));
      expect(runtime.timers, hasLength(4096));

      final retired = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: '0',
      );
      expect(decodeJavaScriptTransport(retired.result), {
        'fired': 1,
        'child': 0,
      });
      expect(retired.errors, isEmpty);
      expect(retired.timers, isEmpty);

      final parent = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: '1',
      );
      expect(decodeJavaScriptTransport(parent.result), {
        'fired': 2,
        'child': 0,
      });
      expect(parent.errors, isEmpty);
      expect(parent.timers, hasLength(1));
      expect(parent.timers.single.index, '4096');
      expect(parent.timers.single.timeoutMs.toInt(), 0);

      final stale = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: '0',
      );
      expect(stale.result, parent.result);
      expect(stale.errors, isEmpty);
      expect(stale.timers, isEmpty);

      final child = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: '4096',
      );
      expect(decodeJavaScriptTransport(child.result), {'fired': 2, 'child': 1});
      expect(child.errors, isEmpty);
      expect(child.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: runtime.handle);
    },
  );

  test(
    'keeps a running timer slot occupied until its callback returns',
    () async {
      final runtime = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.parent = 0;
  config.child = 0;
  setTimeout(() => {
    config.parent++;
    setTimeout(() => { config.child++; }, 0);
  }, 0);
  setTimeout(() => {
    config.parent++;
    setTimeout(() => { config.child++; }, 0);
  }, 0);
  for (let i = 2; i < 4096; i++) setTimeout(() => {}, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));
      expect(runtime.timers, hasLength(4096));

      final full = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: '0',
      );
      expect(decodeJavaScriptTransport(full.result), {'parent': 1, 'child': 0});
      expect(full.errors, isEmpty);
      expect(full.timers, isEmpty);

      final reclaimed = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: '1',
      );
      expect(decodeJavaScriptTransport(reclaimed.result), {
        'parent': 2,
        'child': 0,
      });
      expect(reclaimed.errors, isEmpty);
      expect(reclaimed.timers, hasLength(1));
      expect(reclaimed.timers.single.index, '4096');
      expect(reclaimed.timers.single.timeoutMs.toInt(), 0);

      final child = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: reclaimed.timers.single.index,
      );
      expect(decodeJavaScriptTransport(child.result), {
        'parent': 2,
        'child': 1,
      });
      expect(child.errors, isEmpty);
      expect(child.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: runtime.handle);
    },
  );

  test('releases a failed timer slot for a later registration', () async {
    final runtime = await createOwnedScriptRuntime(
      script: '''
function main(config) {
  config.failed = 0;
  config.next = 0;
  config.child = 0;
  setTimeout(() => {
    config.failed++;
    throw new Error('failed slot fixture');
  }, 0);
  setTimeout(() => {
    config.next++;
    setTimeout(() => { config.child++; }, 0);
  }, 0);
  for (let i = 2; i < 4096; i++) setTimeout(() => {}, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));
    expect(runtime.timers, hasLength(4096));

    final failed = await fireOwnedScriptTimer(
      handle: runtime.handle,
      timerIndex: '0',
    );
    expect(decodeJavaScriptTransport(failed.result), {
      'failed': 1,
      'next': 0,
      'child': 0,
    });
    expect(failed.errors, hasLength(1));
    expect(failed.errors.single, contains('failed slot fixture'));
    expect(failed.timers, isEmpty);

    final next = await fireOwnedScriptTimer(
      handle: runtime.handle,
      timerIndex: '1',
    );
    expect(decodeJavaScriptTransport(next.result), {
      'failed': 1,
      'next': 1,
      'child': 0,
    });
    expect(next.errors, isEmpty);
    expect(next.timers, hasLength(1));
    expect(next.timers.single.index, '4096');
    expect(next.timers.single.timeoutMs.toInt(), 0);

    final child = await fireOwnedScriptTimer(
      handle: runtime.handle,
      timerIndex: '4096',
    );
    expect(decodeJavaScriptTransport(child.result), {
      'failed': 1,
      'next': 1,
      'child': 1,
    });
    expect(child.errors, isEmpty);
    expect(child.timers, isEmpty);
    await disposeOwnedScriptRuntime(handle: runtime.handle);
  });

  test(
    'collects callback-created timers across the FRB event batch boundary',
    () async {
      final runtime = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.parent = 0;
  config.child = 0;
  setTimeout(() => {
    config.parent++;
    for (let i = 0; i < 1025; i++) {
      setTimeout(() => { config.child++; }, 0);
    }
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));
      expect(runtime.timers.map((timer) => timer.index).toList(), ['0']);
      expect(decodeJavaScriptTransport(runtime.result), {
        'parent': 0,
        'child': 0,
      });

      final parent = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: '0',
      );
      expect(decodeJavaScriptTransport(parent.result), {
        'parent': 1,
        'child': 0,
      });
      expect(parent.errors, isEmpty);
      expect(parent.timers, hasLength(1025));
      expect(parent.timers.map((timer) => timer.index).toList(), [
        for (var index = 1; index <= 1025; index++) '$index',
      ]);
      expect(
        parent.timers.every((timer) => timer.timeoutMs.toInt() == 0),
        isTrue,
      );

      final duplicateParent = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: '0',
      );
      expect(duplicateParent.result, parent.result);
      expect(duplicateParent.timers, isEmpty);
      expect(duplicateParent.errors, isEmpty);

      for (final id in ['1025', '1']) {
        final child = await fireOwnedScriptTimer(
          handle: runtime.handle,
          timerIndex: id,
        );
        expect(decodeJavaScriptTransport(child.result), {
          'parent': 1,
          'child': id == '1025' ? 1 : 2,
        });
        expect(child.timers, isEmpty);
        expect(child.errors, isEmpty);
      }
      await disposeOwnedScriptRuntime(handle: runtime.handle);
    },
  );

  test(
    'ignores an unknown timer event without pumping jobs or consuming a callback',
    () async {
      final runtime = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.jobRan = false;
  config.timerRan = false;
  Promise.resolve().then(() => { config.jobRan = true; });
  setTimeout(() => { config.timerRan = true; }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));

      expect(runtime.timers, hasLength(1));
      final timerIndex = runtime.timers.single.index;
      final ignored = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: 'unknown-$timerIndex',
      );
      expect(decodeJavaScriptTransport(ignored.result), {
        'jobRan': false,
        'timerRan': false,
      });
      expect(ignored.errors, isEmpty);
      expect(ignored.timers, isEmpty);

      final event = await fireOwnedScriptTimer(
        handle: runtime.handle,
        timerIndex: timerIndex,
      );
      expect(decodeJavaScriptTransport(event.result), {
        'jobRan': true,
        'timerRan': true,
      });
      expect(event.errors, isEmpty);
      expect(event.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: runtime.handle);
    },
  );

  test('does not coerce timer index aliases or pump jobs for them', () async {
    final start = await createOwnedScriptRuntime(
      script: '''
function main(config) {
  config.calls = 0;
  config.jobRan = false;
  Promise.resolve().then(() => { config.jobRan = true; });
  setTimeout(() => config.calls++, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
    expect(start.timers, hasLength(1));
    final index = start.timers.single.index;
    expect(index, '0');
    // IDs are strings, not numeric inputs. FRB must preserve distinctions
    // such as embedded NUL, whitespace, numeric notation and Unicode digits.
    final aliases = [
      '',
      '00',
      '+0',
      '-0',
      '0.0',
      '0e0',
      '0x0',
      ' 0',
      '0 ',
      '0\u0000',
      '０',
      '٠',
    ];
    for (final alias in aliases) {
      final ignored = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: alias,
      );
      expect(decodeJavaScriptTransport(ignored.result), {
        'calls': 0,
        'jobRan': false,
      }, reason: 'Unexpected timer lookup for ${alias.codeUnits}');
      expect(ignored.errors, isEmpty);
      expect(ignored.timers, isEmpty);
    }
    final delivered = await fireOwnedScriptTimer(
      handle: start.handle,
      timerIndex: index,
    );
    expect(decodeJavaScriptTransport(delivered.result), {
      'calls': 1,
      'jobRan': true,
    });
    expect(delivered.errors, isEmpty);
    expect(delivered.timers, isEmpty);
    final duplicate = await fireOwnedScriptTimer(
      handle: start.handle,
      timerIndex: index,
    );
    expect(duplicate.result, delivered.result);
    expect(duplicate.errors, isEmpty);
    expect(duplicate.timers, isEmpty);
  });

  test(
    'ignores duplicate timer delivery without consuming another callback',
    () async {
      final start = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  setTimeout(() => config.count += 1, 0);
  setTimeout(() => config.count += 10, 0);
  return config;
}
''',
        config: '{"count": 0}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
      expect(start.timers, hasLength(2));
      expect(start.timers[0].index, isNot(start.timers[1].index));

      Future<ScriptRuntimeEvent> fire(String index) =>
          fireOwnedScriptTimer(handle: start.handle, timerIndex: index);

      final first = await fire(start.timers[0].index);
      expect(decodeJavaScriptTransport(first.result), {'count': 1});
      expect(first.errors, isEmpty);
      expect(first.timers, isEmpty);

      // Successful callbacks are retired. Duplicate delivery returns the current
      // snapshot without rerunning that callback or consuming the second one.
      final duplicate = await fire(start.timers[0].index);
      expect(decodeJavaScriptTransport(duplicate.result), {'count': 1});
      expect(duplicate.errors, isEmpty);
      expect(duplicate.timers, isEmpty);

      final second = await fire(start.timers[1].index);
      expect(decodeJavaScriptTransport(second.result), {'count': 11});
      expect(second.errors, isEmpty);
      expect(second.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: start.handle);
    },
  );

  test(
    'does not retry a failed callback or lose its nested timer on duplicate delivery',
    () async {
      final start = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  setTimeout(() => {
    config.count++;
    setTimeout(() => config.count += 10, 0);
    throw new Error('failed delivery fixture');
  }, 0);
  return config;
}
''',
        config: '{"count": 0}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
      expect(start.timers, hasLength(1));
      final parentIndex = start.timers.single.index;
      Future<ScriptRuntimeEvent> fire(String index) =>
          fireOwnedScriptTimer(handle: start.handle, timerIndex: index);

      final failed = await fire(parentIndex);
      expect(decodeJavaScriptTransport(failed.result), {'count': 1});
      expect(failed.errors, hasLength(1));
      expect(failed.errors.single, contains('failed delivery fixture'));
      expect(failed.timers, hasLength(1));
      final childIndex = failed.timers.single.index;
      expect(childIndex, isNot(parentIndex));

      final duplicate = await fire(parentIndex);
      expect(decodeJavaScriptTransport(duplicate.result), {'count': 1});
      expect(duplicate.errors, isEmpty);
      expect(duplicate.timers, isEmpty);

      final child = await fire(childIndex);
      expect(decodeJavaScriptTransport(child.result), {'count': 11});
      expect(child.errors, isEmpty);
      expect(child.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: start.handle);
    },
  );

  test(
    'pumps Promise jobs and retains pending timers after callback failure',
    () async {
      final start = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.jobRan = false;
  setTimeout(() => {
    config.count++;
    setTimeout(() => config.count += 10, 0);
    Promise.resolve().then(() => {
      config.jobRan = true;
      config.count += 100;
    });
    throw new Error('throw after queueing job');
  }, 0);
  setTimeout(() => config.count += 1000, 0);
  return config;
}
''',
        config: '{"count": 0}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
      expect(start.timers, hasLength(2));

      final failed = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.first.index,
      );
      expect(decodeJavaScriptTransport(failed.result), {
        'count': 101,
        'jobRan': true,
      });
      expect(failed.errors, hasLength(1));
      expect(failed.errors.single, contains('throw after queueing job'));
      expect(failed.timers, hasLength(1));

      final subsequent = <Map<dynamic, dynamic>>[];
      for (final timer in failed.timers) {
        final event = await fireOwnedScriptTimer(
          handle: start.handle,
          timerIndex: timer.index,
        );
        expect(event.errors, isEmpty);
        subsequent.add(decodeJavaScriptTransport(event.result));
      }
      expect(subsequent, hasLength(1));
      expect(subsequent.single['count'], 111);
      expect(subsequent.single['jobRan'], true);
      await disposeOwnedScriptRuntime(handle: start.handle);
    },
  );

  test('rejects early delivery without blocking a ready timer', () async {
    final start = await createOwnedScriptRuntime(
      script: '''
function main(config) {
  setTimeout(() => config.count = 1000, 60000);
  setTimeout(() => config.count++, 0);
  return config;
}
''',
      config: '{"count": 0}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
    expect(start.timers, hasLength(2));
    final delayed = start.timers.singleWhere(
      (timer) => timer.timeoutMs.toInt() == 60000,
    );
    final ready = start.timers.singleWhere(
      (timer) => timer.timeoutMs.toInt() == 0,
    );
    expect(delayed.index, isNot(ready.index));
    Future<ScriptRuntimeEvent> fire(String index) =>
        fireOwnedScriptTimer(handle: start.handle, timerIndex: index);

    Future<void> expectEarlyRejection() => expectLater(
      fire(delayed.index),
      throwsA(
        predicate<Object>(
          (error) => '$error'.contains(
            'timer event arrived before its millisecond deadline',
          ),
        ),
      ),
    );

    expect(decodeJavaScriptTransport(start.result), {'count': 0});
    await expectEarlyRejection();
    final event = await fire(ready.index);
    expect(decodeJavaScriptTransport(event.result), {'count': 1});
    expect(event.errors, isEmpty);
    expect(event.timers, isEmpty);
    await expectEarlyRejection();
    final snapshot = await fire(ready.index);
    expect(decodeJavaScriptTransport(snapshot.result), {'count': 1});
    expect(snapshot.errors, isEmpty);
    expect(snapshot.timers, isEmpty);
    await disposeOwnedScriptRuntime(handle: start.handle);
  });

  test(
    'isolates concurrent early timer rejections from ready delivery',
    () async {
      final start = await createOwnedScriptRuntime(
        script: '''function main(config) {
  setTimeout(() => { config.delayed++; }, 60000);
  setTimeout(() => { config.ready++; }, 0);
  return config;
}''',
        config: '{"delayed": 0, "ready": 0}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
      expect(start.timers, hasLength(2));
      final delayed = start.timers.singleWhere(
        (timer) => timer.timeoutMs.toInt() == 60000,
      );
      final ready = start.timers.singleWhere(
        (timer) => timer.timeoutMs.toInt() == 0,
      );
      Future<void> rejectEarly() => expectLater(
        fireOwnedScriptTimer(handle: start.handle, timerIndex: delayed.index),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'timer event arrived before its millisecond deadline',
            ),
          ),
        ),
      );
      final delivered = <ScriptRuntimeEvent>[];
      Future<void> deliverReady() async {
        delivered.add(
          await fireOwnedScriptTimer(
            handle: start.handle,
            timerIndex: ready.index,
          ),
        );
      }

      // Do not assume FRB worker/mutex ordering. Every ready duplicate must see
      // one retired callback, while rejected future events cannot advance time.
      await Future.wait<void>([
        for (var index = 0; index < 8; index++) ...[
          rejectEarly(),
          deliverReady(),
        ],
      ]).timeout(const Duration(seconds: 5));
      expect(delivered, hasLength(8));
      for (final event in delivered) {
        expect(decodeJavaScriptTransport(event.result), {
          'delayed': 0,
          'ready': 1,
        });
        expect(event.errors, isEmpty);
        expect(event.timers, isEmpty);
      }
      await rejectEarly();
      final finalSnapshot = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: ready.index,
      );
      expect(decodeJavaScriptTransport(finalSnapshot.result), {
        'delayed': 0,
        'ready': 1,
      });
      expect(finalSnapshot.errors, isEmpty);
      expect(finalSnapshot.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: start.handle);
    },
  );

  test(
    'requires exact owner handles for timer delivery and disposal',
    () async {
      final start = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.count = 0;
  config.jobRan = false;
  Promise.resolve().then(() => { config.jobRan = true; });
  setTimeout(() => { config.count++; }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
      expect(start.timers, hasLength(1));
      final aliases = [
        '',
        '0${start.handle}',
        '+${start.handle}',
        ' ${start.handle}',
        '${start.handle} ',
        '${start.handle}.0',
        '${start.handle}\u0000',
        start.handle
            .split('')
            .map((digit) => String.fromCharCode(digit.codeUnitAt(0) + 0xfee0))
            .join(),
      ];
      expect(aliases.toSet(), hasLength(aliases.length));
      expect(aliases, isNot(contains(start.handle)));
      for (final alias in aliases) {
        await expectLater(
          fireOwnedScriptTimer(
            handle: alias,
            timerIndex: start.timers.single.index,
          ),
          throwsA(
            predicate<Object>(
              (error) => '$error'.contains(
                'script runtime handle is absent or disposed',
              ),
            ),
          ),
          reason: 'Unexpected owner lookup for ${alias.codeUnits}',
        );
        await disposeOwnedScriptRuntime(handle: alias);
      }

      final untouched = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: 'unknown-owner-handle-probe',
      );
      expect(decodeJavaScriptTransport(untouched.result), {
        'count': 0,
        'jobRan': false,
      });
      expect(untouched.errors, isEmpty);
      expect(untouched.timers, isEmpty);

      final delivered = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.single.index,
      );
      expect(decodeJavaScriptTransport(delivered.result), {
        'count': 1,
        'jobRan': true,
      });
      expect(delivered.errors, isEmpty);
      expect(delivered.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: start.handle);
    },
  );

  test('requires exact timer IDs without consuming a pending callback', () async {
    final start = await createOwnedScriptRuntime(
      script:
          'function main(config) { setTimeout(() => config.count++, 0); return config; }',
      config: '{"count": 0}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
    expect(start.timers, hasLength(1));
    final index = start.timers.single.index;
    expect(index, '0');

    // IDs are opaque strings across the bridge, not numeric inputs to coerce.
    for (final unknown in ['', '00', '+0', ' 0', '0 ', '0.0', '0\u0000', '１']) {
      final event = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: unknown,
      );
      expect(decodeJavaScriptTransport(event.result), {
        'count': 0,
      }, reason: 'Unexpected delivery for ${unknown.codeUnits}');
      expect(event.errors, isEmpty);
      expect(event.timers, isEmpty);
    }

    final event = await fireOwnedScriptTimer(
      handle: start.handle,
      timerIndex: index,
    );
    expect(decodeJavaScriptTransport(event.result), {'count': 1});
    expect(event.errors, isEmpty);
    expect(event.timers, isEmpty);
    await disposeOwnedScriptRuntime(handle: start.handle);
  });

  test(
    'routes colliding nested timer IDs only to their selected owner',
    () async {
      final left = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  setTimeout(() => {
    config.count++;
    setTimeout(() => config.count += 10, 0);
  }, 0);
  return config;
}
''',
        config: '{"count": 0}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: left.handle));
      final right = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  setTimeout(() => {
    config.count += 2;
    setTimeout(() => config.count += 20, 0);
  }, 0);
  return config;
}
''',
        config: '{"count": 100}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: right.handle));
      expect(left.handle, isNot(right.handle));
      expect(left.timers, hasLength(1));
      expect(right.timers, hasLength(1));
      expect(left.timers.single.index, right.timers.single.index);

      final leftParent = await fireOwnedScriptTimer(
        handle: left.handle,
        timerIndex: left.timers.single.index,
      );
      final rightParent = await fireOwnedScriptTimer(
        handle: right.handle,
        timerIndex: right.timers.single.index,
      );
      expect(decodeJavaScriptTransport(leftParent.result), {'count': 1});
      expect(decodeJavaScriptTransport(rightParent.result), {'count': 102});
      expect(leftParent.timers, hasLength(1));
      expect(rightParent.timers, hasLength(1));
      expect(leftParent.timers.single.index, rightParent.timers.single.index);
      expect(leftParent.timers.single.index, isNot(left.timers.single.index));
      expect(leftParent.errors, isEmpty);
      expect(rightParent.errors, isEmpty);

      final rightChild = await fireOwnedScriptTimer(
        handle: right.handle,
        timerIndex: rightParent.timers.single.index,
      );
      expect(decodeJavaScriptTransport(rightChild.result), {'count': 122});
      expect(rightChild.errors, isEmpty);
      expect(rightChild.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: right.handle);

      final leftChild = await fireOwnedScriptTimer(
        handle: left.handle,
        timerIndex: leftParent.timers.single.index,
      );
      expect(decodeJavaScriptTransport(leftChild.result), {'count': 11});
      expect(leftChild.errors, isEmpty);
      expect(leftChild.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: left.handle);
    },
  );

  test('serializes concurrent timer deliveries for one owner', () async {
    const callbackCount = 8;
    final start = await createOwnedScriptRuntime(
      script:
          '''
function main(config) {
  config.count = 0;
  for (let i = 0; i < $callbackCount; i++) {
    setTimeout(() => config.count++, 0);
  }
  return config;
}
''',
      config: '{}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
    expect(start.timers, hasLength(callbackCount));

    final events = await Future.wait(
      start.timers.map(
        (timer) =>
            fireOwnedScriptTimer(handle: start.handle, timerIndex: timer.index),
      ),
    );
    final observedCounts =
        events
            .map(
              (event) =>
                  decodeJavaScriptTransport(event.result)['count'] as int,
            )
            .toList()
          ..sort();

    expect(observedCounts, List<int>.generate(callbackCount, (i) => i + 1));
    expect(events.every((event) => event.errors.isEmpty), isTrue);
    expect(events.every((event) => event.timers.isEmpty), isTrue);
    final finalState = await fireOwnedScriptTimer(
      handle: start.handle,
      timerIndex: start.timers.first.index,
    );
    expect(decodeJavaScriptTransport(finalState.result), {
      'count': callbackCount,
    });
    expect(finalState.errors, isEmpty);
    expect(finalState.timers, isEmpty);
    await disposeOwnedScriptRuntime(handle: start.handle);
  });

  test('retires a timer once under concurrent duplicate deliveries', () async {
    final start = await createOwnedScriptRuntime(
      script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => config.count++, 0);
  setTimeout(() => config.count += 10, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
    expect(start.timers, hasLength(2));
    expect(start.timers.first.index, isNot(start.timers.last.index));

    final events = await Future.wait(
      List.generate(
        8,
        (_) => fireOwnedScriptTimer(
          handle: start.handle,
          timerIndex: start.timers.first.index,
        ),
      ),
    );
    for (final event in events) {
      expect(decodeJavaScriptTransport(event.result), {'count': 1});
      expect(event.errors, isEmpty);
      expect(event.timers, isEmpty);
    }
    final remaining = await fireOwnedScriptTimer(
      handle: start.handle,
      timerIndex: start.timers.last.index,
    );
    expect(decodeJavaScriptTransport(remaining.result), {'count': 11});
    expect(remaining.errors, isEmpty);
    expect(remaining.timers, isEmpty);
    await disposeOwnedScriptRuntime(handle: start.handle);
  });

  test(
    'reports a throwing timer once under concurrent duplicate deliveries',
    () async {
      final start = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.failed = 0;
  config.survived = 0;
  setTimeout(() => {
    config.failed++;
    throw new Error('concurrent callback failure');
  }, 0);
  setTimeout(() => config.survived++, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
      expect(start.timers, hasLength(2));

      final failures = List.generate(
        8,
        (_) => fireOwnedScriptTimer(
          handle: start.handle,
          timerIndex: start.timers.first.index,
        ),
      );
      final events = await Future.wait(failures);
      expect(
        events.fold<int>(0, (count, event) => count + event.errors.length),
        1,
      );
      expect(
        events.expand((event) => event.errors).single,
        contains('concurrent callback failure'),
      );
      for (final event in events) {
        expect(decodeJavaScriptTransport(event.result), {
          'failed': 1,
          'survived': 0,
        });
        expect(event.timers, isEmpty);
      }

      final survivor = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.last.index,
      );
      expect(decodeJavaScriptTransport(survivor.result), {
        'failed': 1,
        'survived': 1,
      });
      expect(survivor.errors, isEmpty);
      expect(survivor.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: start.handle);
    },
  );

  test(
    'serializes timer delivery racing with disposal across the bridge',
    () async {
      final runtime = await createOwnedScriptRuntime(
        script:
            'function main(config) { setTimeout(() => config.count++, 0); return config; }',
        config: '{"count": 0}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));
      expect(runtime.timers, hasLength(1));

      final counts = <int>[];
      final rejected = <Object>[];
      Future<void> deliver() async {
        try {
          final event = await fireOwnedScriptTimer(
            handle: runtime.handle,
            timerIndex: runtime.timers.single.index,
          );
          expect(event.errors, isEmpty);
          expect(event.timers, isEmpty);
          counts.add(decodeJavaScriptTransport(event.result)['count'] as int);
        } catch (error) {
          rejected.add(error);
        }
      }

      // Attach error handling before submitting disposal. Either mutex order is
      // valid: a completed callback snapshot or the explicit disposed error.
      await Future.wait<void>([
        for (var index = 0; index < 4; index++) deliver(),
        disposeOwnedScriptRuntime(handle: runtime.handle),
        for (var index = 0; index < 4; index++) deliver(),
      ]).timeout(const Duration(seconds: 5));
      expect(counts.length + rejected.length, 8);
      expect(counts, everyElement(1));
      expect(
        rejected.map((error) => '$error'),
        everyElement(contains('script runtime handle is absent or disposed')),
      );
      await expectLater(
        fireOwnedScriptTimer(
          handle: runtime.handle,
          timerIndex: runtime.timers.single.index,
        ),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'script runtime handle is absent or disposed',
            ),
          ),
        ),
      );
      await disposeOwnedScriptRuntime(handle: runtime.handle);
    },
  );

  test(
    'does not retry a callback after concurrent snapshot traversal failures',
    () async {
      final start = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.parent = 0;
  config.child = 0;
  setTimeout(() => {
    config.parent++;
    setTimeout(() => config.child++, 0);
    let nested = {};
    for (let i = 0; i < 260; i++) nested = {child: nested};
    config.nested = nested;
  }, 0);
  setTimeout(() => { delete config.nested; }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
      expect(start.timers, hasLength(2));

      await Future.wait([
        for (var index = 0; index < 8; index++)
          expectLater(
            fireOwnedScriptTimer(
              handle: start.handle,
              timerIndex: start.timers.first.index,
            ),
            throwsA(
              predicate<Object>(
                (error) => '$error'.contains('traversal limit'),
              ),
            ),
          ),
      ]).timeout(const Duration(seconds: 5));

      final recovered = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.last.index,
      );
      expect(decodeJavaScriptTransport(recovered.result), {
        'parent': 1,
        'child': 0,
      });
      expect(recovered.errors, isEmpty);
      expect(recovered.timers, hasLength(1));
      expect(recovered.timers.single.index, '2');
      final child = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: recovered.timers.single.index,
      );
      expect(decodeJavaScriptTransport(child.result), {
        'parent': 1,
        'child': 1,
      });
      expect(child.errors, isEmpty);
      expect(child.timers, isEmpty);
      final duplicate = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.first.index,
      );
      expect(duplicate.result, child.result);
      expect(duplicate.errors, isEmpty);
      expect(duplicate.timers, isEmpty);
    },
  );

  test(
    'isolates a failed timer snapshot and disposal from another owners jobs and nested timers',
    () async {
      final failed = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count++;
    setTimeout(() => config.count += 1000, 0);
    let nested = {};
    for (let i = 0; i < 260; i++) nested = {child: nested};
    config.nested = nested;
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: failed.handle));
      final survivor = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.count = 10;
  config.jobRan = false;
  Promise.resolve().then(() => { config.jobRan = true; });
  setTimeout(() => {
    config.count++;
    setTimeout(() => config.count++, 0);
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: survivor.handle));
      expect(failed.handle, isNot(survivor.handle));
      expect(failed.timers.single.index, survivor.timers.single.index);
      expect(decodeJavaScriptTransport(survivor.result), {
        'count': 10,
        'jobRan': false,
      });

      final survivorEvent = fireOwnedScriptTimer(
        handle: survivor.handle,
        timerIndex: survivor.timers.single.index,
      );
      await Future.wait([
        expectLater(
          fireOwnedScriptTimer(
            handle: failed.handle,
            timerIndex: failed.timers.single.index,
          ),
          throwsA(
            predicate<Object>((error) => '$error'.contains('traversal limit')),
          ),
        ),
        survivorEvent.then((event) {
          expect(decodeJavaScriptTransport(event.result), {
            'count': 11,
            'jobRan': true,
          });
          expect(event.errors, isEmpty);
          expect(event.timers, hasLength(1));
          expect(event.timers.single.index, '1');
        }),
      ]).timeout(const Duration(seconds: 5));

      await disposeOwnedScriptRuntime(handle: failed.handle);
      await expectLater(
        fireOwnedScriptTimer(handle: failed.handle, timerIndex: '1'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'script runtime handle is absent or disposed',
            ),
          ),
        ),
      );
      final child = await fireOwnedScriptTimer(
        handle: survivor.handle,
        timerIndex: (await survivorEvent).timers.single.index,
      );
      expect(decodeJavaScriptTransport(child.result), {
        'count': 12,
        'jobRan': true,
      });
      expect(child.errors, isEmpty);
      expect(child.timers, isEmpty);
    },
  );

  test('serializes bridge timer deliveries racing with owner disposal', () async {
    final start = await createOwnedScriptRuntime(
      script:
          'function main(config) { setTimeout(() => config.count++, 0); return config; }',
      config: '{"count": 0}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
    final survivor = await createOwnedScriptRuntime(
      script:
          'function main(config) { setTimeout(() => config.count++, 0); return config; }',
      config: '{"count": 40}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: survivor.handle));
    expect(start.timers.single.index, survivor.timers.single.index);
    final delivered = <ScriptRuntimeEvent>[];
    final rejected = <Object>[];
    Future<void> deliver() async {
      try {
        delivered.add(
          await fireOwnedScriptTimer(
            handle: start.handle,
            timerIndex: start.timers.single.index,
          ),
        );
      } catch (error) {
        rejected.add(error);
      }
    }

    final operations = <Future<void>>[];
    for (var index = 0; index < 8; index++) {
      operations.add(deliver());
      operations.add(disposeOwnedScriptRuntime(handle: start.handle));
      operations.add(deliver());
    }
    await Future.wait(operations).timeout(const Duration(seconds: 5));
    expect(delivered.length + rejected.length, 16);
    for (final event in delivered) {
      expect(decodeJavaScriptTransport(event.result), {'count': 1});
      expect(event.errors, isEmpty);
      expect(event.timers, isEmpty);
    }
    for (final error in rejected) {
      expect('$error', contains('script runtime handle is absent or disposed'));
    }
    await expectLater(
      fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.single.index,
      ),
      throwsA(
        predicate<Object>(
          (error) =>
              '$error'.contains('script runtime handle is absent or disposed'),
        ),
      ),
    );
    final event = await fireOwnedScriptTimer(
      handle: survivor.handle,
      timerIndex: survivor.timers.single.index,
    );
    expect(decodeJavaScriptTransport(event.result), {'count': 41});
    expect(event.errors, isEmpty);
    expect(event.timers, isEmpty);
  });

  test('joins concurrent disposals and rejects later timer delivery', () async {
    final start = await createOwnedScriptRuntime(
      script:
          'function main(config) { setTimeout(() => config.count++, 0); return config; }',
      config: '{"count": 0}',
    );
    expect(start.timers, hasLength(1));

    await Future.wait(
      List.generate(8, (_) => disposeOwnedScriptRuntime(handle: start.handle)),
    );
    await expectLater(
      fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.single.index,
      ),
      throwsA(
        predicate<Object>(
          (error) =>
              '$error'.contains('script runtime handle is absent or disposed'),
        ),
      ),
    );

    final survivor = await createOwnedScriptRuntime(
      script:
          'function main(config) { setTimeout(() => config.count++, 0); return config; }',
      config: '{"count": 9}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: survivor.handle));
    final event = await fireOwnedScriptTimer(
      handle: survivor.handle,
      timerIndex: survivor.timers.single.index,
    );
    expect(decodeJavaScriptTransport(event.result), {'count': 10});
    expect(event.errors, isEmpty);
    expect(event.timers, isEmpty);
    await disposeOwnedScriptRuntime(handle: survivor.handle);
  });

  test(
    'keeps the original returned root when a timer returns a replacement',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  const result = {count: 1};
  setTimeout(() => {
    config.count = 999;
    result.count = 2;
    return {count: 777};
  }, 0);
  return result;
}
''',
        config: '{"count": 0}',
      );
      addTearDown(session.dispose);
      final updated = Completer<String>();
      final snapshots = <String>[];
      final errors = <String>[];
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (!updated.isCompleted) updated.complete(snapshot);
      });
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
      expect(
        decodeJavaScriptTransport(
          await updated.future.timeout(const Duration(seconds: 2)),
        ),
        {'count': 2},
      );
      await session.dispose();
      expect(snapshots, hasLength(1));
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
      expect(errors, isEmpty);
    },
  );

  test(
    'keeps a scalar root stable across callback mutations and returns',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 1;
  setTimeout(() => {
    config.count = 2;
    setTimeout(() => {
      config.count = 3;
      return {count: 300};
    }, 0);
    return 200;
  }, 0);
  return config.count;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final snapshots = <String>[];
      final errors = <String>[];
      final completed = Completer<void>();
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (snapshots.length == 2 && !completed.isCompleted) {
          completed.complete();
        }
      });
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), 1);
      await completed.future.timeout(const Duration(seconds: 2));
      await session.dispose();
      expect(snapshots.map(decodeJavaScriptTransport).toList(), [1, 1]);
      expect(decodeJavaScriptTransport(session.snapshot), 1);
      expect(errors, isEmpty);
    },
  );

  test('refreshes shared getter values once per timer snapshot', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  let reads = 0;
  let value = 3;
  const shared = {get value() { reads++; return value; }};
  const result = {left: shared, right: shared, get reads() { return reads; }};
  setTimeout(() => { value = 7; }, 0);
  return result;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final initial = decodeJavaScriptTransport(session.snapshot) as Map;
    final updated = Completer<String>();
    final snapshots = <String>[];
    final errors = <String>[];
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      snapshots.add(snapshot);
      if (!updated.isCompleted) updated.complete(snapshot);
    });
    final errorSubscription = session.errors.listen(errors.add);
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    expect(identical(initial['left'], initial['right']), isTrue);
    expect(initial['left']['value'], 3);
    expect(initial['reads'], 1);
    final later =
        decodeJavaScriptTransport(
              await updated.future.timeout(const Duration(seconds: 2)),
            )
            as Map;
    await session.dispose();
    expect(identical(later['left'], later['right']), isTrue);
    expect(later['left']['value'], 7);
    expect(later['reads'], 2);
    expect(identical(initial['left'], later['left']), isFalse);
    expect(initial['left']['value'], 3);
    expect(initial['reads'], 1);
    expect(snapshots, hasLength(1));
    expect(session.snapshot, snapshots.single);
    expect(errors, isEmpty);
  });

  test('schedules timers registered while encoding rooted snapshots', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  let reads = 0;
  let count = 0;
  return {
    get trigger() {
      reads++;
      if (reads <= 2) setTimeout(() => count++, 0);
      return reads;
    },
    get count() { return count; }
  };
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final initial = decodeJavaScriptTransport(session.snapshot);
    final snapshots = <Map<dynamic, dynamic>>[];
    final errors = <String>[];
    final completed = Completer<void>();
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      final decoded = decodeJavaScriptTransport(snapshot) as Map;
      snapshots.add(decoded);
      if (decoded['count'] == 2 && !completed.isCompleted) completed.complete();
    });
    final errorSubscription = session.errors.listen(errors.add);
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    expect(initial, {'trigger': 1, 'count': 0});
    await completed.future.timeout(const Duration(seconds: 2));
    await session.dispose();
    expect(snapshots, [
      {'trigger': 2, 'count': 1},
      {'trigger': 3, 'count': 2},
    ]);
    expect(initial, {'trigger': 1, 'count': 0});
    expect(decodeJavaScriptTransport(session.snapshot), snapshots.last);
    expect(errors, isEmpty);
  });

  test('copies mutated buffers into independent timer snapshots', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  const buffer = new ArrayBuffer(3);
  const bytes = new Uint8Array(buffer);
  bytes.set([0, 128, 255]);
  config.buffer = buffer;
  config.alias = buffer;
  setTimeout(() => bytes.set([255, 0, 128]), 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final initial = decodeJavaScriptTransport(session.snapshot) as Map;
    final updated = Completer<String>();
    final snapshots = <String>[];
    final errors = <String>[];
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      snapshots.add(snapshot);
      if (!updated.isCompleted) updated.complete(snapshot);
    });
    final errorSubscription = session.errors.listen(errors.add);
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    expect(initial['buffer'], isA<Uint8List>());
    expect(initial['buffer'], [0, 128, 255]);
    expect(initial['alias'], [0, 128, 255]);
    final later =
        decodeJavaScriptTransport(
              await updated.future.timeout(const Duration(seconds: 2)),
            )
            as Map;
    await session.dispose();
    expect(later['buffer'], isA<Uint8List>());
    expect(later['buffer'], [255, 0, 128]);
    expect(later['alias'], [255, 0, 128]);
    expect(identical(later['buffer'], later['alias']), isFalse);
    (later['buffer'] as Uint8List)[0] = 42;
    expect(later['alias'], [255, 0, 128]);
    expect(initial['buffer'], [0, 128, 255]);
    expect(initial['alias'], [0, 128, 255]);
    expect(snapshots, hasLength(1));
    expect(session.snapshot, snapshots.single);
    expect(errors, isEmpty);
  });

  test('preserves cyclic aliases in fresh timer snapshots', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  const shared = {count: 0};
  config.left = shared;
  config.right = shared;
  config.self = config;
  shared.owner = config;
  setTimeout(() => shared.count++, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final initial = decodeJavaScriptTransport(session.snapshot) as Map;
    final updated = Completer<String>();
    final snapshots = <String>[];
    final errors = <String>[];
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      snapshots.add(snapshot);
      if (!updated.isCompleted) updated.complete(snapshot);
    });
    final errorSubscription = session.errors.listen(errors.add);
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    expect(identical(initial['self'], initial), isTrue);
    expect(identical(initial['left'], initial['right']), isTrue);
    expect(identical(initial['left']['owner'], initial), isTrue);
    expect(initial['left']['count'], 0);

    final later =
        decodeJavaScriptTransport(
              await updated.future.timeout(const Duration(seconds: 2)),
            )
            as Map;
    await session.dispose();
    expect(identical(later['self'], later), isTrue);
    expect(identical(later['left'], later['right']), isTrue);
    expect(identical(later['left']['owner'], later), isTrue);
    expect(later['left']['count'], 1);
    expect(identical(initial, later), isFalse);
    expect(identical(initial['left'], later['left']), isFalse);
    expect(initial['left']['count'], 0);
    expect(snapshots, hasLength(1));
    expect(session.snapshot, snapshots.single);
    expect(errors, isEmpty);
  });

  test(
    'serializes a timer delay through toJSON before host scheduling',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  config.serializations = 0;
  const delay = {
    toJSON() {
      config.serializations++;
      return 0;
    },
    valueOf() {
      throw new Error('delay must use JSON serialization');
    }
  };
  setTimeout(() => config.count++, delay);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final updated = Completer<String>();
      final snapshots = <String>[];
      final errors = <String>[];
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (!updated.isCompleted) updated.complete(snapshot);
      });
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {
        'count': 0,
        'serializations': 1,
      });
      expect(
        decodeJavaScriptTransport(
          await updated.future.timeout(const Duration(seconds: 2)),
        ),
        {'count': 1, 'serializations': 1},
      );
      await session.dispose();
      expect(snapshots, hasLength(1));
      expect(decodeJavaScriptTransport(session.snapshot), {
        'count': 1,
        'serializations': 1,
      });
      expect(errors, isEmpty);
    },
  );

  test(
    'isolates throwing timer delay serialization from later timers',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  config.serializations = 0;
  const delay = {
    toJSON() {
      config.serializations++;
      throw new Error('delay serialization fixture');
    }
  };
  config.registrationReturnedUndefined =
      setTimeout(() => config.count = 1000, delay) === undefined;
  setTimeout(() => config.count++, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final updated = Completer<String>();
      final snapshots = <String>[];
      final errors = <String>[];
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (!updated.isCompleted) updated.complete(snapshot);
      });
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {
        'count': 0,
        'serializations': 1,
        'registrationReturnedUndefined': true,
      });
      expect(
        decodeJavaScriptTransport(
          await updated.future.timeout(const Duration(seconds: 2)),
        ),
        {
          'count': 1,
          'serializations': 1,
          'registrationReturnedUndefined': true,
        },
      );
      await session.dispose();
      expect(snapshots, hasLength(1));
      expect(session.snapshot, snapshots.single);
      expect(errors, isEmpty);
    },
  );

  test(
    'retains a timer registered reentrantly by delay serialization',
    () async {
      final start = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.outer = 0;
  config.inner = 0;
  config.serializations = 0;
  setTimeout(() => config.outer++, {
    toJSON() {
      config.serializations++;
      setTimeout(() => config.inner++, 0);
      return 0;
    }
  });
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
      expect(decodeJavaScriptTransport(start.result), {
        'outer': 0,
        'inner': 0,
        'serializations': 1,
      });
      expect(start.timers, hasLength(2));
      expect(start.timers.map((timer) => timer.index).toSet(), {'0', '1'});
      expect(
        start.timers.every((timer) => timer.timeoutMs.toInt() == 0),
        isTrue,
      );

      final outer = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: '0',
      );
      expect(decodeJavaScriptTransport(outer.result), {
        'outer': 1,
        'inner': 0,
        'serializations': 1,
      });
      expect(outer.errors, isEmpty);
      expect(outer.timers, isEmpty);

      final inner = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: '1',
      );
      expect(decodeJavaScriptTransport(inner.result), {
        'outer': 1,
        'inner': 1,
        'serializations': 1,
      });
      expect(inner.errors, isEmpty);
      expect(inner.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: start.handle);
    },
  );

  test(
    'preserves a reentrant timer when outer delay serialization throws',
    () async {
      final start = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.outer = 0;
  config.inner = 0;
  config.serializations = 0;
  config.registrationReturnedUndefined = setTimeout(() => config.outer++, {
    toJSON() {
      config.serializations++;
      setTimeout(() => config.inner++, 0);
      throw new Error('outer reentrant serialization fixture');
    }
  }) === undefined;
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
      expect(decodeJavaScriptTransport(start.result), {
        'outer': 0,
        'inner': 0,
        'serializations': 1,
        'registrationReturnedUndefined': true,
      });
      expect(start.timers, hasLength(1));
      expect(start.timers.single.index, '1');
      expect(start.timers.single.timeoutMs.toInt(), 0);

      final failedOuter = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: '0',
      );
      expect(failedOuter.result, start.result);
      expect(failedOuter.errors, isEmpty);
      expect(failedOuter.timers, isEmpty);

      final inner = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.single.index,
      );
      expect(decodeJavaScriptTransport(inner.result), {
        'outer': 0,
        'inner': 1,
        'serializations': 1,
        'registrationReturnedUndefined': true,
      });
      expect(inner.errors, isEmpty);
      expect(inner.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: start.handle);
    },
  );

  test(
    'preserves a reentrant timer when the outer serialized delay is rejected',
    () async {
      final start = await createOwnedScriptRuntime(
        script: '''
function main(config) {
  config.outer = 0;
  config.inner = 0;
  config.serializations = 0;
  config.registrationReturnedUndefined = setTimeout(() => config.outer++, {
    toJSON() {
      config.serializations++;
      setTimeout(() => config.inner++, 0);
      return 0.5;
    }
  }) === undefined;
  return config;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
      expect(decodeJavaScriptTransport(start.result), {
        'outer': 0,
        'inner': 0,
        'serializations': 1,
        'registrationReturnedUndefined': true,
      });
      expect(start.timers, hasLength(1));
      expect(start.timers.single.index, '1');
      expect(start.timers.single.timeoutMs.toInt(), 0);

      final rejectedOuter = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: '0',
      );
      expect(rejectedOuter.result, start.result);
      expect(rejectedOuter.errors, isEmpty);
      expect(rejectedOuter.timers, isEmpty);

      final inner = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.single.index,
      );
      expect(decodeJavaScriptTransport(inner.result), {
        'outer': 0,
        'inner': 1,
        'serializations': 1,
        'registrationReturnedUndefined': true,
      });
      expect(inner.errors, isEmpty);
      expect(inner.timers, isEmpty);
      final duplicate = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.single.index,
      );
      expect(duplicate.result, inner.result);
      expect(duplicate.errors, isEmpty);
      expect(duplicate.timers, isEmpty);
      await disposeOwnedScriptRuntime(handle: start.handle);
    },
  );

  test('transports sparse rooted arrays across nested host timers', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  const result = [config.value];
  setTimeout(() => {
    result.length = 3;
    result[2] = 9;
    setTimeout(() => {
      result.splice(0, 2);
      result.push(11);
    }, 0);
  }, 0);
  return result;
}
''',
      config: '{"value": 4}',
    );
    addTearDown(session.dispose);
    final initial = decodeJavaScriptTransport(session.snapshot);
    final snapshots = <dynamic>[];
    final errors = <String>[];
    final finished = Completer<void>();
    final subscription = session.snapshots.listen((snapshot) {
      snapshots.add(decodeJavaScriptTransport(snapshot));
      if (snapshots.length == 2) finished.complete();
    });
    final errorSubscription = session.errors.listen(errors.add);
    addTearDown(subscription.cancel);
    addTearDown(errorSubscription.cancel);

    expect(initial, [4]);
    await finished.future.timeout(const Duration(seconds: 2));
    await session.dispose();
    expect(snapshots, [
      [4, null, 9],
      [9, 11],
    ]);
    expect(initial, [4]);
    expect(decodeJavaScriptTransport(session.snapshot), [9, 11]);
    expect(errors, isEmpty);
  });

  test('fires a host timer and publishes the updated rooted snapshot', () async {
    final snapshots = <String>[];
    final updated = Completer<void>();
    final session = await JavaScriptRuntimeSession.create(
      script:
          'function main(config) { config.count = 0; setTimeout(() => config.count++, 0); return config; }',
      config: '{}',
    );
    addTearDown(session.dispose);
    final subscription = session.snapshots.listen((snapshot) {
      snapshots.add(snapshot);
      updated.complete();
    });
    addTearDown(subscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
    await updated.future.timeout(const Duration(seconds: 2));
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
    expect(snapshots, hasLength(1));
    await session.dispose();
  });

  test('truncates embedded NULs at the native transport boundary', () async {
    final start = await createOwnedScriptRuntime(
      script: 'function main(config) { return {value: config.value}; }',
      config: '{"value":"before\\u0000after"}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));

    expect(decodeJavaScriptTransport(start.result), {'value': 'before'});
    expect(start.timers, isEmpty);
  });

  test(
    'ignores malformed Unicode after NUL in initial and timer snapshots',
    () async {
      final start = await createOwnedScriptRuntime(
        script: r'''
function main(config) {
  const result = {value: 'before\u0000\ud800'};
  setTimeout(() => { result.value = 'after\u0000\udfff'; }, 0);
  return result;
}
''',
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));

      expect(decodeJavaScriptTransport(start.result), {'value': 'before'});
      final event = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.single.index,
      );
      expect(decodeJavaScriptTransport(event.result), {'value': 'after'});
      expect(event.errors, isEmpty);
      expect(event.timers, isEmpty);
      expect(decodeJavaScriptTransport(start.result), {'value': 'before'});
    },
  );

  test(
    'recovers from malformed Unicode before NUL without replaying the timer',
    () async {
      final start = await createOwnedScriptRuntime(
        script: r"""
function main(config) {
  const result = {value: 'initial', calls: 0};
  setTimeout(() => {
    result.calls++;
    result.value = 'bad\ud800\u0000suffix';
  }, 0);
  setTimeout(() => { result.value = 'recovered'; }, 0);
  return result;
}
""",
        config: '{}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: start.handle));
      expect(start.timers, hasLength(2));
      expect(decodeJavaScriptTransport(start.result), {
        'value': 'initial',
        'calls': 0,
      });
      for (var attempt = 0; attempt < 2; attempt++) {
        await expectLater(
          fireOwnedScriptTimer(
            handle: start.handle,
            timerIndex: start.timers.first.index,
          ),
          throwsA(
            predicate<Object>((error) => '$error'.contains('invalid utf-8')),
          ),
        );
      }
      final recovered = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.last.index,
      );
      expect(decodeJavaScriptTransport(recovered.result), {
        'value': 'recovered',
        'calls': 1,
      });
      expect(recovered.errors, isEmpty);
      expect(recovered.timers, isEmpty);
      final duplicate = await fireOwnedScriptTimer(
        handle: start.handle,
        timerIndex: start.timers.first.index,
      );
      expect(duplicate.result, recovered.result);
      expect(duplicate.errors, isEmpty);
      expect(duplicate.timers, isEmpty);
      expect(decodeJavaScriptTransport(start.result), {
        'value': 'initial',
        'calls': 0,
      });
    },
  );

  test(
    'host session delivers nested timers after malformed snapshot recovery',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: r"""
function main(config) {
  const result = {value: 'initial', calls: 0, nested: false};
  setTimeout(() => {
    result.calls++;
    setTimeout(() => { result.nested = true; }, 0);
    result.value = 'bad\ud800';
  }, 0);
  setTimeout(() => { result.value = 'recovered'; }, 100);
  return result;
}
""",
        config: '{}',
      );
      addTearDown(session.dispose);
      final errors = <String>[];
      final snapshots = <dynamic>[];
      final failed = Completer<void>();
      final recovered = Completer<void>();
      final nested = Completer<void>();
      String? snapshotAtFailure;
      final errorSubscription = session.errors.listen((error) {
        errors.add(error);
        snapshotAtFailure = session.snapshot;
        if (!failed.isCompleted) failed.complete();
      });
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        final decoded = decodeJavaScriptTransport(snapshot);
        snapshots.add(decoded);
        if (decoded['value'] == 'recovered' && !recovered.isCompleted) {
          recovered.complete();
        }
        if (decoded['nested'] == true && !nested.isCompleted) {
          nested.complete();
        }
      });
      addTearDown(errorSubscription.cancel);
      addTearDown(snapshotSubscription.cancel);

      await failed.future.timeout(const Duration(seconds: 2));
      expect(decodeJavaScriptTransport(snapshotAtFailure!), {
        'value': 'initial',
        'calls': 0,
        'nested': false,
      });
      await recovered.future.timeout(const Duration(seconds: 2));
      await nested.future.timeout(const Duration(seconds: 2));
      await session.dispose();
      expect(errors, hasLength(1));
      expect(errors.single, contains('invalid utf-8'));
      expect(snapshots, [
        {'value': 'recovered', 'calls': 1, 'nested': false},
        {'value': 'recovered', 'calls': 1, 'nested': true},
      ]);
      expect(decodeJavaScriptTransport(session.snapshot), {
        'value': 'recovered',
        'calls': 1,
        'nested': true,
      });
    },
  );

  test(
    'disposing after one session snapshot failure preserves another session',
    () async {
      final failed = await JavaScriptRuntimeSession.create(
        script: r"""
function main(config) {
  setTimeout(() => {
    config.count++;
    setTimeout(() => { config.count = 1000; }, 0);
    config.value = 'bad\ud800\u0000suffix';
  }, 100);
  return config;
}
""",
        config: '{"count":0,"value":"initial"}',
      );
      addTearDown(failed.dispose);
      final survivor = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    setTimeout(() => { config.count = 2; }, 0);
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(survivor.dispose);

      final errors = <String>[];
      final snapshots = <String>[];
      final failureDisposed = Completer<void>();
      final errorsClosed = Completer<void>();
      final survivorFinished = Completer<void>();
      final errorSubscription = failed.errors.listen((error) {
        errors.add(error);
        failed.dispose().then(
          (_) => failureDisposed.complete(),
          onError: failureDisposed.completeError,
        );
      }, onDone: errorsClosed.complete);
      final failedSnapshotSubscription = failed.snapshots.listen((_) {});
      final survivorSubscription = survivor.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (decodeJavaScriptTransport(snapshot)['count'] == 2 &&
            !survivorFinished.isCompleted) {
          survivorFinished.complete();
        }
      });
      addTearDown(errorSubscription.cancel);
      addTearDown(failedSnapshotSubscription.cancel);
      addTearDown(survivorSubscription.cancel);

      await Future.wait([
        failureDisposed.future,
        errorsClosed.future,
        survivorFinished.future,
      ]).timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError(
          'Timed out: errors=$errors, snapshots=$snapshots, '
          'failureDisposed=${failureDisposed.isCompleted}, '
          'errorsClosed=${errorsClosed.isCompleted}, '
          'survivorFinished=${survivorFinished.isCompleted}',
        ),
      );
      await survivor.dispose();

      expect(errors, hasLength(1));
      expect(errors.single, contains('invalid utf-8'));
      expect(decodeJavaScriptTransport(failed.snapshot), {
        'count': 0,
        'value': 'initial',
      });
      expect(snapshots.map(decodeJavaScriptTransport).toList(), [
        {'count': 1},
        {'count': 2},
      ]);
      expect(decodeJavaScriptTransport(survivor.snapshot), {'count': 2});
      await expectLater(
        fireOwnedScriptTimer(handle: failed.handle, timerIndex: '1'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'script runtime handle is absent or disposed',
            ),
          ),
        ),
      );
    },
  );

  test(
    'host session preserves its last snapshot across malformed Unicode recovery',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: r"""
function main(config) {
  const result = {value: 'initial', calls: 0};
  setTimeout(() => {
    result.calls++;
    result.value = 'bad\ud800\u0000suffix';
  }, 0);
  setTimeout(() => { result.value = 'recovered'; }, 100);
  return result;
}
""",
        config: '{}',
      );
      addTearDown(session.dispose);
      final initial = session.snapshot;
      final errors = <String>[];
      final snapshots = <String>[];
      final failed = Completer<void>();
      final recovered = Completer<String>();
      String? snapshotAtFailure;
      final errorSubscription = session.errors.listen((error) {
        errors.add(error);
        snapshotAtFailure = session.snapshot;
        if (!failed.isCompleted) failed.complete();
      });
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (!recovered.isCompleted) recovered.complete(snapshot);
      });
      addTearDown(errorSubscription.cancel);
      addTearDown(snapshotSubscription.cancel);

      await failed.future.timeout(const Duration(seconds: 2));
      expect(snapshotAtFailure, initial);
      expect(decodeJavaScriptTransport(initial), {
        'value': 'initial',
        'calls': 0,
      });
      final result = await recovered.future.timeout(const Duration(seconds: 2));
      expect(decodeJavaScriptTransport(result), {
        'value': 'recovered',
        'calls': 1,
      });
      await session.dispose();
      expect(errors, hasLength(1));
      expect(errors.single, contains('invalid utf-8'));
      expect(snapshots, [result]);
      expect(session.snapshot, result);
      await expectLater(
        fireOwnedScriptTimer(handle: session.handle, timerIndex: '0'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'script runtime handle is absent or disposed',
            ),
          ),
        ),
      );
    },
  );

  test(
    'keeps the returned object rooted when it differs from the input',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script:
            'function main(config) { const result = { count: 3, input: config }; setTimeout(() => result.count++, 0); return result; }',
        config: '{"count": 17}',
      );
      addTearDown(session.dispose);
      final updated = Completer<String>();
      final subscription = session.snapshots.listen((snapshot) {
        if (!updated.isCompleted) updated.complete(snapshot);
      });
      addTearDown(subscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {
        'count': 3,
        'input': {'count': 17},
      });
      expect(
        decodeJavaScriptTransport(
          await updated.future.timeout(const Duration(seconds: 2)),
        ),
        {
          'count': 4,
          'input': {'count': 17},
        },
      );
      await session.dispose();
    },
  );

  test(
    'ignores a timer callback return value when publishing snapshots',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count++;
    return { count: 1000, replacement: true };
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final updated = Completer<String>();
      final errors = <String>[];
      final snapshots = <String>[];
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (!updated.isCompleted) updated.complete(snapshot);
      });
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
      expect(
        decodeJavaScriptTransport(
          await updated.future.timeout(const Duration(seconds: 2)),
        ),
        {'count': 1},
      );
      await session.dispose();
      expect(snapshots, hasLength(1));
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
      expect(errors, isEmpty);
    },
  );

  test('does not assimilate a thenable returned by a timer callback', () async {
    final runtime = await createOwnedScriptRuntime(
      script: '''
function main(config) {
  config.calls = 0;
  config.thenReads = 0;
  config.child = 0;
  setTimeout(() => {
    config.calls++;
    setTimeout(() => config.child++, 0);
    return {
      get then() {
        config.thenReads++;
        throw new Error('timer return must not be assimilated');
      }
    };
  }, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(() => disposeOwnedScriptRuntime(handle: runtime.handle));
    expect(runtime.timers, hasLength(1));
    expect(decodeJavaScriptTransport(runtime.result), {
      'calls': 0,
      'thenReads': 0,
      'child': 0,
    });

    final event = await fireOwnedScriptTimer(
      handle: runtime.handle,
      timerIndex: runtime.timers.single.index,
    );
    expect(decodeJavaScriptTransport(event.result), {
      'calls': 1,
      'thenReads': 0,
      'child': 0,
    });
    expect(event.errors, isEmpty);
    expect(event.timers, hasLength(1));
    expect(event.timers.single.index, '1');

    final duplicate = await fireOwnedScriptTimer(
      handle: runtime.handle,
      timerIndex: runtime.timers.single.index,
    );
    expect(duplicate.result, event.result);
    expect(duplicate.errors, isEmpty);
    expect(duplicate.timers, isEmpty);

    final child = await fireOwnedScriptTimer(
      handle: runtime.handle,
      timerIndex: event.timers.single.index,
    );
    expect(decodeJavaScriptTransport(child.result), {
      'calls': 1,
      'thenReads': 0,
      'child': 1,
    });
    expect(child.errors, isEmpty);
    expect(child.timers, isEmpty);
  });

  test('invokes a retained timer object through its call property', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.count = 0;
  const callback = {
    increment: 7,
    call() {
      config.count += this.increment;
      config.argumentCount = arguments.length;
    }
  };
  setTimeout(callback, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final updated = Completer<String>();
    final errors = <String>[];
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      if (!updated.isCompleted) updated.complete(snapshot);
    });
    final errorSubscription = session.errors.listen(errors.add);
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
    expect(
      decodeJavaScriptTransport(
        await updated.future.timeout(const Duration(seconds: 2)),
      ),
      {'count': 7, 'argumentCount': 0},
    );
    await session.dispose();
    expect(errors, isEmpty);
  });

  test(
    'looks up the retained callback call property when the timer fires',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  const callback = {
    increment: 7,
    call() { config.count = 1000; }
  };
  setTimeout(callback, 0);
  callback.call = function() {
    config.count += this.increment;
    config.argumentCount = arguments.length;
  };
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final updated = Completer<String>();
      final snapshots = <String>[];
      final errors = <String>[];
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (!updated.isCompleted) updated.complete(snapshot);
      });
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
      expect(
        decodeJavaScriptTransport(
          await updated.future.timeout(const Duration(seconds: 2)),
        ),
        {'count': 7, 'argumentCount': 0},
      );
      await session.dispose();
      expect(snapshots, hasLength(1));
      expect(decodeJavaScriptTransport(session.snapshot), {
        'count': 7,
        'argumentCount': 0,
      });
      expect(errors, isEmpty);
    },
  );

  test(
    'reports a non-callable retained callback and continues later timers',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  const callback = {
    call() { config.count = 1000; }
  };
  setTimeout(callback, 0);
  callback.call = 3;
  setTimeout(() => { config.count = 2; }, 100);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final callbackError = Completer<String>();
      final laterUpdate = Completer<String>();
      final snapshots = <String>[];
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (decodeJavaScriptTransport(snapshot)['count'] == 2 &&
            !laterUpdate.isCompleted) {
          laterUpdate.complete(snapshot);
        }
      });
      final errorSubscription = session.errors.listen((error) {
        if (!callbackError.isCompleted) callbackError.complete(error);
      });
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(
        await callbackError.future.timeout(const Duration(seconds: 2)),
        contains('not a function'),
      );
      expect(
        decodeJavaScriptTransport(
          await laterUpdate.future.timeout(const Duration(seconds: 2)),
        ),
        {'count': 2},
      );
      await session.dispose();
      expect(snapshots, hasLength(2));
      expect(decodeJavaScriptTransport(snapshots.first), {'count': 0});
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
    },
  );

  test(
    'retains a timer registered by a throwing callback call getter',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  config.lookups = 0;
  const callback = {
    get call() {
      config.lookups++;
      setTimeout(() => { config.count = 1; }, 0);
      throw new Error('call getter boom');
    }
  };
  setTimeout(callback, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final updated = Completer<void>();
      final snapshots = <String>[];
      final errors = <String>[];
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (decodeJavaScriptTransport(snapshot)['count'] == 1 &&
            !updated.isCompleted) {
          updated.complete();
        }
      });
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {
        'count': 0,
        'lookups': 0,
      });
      await updated.future.timeout(const Duration(seconds: 2));
      await session.dispose();
      expect(errors, hasLength(1));
      expect(errors.single, contains('call getter boom'));
      expect(snapshots.map(decodeJavaScriptTransport).toList(), [
        {'count': 0, 'lookups': 1},
        {'count': 1, 'lookups': 1},
      ]);
      expect(decodeJavaScriptTransport(session.snapshot), {
        'count': 1,
        'lookups': 1,
      });
    },
  );

  test(
    'invokes a successful call getter once and delivers its nested timer',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  config.lookups = 0;
  const callback = {
    increment: 7,
    get call() {
      config.lookups++;
      setTimeout(() => { config.count += 10; }, 0);
      return function() {
        config.count += this.increment;
        config.argumentCount = arguments.length;
      };
    }
  };
  setTimeout(callback, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final completed = Completer<void>();
      final snapshots = <String>[];
      final errors = <String>[];
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (decodeJavaScriptTransport(snapshot)['count'] == 17 &&
            !completed.isCompleted) {
          completed.complete();
        }
      });
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {
        'count': 0,
        'lookups': 0,
      });
      await completed.future.timeout(const Duration(seconds: 2));
      await session.dispose();
      expect(snapshots.map(decodeJavaScriptTransport).toList(), [
        {'count': 7, 'lookups': 1, 'argumentCount': 0},
        {'count': 17, 'lookups': 1, 'argumentCount': 0},
      ]);
      expect(session.snapshot, snapshots.last);
      expect(errors, isEmpty);
    },
  );

  test('preserves strict timer receiver and drops extra arguments', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.fired = false;
  const result = setTimeout(function() {
    'use strict';
    config.fired = true;
    config.undefinedReceiver = this === undefined;
    config.argumentCount = arguments.length;
  }, 0, 'not forwarded', 42);
  config.undefinedReturn = result === undefined;
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final updated = Completer<String>();
    final errors = <String>[];
    final snapshots = <String>[];
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      snapshots.add(snapshot);
      if (!updated.isCompleted) updated.complete(snapshot);
    });
    final errorSubscription = session.errors.listen(errors.add);
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), {
      'fired': false,
      'undefinedReturn': true,
    });
    final expected = {
      'fired': true,
      'undefinedReturn': true,
      'undefinedReceiver': true,
      'argumentCount': 0,
    };
    expect(
      decodeJavaScriptTransport(
        await updated.future.timeout(const Duration(seconds: 2)),
      ),
      expected,
    );
    await session.dispose();
    expect(snapshots, hasLength(1));
    expect(decodeJavaScriptTransport(session.snapshot), expected);
    expect(errors, isEmpty);
  });

  test('preserves a bound timer receiver and prebound arguments', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.calls = 0;
  const receiver = { value: 7 };
  const callback = function(first, second) {
    'use strict';
    config.calls++;
    config.boundReceiver = this === receiver;
    config.value = this.value;
    config.arguments = [first, second];
    config.argumentCount = arguments.length;
  }.bind(receiver, 'bound', 42);
  setTimeout(callback, 0, 'not forwarded');
  receiver.value = 9;
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final updated = Completer<String>();
    final snapshots = <String>[];
    final errors = <String>[];
    final subscription = session.snapshots.listen((snapshot) {
      snapshots.add(snapshot);
      if (!updated.isCompleted) updated.complete(snapshot);
    });
    final errorSubscription = session.errors.listen(errors.add);
    addTearDown(subscription.cancel);
    addTearDown(errorSubscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), {'calls': 0});
    final expected = {
      'calls': 1,
      'boundReceiver': true,
      'value': 9,
      'arguments': ['bound', 42],
      'argumentCount': 2,
    };
    expect(
      decodeJavaScriptTransport(
        await updated.future.timeout(const Duration(seconds: 2)),
      ),
      expected,
    );
    await session.dispose();
    expect(snapshots, hasLength(1));
    expect(decodeJavaScriptTransport(session.snapshot), expected);
    expect(errors, isEmpty);
  });

  test(
    'coerces a sloppy timer callback receiver to the global object',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  setTimeout(function() {
    config.globalReceiver = this === globalThis;
    config.argumentCount = arguments.length;
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final updated = Completer<String>();
      final subscription = session.snapshots.listen((snapshot) {
        if (!updated.isCompleted) updated.complete(snapshot);
      });
      addTearDown(subscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), isEmpty);
      expect(
        decodeJavaScriptTransport(
          await updated.future.timeout(const Duration(seconds: 2)),
        ),
        {'globalReceiver': true, 'argumentCount': 0},
      );
      await session.dispose();
    },
  );

  test('preserves undefined receiver for a strict timer callback', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  setTimeout(function() {
    'use strict';
    config.undefinedReceiver = this === undefined;
    config.argumentCount = arguments.length;
  }, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final updated = Completer<String>();
    final subscription = session.snapshots.listen((snapshot) {
      if (!updated.isCompleted) updated.complete(snapshot);
    });
    addTearDown(subscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), isEmpty);
    expect(
      decodeJavaScriptTransport(
        await updated.future.timeout(const Duration(seconds: 2)),
      ),
      {'undefinedReceiver': true, 'argumentCount': 0},
    );
    await session.dispose();
  });

  test(
    'delivers separately registered copies of one retained callback',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  config.calls = 0;
  const callback = {
    increment: 3,
    call() {
      config.count += this.increment;
      config.calls++;
    }
  };
  setTimeout(callback, 0);
  setTimeout(callback, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final snapshots = <String>[];
      final errors = <String>[];
      final completed = Completer<void>();
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (decodeJavaScriptTransport(snapshot)['calls'] == 2 &&
            !completed.isCompleted) {
          completed.complete();
        }
      });
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {
        'count': 0,
        'calls': 0,
      });
      await completed.future.timeout(const Duration(seconds: 2));
      await session.dispose();

      expect(snapshots, hasLength(2));
      expect(decodeJavaScriptTransport(snapshots.last), {
        'count': 6,
        'calls': 2,
      });
      expect(decodeJavaScriptTransport(session.snapshot), {
        'count': 6,
        'calls': 2,
      });
      expect(errors, isEmpty);
    },
  );

  test('routes a negative integer delay as a zero-delay host timer', () async {
    final session = await JavaScriptRuntimeSession.create(
      script:
          'function main(config) { config.count = 0; setTimeout(() => config.count++, -25); return config; }',
      config: '{}',
    );
    addTearDown(session.dispose);
    final updated = Completer<String>();
    final errors = <String>[];
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      if (!updated.isCompleted) updated.complete(snapshot);
    });
    final errorSubscription = session.errors.listen(errors.add);
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
    expect(
      decodeJavaScriptTransport(
        await updated.future.timeout(const Duration(seconds: 2)),
      ),
      {'count': 1},
    );
    await session.dispose();
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
    expect(errors, isEmpty);
  });

  test(
    'a rejected fractional delay does not block a later valid timer',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => config.count += 100, 1.5);
  setTimeout(() => config.count++, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final snapshots = <String>[];
      final completed = Completer<void>();
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (decodeJavaScriptTransport(snapshot)['count'] == 1 &&
            !completed.isCompleted) {
          completed.complete();
        }
      });
      addTearDown(snapshotSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
      await completed.future.timeout(const Duration(seconds: 2));
      await session.dispose();
      expect(snapshots.map(decodeJavaScriptTransport).toList(), [
        {'count': 1},
      ]);
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
    },
  );

  test(
    'routes omitted and null timer delays through the host session',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => config.count++);
  setTimeout(() => config.count++, null);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final completed = Completer<void>();
      final errors = <String>[];
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        if (decodeJavaScriptTransport(snapshot)['count'] == 2 &&
            !completed.isCompleted) {
          completed.complete();
        }
      });
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
      await completed.future.timeout(const Duration(seconds: 2));
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
      await session.dispose();
      expect(errors, isEmpty);
    },
  );

  test(
    'routes JSON-normalized nonfinite timer delays through the host',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  [NaN, Infinity, -Infinity, -0].forEach((delay, index) => {
    setTimeout(() => config.count += 1 << index, delay);
  });
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final counts = <int>[];
      final errors = <String>[];
      final completed = Completer<void>();
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        final count = decodeJavaScriptTransport(snapshot)['count'] as int;
        counts.add(count);
        if (counts.length == 4 && !completed.isCompleted) completed.complete();
      });
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
      await completed.future.timeout(const Duration(seconds: 2));
      await session.dispose();
      // Each callback contributes a distinct bit. Do not prescribe relative
      // ordering of host timers with equal deadlines.
      var previous = 0;
      final contributions = <int>[];
      for (final count in counts) {
        contributions.add(count - previous);
        previous = count;
      }
      expect(contributions, unorderedEquals([1, 2, 4, 8]));
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 15});
      expect(errors, isEmpty);
    },
  );

  test('schedules timers created by a fired timer callback', () async {
    final snapshots = <String>[];
    final updated = Completer<void>();
    final session = await JavaScriptRuntimeSession.create(
      script:
          'function main(config) { config.count = 0; setTimeout(() => { config.count++; setTimeout(() => config.count++, 0); }, 0); return config; }',
      config: '{}',
    );
    addTearDown(session.dispose);
    final subscription = session.snapshots.listen((snapshot) {
      snapshots.add(snapshot);
      if (decodeJavaScriptTransport(snapshot)['count'] == 2 &&
          !updated.isCompleted) {
        updated.complete();
      }
    });
    addTearDown(subscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
    await updated.future.timeout(const Duration(seconds: 2));
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
    expect(snapshots, hasLength(2));
    await session.dispose();
  });

  test(
    'keeps a host session running when one snapshot subscriber cancels',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => config.count++, 0);
  setTimeout(() => config.count++, 10);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final firstSubscriberSnapshots = <String>[];
      final secondSubscriberCounts = <int>[];
      final firstCancelled = Completer<void>();
      final secondFinished = Completer<void>();
      late StreamSubscription<String> firstSubscriber;
      var cancellationRequested = false;
      firstSubscriber = session.snapshots.listen((snapshot) {
        firstSubscriberSnapshots.add(snapshot);
        if (!cancellationRequested) {
          cancellationRequested = true;
          firstSubscriber.cancel().then((_) => firstCancelled.complete());
        }
      });
      final secondSubscriber = session.snapshots.listen((snapshot) {
        final count = decodeJavaScriptTransport(snapshot)['count'] as int;
        secondSubscriberCounts.add(count);
        if (count == 2 && !secondFinished.isCompleted) {
          secondFinished.complete();
        }
      });
      addTearDown(firstSubscriber.cancel);
      addTearDown(secondSubscriber.cancel);

      await firstCancelled.future.timeout(const Duration(seconds: 2));
      await secondFinished.future.timeout(const Duration(seconds: 2));

      expect(firstSubscriberSnapshots, hasLength(1));
      expect(secondSubscriberCounts, [1, 2]);
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
      await session.dispose();
    },
  );

  test(
    'advances without snapshot listeners and does not replay old events',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    setTimeout(() => config.count = 2, 0);
    throw new Error('attach observer after first snapshot');
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final observedCounts = <int>[];
      final errors = <String>[];
      final completed = Completer<void>();
      StreamSubscription<String>? lateSubscriber;
      final errorSubscription = session.errors.listen((error) {
        errors.add(error);
        expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
        lateSubscriber = session.snapshots.listen((snapshot) {
          final count = decodeJavaScriptTransport(snapshot)['count'] as int;
          observedCounts.add(count);
          if (count == 2 && !completed.isCompleted) completed.complete();
        });
      });
      addTearDown(errorSubscription.cancel);
      addTearDown(() async => lateSubscriber?.cancel());

      await completed.future.timeout(const Duration(seconds: 2));
      await session.dispose();
      expect(errors, hasLength(1));
      expect(errors.single, contains('attach observer after first snapshot'));
      expect(observedCounts, [2]);
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
    },
  );

  test('buffers paused observer snapshots without pausing the owner', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    setTimeout(() => config.count = 2, 0);
  }, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final pausedCounts = <int>[];
    final liveCounts = <int>[];
    final liveFinished = Completer<void>();
    final resumedFinished = Completer<void>();
    final paused = session.snapshots.listen((snapshot) {
      final count = decodeJavaScriptTransport(snapshot)['count'] as int;
      pausedCounts.add(count);
      if (count == 2 && !resumedFinished.isCompleted) {
        resumedFinished.complete();
      }
    });
    addTearDown(paused.cancel);
    paused.pause();
    final live = session.snapshots.listen((snapshot) {
      final count = decodeJavaScriptTransport(snapshot)['count'] as int;
      liveCounts.add(count);
      if (count == 2 && !liveFinished.isCompleted) liveFinished.complete();
    });
    addTearDown(live.cancel);

    await liveFinished.future.timeout(const Duration(seconds: 2));
    expect(pausedCounts, isEmpty);
    expect(liveCounts, [1, 2]);
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
    paused.resume();
    await resumedFinished.future.timeout(const Duration(seconds: 2));
    expect(pausedCounts, [1, 2]);
    expect(liveCounts, [1, 2]);
    await session.dispose();
  });

  test(
    'buffers paused error events without blocking timer snapshots',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    setTimeout(() => {
      config.count = 2;
      setTimeout(() => config.count = 3, 0);
      throw new Error('second paused error');
    }, 0);
    throw new Error('first paused error');
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final errors = <String>[];
      final counts = <int>[];
      final finished = Completer<void>();
      final resumed = Completer<void>();
      final errorSubscription = session.errors.listen((error) {
        errors.add(error);
        if (errors.length == 2 && !resumed.isCompleted) resumed.complete();
      });
      addTearDown(errorSubscription.cancel);
      errorSubscription.pause();
      final snapshots = session.snapshots.listen((snapshot) {
        final count = decodeJavaScriptTransport(snapshot)['count'] as int;
        counts.add(count);
        if (count == 3 && !finished.isCompleted) finished.complete();
      });
      addTearDown(snapshots.cancel);

      await finished.future.timeout(const Duration(seconds: 2));
      expect(errors, isEmpty);
      expect(counts, [1, 2, 3]);
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 3});
      errorSubscription.resume();
      await resumed.future.timeout(const Duration(seconds: 2));
      await session.dispose();
      expect(errors, hasLength(2));
      expect(errors[0], contains('first paused error'));
      expect(errors[1], contains('second paused error'));
      expect(counts, [1, 2, 3]);
    },
  );

  test(
    'releases the owner before a paused observer accepts stream closure',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  setTimeout(() => config.count++, 60000);
  return config;
}
''',
        config: '{"count": 0}',
      );
      addTearDown(session.dispose);
      final snapshotDone = Completer<void>();
      final errorsDone = Completer<void>();
      final snapshots = <String>[];
      final errors = <String>[];
      final paused = session.snapshots.listen(
        snapshots.add,
        onDone: snapshotDone.complete,
      );
      addTearDown(paused.cancel);
      paused.pause();
      final errorSubscription = session.errors.listen(
        errors.add,
        onDone: errorsDone.complete,
      );
      addTearDown(errorSubscription.cancel);

      var disposalCompleted = false;
      final disposal = session.dispose().then((_) => disposalCompleted = true);
      expect(
        await session.snapshots.toList().timeout(const Duration(seconds: 2)),
        isEmpty,
      );
      await expectLater(
        fireOwnedScriptTimer(handle: session.handle, timerIndex: '0'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'script runtime handle is absent or disposed',
            ),
          ),
        ),
      );
      expect(disposalCompleted, isFalse);
      expect(snapshotDone.isCompleted, isFalse);
      expect(errorsDone.isCompleted, isFalse);
      paused.resume();
      await disposal.timeout(const Duration(seconds: 2));
      await Future.wait([
        snapshotDone.future,
        errorsDone.future,
      ]).timeout(const Duration(seconds: 2));
      expect(disposalCompleted, isTrue);
      expect(snapshots, isEmpty);
      expect(errors, isEmpty);
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
    },
  );

  test(
    'cancelling a paused error observer unblocks final session teardown',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  setTimeout(() => config.count++, 60000);
  return config;
}
''',
        config: '{"count": 0}',
      );
      addTearDown(session.dispose);
      final errors = <String>[];
      var errorDone = false;
      final paused = session.errors.listen(
        errors.add,
        onDone: () => errorDone = true,
      );
      addTearDown(paused.cancel);
      paused.pause();
      var disposalCompleted = false;
      final disposal = session.dispose().then((_) => disposalCompleted = true);

      expect(
        await session.errors.toList().timeout(const Duration(seconds: 2)),
        isEmpty,
      );
      expect(
        await session.snapshots.toList().timeout(const Duration(seconds: 2)),
        isEmpty,
      );
      expect(disposalCompleted, isFalse);
      expect(errorDone, isFalse);
      await expectLater(
        fireOwnedScriptTimer(handle: session.handle, timerIndex: '0'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'script runtime handle is absent or disposed',
            ),
          ),
        ),
      );
      await paused.cancel();
      await disposal.timeout(const Duration(seconds: 2));
      expect(disposalCompleted, isTrue);
      expect(errorDone, isFalse);
      expect(errors, isEmpty);
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
    },
  );

  test('drains buffered snapshots after native owner disposal', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    setTimeout(() => config.count = 2, 0);
  }, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final bufferedEvents = <Object>[];
    final paused = session.snapshots.listen(
      (snapshot) => bufferedEvents.add(
        decodeJavaScriptTransport(snapshot)['count'] as int,
      ),
      onDone: () => bufferedEvents.add('done'),
    );
    addTearDown(paused.cancel);
    paused.pause();
    final delivered = Completer<void>();
    final live = session.snapshots.listen((snapshot) {
      if (decodeJavaScriptTransport(snapshot)['count'] == 2 &&
          !delivered.isCompleted) {
        delivered.complete();
      }
    });
    addTearDown(live.cancel);
    await delivered.future.timeout(const Duration(seconds: 2));
    expect(bufferedEvents, isEmpty);

    var disposalCompleted = false;
    final disposal = session.dispose().then((_) => disposalCompleted = true);
    // A late subscription observes close without replay, even while the
    // original paused subscription still owns two buffered data events.
    expect(
      await session.snapshots.toList().timeout(const Duration(seconds: 2)),
      isEmpty,
    );
    await expectLater(
      fireOwnedScriptTimer(handle: session.handle, timerIndex: '0'),
      throwsA(
        predicate<Object>(
          (error) =>
              '$error'.contains('script runtime handle is absent or disposed'),
        ),
      ),
    );
    expect(disposalCompleted, isFalse);
    expect(bufferedEvents, isEmpty);
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
    paused.resume();
    await disposal.timeout(const Duration(seconds: 2));
    expect(bufferedEvents, [1, 2, 'done']);
    expect(disposalCompleted, isTrue);
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
  });

  test('drains buffered errors after native owner disposal', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    setTimeout(() => {
      config.count = 2;
      throw new Error('buffered second failure');
    }, 0);
    throw new Error('buffered first failure');
  }, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final bufferedEvents = <String>[];
    final paused = session.errors.listen(
      bufferedEvents.add,
      onDone: () => bufferedEvents.add('done'),
    );
    addTearDown(paused.cancel);
    paused.pause();
    final liveErrors = <String>[];
    final delivered = Completer<void>();
    final live = session.errors.listen((error) {
      liveErrors.add(error);
      if (liveErrors.length == 2 && !delivered.isCompleted) {
        delivered.complete();
      }
    });
    addTearDown(live.cancel);
    await delivered.future.timeout(const Duration(seconds: 2));
    expect(bufferedEvents, isEmpty);
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});

    var disposalCompleted = false;
    final disposal = session.dispose().then((_) => disposalCompleted = true);
    expect(
      await session.errors.toList().timeout(const Duration(seconds: 2)),
      isEmpty,
    );
    await expectLater(
      fireOwnedScriptTimer(handle: session.handle, timerIndex: '0'),
      throwsA(
        predicate<Object>(
          (error) =>
              '$error'.contains('script runtime handle is absent or disposed'),
        ),
      ),
    );
    expect(disposalCompleted, isFalse);
    expect(bufferedEvents, isEmpty);
    paused.resume();
    await disposal.timeout(const Duration(seconds: 2));
    expect(liveErrors[0], contains('buffered first failure'));
    expect(liveErrors[1], contains('buffered second failure'));
    expect(bufferedEvents, [...liveErrors, 'done']);
    expect(disposalCompleted, isTrue);
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
  });

  test('cancels both buffered channels before completing disposal', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    throw new Error('cancel buffered failure');
  }, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final bufferedSnapshots = <String>[];
    final bufferedErrors = <String>[];
    final snapshots = session.snapshots.listen(
      bufferedSnapshots.add,
      onDone: () => bufferedSnapshots.add('done'),
    );
    final errors = session.errors.listen(
      bufferedErrors.add,
      onDone: () => bufferedErrors.add('done'),
    );
    addTearDown(snapshots.cancel);
    addTearDown(errors.cancel);
    snapshots.pause();
    errors.pause();
    final delivered = Completer<String>();
    final live = session.errors.listen((error) {
      if (!delivered.isCompleted) delivered.complete(error);
    });
    addTearDown(live.cancel);
    expect(
      await delivered.future.timeout(const Duration(seconds: 2)),
      contains('cancel buffered failure'),
    );
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});

    var disposalCompleted = false;
    final disposal = session.dispose().then((_) => disposalCompleted = true);
    expect(
      await session.snapshots.toList().timeout(const Duration(seconds: 2)),
      isEmpty,
    );
    await expectLater(
      fireOwnedScriptTimer(handle: session.handle, timerIndex: '0'),
      throwsA(
        predicate<Object>(
          (error) =>
              '$error'.contains('script runtime handle is absent or disposed'),
        ),
      ),
    );
    expect(disposalCompleted, isFalse);
    await snapshots.cancel();
    expect(
      await session.errors.toList().timeout(const Duration(seconds: 2)),
      isEmpty,
    );
    expect(disposalCompleted, isFalse);
    await errors.cancel();
    await disposal.timeout(const Duration(seconds: 2));
    expect(disposalCompleted, isTrue);
    expect(bufferedSnapshots, isEmpty);
    expect(bufferedErrors, isEmpty);
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
  });

  test('joins host disposal callers and closes late subscriptions', () async {
    final session = await JavaScriptRuntimeSession.create(
      script:
          'function main(config) { setTimeout(() => config.count++, 60000); return config; }',
      config: '{"count": 0}',
    );
    addTearDown(session.dispose);
    final snapshots = <String>[];
    final errors = <String>[];
    var snapshotClosures = 0;
    var errorClosures = 0;
    final snapshotSubscription = session.snapshots.listen(
      snapshots.add,
      onDone: () => snapshotClosures++,
    );
    final errorSubscription = session.errors.listen(
      errors.add,
      onDone: () => errorClosures++,
    );
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    final disposal = session.dispose();
    final joined = List.generate(8, (_) => session.dispose());
    for (final future in joined) {
      expect(identical(future, disposal), isTrue);
    }
    await Future.wait([
      disposal,
      ...joined,
    ]).timeout(const Duration(seconds: 2));
    expect(identical(session.dispose(), disposal), isTrue);
    expect(snapshotClosures, 1);
    expect(errorClosures, 1);
    expect(snapshots, isEmpty);
    expect(errors, isEmpty);
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
    expect(
      await session.snapshots.toList().timeout(const Duration(seconds: 2)),
      isEmpty,
    );
    expect(
      await session.errors.toList().timeout(const Duration(seconds: 2)),
      isEmpty,
    );
    await expectLater(
      fireOwnedScriptTimer(handle: session.handle, timerIndex: '0'),
      throwsA(
        predicate<Object>(
          (error) =>
              '$error'.contains('script runtime handle is absent or disposed'),
        ),
      ),
    );
  });

  test('joins reentrant disposal from both stream closure callbacks', () async {
    final session = await JavaScriptRuntimeSession.create(
      script:
          'function main(config) { setTimeout(() => config.count++, 60000); return config; }',
      config: '{"count": 0}',
    );
    addTearDown(session.dispose);
    final closureOrder = <String>[];
    final reentrantDisposals = <Future<void>>[];
    final ownerChecks = <Future<void>>[];
    void onClosed(String channel) {
      closureOrder.add(channel);
      reentrantDisposals.add(session.dispose());
      ownerChecks.add(
        expectLater(
          fireOwnedScriptTimer(handle: session.handle, timerIndex: '0'),
          throwsA(
            predicate<Object>(
              (error) => '$error'.contains(
                'script runtime handle is absent or disposed',
              ),
            ),
          ),
        ),
      );
    }

    final snapshots = <String>[];
    final errors = <String>[];
    final snapshotSubscription = session.snapshots.listen(
      snapshots.add,
      onDone: () => onClosed('snapshots'),
    );
    final errorSubscription = session.errors.listen(
      errors.add,
      onDone: () => onClosed('errors'),
    );
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    final disposal = session.dispose();
    await disposal.timeout(const Duration(seconds: 2));
    await Future.wait(ownerChecks).timeout(const Duration(seconds: 2));
    expect(closureOrder, ['snapshots', 'errors']);
    expect(reentrantDisposals, hasLength(2));
    for (final joined in reentrantDisposals) {
      expect(identical(joined, disposal), isTrue);
    }
    await Future.wait(reentrantDisposals).timeout(const Duration(seconds: 2));
    expect(snapshots, isEmpty);
    expect(errors, isEmpty);
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
  });

  test(
    'dispose cancels pending host timers before releasing the owner',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script:
            'function main(config) { config.count = 0; setTimeout(() => config.count++, 100); return config; }',
        config: '{}',
      );
      var updates = 0;
      final subscription = session.snapshots.listen((_) => updates++);

      await session.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(updates, 0);
      await subscription.cancel();
    },
  );

  test(
    'dispose cancels a zero-delay host timer before its first event turn',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script:
            'function main(config) { config.count = 0; setTimeout(() => config.count++, 0); return config; }',
        config: '{}',
      );
      final snapshots = <String>[];
      final streamClosed = Completer<void>();
      final subscription = session.snapshots.listen(
        snapshots.add,
        onDone: streamClosed.complete,
      );

      await session.dispose();
      await streamClosed.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);

      expect(snapshots, isEmpty);
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
      await expectLater(
        fireOwnedScriptTimer(handle: session.handle, timerIndex: '0'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'script runtime handle is absent or disposed',
            ),
          ),
        ),
      );
      await subscription.cancel();
    },
  );

  test(
    'disposal from a snapshot listener suppresses a queued sibling timer',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => config.count++, 0);
  setTimeout(() => config.count += 10, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final snapshots = <String>[];
      final errors = <String>[];
      final disposalStarted = Completer<void>();
      final snapshotsClosed = Completer<void>();
      final errorsClosed = Completer<void>();
      Future<void>? disposal;
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (!disposalStarted.isCompleted) {
          disposal = session.dispose();
          disposalStarted.complete();
        }
      }, onDone: snapshotsClosed.complete);
      final errorSubscription = session.errors.listen(
        errors.add,
        onDone: errorsClosed.complete,
      );
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      await disposalStarted.future.timeout(const Duration(seconds: 2));
      await disposal!.timeout(const Duration(seconds: 2));
      await Future.wait([
        snapshotsClosed.future,
        errorsClosed.future,
      ]).timeout(const Duration(seconds: 2));

      expect(snapshots, hasLength(1));
      expect(
        decodeJavaScriptTransport(snapshots.single)['count'],
        anyOf(1, 10),
      );
      expect(
        decodeJavaScriptTransport(session.snapshot)['count'],
        anyOf(1, 10),
      );
      expect(errors, isEmpty);
    },
  );

  test(
    'disposes from a snapshot listener before a nested timer fires',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count++;
    setTimeout(() => config.count++, 100);
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final snapshots = <String>[];
      final errors = <String>[];
      final disposalStarted = Completer<void>();
      Future<void>? disposal;
      final snapshotsClosed = Completer<void>();
      final errorsClosed = Completer<void>();
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (!disposalStarted.isCompleted) {
          disposal = session.dispose();
          disposalStarted.complete();
        }
      }, onDone: snapshotsClosed.complete);
      final errorSubscription = session.errors.listen(
        errors.add,
        onDone: errorsClosed.complete,
      );
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      await disposalStarted.future.timeout(const Duration(seconds: 2));
      await disposal!.timeout(const Duration(seconds: 2));
      await Future.wait([
        snapshotsClosed.future,
        errorsClosed.future,
      ]).timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(snapshots, hasLength(1));
      expect(decodeJavaScriptTransport(snapshots.single), {'count': 1});
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
      expect(errors, isEmpty);
    },
  );

  test(
    'disposes from an error listener before a failed callbacks nested timer fires',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    setTimeout(() => config.count = 1000, 100);
    throw new Error('dispose from error');
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final snapshots = <String>[];
      final errors = <String>[];
      final disposalStarted = Completer<void>();
      final snapshotsClosed = Completer<void>();
      final errorsClosed = Completer<void>();
      Future<void>? disposal;
      final snapshotSubscription = session.snapshots.listen(
        snapshots.add,
        onDone: snapshotsClosed.complete,
      );
      final errorSubscription = session.errors.listen((error) {
        errors.add(error);
        if (!disposalStarted.isCompleted) {
          disposal = session.dispose();
          disposalStarted.complete();
        }
      }, onDone: errorsClosed.complete);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
      await disposalStarted.future.timeout(const Duration(seconds: 2));
      await disposal!.timeout(const Duration(seconds: 2));
      await Future.wait([
        snapshotsClosed.future,
        errorsClosed.future,
      ]).timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(errors, hasLength(1));
      expect(errors.single, contains('dispose from error'));
      expect(snapshots, hasLength(1));
      expect(decodeJavaScriptTransport(snapshots.single), {'count': 1});
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
      await session.dispose();
    },
  );

  test(
    'disposing one session closes its streams and preserves another owner',
    () async {
      final disposed = await JavaScriptRuntimeSession.create(
        script:
            'function main(config) { config.count = 0; setTimeout(() => config.count++, 60000); return config; }',
        config: '{}',
      );
      addTearDown(disposed.dispose);
      final survivor = await JavaScriptRuntimeSession.create(
        script:
            'function main(config) { config.count = 10; setTimeout(() => config.count++, 0); return config; }',
        config: '{}',
      );
      addTearDown(survivor.dispose);
      expect(disposed.handle, isNot(survivor.handle));

      final snapshotsClosed = Completer<void>();
      final errorsClosed = Completer<void>();
      final disposedSnapshots = <String>[];
      final disposedErrors = <String>[];
      final snapshotSubscription = disposed.snapshots.listen(
        disposedSnapshots.add,
        onDone: snapshotsClosed.complete,
      );
      final errorSubscription = disposed.errors.listen(
        disposedErrors.add,
        onDone: errorsClosed.complete,
      );
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);
      final updated = Completer<String>();
      final survivorSubscription = survivor.snapshots.listen((snapshot) {
        if (!updated.isCompleted) updated.complete(snapshot);
      });
      addTearDown(survivorSubscription.cancel);

      final disposal = disposed.dispose();
      expect(identical(disposal, disposed.dispose()), isTrue);
      await disposal.timeout(const Duration(seconds: 2));
      await Future.wait([
        snapshotsClosed.future,
        errorsClosed.future,
      ]).timeout(const Duration(seconds: 2));
      expect(disposedSnapshots, isEmpty);
      expect(disposedErrors, isEmpty);
      expect(decodeJavaScriptTransport(disposed.snapshot), {'count': 0});
      expect(
        decodeJavaScriptTransport(
          await updated.future.timeout(const Duration(seconds: 2)),
        ),
        {'count': 11},
      );
      expect(decodeJavaScriptTransport(survivor.snapshot), {'count': 11});
      await disposed.dispose();
    },
  );

  test('forwards timer errors and continues with later timers', () async {
    final session = await JavaScriptRuntimeSession.create(
      script:
          'function main(config) { config.count = 0; setTimeout(() => { throw new Error("timer boom"); }, 0); setTimeout(() => config.count++, 0); return config; }',
      config: '{}',
    );
    addTearDown(session.dispose);

    final error = Completer<String>();
    final updated = Completer<void>();
    final errorSubscription = session.errors.listen((value) {
      if (!error.isCompleted) error.complete(value);
    });
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      if (decodeJavaScriptTransport(snapshot)['count'] == 1 &&
          !updated.isCompleted) {
        updated.complete();
      }
    });
    addTearDown(errorSubscription.cancel);
    addTearDown(snapshotSubscription.cancel);

    expect(
      await error.future.timeout(const Duration(seconds: 2)),
      contains('timer boom'),
    );
    await updated.future.timeout(const Duration(seconds: 2));
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
    await session.dispose();
  });

  test(
    'isolates cancellation of one error subscriber from the owner',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    setTimeout(() => {
      config.count = 2;
      throw new Error('second observer error');
    }, 0);
    throw new Error('first observer error');
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final firstErrors = <String>[];
      final survivorErrors = <String>[];
      final counts = <int>[];
      final cancelled = Completer<void>();
      final completed = Completer<void>();
      late StreamSubscription<String> firstSubscriber;
      firstSubscriber = session.errors.listen((error) {
        firstErrors.add(error);
        firstSubscriber.cancel().then((_) => cancelled.complete());
      });
      final survivor = session.errors.listen((error) {
        survivorErrors.add(error);
        if (survivorErrors.length == 2) completed.complete();
      });
      final snapshots = session.snapshots.listen((snapshot) {
        counts.add(decodeJavaScriptTransport(snapshot)['count'] as int);
      });
      addTearDown(firstSubscriber.cancel);
      addTearDown(survivor.cancel);
      addTearDown(snapshots.cancel);

      await cancelled.future.timeout(const Duration(seconds: 2));
      await completed.future.timeout(const Duration(seconds: 2));
      await session.dispose();

      expect(firstErrors, hasLength(1));
      expect(firstErrors.single, contains('first observer error'));
      expect(survivorErrors, hasLength(2));
      expect(survivorErrors[0], contains('first observer error'));
      expect(survivorErrors[1], contains('second observer error'));
      expect(counts, [1, 2]);
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
    },
  );

  test(
    'does not replay an unobserved timer error to a late subscriber',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    throw new Error('unobserved timer boom');
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);

      final updated = Completer<void>();
      final snapshots = session.snapshots.listen((snapshot) {
        if (decodeJavaScriptTransport(snapshot)['count'] == 1 &&
            !updated.isCompleted) {
          updated.complete();
        }
      });
      addTearDown(snapshots.cancel);

      await updated.future.timeout(const Duration(seconds: 2));
      final errors = <String>[];
      final errorSubscription = session.errors.listen(errors.add);
      addTearDown(errorSubscription.cancel);
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});

      await session.dispose();

      expect(errors, isEmpty);
    },
  );

  test(
    'forwards independent timer errors without dropping later failures',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => { throw new Error('first timer boom'); }, 0);
  setTimeout(() => { throw new Error('second timer boom'); }, 0);
  setTimeout(() => config.count++, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);

      final errors = <String>[];
      final allErrors = Completer<void>();
      final finalSnapshot = Completer<String>();
      final errorSubscription = session.errors.listen((error) {
        errors.add(error);
        if (errors.length == 2 && !allErrors.isCompleted) {
          allErrors.complete();
        }
      });
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        if (decodeJavaScriptTransport(snapshot)['count'] == 1 &&
            !finalSnapshot.isCompleted) {
          finalSnapshot.complete(snapshot);
        }
      });
      addTearDown(errorSubscription.cancel);
      addTearDown(snapshotSubscription.cancel);

      await Future.wait([
        allErrors.future,
        finalSnapshot.future,
      ]).timeout(const Duration(seconds: 2));
      await session.dispose();

      expect(errors, hasLength(2));
      expect(
        errors,
        everyElement(
          anyOf(contains('first timer boom'), contains('second timer boom')),
        ),
      );
      expect(errors.join('\n'), contains('first timer boom'));
      expect(errors.join('\n'), contains('second timer boom'));
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
    },
  );

  test('reports a string callback without evaluating it as source', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.count = 0;
  setTimeout('config.count = 1000', 0);
  setTimeout(() => config.count++, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final errors = <String>[];
    final snapshots = <String>[];
    final failed = Completer<void>();
    final updated = Completer<void>();
    final errorSubscription = session.errors.listen((error) {
      errors.add(error);
      if (!failed.isCompleted) failed.complete();
    });
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      snapshots.add(snapshot);
      if (decodeJavaScriptTransport(snapshot)['count'] == 1 &&
          !updated.isCompleted) {
        updated.complete();
      }
    });
    addTearDown(errorSubscription.cancel);
    addTearDown(snapshotSubscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
    await Future.wait([
      failed.future,
      updated.future,
    ]).timeout(const Duration(seconds: 2));
    await session.dispose();
    expect(errors, hasLength(1));
    expect(errors.single, contains('TypeError'));
    expect(snapshots, isNotEmpty);
    expect(
      snapshots.map((snapshot) => decodeJavaScriptTransport(snapshot)['count']),
      everyElement(anyOf(0, 1)),
    );
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
  });

  test('delivers a timer registered by a throwing snapshot getter', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    Object.defineProperty(config, 'broken', {
      enumerable: true,
      configurable: true,
      get() {
        setTimeout(() => {
          delete config.broken;
          config.count = 2;
        }, 0);
        throw new Error('registration getter failure');
      }
    });
  }, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final snapshots = <dynamic>[];
    final errors = <String>[];
    final completed = Completer<void>();
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      final decoded = decodeJavaScriptTransport(snapshot);
      snapshots.add(decoded);
      if (decoded['count'] == 2 && !completed.isCompleted) {
        completed.complete();
      }
    });
    final errorSubscription = session.errors.listen(errors.add);
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
    await completed.future.timeout(const Duration(seconds: 2));
    await session.dispose();
    expect(snapshots, [
      {'count': 1, 'broken': null},
      {'count': 2},
    ]);
    expect(errors, isEmpty);
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
    await expectLater(
      fireOwnedScriptTimer(handle: session.handle, timerIndex: '1'),
      throwsA(
        predicate<Object>(
          (error) =>
              '$error'.contains('script runtime handle is absent or disposed'),
        ),
      ),
    );
  });

  test(
    'encodes a throwing snapshot getter as null and continues timers',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    Object.defineProperty(config, 'broken', {
      enumerable: true,
      configurable: true,
      get() { throw new Error('snapshot getter boom'); }
    });
  }, 0);
  setTimeout(() => {
    delete config.broken;
    config.count = 2;
  }, 100);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final first = Completer<String>();
      final second = Completer<String>();
      final errors = <String>[];
      final snapshots = <String>[];
      final errorSubscription = session.errors.listen(errors.add);
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        final count = decodeJavaScriptTransport(snapshot)['count'];
        if (count == 1 && !first.isCompleted) first.complete(snapshot);
        if (count == 2 && !second.isCompleted) second.complete(snapshot);
      });
      addTearDown(errorSubscription.cancel);
      addTearDown(snapshotSubscription.cancel);

      expect(
        decodeJavaScriptTransport(
          await first.future.timeout(const Duration(seconds: 2)),
        ),
        {'count': 1, 'broken': null},
      );
      expect(
        decodeJavaScriptTransport(
          await second.future.timeout(const Duration(seconds: 2)),
        ),
        {'count': 2},
      );
      await session.dispose();
      expect(errors, isEmpty);
      expect(snapshots, hasLength(2));
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
    },
  );

  test(
    'delivers retained nested timer requests after snapshot failure recovery',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''function main(config) {
  config.count = 0;
  setTimeout(() => {
    setTimeout(() => config.count += 10, 0);
    let nested = {};
    for (let i = 0; i < 260; i++) nested = {child: nested};
    config.nested = nested;
  }, 0);
  setTimeout(() => {
    delete config.nested;
    config.count = 1;
  }, 100);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final errors = <String>[];
      final snapshots = <dynamic>[];
      final completed = Completer<void>();
      final failed = Completer<void>();
      String? snapshotAtFailure;
      final errorSubscription = session.errors.listen((error) {
        errors.add(error);
        snapshotAtFailure = session.snapshot;
        if (!failed.isCompleted) failed.complete();
      });
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        final decoded = decodeJavaScriptTransport(snapshot);
        snapshots.add(decoded);
        if (decoded['count'] == 11 && !completed.isCompleted) {
          completed.complete();
        }
      });
      addTearDown(errorSubscription.cancel);
      addTearDown(snapshotSubscription.cancel);

      await failed.future.timeout(const Duration(seconds: 2));
      expect(decodeJavaScriptTransport(snapshotAtFailure!), {'count': 0});
      await completed.future.timeout(const Duration(seconds: 2));
      await session.dispose();
      expect(errors, hasLength(1));
      expect(errors.single, contains('traversal limit'));
      expect(snapshots, [
        {'count': 1},
        {'count': 11},
      ]);
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 11});
    },
  );

  test(
    'disposes retained nested timers after a failed callback snapshot',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    setTimeout(() => config.count = 1000, 0);
    let nested = {};
    for (let i = 0; i < 260; i++) nested = {child: nested};
    config.nested = nested;
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final errors = <String>[];
      final snapshots = <String>[];
      final disposed = Completer<void>();
      final snapshotsDone = Completer<void>();
      final errorsDone = Completer<void>();
      final snapshotSubscription = session.snapshots.listen(
        snapshots.add,
        onDone: snapshotsDone.complete,
      );
      final errorSubscription = session.errors.listen((error) {
        errors.add(error);
        session.dispose().then(
          disposed.complete,
          onError: disposed.completeError,
        );
      }, onDone: errorsDone.complete);
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      await disposed.future.timeout(const Duration(seconds: 2));
      await Future.wait([snapshotsDone.future, errorsDone.future]);
      expect(errors, hasLength(1));
      expect(errors.single, contains('traversal limit'));
      expect(snapshots, isEmpty);
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
      await expectLater(
        fireOwnedScriptTimer(handle: session.handle, timerIndex: '1'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'script runtime handle is absent or disposed',
            ),
          ),
        ),
      );

      final survivor = await createOwnedScriptRuntime(
        script: '''function main(config) {
  setTimeout(() => config.count++, 0);
  return config;
}''',
        config: '{"count": 4}',
      );
      addTearDown(() => disposeOwnedScriptRuntime(handle: survivor.handle));
      expect(survivor.handle, isNot(session.handle));
      final event = await fireOwnedScriptTimer(
        handle: survivor.handle,
        timerIndex: survivor.timers.single.index,
      );
      expect(decodeJavaScriptTransport(event.result), {'count': 5});
      expect(event.errors, isEmpty);
      expect(event.timers, isEmpty);
    },
  );

  test('recovers after a timer snapshot exceeds the traversal limit', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    let nested = {};
    for (let i = 0; i < 260; i++) nested = { child: nested };
    config.nested = nested;
  }, 0);
  setTimeout(() => {
    delete config.nested;
    config.count = 1;
  }, 100);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final errors = <String>[];
    final snapshots = <String>[];
    final failed = Completer<void>();
    final recovered = Completer<String>();
    String? snapshotAtFailure;
    final errorSubscription = session.errors.listen((error) {
      snapshotAtFailure = session.snapshot;
      errors.add(error);
      if (!failed.isCompleted) failed.complete();
    });
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      snapshots.add(snapshot);
      if (!recovered.isCompleted) recovered.complete(snapshot);
    });
    addTearDown(errorSubscription.cancel);
    addTearDown(snapshotSubscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
    await failed.future.timeout(const Duration(seconds: 2));
    expect(decodeJavaScriptTransport(snapshotAtFailure!), {'count': 0});
    expect(
      decodeJavaScriptTransport(
        await recovered.future.timeout(const Duration(seconds: 2)),
      ),
      {'count': 1},
    );
    await session.dispose();
    expect(errors, hasLength(1));
    expect(errors.single, contains('traversal limit'));
    expect(snapshots, hasLength(1));
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
  });

  test(
    'delivers a serial zero-delay timer chain through the host session',
    () async {
      const callbacks = 32;
      final session = await JavaScriptRuntimeSession.create(
        script:
            '''
function main(config) {
  config.count = 0;
  function tick() {
    config.count++;
    if (config.count < $callbacks) setTimeout(tick, 0);
  }
  setTimeout(tick, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);

      final observedCounts = <int>[];
      final completed = Completer<void>();
      final subscription = session.snapshots.listen((snapshot) {
        final count = decodeJavaScriptTransport(snapshot)['count'] as int;
        observedCounts.add(count);
        if (count == callbacks && !completed.isCompleted) completed.complete();
      });
      addTearDown(subscription.cancel);

      await completed.future.timeout(const Duration(seconds: 3));
      expect(
        observedCounts,
        List<int>.generate(callbacks, (index) => index + 1),
      );
      expect(decodeJavaScriptTransport(session.snapshot), {'count': callbacks});
      await session.dispose();
    },
  );

  test('delivers a timer registered by a callback Promise job', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    Promise.resolve().then(() => {
      config.count = 1;
      setTimeout(() => { config.count = 2; }, 0);
    });
  }, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final counts = <int>[];
    final errors = <String>[];
    final completed = Completer<void>();
    final errorSubscription = session.errors.listen(errors.add);
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      final count = decodeJavaScriptTransport(snapshot)['count'] as int;
      counts.add(count);
      if (count == 2 && !completed.isCompleted) completed.complete();
    });
    addTearDown(errorSubscription.cancel);
    addTearDown(snapshotSubscription.cancel);

    expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
    await completed.future.timeout(const Duration(seconds: 2));
    await session.dispose();
    expect(counts, [1, 2]);
    expect(errors, isEmpty);
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
  });

  test(
    'delivers a finally registered timer after Promise recovery and callback failure',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count++;
    Promise.resolve().then(() => {
      throw new Error('caught job failure');
    }).catch(() => {
      config.count += 10;
    }).finally(() => {
      setTimeout(() => { config.count += 100; }, 0);
    });
    throw new Error('parent callback failure');
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final counts = <int>[];
      final errors = <String>[];
      final completed = Completer<void>();
      final errorSubscription = session.errors.listen(errors.add);
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        final count = decodeJavaScriptTransport(snapshot)['count'] as int;
        counts.add(count);
        if (count == 111 && !completed.isCompleted) completed.complete();
      });
      addTearDown(errorSubscription.cancel);
      addTearDown(snapshotSubscription.cancel);

      expect(decodeJavaScriptTransport(session.snapshot), {'count': 0});
      await completed.future.timeout(const Duration(seconds: 2));
      await session.dispose();
      expect(counts, [11, 111]);
      expect(errors, hasLength(1));
      expect(errors.single, contains('parent callback failure'));
      expect(errors.single, isNot(contains('caught job failure')));
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 111});
      await expectLater(
        fireOwnedScriptTimer(handle: session.handle, timerIndex: '1'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'script runtime handle is absent or disposed',
            ),
          ),
        ),
      );
    },
  );

  test('isolates a throwing snapshot observer from runtime delivery', () async {
    final session = await JavaScriptRuntimeSession.create(
      script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    setTimeout(() => { config.count = 2; }, 0);
  }, 0);
  return config;
}
''',
      config: '{}',
    );
    addTearDown(session.dispose);
    final observerFailure = StateError('snapshot observer failure');
    final zoneErrors = <Object>[];
    final throwingCounts = <int>[];
    late StreamSubscription<String> throwingSubscription;
    runZonedGuarded(() {
      throwingSubscription = session.snapshots.listen((snapshot) {
        final count = decodeJavaScriptTransport(snapshot)['count'] as int;
        throwingCounts.add(count);
        if (count == 1) throw observerFailure;
      });
    }, (error, stackTrace) => zoneErrors.add(error));
    addTearDown(throwingSubscription.cancel);

    final counts = <int>[];
    final runtimeErrors = <String>[];
    final completed = Completer<void>();
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      final count = decodeJavaScriptTransport(snapshot)['count'] as int;
      counts.add(count);
      if (count == 2 && !completed.isCompleted) completed.complete();
    });
    final errorSubscription = session.errors.listen(runtimeErrors.add);
    addTearDown(snapshotSubscription.cancel);
    addTearDown(errorSubscription.cancel);

    await completed.future.timeout(const Duration(seconds: 2));
    await session.dispose();
    expect(counts, [1, 2]);
    expect(throwingCounts, [1, 2]);
    expect(zoneErrors, hasLength(1));
    expect(zoneErrors.single, same(observerFailure));
    expect(runtimeErrors, isEmpty);
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
    await expectLater(
      fireOwnedScriptTimer(handle: session.handle, timerIndex: '1'),
      throwsA(
        predicate<Object>(
          (error) =>
              '$error'.contains('script runtime handle is absent or disposed'),
        ),
      ),
    );
  });

  test(
    'isolates a throwing error observer from later runtime errors',
    () async {
      final session = await JavaScriptRuntimeSession.create(
        script: '''
function main(config) {
  config.count = 0;
  setTimeout(() => {
    config.count = 1;
    setTimeout(() => {
      config.count = 2;
      throw new Error('second runtime failure');
    }, 0);
    throw new Error('first runtime failure');
  }, 0);
  return config;
}
''',
        config: '{}',
      );
      addTearDown(session.dispose);
      final observerFailure = StateError('error observer failure');
      final zoneErrors = <Object>[];
      final throwingErrors = <String>[];
      late StreamSubscription<String> throwingSubscription;
      runZonedGuarded(() {
        throwingSubscription = session.errors.listen((error) {
          throwingErrors.add(error);
          if (throwingErrors.length == 1) throw observerFailure;
        });
      }, (error, stackTrace) => zoneErrors.add(error));
      addTearDown(throwingSubscription.cancel);

      final counts = <int>[];
      final runtimeErrors = <String>[];
      final completed = Completer<void>();
      final snapshotSubscription = session.snapshots.listen((snapshot) {
        counts.add(decodeJavaScriptTransport(snapshot)['count'] as int);
      });
      final errorSubscription = session.errors.listen((error) {
        runtimeErrors.add(error);
        if (runtimeErrors.length == 2 && !completed.isCompleted) {
          completed.complete();
        }
      });
      addTearDown(snapshotSubscription.cancel);
      addTearDown(errorSubscription.cancel);

      await completed.future.timeout(const Duration(seconds: 2));
      await session.dispose();
      expect(counts, [1, 2]);
      expect(runtimeErrors, hasLength(2));
      expect(runtimeErrors[0], contains('first runtime failure'));
      expect(runtimeErrors[1], contains('second runtime failure'));
      expect(throwingErrors, runtimeErrors);
      expect(zoneErrors, hasLength(1));
      expect(zoneErrors.single, same(observerFailure));
      expect(decodeJavaScriptTransport(session.snapshot), {'count': 2});
      await expectLater(
        fireOwnedScriptTimer(handle: session.handle, timerIndex: '1'),
        throwsA(
          predicate<Object>(
            (error) => '$error'.contains(
              'script runtime handle is absent or disposed',
            ),
          ),
        ),
      );
    },
  );

  test('retains a nested timer when its parent callback throws', () async {
    final session = await JavaScriptRuntimeSession.create(
      script:
          'function main(config) { config.count = 0; setTimeout(() => { setTimeout(() => config.count++, 0); throw new Error("parent timer boom"); }, 0); return config; }',
      config: '{}',
    );
    addTearDown(session.dispose);

    final error = Completer<String>();
    final updated = Completer<void>();
    final errorSubscription = session.errors.listen((value) {
      if (!error.isCompleted) error.complete(value);
    });
    final snapshotSubscription = session.snapshots.listen((snapshot) {
      if (decodeJavaScriptTransport(snapshot)['count'] == 1 &&
          !updated.isCompleted) {
        updated.complete();
      }
    });
    addTearDown(errorSubscription.cancel);
    addTearDown(snapshotSubscription.cancel);

    expect(
      await error.future.timeout(const Duration(seconds: 2)),
      contains('parent timer boom'),
    );
    await updated.future.timeout(const Duration(seconds: 2));
    expect(decodeJavaScriptTransport(session.snapshot), {'count': 1});
    await session.dispose();
  });
}
