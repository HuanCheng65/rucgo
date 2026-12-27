/// 发出去的正文用 gzip 压过再发。对话每一轮都要把前面的全部重发一遍，多是文字，能小一半以上。
///
/// 服务收不收压缩的正文没有办法先问：文档大多不写。所以先压着发，被拒绝了原样再发一次；原样的能成，
/// 就记下这个主机，以后不压。
library;

import 'dart:developer' show log;
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart' show SharedPreferencesAsync;

/// 不收压缩正文的主机。前台与后台都要看到，不经内存里那一份设置。
class PlainHosts {
  const PlainHosts();

  static const _key = 'net.plainHosts';

  /// 读不到、写不进都不耽误这次请求：按没记过算，大不了多发一次。
  Future<Set<String>> read() async {
    try {
      return {...?await SharedPreferencesAsync().getStringList(_key)};
    } on Exception catch (error) {
      log('读不到不收压缩的主机：$error', name: 'net');
      return const {};
    }
  }

  Future<void> add(String host) async {
    try {
      await SharedPreferencesAsync().setStringList(_key, [...{...await read(), host}]);
    } on Exception catch (error) {
      log('没记下不收压缩的主机：$error', name: 'net');
    }
  }
}

class ZippedRequests implements HttpClientAdapter {
  ZippedRequests(this._inner, {this._plain = const PlainHosts()});

  final HttpClientAdapter _inner;
  final PlainHosts _plain;

  /// 太短的不值得压。
  static const _least = 4 * 1024;

  /// 与正文怎么写无关的拒绝：Key 不对、没钱、太频繁。原样再发也一样。
  static const _unrelated = {401, 402, 403, 404, 408, 429};

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    if (requestStream == null) return _inner.fetch(options, null, cancelFuture);
    final collected = BytesBuilder(copy: false);
    await requestStream.forEach(collected.add);
    final body = collected.takeBytes();
    final host = options.uri.host;
    Future<ResponseBody> send(Uint8List bytes, {bool zipped = false}) => _inner.fetch(
      options.copyWith(
        headers: {
          for (final MapEntry(:key, :value) in options.headers.entries)
            if (key.toLowerCase() != Headers.contentLengthHeader) key: value,
          Headers.contentLengthHeader: '${bytes.length}',
          if (zipped) HttpHeaders.contentEncodingHeader: 'gzip',
        },
      ),
      Stream.value(bytes),
      cancelFuture,
    );

    if (body.length < _least || (await _plain.read()).contains(host)) return send(body);
    final first = await send(Uint8List.fromList(gzip.encode(body)), zipped: true);
    final status = first.statusCode;
    if (status < 400 || status > 500 || _unrelated.contains(status)) return first;
    await first.stream.listen(null).cancel();
    final second = await send(body);
    if (second.statusCode < 400) await _plain.add(host);
    return second;
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);
}
