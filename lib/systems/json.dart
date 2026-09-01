import 'dart:convert';

/// 把响应体统一成 JSON 对象。
///
/// dio 是否已经替我们解析，取决于服务端给的 Content-Type，而校内各系统在这件
/// 事上并不一致。这里做一次归一，两种情况都不是则说明拿回来的根本不是 JSON
/// 对象——多半是被重定向到了某个 HTML 页面，直接抛出，不要当成空数据往下传。
Map<String, dynamic> asJsonObject(dynamic body) {
  if (body is Map<String, dynamic>) return body;
  if (body is String) {
    final decoded = jsonDecode(body);
    if (decoded is Map<String, dynamic>) return decoded;
    throw FormatException('响应体是 JSON，但顶层不是对象：${decoded.runtimeType}');
  }
  throw FormatException('响应体既不是 JSON 对象也不是字符串：${body.runtimeType}');
}
