// Live Cloudflare edge discovery and measurement. Plain dart:io, no Flutter imports.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

const cloudflareIpv4RangesUrl = 'https://www.cloudflare.com/ips-v4';
const cloudflareSpeedHost = 'speed.cloudflare.com';
const _tcpPort = 443;
const cloudflareLowLatencyCount = 20;
const cloudflareMiddleLatencyCount = 20;
const cloudflareDownloadBytes = 10 * 1000 * 1000;

final _cidrPattern = RegExp(
  r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})/(\d{1,2})$',
);

class CloudflareScanControl {
  final _cancelled = Completer<void>();
  bool get cancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (!cancelled) _cancelled.complete();
  }
}

class Ipv4Range {
  const Ipv4Range(this.start, this.size);

  final int start;
  final int size;

  static Ipv4Range? tryParse(String cidr) {
    final match = _cidrPattern.firstMatch(cidr.trim());
    if (match == null) return null;
    final octets = [for (var i = 1; i <= 4; i++) int.parse(match.group(i)!)];
    final prefix = int.parse(match.group(5)!);
    if (octets.any((octet) => octet > 255) || prefix < 8 || prefix > 32) {
      return null;
    }
    final address =
        (octets[0] << 24) | (octets[1] << 16) | (octets[2] << 8) | octets[3];
    final size = 1 << (32 - prefix);
    return Ipv4Range(address & ~(size - 1), size);
  }
}

class CloudflareCandidate {
  const CloudflareCandidate(this.ip, this.latencyMs, {this.domain});

  final String ip;

  /// TCP connect time to port 443 for IP scans. TLS handshake time with the
  /// domain as SNI for domain scans.
  final int latencyMs;

  /// The preferred domain this IP was resolved from, if the input was a list.
  final String? domain;
}

class CloudflareSpeedResult {
  const CloudflareSpeedResult({
    required this.ip,
    required this.latencyMs,
    this.mbps,
    this.error,
    this.domain,
  });

  final String ip;
  final int latencyMs;
  final String? domain;

  /// Download throughput in MB/s (megabytes per second).
  final double? mbps;
  final String? error;

  bool get ok => error == null && mbps != null;
}

/// Downloads Cloudflare's published IPv4 ranges. There is no built-in fallback
/// list, so a failed fetch stops the scan instead of testing stale addresses.
Future<List<Ipv4Range>> fetchCloudflareIpv4Ranges() async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  // The scan measures the current network, so ignore env proxy settings here.
  client.findProxy = (_) => 'DIRECT';
  try {
    final request = await client.getUrl(Uri.parse(cloudflareIpv4RangesUrl));
    final response = await request.close().timeout(const Duration(seconds: 15));
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Cloudflare IP 段接口返回 ${response.statusCode}');
    }
    final body = await response.transform(utf8.decoder).join();
    final ranges = [
      for (final line in const LineSplitter().convert(body))
        ?Ipv4Range.tryParse(line),
    ];
    if (ranges.isEmpty) {
      throw const FormatException('Cloudflare IP 段列表为空');
    }
    return ranges;
  } finally {
    client.close(force: true);
  }
}

/// Picks up to [count] distinct random host addresses across [ranges]. Each
/// address is drawn uniformly from the whole address space, so large blocks get
/// proportionally more samples. Network and broadcast-style last octets are
/// skipped.
List<String> sampleCloudflareIpv4(
  List<Ipv4Range> ranges, {
  required int count,
  required Random random,
}) {
  final total = ranges.fold<int>(0, (sum, range) => sum + range.size);
  if (total == 0) return const [];
  final picked = <int>{};
  for (
    var attempt = 0;
    attempt < count * 20 && picked.length < count;
    attempt++
  ) {
    var offset = random.nextInt(total);
    for (final range in ranges) {
      if (offset < range.size) {
        final address = range.start + offset;
        final last = address & 0xff;
        if (last != 0 && last != 0xff) picked.add(address);
        break;
      }
      offset -= range.size;
    }
  }
  return [for (final address in picked) _formatIpv4(address)];
}

/// TCP-connects to each IP on port 443 and returns the reachable ones, lowest
/// latency first. At most [concurrency] connections are open at once.
Future<List<CloudflareCandidate>> probeCloudflareTcp(
  List<String> ips, {
  int concurrency = 48,
  Duration timeout = const Duration(seconds: 2),
  void Function(int done, int total)? onProgress,
  void Function(CloudflareCandidate candidate)? onCandidate,
  CloudflareScanControl? control,
}) async {
  final found = <CloudflareCandidate>[];
  var next = 0;
  var done = 0;

  Future<void> worker() async {
    while (next < ips.length && !(control?.cancelled ?? false)) {
      final ip = ips[next++];
      final latency = await _tcpConnectMs(ip, timeout);
      if (control?.cancelled ?? false) return;
      done++;
      if (latency != null) {
        final candidate = CloudflareCandidate(ip, latency);
        found.add(candidate);
        onCandidate?.call(candidate);
      }
      onProgress?.call(done, ips.length);
    }
  }

  await Future.wait([
    for (var i = 0; i < min(concurrency, ips.length); i++) worker(),
  ]);
  found.sort((a, b) => a.latencyMs.compareTo(b.latencyMs));
  return found;
}

/// Chooses the download-test set from [sorted], which must be ordered by
/// latency: the [lowCount] lowest-latency IPs, then [midCount] IPs centred on
/// the median of the remaining IPs. Returns fewer when fewer are reachable.
List<CloudflareCandidate> pickCloudflareTiers(
  List<CloudflareCandidate> sorted, {
  int lowCount = cloudflareLowLatencyCount,
  int midCount = cloudflareMiddleLatencyCount,
}) {
  final low = sorted.take(lowCount).toList();
  final rest = sorted.skip(low.length).toList();
  if (rest.isEmpty || midCount <= 0) return low;
  final take = min(midCount, rest.length);
  final start = (rest.length - take) ~/ 2;
  return [...low, ...rest.skip(start).take(take)];
}

/// Downloads [bytes] from speed.cloudflare.com through [candidate]'s IP. The
/// TLS certificate is checked against speed.cloudflare.com, so a wrong
/// endpoint fails instead of being trusted.
Future<CloudflareSpeedResult> measureCloudflareDownload(
  CloudflareCandidate candidate, {
  int bytes = cloudflareDownloadBytes,
  Duration timeout = const Duration(seconds: 60),
  CloudflareScanControl? control,
}) async {
  final opened = <Socket>[];
  try {
    if (control?.cancelled ?? false) throw const SocketException('已暂停');
    final download = _downloadMbps(candidate.ip, bytes, opened, control);
    final mbps = await Future.any<double>([
      download,
      if (control != null)
        control.whenCancelled.then<double>(
          (_) => throw const SocketException('已暂停'),
        ),
    ]).timeout(timeout);
    return CloudflareSpeedResult(
      ip: candidate.ip,
      latencyMs: candidate.latencyMs,
      mbps: mbps,
      domain: candidate.domain,
    );
  } on Object catch (error) {
    return CloudflareSpeedResult(
      ip: candidate.ip,
      latencyMs: candidate.latencyMs,
      error: _describeError(error),
      domain: candidate.domain,
    );
  } finally {
    for (final socket in opened) {
      socket.destroy();
    }
  }
}

/// Successful results first, by download speed (fastest first). Failed results
/// follow, by latency.
List<CloudflareSpeedResult> sortCloudflareResults(
  Iterable<CloudflareSpeedResult> results,
) {
  final sorted = results.toList();
  sorted.sort((a, b) {
    if (a.ok != b.ok) return a.ok ? -1 : 1;
    if (!a.ok) return a.latencyMs.compareTo(b.latencyMs);
    return b.mbps!.compareTo(a.mbps!);
  });
  return sorted;
}

final _hostPattern = RegExp(
  r'^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$',
);

/// Hostnames from pasted text, separated by whitespace, commas, semicolons or
/// pipes. Scheme, path, port, comments and the "-1034" free-plan tag are
/// stripped. Invalid tokens and duplicates are dropped; input order is kept.
List<String> parseCloudflareDomains(String text) {
  final seen = <String>{};
  for (final token in text.split(RegExp(r'[\s,;|]+'))) {
    var host = token.trim().toLowerCase().replaceFirst(
      RegExp(r'^https?://'),
      '',
    );
    host = host.split('#').first.split('/').first.split(':').first;
    host = host.replaceFirst(RegExp(r'-1034$'), '');
    if (_hostPattern.hasMatch(host)) seen.add(host);
  }
  return seen.toList();
}

/// TLS-probes each domain: resolves its IPv4 address, opens TCP 443, and
/// completes a handshake with the domain as SNI. A certificate that does not
/// match the domain counts as unreachable. Returns reachable domains by latency.
Future<List<CloudflareCandidate>> probeCloudflareDomains(
  List<String> domains, {
  int concurrency = 48,
  Duration timeout = const Duration(seconds: 4),
  void Function(int done, int total)? onProgress,
  void Function(CloudflareCandidate candidate)? onCandidate,
  CloudflareScanControl? control,
}) async {
  final found = <CloudflareCandidate>[];
  var next = 0;
  var done = 0;

  Future<void> worker() async {
    while (next < domains.length && !(control?.cancelled ?? false)) {
      final domain = domains[next++];
      final candidate = await _probeDomainTls(domain, timeout);
      if (control?.cancelled ?? false) return;
      done++;
      if (candidate != null) {
        found.add(candidate);
        onCandidate?.call(candidate);
      }
      onProgress?.call(done, domains.length);
    }
  }

  await Future.wait([
    for (var i = 0; i < min(concurrency, domains.length); i++) worker(),
  ]);
  found.sort((a, b) => a.latencyMs.compareTo(b.latencyMs));
  return found;
}

Future<CloudflareCandidate?> _probeDomainTls(
  String domain,
  Duration timeout,
) async {
  Socket? raw;
  SecureSocket? secure;
  try {
    final addresses = await InternetAddress.lookup(
      domain,
      type: InternetAddressType.IPv4,
    ).timeout(timeout);
    if (addresses.isEmpty) return null;
    final ip = addresses.first.address;
    final clock = Stopwatch()..start();
    raw = await Socket.connect(ip, _tcpPort, timeout: timeout);
    secure = await SecureSocket.secure(raw, host: domain).timeout(timeout);
    clock.stop();
    return CloudflareCandidate(ip, clock.elapsedMilliseconds, domain: domain);
  } on Object {
    return null;
  } finally {
    secure?.destroy();
    raw?.destroy();
  }
}

Future<int?> _tcpConnectMs(String ip, Duration timeout) async {
  final clock = Stopwatch()..start();
  try {
    final socket = await Socket.connect(ip, _tcpPort, timeout: timeout);
    clock.stop();
    socket.destroy();
    return clock.elapsedMilliseconds;
  } on Object {
    return null;
  }
}

Future<double> _downloadMbps(
  String ip,
  int bytes,
  List<Socket> opened,
  CloudflareScanControl? control,
) async {
  final raw = await Socket.connect(
    ip,
    _tcpPort,
    timeout: const Duration(seconds: 3),
  );
  opened.add(raw);
  if (control?.cancelled ?? false) {
    raw.destroy();
    throw const SocketException('已暂停');
  }
  final secure = await SecureSocket.secure(raw, host: cloudflareSpeedHost);
  opened.add(secure);
  if (control?.cancelled ?? false) {
    secure.destroy();
    throw const SocketException('已暂停');
  }
  secure.write(
    'GET /__down?bytes=$bytes HTTP/1.1\r\n'
    'Host: $cloudflareSpeedHost\r\n'
    'User-Agent: DickClash\r\n'
    'Connection: close\r\n\r\n',
  );
  await secure.flush();

  final header = <int>[];
  var headerDone = false;
  var received = 0;
  Stopwatch? body;
  await for (final chunk in secure) {
    if (headerDone) {
      received += chunk.length;
    } else {
      header.addAll(chunk);
      final end = _headerEnd(header);
      if (end < 0) continue;
      final status = _statusCode(header);
      if (status != HttpStatus.ok) {
        throw HttpException('下载测速返回 HTTP $status');
      }
      headerDone = true;
      received = header.length - end - 4;
      body = Stopwatch()..start();
    }
    if (received >= bytes) break;
  }

  final elapsedMicros = body?.elapsedMicroseconds ?? 0;
  if (!headerDone || received == 0 || elapsedMicros == 0) {
    throw const HttpException('下载测速没有收到数据');
  }
  return (received / 1e6) / (elapsedMicros / 1e6);
}

int _headerEnd(List<int> bytes) {
  for (var i = 0; i + 3 < bytes.length; i++) {
    if (bytes[i] == 13 &&
        bytes[i + 1] == 10 &&
        bytes[i + 2] == 13 &&
        bytes[i + 3] == 10) {
      return i;
    }
  }
  return -1;
}

int _statusCode(List<int> header) {
  final statusLine = ascii.decode(
    header.takeWhile((byte) => byte != 13).toList(),
    allowInvalid: true,
  );
  final parts = statusLine.split(' ');
  return parts.length < 2 ? 0 : int.tryParse(parts[1]) ?? 0;
}

String _formatIpv4(int address) =>
    '${(address >> 24) & 0xff}.${(address >> 16) & 0xff}.'
    '${(address >> 8) & 0xff}.${address & 0xff}';

String _describeError(Object error) {
  if (error is TimeoutException) return '超时';
  if (error is SocketException || error is HandshakeException) return '连接失败';
  return '测速失败';
}
