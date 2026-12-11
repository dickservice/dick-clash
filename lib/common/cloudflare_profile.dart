import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fl_clash/common/exception.dart';
import 'package:fl_clash/common/yaml_writer.dart';
import 'package:yaml/yaml.dart';

final _profileWrites = <int, Future<void>>{};

String cloudflareEndpointKey(int profileId) => 'cf_endpoint_$profileId';

Future<T> withCloudflareProfileWrite<T>(
  int profileId,
  Future<T> Function() operation,
) async {
  final previous = _profileWrites[profileId] ?? Future<void>.value();
  final done = Completer<void>();
  _profileWrites[profileId] = done.future;
  await previous;
  try {
    return await operation();
  } finally {
    done.complete();
    if (identical(_profileWrites[profileId], done.future)) {
      final removed = _profileWrites.remove(profileId);
      assert(identical(removed, done.future));
    }
  }
}

Uint8List overrideCloudflareEndpoint(Uint8List bytes, String endpoint) {
  final config = loadYaml(utf8.decode(bytes));
  if (config is! Map || config['proxies'] is! List) {
    throw const MessageException('配置中没有可覆盖的看片王节点');
  }
  var matched = 0;
  final proxies = (config['proxies'] as List).map((proxy) {
    if (proxy is! Map ||
        !(proxy['name']?.toString().contains('看片王') ?? false)) {
      return proxy;
    }
    matched++;
    return {...proxy, 'server': endpoint};
  }).toList();
  if (matched == 0) throw const MessageException('配置中没有可覆盖的看片王节点');
  return Uint8List.fromList(
    utf8.encode(writeYaml({...config, 'proxies': proxies})),
  );
}
