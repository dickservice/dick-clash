import 'package:fl_clash/core/desktop/model.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/core/spill.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:test/test.dart';

class _SilentCore extends CoreHandlerInterface {
  final invoked = <CoreMethod>[];
  final argumentsSeen = <Object?>[];

  @override
  Future<Object?> invokeMethod({
    required CoreMethod method,
    Object? arguments,
    Duration? timeout,
    CoreResultModel? model,
  }) async {
    invoked.add(method);
    argumentsSeen.add(arguments);
    throw const CoreMethodException(
      code: 'no_response',
      message: 'Core did not answer',
    );
  }

  @override
  Future<CoreLifecycleResult> start() async => _unused;

  @override
  Future<CoreLifecycleResult> restart() async => _unused;

  @override
  Future<CoreLifecycleResult> stop() async => _unused;

  @override
  Future<CoreLifecycleResult> close() async => _unused;
}

const _unused = CoreLifecycleResult(
  revision: 0,
  outcome: CoreLifecycleOutcome.applied,
);

const _setupParams = SetupParams(
  selectedMap: {},
  options: CoreOptions(testUrl: 'http://x.com'),
);

const _updateParams = UpdateParams(
  tun: Tun(),
  mixedPort: 7890,
  allowLan: true,
  findProcessMode: FindProcessMode.strict,
  mode: Mode.rule,
  logLevel: LogLevel.info,
  ipv6: false,
  tcpConcurrent: false,
  externalController: ExternalControllerStatus.close,
  unifiedDelay: false,
  options: CoreOptions(testUrl: 'http://x.com'),
);

void main() {
  late _SilentCore core;

  setUp(() => core = _SilentCore());

  final cases = <String, Future<Object?> Function()>{
    'setupConfig': () => core.setupConfig(_setupParams),
    'updateConfig': () => core.updateConfig(_updateParams),
    'validateConfig': () => core.validateConfig('/tmp/config.yaml'),
    'changeProxy': () => core.changeProxy(
      const ChangeProxyParams(groupName: 'G', proxyName: 'P'),
    ),
    'updateGeoData': () => core.updateGeoData('geoip'),
    'updateExternalProvider': () => core.updateExternalProvider('provider'),
    'sideLoadExternalProvider': () =>
        core.sideLoadExternalProvider(providerName: 'p', data: 'd'),
    'clearEffect': () => core.clearEffect(1),
  };

  group('an unanswered call is not reported as an applied change', () {
    cases.forEach((name, invoke) {
      test('$name surfaces the silence instead of an empty message', () {
        expect(
          invoke(),
          throwsA(
            isA<CoreMethodException>().having(
              (error) => error.code,
              'code',
              'no_response',
            ),
          ),
        );
      });
    });
  });

  test('validation issues remain query results', () async {
    final core = _AnsweringCore('nameserver is empty');
    expect(
      await core.validateConfig('/tmp/config.yaml'),
      'nameserver is empty',
    );
  });

  test('geo updates use the versioned method argument contract', () async {
    final core = _AnsweringCore(null);
    await core.updateGeoData('MMDB');
    expect(core.invoked, [CoreMethod.geoUpdate]);
    expect(core.argumentsSeen.single, {'type': 'MMDB'});
  });

  test('single speed uses the native dispatch wire contract', () async {
    final core = _AnsweringCore({'name': 'P', 'value': 1234});
    expect(await core.getDownloadSpeed('https://speed.test', 'P'), 1234);
    expect(core.invoked.single.wireName, 'asyncTestDownloadSpeed');
    expect(core.argumentsSeen.single, {
      'proxy-name': 'P',
      'test-url': 'https://speed.test',
      'timeout': 30000,
    });
  });

  test('batch speed preserves request identity and clamps workers', () async {
    final core = _AnsweringCore([
      {'name': 'P', 'value': 1234, 'request-id': 'batch'},
      {'name': 'Q', 'value': -1, 'request-id': 'batch'},
    ]);
    expect(
      await core.getDownloadSpeedBatch(
        url: 'https://speed.test',
        proxyNames: ['P', 'Q'],
        concurrency: 99,
        requestId: 'batch',
      ),
      {'P': 1234, 'Q': -1},
    );
    expect(core.invoked.single.wireName, 'asyncTestDownloadSpeedBatch');
    expect(core.argumentsSeen.single, {
      'proxy-names': ['P', 'Q'],
      'test-url': 'https://speed.test',
      'timeout': 30000,
      'concurrency': 16,
      'request-id': 'batch',
    });
  });

  test('void setup accepts an acknowledged empty result', () async {
    final core = _AnsweringCore(null);
    await core.setupConfig(_setupParams);
    expect(core.invoked, [CoreMethod.configSetup]);
  });
}

class _AnsweringCore extends _SilentCore {
  _AnsweringCore(this.result);

  final Object? result;

  @override
  Future<Object?> invokeMethod({
    required CoreMethod method,
    Object? arguments,
    Duration? timeout,
    CoreResultModel? model,
  }) async {
    invoked.add(method);
    argumentsSeen.add(arguments);
    return result;
  }
}
