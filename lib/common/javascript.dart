import 'dart:convert';

import 'package:fl_clash/common/exception.dart';
import 'package:flutter/foundation.dart';
import 'package:rust_api/rust_api.dart';

import 'javascript_transport.dart';

typedef ScriptEvaluator =
    Future<String> Function({required String script, required String config});

@visibleForTesting
ScriptEvaluator scriptEvaluator = _nativeScriptEvaluator;

Future<String> _nativeScriptEvaluator({
  required String script,
  required String config,
}) => evaluateScript(script: script, config: config);

Future<Map<String, dynamic>> handleEvaluate(
  String scriptContent,
  Map<String, dynamic> config,
) async {
  if (config['proxy-providers'] == null) {
    config['proxy-providers'] = {};
  }
  final String result;
  final evaluator = scriptEvaluator;
  try {
    result = await evaluator(
      script: scriptContent,
      config: json.encode(config),
    );
  } catch (e) {
    throw MessageException(e.toString());
  }
  // Select the owned native protocol by adapter identity, never user keys.
  final decoded = identical(evaluator, _nativeScriptEvaluator)
      ? decodeJavaScriptTransport(result)
      : json.decode(result);
  if (decoded is! Map) {
    throw const MessageException(
      'script did not return a configuration object',
    );
  }
  return Map<String, dynamic>.from(decoded);
}
