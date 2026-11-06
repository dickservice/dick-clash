import 'dart:async';

import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/desktop/model.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/core/method.dart';
import 'package:flutter_test/flutter_test.dart';

class _PendingLogCore extends CoreHandlerInterface {
  final reply = Completer<Object?>();
  final calls = <CoreMethod>[];

  @override
  Future<T?> invokeMethod<T>({
    required CoreMethod method,
    Object? arguments,
    Duration? timeout,
  }) async {
    calls.add(method);
    expect(arguments, isNull);
    return await reply.future as T?;
  }

  @override
  Future<CoreLifecycleResult> start() async => throw UnimplementedError();
  @override
  Future<CoreLifecycleResult> restart() async => throw UnimplementedError();
  @override
  Future<CoreLifecycleResult> stop() async => throw UnimplementedError();
  @override
  Future<CoreLifecycleResult> close() async => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final method in [CoreMethod.startLog, CoreMethod.stopLog]) {
    for (final throughController in [false, true]) {
      final label =
          '${method.name} '
          '${throughController ? 'controller' : 'interface'}';
      Future<void> invoke(_PendingLogCore core) async {
        if (throughController) {
          final controller = CoreController.scoped(core);
          if (method == CoreMethod.startLog) {
            await controller.startLog();
          } else {
            await controller.stopLog();
          }
        } else if (method == CoreMethod.startLog) {
          await core.startLog();
        } else {
          await core.stopLog();
        }
      }

      test('$label waits for typed IPC completion', () async {
        final core = _PendingLogCore();
        var completed = false;
        final pending = invoke(core).then((_) => completed = true);
        await Future<void>.delayed(Duration.zero);
        expect(core.calls, [method]);
        expect(completed, isFalse);
        core.reply.complete(true);
        await pending;
        expect(completed, isTrue);
      });

      test('$label propagates typed IPC errors to its caller', () async {
        final core = _PendingLogCore();
        final pending = invoke(core);
        final assertion = expectLater(
          pending,
          throwsA(
            isA<CoreMethodException>().having(
              (error) => error.code,
              'code',
              'internal_error',
            ),
          ),
        );
        core.reply.completeError(
          const CoreMethodException(
            code: 'internal_error',
            message: 'logging failed',
          ),
        );
        await assertion;
      });

      test('$label tolerates an unanswered bounded call', () async {
        final core = _PendingLogCore();
        final pending = invoke(core);
        core.reply.complete(null);
        await pending;
        expect(core.calls, [method]);
      });
    }
  }
}
