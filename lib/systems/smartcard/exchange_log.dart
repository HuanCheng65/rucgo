import 'dart:convert';

import '../cache.dart';

/// 一次收发：发了什么、回了什么。都是拆过壳的明文。
class Exchange {
  const Exchange({
    required this.at,
    required this.path,
    required this.request,
    this.response,
    this.error,
  });

  factory Exchange.fromJson(Map<String, dynamic> json) => Exchange(
        at: DateTime.parse(json['at'] as String),
        path: json['path'] as String,
        request: json['request'],
        response: json['response'],
        error: json['error'] as String?,
      );

  final DateTime at;
  final String path;
  final Object? request;

  /// 拆壳后的回包。没收到或拆不开时为空，原因在 [error]。
  final Object? response;
  final String? error;

  Map<String, Object?> toJson() => {
        'at': at.toIso8601String(),
        'path': path,
        'request': request,
        'response': response,
        'error': error,
      };
}

/// 本机留存的几次收发，给没见过回包的接口用。
///
/// 扫一扫与「付款码被扫了没有」这两处，回包的形状只能等真用一次才知道，而用的
/// 那一刻没有人开着抓包工具。所以把每次的明文记在本机，用户事后在「会话调试」
/// 里复制出来。
///
/// **写入时就抹掉 `openid`。**它是这个账号在校园卡系统里的身份，落盘、被复制
/// 出去都没有必要；排查时也用不上它的值。其余字段（姓名、金额）照留：复制给谁是
/// 用户自己的决定，抹掉了反而看不出回包的形状。
class ExchangeLog {
  ExchangeLog(this._cache, {this.keep = 30});

  final JsonCache _cache;

  /// 最多留几条，旧的先丢。
  final int keep;

  static const _key = 'exchanges';

  Future<List<Exchange>> all() async {
    final cached = await _cache.read(_key);
    if (cached == null) return const [];
    return [
      for (final row in (cached.value as List).cast<Map<String, dynamic>>())
        Exchange.fromJson(row),
    ];
  }

  /// 记一条。[secrets] 里的每个串在落盘前替换成 `<redacted>`。
  Future<void> add(Exchange exchange, {Iterable<String> secrets = const []}) async {
    var text = jsonEncode(exchange.toJson());
    for (final secret in secrets) {
      if (secret.isNotEmpty) text = text.replaceAll(secret, '<redacted>');
    }
    final rows = [jsonDecode(text), ...(await all()).map((e) => e.toJson())];
    await _cache.write(_key, rows.take(keep).toList());
  }

  Future<void> clear() => _cache.write(_key, const []);
}
