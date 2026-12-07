import 'dart:async';

import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/desktop/model.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/core/spill.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class _PendingLogCore extends CoreHandlerInterface {
  final reply = Completer<Object?>();
  final calls = <CoreMethod>[];

  @override
  Future<Object?> invokeMethod({
    required CoreMethod method,
    Object? arguments,
    Duration? timeout,
    CoreResultModel? model,
  }) async {
    calls.add(method);
    expect(arguments, isNull);
    return reply.future;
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

  for (final method in [CoreMethod.logStart, CoreMethod.logStop]) {
    for (final throughController in [false, true]) {
      final label =
          '${method.name} '
          '${throughController ? 'controller' : 'interface'}';
      Future<void> invoke(_PendingLogCore core) async {
        if (throughController) {
          final controller = CoreController.scoped(core);
          if (method == CoreMethod.logStart) {
            await controller.startLog();
          } else {
            await controller.stopLog();
          }
        } else if (method == CoreMethod.logStart) {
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

      test('$label logs typed IPC errors without surfacing them', () async {
        final core = _PendingLogCore();
        final messages = <String>[];
        final previousDebugPrint = debugPrint;
        debugPrint = (String? message, {int? wrapWidth}) {
          if (message != null) messages.add(message);
        };
        addTearDown(() => debugPrint = previousDebugPrint);
        final pending = invoke(core);
        core.reply.completeError(
          const CoreMethodException(
            code: 'internal_error',
            message: 'logging failed',
          ),
        );
        await pending;
        expect(core.calls, [method]);
        expect(
          messages,
          contains(
            '[APP] ${method.wireName} failed: '
            'CoreMethodException(internal_error, logging failed, null)',
          ),
        );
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
