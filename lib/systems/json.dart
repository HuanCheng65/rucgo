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

/// 同上，但顶层是数组。
///
/// 校内接口绝大多数裹着一层信封，顶层是对象；日程中心那个模块直接给数组。归一
/// 这一步与 [asJsonObject] 是同一件事，只是形状不同。
List<dynamic> asJsonList(dynamic body) {
  if (body is List) return body;
  if (body is String) {
    final decoded = jsonDecode(body);
    if (decoded is List) return decoded;
    throw FormatException('响应体是 JSON，但顶层不是数组：${decoded.runtimeType}');
  }
  throw FormatException('响应体既不是 JSON 数组也不是字符串：${body.runtimeType}');
}

/// 描述一段 JSON 的**结构**：键名、类型、集合长度，不含任何取值。
///
/// 接一个新系统时最费事的一步，是弄清它某个接口回的字段长什么样；而调试页对成功
/// 响应只显示开头 80 个字符——那个上限是有意设的，响应体里带着姓名、学号、手机号。
/// 于是「看得见内容但看不全」与「看得全但泄露内容」成了一对死结。
///
/// 这里解开它：**只报形状，不报内容**，因此可以整段打印。字段名与类型足以写出解析
/// 代码，而那正是要做的事。字符串只给长度，数字只标 int／double——JSON 里同一字段
/// 两种类型是本项目反复踩到的坑，形状恰好能照出来。
/// [maxDepth] 只为了压住噪声，与隐私无关——深处同样一个取值都不含。默认给到 6，
/// 是因为这批系统的响应普遍是「信封 → 数据 → 按日期分组 → 行 → 单元格」这样五六
/// 层，砍在第四层恰好把最要紧的单元格切掉。
String describeJsonShape(Object? value, {int depth = 0, int maxDepth = 6}) {
  if (depth > maxDepth) return '…';

  switch (value) {
    case null:
      return 'null';
    case bool _:
      return 'bool';
    case int _:
      return 'int';
    case double _:
      return 'double';
    case String s:
      return 'str(${s.length})';
    case List list:
      if (list.isEmpty) return '[]';
      // 只描述第一项：同一数组里各项形状不同的情况有，但极少，而逐项展开会把
      // 一份 46 条的清单打成一屏噪声。
      return '[${list.length} × ${describeJsonShape(list.first, depth: depth + 1, maxDepth: maxDepth)}]';
    case Map map:
      if (map.isEmpty) return '{}';
      final fields = map.entries.map((e) =>
          '${e.key}: ${describeJsonShape(e.value, depth: depth + 1, maxDepth: maxDepth)}');
      return '{${fields.join(', ')}}';
    default:
      return value.runtimeType.toString();
  }
}
