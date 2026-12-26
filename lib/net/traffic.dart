/// App 用了多少流量。
///
/// 总数问系统（[SystemTraffic]）：连网页在内全算上，分移动数据与 WLAN、前台与后台，App 没记过的日子也查得到。
/// 用在哪由自己记（[trafficLog]）：[MeteredAdapter] 数一个 Dio 收发的正文。请求头、加密和网页里的不在内，
/// 所以加起来比系统的少。
library;

import 'dart:async';
import 'dart:developer' show log;
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// 流量用在哪。
enum TrafficUse {
  /// 模型服务。
  model,

  /// 海报、头像、图标。
  picture,

  /// 学校系统。
  school,

  /// Remi 与迷你应用打开的其他网站。
  web,

  /// 安装包与 Python。
  download,
}

/// 系统记的一段时间，通常两小时一段。
class TrafficSpan {
  const TrafficSpan({required this.from, required this.to, required this.sent, required this.received, required this.wifi, this.foreground});

  final DateTime from;
  final DateTime to;
  final int sent;
  final int received;
  final bool wifi;

  /// 安卓 9 以前分不出，为空。
  final bool? foreground;

  int get bytes => sent + received;
}

class SystemTraffic {
  const SystemTraffic();

  static const _channel = MethodChannel('rucgo/traffic');

  /// [since] 以来的各段，查自己的不用授权。没有原生那边（测试、桌面）为空。
  Future<List<TrafficSpan>> since(DateTime since) async {
    try {
      final rows = await _channel.invokeListMethod<Map<Object?, Object?>>('query', {'since': since.millisecondsSinceEpoch});
      DateTime at(Object? ms) => DateTime.fromMillisecondsSinceEpoch(ms! as int);
      return [
        for (final r in rows ?? const <Map<Object?, Object?>>[])
          TrafficSpan(
            from: at(r['from']),
            to: at(r['to']),
            sent: r['sent']! as int,
            received: r['received']! as int,
            wifi: r['wifi']! as bool,
            foreground: r['foreground'] as bool?,
          ),
      ];
    } on MissingPluginException {
      return const [];
    }
  }
}

/// 某一天某种用途收发了多少。
typedef TrafficUsed = ({int sent, int received});

/// 自己记的用途。前台与后台各在自己的 isolate 里写，所以一次请求追加一行。
class TrafficLog {
  TrafficLog(this._directory);

  final Future<Directory> Function() _directory;

  /// 只留这么多天。
  static const _days = 60;

  Future<void> _tail = Future.value();
  var _tidied = false;

  Future<File> _file() async => File('${(await _directory()).path}/traffic.log');

  static String _day(DateTime at) => at.toIso8601String().substring(0, 10);

  /// 记不下来不影响请求。
  Future<void> add(TrafficUse use, {required int sent, required int received, DateTime? at}) =>
      _tail = _tail.then((_) async {
        try {
          final file = await _file();
          if (!_tidied) {
            _tidied = true;
            await _tidy(file, at ?? DateTime.now());
          }
          await file.writeAsString('${_day(at ?? DateTime.now())} ${use.name} $sent $received\n', mode: FileMode.append);
        } on Object catch (error) {
          log('流量没记下来：$error', name: 'traffic');
        }
      });

  /// 每天各用途的合计，天写成 2026-12-26。
  Future<Map<String, Map<TrafficUse, TrafficUsed>>> read() async {
    await _tail;
    final file = await _file();
    return await file.exists() ? _sum(await file.readAsLines()) : const {};
  }

  /// 同一天同一用途的并成一行，太久的去掉。文件不大时不动。
  static Future<void> _tidy(File file, DateTime now) async {
    if (!await file.exists() || await file.length() < 128 * 1024) return;
    final since = _day(DateTime(now.year, now.month, now.day - _days));
    final sums = _sum(await file.readAsLines());
    await file.writeAsString([
      for (final MapEntry(key: day, value: uses) in sums.entries)
        if (day.compareTo(since) >= 0)
          for (final MapEntry(key: use, :value) in uses.entries) '$day ${use.name} ${value.sent} ${value.received}\n',
    ].join());
  }

  static Map<String, Map<TrafficUse, TrafficUsed>> _sum(List<String> lines) {
    final uses = TrafficUse.values.asNameMap();
    final out = <String, Map<TrafficUse, TrafficUsed>>{};
    for (final line in lines) {
      // 写到一半进程没了的那一行读不出来，跳过。
      if (line.split(' ') case [final day, final name, final s, final r]) {
        final use = uses[name], sent = int.tryParse(s), received = int.tryParse(r);
        if (use == null || sent == null || received == null) continue;
        final had = out.putIfAbsent(day, () => {})[use] ?? (sent: 0, received: 0);
        out[day]![use] = (sent: had.sent + sent, received: had.received + received);
      }
    }
    return out;
  }
}

final trafficLog = TrafficLog(getApplicationSupportDirectory);

/// 数一个 Dio 收发了多少，记在 [use] 名下。
class MeteredAdapter implements HttpClientAdapter {
  /// [inner] 交回的内容不能是解压过的，不然数的比网上走的多。
  MeteredAdapter(this.use, {HttpClientAdapter? inner, TrafficLog? to})
    : _inner = inner ?? IOHttpClientAdapter(createHttpClient: () => HttpClient()..autoUncompress = false),
      _log = to ?? trafficLog;

  final TrafficUse use;
  final HttpClientAdapter _inner;
  final TrafficLog _log;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    var sent = 0;
    final body = await _inner.fetch(
      options,
      requestStream?.map((chunk) {
        sent += chunk.length;
        return chunk;
      }),
      cancelFuture,
    );
    var received = 0;
    var noted = false;
    void note() {
      if (noted) return;
      noted = true;
      unawaited(_log.add(use, sent: sent, received: received));
    }

    Stream<Uint8List> counted(Stream<Uint8List> source) async* {
      try {
        await for (final chunk in source) {
          received += chunk.length;
          yield chunk;
        }
      } finally {
        note();
      }
    }

    final raw = counted(body.stream);
    // 默认就声明能收 gzip，数完再解开。
    final zipped = body.headers[HttpHeaders.contentEncodingHeader]?.firstOrNull?.toLowerCase() == 'gzip';
    body.stream = zipped ? raw.cast<List<int>>().transform(gzip.decoder).map(Uint8List.fromList) : raw;
    return body;
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);
}
