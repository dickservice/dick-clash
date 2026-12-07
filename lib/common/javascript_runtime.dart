import 'dart:async';

import 'package:rust_api/rust_api.dart';

class JavaScriptRuntimeSession {
  final String handle;
  final Map<String, Timer> _timers = {};
  final StreamController<String> _snapshots = StreamController.broadcast();
  final StreamController<String> _errors = StreamController.broadcast();
  Future<void> _pending = Future<void>.value();
  Future<void>? _disposeFuture;
  late String _snapshot;
  bool _disposed = false;

  JavaScriptRuntimeSession._(ScriptRuntimeStart start) : handle = start.handle {
    _snapshot = start.result;
    _schedule(start.timers);
  }

  static Future<JavaScriptRuntimeSession> create({
    required String script,
    required String config,
  }) async {
    final start = await createOwnedScriptRuntime(
      script: script,
      config: config,
    );
    return JavaScriptRuntimeSession._(start);
  }

  String get snapshot => _snapshot;
  Stream<String> get snapshots => _snapshots.stream;
  Stream<String> get errors => _errors.stream;

  Future<void> dispose() {
    return _disposeFuture ??= _dispose();
  }

  Future<void> _dispose() async {
    _disposed = true;
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    try {
      await _pending;
    } finally {
      try {
        await disposeOwnedScriptRuntime(handle: handle);
      } finally {
        await _snapshots.close();
        await _errors.close();
      }
    }
  }

  void _schedule(List<ScriptTimer> timers) {
    if (_disposed) return;
    for (final timer in timers) {
      final timeoutMs = timer.timeoutMs.toInt();
      if (timeoutMs < 0) {
        _errors.add('script runtime returned a negative timer delay');
        unawaited(dispose());
        return;
      }
      _timers[timer.index] = Timer(Duration(milliseconds: timeoutMs), () {
        _timers.remove(timer.index);
        _pending = _pending.then((_) => _fire(timer.index)).catchError((
          Object error,
          StackTrace stackTrace,
        ) {
          if (!_errors.isClosed) _errors.add('$error\n$stackTrace');
        });
      });
    }
  }

  Future<void> _fire(String timerIndex) async {
    if (_disposed) return;
    final event = await fireOwnedScriptTimer(
      handle: handle,
      timerIndex: timerIndex,
    );
    if (_disposed) return;
    _snapshot = event.result;
    _snapshots.add(_snapshot);
    for (final error in event.errors) {
      _errors.add(error);
    }
    _schedule(event.timers);
  }
}
