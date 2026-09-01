/// 办事大厅里的一项服务。
///
/// 服务端一条记录有二十多个字段，多半是发布与统计用的。这里只留能用上的。
class ServiceApp {
  const ServiceApp({
    required this.id,
    required this.name,
    required this.url,
    required this.online,
    required this.icon,
    required this.clicks,
    required this.favorite,
    required this.categories,
    required this.mode,
    required this.allowed,
  });

  final int id;
  final String name;

  /// 打开这项服务的地址。
  ///
  /// 优先 `entranceUrl` 而不是 `appUrl`：办事类的条目里，`appUrl` 指向门户自己的
  /// 「办事指南」中转页（`/sopplus/_web/fusionportal/serviceCenter/details.html`，
  /// 真地址还被编码塞在它的查询串里），`entranceUrl` 才是直接能办的那一页。
  /// 六百多条里有一百三十九条两者不同。
  ///
  /// 但 `entranceUrl` 为 `#` 的例外：那表示这项没有线上入口（可办的三百零三条里
  /// 有八十三条如此，多为线下办理），此时只能打开办事指南页，上面有流程、材料与
  /// 办理地点。
  final Uri url;

  /// 这项能不能在线上办完。为假时 [url] 指向的是办事指南而不是办理入口。
  final bool online;

  /// 图标。实测不需要会话即可取到，可以直接交给 Image.network。
  final Uri icon;

  /// 全校累计点击量。没有分类树，排序全靠它。
  final int clicks;

  final bool favorite;

  /// 所属分类，来自 `appType`（形如 `认证接入,财务,`）。
  final List<String> categories;

  /// 线上办理 ／ 线下办理 ／ 线上线下结合办理，也可能为空。
  final String mode;

  /// 当前用户能不能办。六百零八条里本人可办三百零三条。
  final bool allowed;

  static final _host = Uri.parse('https://my.ruc.edu.cn');

  /// `#` 是服务端表示「没有线上入口」的写法。
  static const _noEntrance = '#';

  factory ServiceApp.fromJson(Map<String, dynamic> json) {
    // 地址要先去掉首尾空白：实测有条目写成 " https://xljk.ruc.edu.cn"，
    // 带着那个前导空格解析会当成非法的 scheme 直接抛异常。
    final entrance = (json['entranceUrl'] as String).trim();
    final online = entrance != _noEntrance;

    return ServiceApp(
        id: json['id'] as int,
        name: (json['name'] as String).trim(),
        url: _host
            .resolve(online ? entrance : (json['appUrl'] as String).trim()),
        online: online,
        icon: _host.resolve((json['iconUrl'] as String).trim()),
        clicks: json['clickNum'] as int,
        favorite: json['isfavorite'] as bool,
        categories: [
          for (final part in (json['appType'] as String? ?? '').split(','))
            if (part.trim().isNotEmpty) part.trim(),
        ],
        mode: (json['modeName'] as String? ?? '').trim(),
        allowed: json['isAllow'] as bool);
  }
}

/// 解析办事大厅的全量清单。
///
/// **这个接口的空结果同样是静默的。**`_p` 传错（它是模块的调用来源标识，办事大厅
/// 用的是 `as=2&p=1&m=N&` 那一串）时，服务端照样回 `result: "1"`，只是把 `data`
/// 从对象换成了空数组。所以判据不能只看 `result`，必须要求 `data` 是带 `appList`
/// 的对象——那正是传错时唯一变化的地方。
List<ServiceApp> parseServiceApps(Map<String, dynamic> body) {
  final result = body['result'];
  if (result != '1') {
    throw FormatException(
        '服务清单返回 result=$result（成功为 "1"），reason=${body['reason']}');
  }

  final data = body['data'];
  if (data is! Map<String, dynamic>) {
    throw FormatException('服务清单的 data 是 ${data.runtimeType} 而不是对象，'
        '多半是 _p 传错了——服务端此时不报错，只把 data 换成空数组');
  }

  final list = data['appList'];
  if (list is! List) {
    throw FormatException('服务清单的 data.appList 是 ${list.runtimeType}，不是数组');
  }

  return [
    for (final row in list) ServiceApp.fromJson(row as Map<String, dynamic>),
  ];
}
