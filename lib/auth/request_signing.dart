import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 一个系统给请求签名的方式。[body] 为 null 表示这是一个 GET。
typedef RequestSigner = SignedRequest Function(
    Uri url, Map<String, Object?>? body);

/// 一个签好名的请求：地址、要发的参数、要加的请求头。
///
/// 三样必须一起交出来。签名是对**实际发出去的那份参数**算的，签完之后再动参数
/// 就对不上了——而对不上的样子与参数写错完全一样（都是 `code=400 请求参数错误`），
/// 排查时分不开。
class SignedRequest {
  const SignedRequest({
    required this.url,
    required this.body,
    required this.headers,
  });

  final Uri url;

  /// POST 的请求体。GET 的参数已经并进 [url]，这里是空的。
  final Map<String, Object?> body;

  final Map<String, String> headers;
}

/// 创高智联（chingo）那套产品的请求签名。校内的 easybook 用的是它。
///
/// **没有签名不是「少一层校验」，是直接被拒。**未带签名的请求返回 HTTP 200 加
/// `{"code":400,"message":"请求参数错误"}`，与参数写错长得一模一样。因此这一层
/// 必须先于任何取数工作跑通，否则后面每一个失败都读不出原因。
///
/// 算法 2026-09-01 从前端包 `chingo.3c75ea00.js` 的 `Y`（组装请求）与 `G`（算
/// 摘要）两个函数逐字读出，并对 `/api/front/website/init` 实测验证过——带签名回
/// `code=200`，不带回 `code=400`：
///
/// ```
/// sign = MD5( salt + path
///           + 参数按键名排序后逐个 key+value 拼接
///           + timestamp + " " + salt )
/// ```
///
/// 三条容易写错的细节，都在 `G` 里明写着：
///
/// 1. **拼接时跳过值为对象、数组、空串与 null 的键**，但**不跳过 0 与 false**。
///    照「假值一律跳过」写会漏掉数字 0。
/// 2. **path 是相对接口基址的那一段**（`/api/right`），不是地址里的整条路径
///    （`/venue-server/api/right`）。
/// 3. **GET 会先往参数里塞 `nocache`，而它参与签名。**少塞它，签名与服务端算的
///    对不上；塞了却不写进查询串，同样对不上。
class ChingoSigner {
  const ChingoSigner({
    required this.base,
    required this.salt,
    required this.appKey,
    this.clock = _systemClock,
  });

  /// 接口基址，形如 `https://easybook.ruc.edu.cn/venue-server`（结尾不带斜杠）。
  final Uri base;

  final String salt;
  final String appKey;

  /// 取当前毫秒。可替换只为一件事：摘要里除参数之外唯一的变量就是它，钉住之后
  /// 才能拿一组定值去比对——而这一层的价值全在于与服务端逐字一致。
  final int Function() clock;

  static int _systemClock() => DateTime.now().millisecondsSinceEpoch;

  /// 前端在签名前从参数里删掉的键，删的是**要发出去的那一份**，不只是摘要的输入。
  static const _dropped = {
    'gmtCreate',
    'gmtModified',
    'creator',
    'modifier',
    'id',
    '_index',
    '_rowKey',
  };

  /// 签一个 GET。`nocache` 同时进查询串与摘要。
  SignedRequest get(Uri url) {
    final timestamp = clock();
    final data = _prepare({
      ...url.queryParameters,
      'nocache': timestamp,
    });

    return SignedRequest(
      url: url.replace(queryParameters: {
        for (final entry in data.entries) entry.key: '${entry.value}',
      }),
      body: const {},
      headers: _headers(url, data, timestamp),
    );
  }

  /// 签一个 POST。返回的 [SignedRequest.body] 才是该发出去的那份参数。
  SignedRequest post(Uri url, Map<String, Object?> body) {
    final timestamp = clock();
    final data = _prepare(body);

    return SignedRequest(
      url: url,
      body: data,
      headers: _headers(url, data, timestamp),
    );
  }

  Map<String, String> _headers(
    Uri url,
    Map<String, Object?> data,
    int timestamp,
  ) =>
      {
        'app-key': appKey,
        'timestamp': '$timestamp',
        'sign': _digest(_pathOf(url), data, timestamp),
      };

  /// 字符串值发出去之前先去掉首尾空白（前端的 `W`），摘要算的也是去掉之后的值。
  Map<String, Object?> _prepare(Map<String, Object?> data) {
    final prepared = <String, Object?>{};
    for (final entry in data.entries) {
      if (_dropped.contains(entry.key)) continue;
      final value = entry.value;
      prepared[entry.key] = value is String ? value.trim() : value;
    }
    return prepared;
  }

  String _digest(String path, Map<String, Object?> data, int timestamp) {
    final buffer = StringBuffer(salt)..write(path);

    for (final key in data.keys.toList()..sort()) {
      final value = data[key];
      // 与前端的 `"object" != typeof l && "" !== l && null !== l` 对齐。
      if (value == null || value == '' || value is Map || value is List) {
        continue;
      }
      buffer
        ..write(key)
        ..write(_text(value));
    }

    buffer
      ..write(timestamp)
      ..write(' ')
      ..write(salt);
    return md5.convert(utf8.encode(buffer.toString())).toString();
  }

  /// 值拼进摘要时的写法。
  ///
  /// **浮点数直接拒绝**，不是没想到它。JavaScript 把 `1.0` 写成 `1`，Dart 写成
  /// `1.0`，摘要因此不同；而对不上的表现是一句 `请求参数错误`，读不出是这里的
  /// 事。宁可在发出去之前就炸，也别把它变成一个查不动的线上问题。
  String _text(Object value) => value is double
      ? throw ArgumentError.value(
          value, 'value', '签名不接受浮点数：与前端的写法对不上，摘要会不一致')
      : '$value';

  String _pathOf(Uri url) {
    if (url.origin != base.origin || !url.path.startsWith(base.path)) {
      throw ArgumentError.value(
          '$url', 'url', '不在 $base 之下，取不出签名要的那段 path');
    }
    return url.path.substring(base.path.length);
  }
}
