/// 最近发出的请求：什么时候、哪台主机、哪个路径。
///
/// 用来回答「打开一次『今天』页到底发了哪些请求、碰了哪些系统」。只记在内存里，
/// 不落盘、不上传；查询串不记（里面有票据与学号）。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;

import 'package:dio/dio.dart';

import '../systems/library/library_proxy.dart';

/// 一次请求。重定向的每一跳各算一次：换票的那几跳正是登录的成本。
class RequestRecord {
  const RequestRecord({required this.at, required this.method, required this.host, required this.path});

  final DateTime at;
  final String method;
  final String host;
  final String path;

  @override
  String toString() => '$method $host$path';
}

/// 一个主机有了回应。
class HostAnswer {
  const HostAnswer({required this.host, required this.sent, required this.recovered});

  final String host;

  /// 这个请求是第几个发出的，见 [RequestLog.sent]。
  final int sent;

  /// 这个主机上一次还连不上：网络刚恢复。
  final bool recovered;
}

/// 全应用共用的一本记录。请求从两处发出（[RucHttp] 与食堂热度自己的 Dio），都记在这里。
final requestLog = RequestLog();

class RequestLog {
  /// 只留最近这么多条，够看一次打开页面的全部请求。
  static const capacity = 500;

  final _records = ListQueue<RequestRecord>();

  final _answers = StreamController<HostAnswer>.broadcast(sync: true);

  /// 上一次请求连不上的主机。
  final _unreachable = <String>{};

  /// 每拿到一个回应（不论状态码）响一次。
  Stream<HostAnswer> get answers => _answers.stream;

  /// 到现在一共发出了多少个请求。
  int get sent => _sent;
  int _sent = 0;

  /// 从早到晚。
  List<RequestRecord> get records => List.unmodifiable(_records);

  void add(RequestRecord record) {
    _sent++;
    _records.addLast(record);
    while (_records.length > capacity) {
      _records.removeFirst();
    }
  }

  /// [since] 之后的请求。
  List<RequestRecord> since(DateTime since) => [for (final r in _records) if (!r.at.isBefore(since)) r];

  /// 把 [since] 之后的请求按主机归总，写进开发日志：哪台主机、几次、哪些路径。
  void report(String what, DateTime since) {
    final picked = this.since(since);
    final byHost = SplayTreeMap<String, List<RequestRecord>>();
    for (final r in picked) {
      (byHost[r.host] ??= []).add(r);
    }
    developer.log(
      [
        '$what：${picked.length} 个请求，${byHost.length} 台主机',
        for (final MapEntry(key: host, value: list) in byHost.entries)
          '  $host ×${list.length}：${{for (final r in list) '${r.method} ${r.path}'}.join('，')}',
      ].join('\n'),
      name: 'requests',
    );
  }

  /// 关闭响应流。应用级全局实例一般随进程结束，单独实例（如测试）可在用完后释放。
  Future<void> dispose() => _answers.close();
}

/// 挂在 Dio 上，每发一个请求记一条。
class RequestLogInterceptor extends Interceptor {
  RequestLogInterceptor(this.log);

  final RequestLog log;

  static const _sentKey = 'requestLog.sent';

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    log.add(RequestRecord(
      at: DateTime.now(),
      method: options.method,
      host: maskProxy(options.uri.host),
      path: options.uri.path,
    ));
    options.extra[_sentKey] = log.sent;
    handler.next(options);
  }

  @override
  void onResponse(Response<dynamic> response, ResponseInterceptorHandler handler) {
    _answered(response.requestOptions);
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    if (err.response != null) {
      _answered(err.requestOptions);
    } else if (err.type == DioExceptionType.connectionError || err.type == DioExceptionType.connectionTimeout) {
      log._unreachable.add(err.requestOptions.uri.host);
    }
    handler.next(err);
  }

  void _answered(RequestOptions options) {
    final host = options.uri.host;
    log._answers.add(HostAnswer(
      host: host,
      sent: options.extra[_sentKey] as int? ?? log.sent,
      recovered: log._unreachable.remove(host),
    ));
  }
}
