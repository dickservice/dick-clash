import 'dart:convert';
import 'dart:typed_data';

/// Snapshot of the original bridge's mutable JSError fields.
class JavaScriptError {
  String message;
  String stack;

  JavaScriptError(this.message, [String? stack])
    : stack = stack ?? StackTrace.current.toString();

  @override
  String toString() => stack.isEmpty ? message : '$message\n$stack';
}

/// Decodes the private native bridge's versioned, fully tagged graph or tree.
/// Callers must select this protocol explicitly, not inspect user map keys.
dynamic decodeJavaScriptTransport(String source) {
  if (source.length > 64 * 1024 * 1024) {
    throw const FormatException('JavaScript transport size limit exceeded');
  }
  final envelope = json.decode(source);
  if (envelope is! List ||
      envelope.length != 3 ||
      envelope[0] != 'flclash-js' ||
      envelope[1] is! int ||
      envelope[1] != 1) {
    throw const FormatException('Invalid JavaScript transport envelope');
  }
  var remaining = 100000;
  final containers = <int, dynamic>{};
  Never invalid() =>
      throw const FormatException('Invalid JavaScript transport node');
  dynamic node(dynamic value, int depth) {
    if (--remaining < 0 || depth >= 256) {
      throw const FormatException(
        'JavaScript transport traversal limit exceeded',
      );
    }
    if (value is! List || value.isEmpty || value[0] is! String) invalid();
    final tag = value[0];
    if (tag == 'null') {
      if (value.length != 1) invalid();
      return null;
    }
    if (value.length != 2) invalid();
    final payload = value[1];
    switch (tag) {
      case 'ref':
        if (payload is! int || !containers.containsKey(payload)) invalid();
        return containers[payload];
      case 'list-def':
      case 'map-def':
        if (payload is! List || payload.length != 2) invalid();
        final id = payload[0];
        final children = payload[1];
        if (id is! int ||
            id < 0 ||
            id >= 100000 ||
            containers.containsKey(id) ||
            children is! List ||
            children.length > remaining) {
          invalid();
        }
        if (tag == 'list-def') {
          final result = <dynamic>[];
          containers[id] = result;
          for (final item in children) {
            result.add(node(item, depth + 1));
          }
          return result;
        }
        final result = <dynamic, dynamic>{};
        containers[id] = result;
        for (final entry in children) {
          if (entry is! List ||
              entry.length != 2 ||
              (entry[0] is! String && entry[0] != null)) {
            invalid();
          }
          result[entry[0]] = node(entry[1], depth + 1);
        }
        return result;
      case 'error':
        if (payload is! List ||
            payload.length != 2 ||
            payload[0] is! String ||
            (payload[1] != null && payload[1] is! String)) {
          invalid();
        }
        return JavaScriptError(payload[0] as String, payload[1] as String?);
      case 'bool':
        if (payload is! bool) invalid();
        return payload;
      case 'int':
        if (payload is! int || payload < -2147483648 || payload > 2147483647) {
          invalid();
        }
        return payload;
      case 'float':
        if (payload is! String) invalid();
        if (payload == 'NaN') return double.nan;
        if (payload == 'inf') return double.infinity;
        if (payload == '-inf') return double.negativeInfinity;
        if (!RegExp(
          r'^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:e[+-]?[0-9]+)?$',
        ).hasMatch(payload)) {
          invalid();
        }
        final number = double.tryParse(payload);
        if (number == null || !number.isFinite) invalid();
        return number;
      case 'string':
        if (payload is! String) invalid();
        return payload;
      case 'bytes':
        if (payload is! String ||
            payload.length > 32 * 1024 * 1024 ||
            payload.length.isOdd ||
            !RegExp(r'^[0-9a-f]*$').hasMatch(payload)) {
          invalid();
        }
        final bytes = Uint8List(payload.length ~/ 2);
        for (var i = 0; i < bytes.length; i++) {
          bytes[i] = int.parse(payload.substring(i * 2, i * 2 + 2), radix: 16);
        }
        return bytes;
      case 'list':
        if (payload is! List || payload.length > remaining) invalid();
        return [for (final item in payload) node(item, depth + 1)];
      case 'map':
        if (payload is! List || payload.length > remaining) invalid();
        final result = <dynamic, dynamic>{};
        for (final entry in payload) {
          if (entry is! List ||
              entry.length != 2 ||
              (entry[0] is! String && entry[0] != null)) {
            invalid();
          }
          // NUL-truncated native keys and null-converted Symbol/private keys
          // can collide; later keys win.
          result[entry[0]] = node(entry[1], depth + 1);
        }
        return result;
      default:
        invalid();
    }
  }

  return node(envelope[2], 0);
}
