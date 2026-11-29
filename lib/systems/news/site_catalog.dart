import 'news.dart';

/// 学院、部门官网的来源目录，读自 `assets/news/sites.json`。
///
/// **加一个学院只改那份 JSON，不改代码。**全校官网九成是同一套建站系统
/// （Gpowersoft，见 `site_list.dart`），列表页结构相同、只有 CSS 类名因模板
/// 而异，所以每个学院只需写清栏目在哪、条目与标题与日期用什么选择器取。将来接
/// 另一套系统（博达 VSB）才需要加一种翻页规则，目录里用 `system` 字段区分。
///
/// 读目录时严格校验：缺字段、写错系统名都直接抛出。目录随应用打包，写错了应该
/// 在开发时就炸，而不是到用户手里变成「这个学院一直没有通知」。
class SiteCatalog {
  const SiteCatalog(this.channels);

  /// 全部栏目，按目录里的顺序。
  final List<SiteChannel> channels;

  /// 按 id（如 `info.xygg`）找栏目。目录里没有返回 null——订阅记录可能是旧版本
  /// 目录留下的，目录删掉一个栏目后，那条订阅就该当作不存在。
  SiteChannel? channel(String id) =>
      channels.where((c) => c.id == id).firstOrNull;

  factory SiteCatalog.fromJson(Map<String, dynamic> json) {
    final version = json['version'];
    if (version != 1) {
      throw FormatException('来源目录的版本是 $version，本应用只认 1');
    }
    final channels = [
      for (final u in _list(json, 'units', 'units')) ..._unit(_map(u, 'units[]')),
    ];
    final ids = <String>{};
    for (final c in channels) {
      if (!ids.add(c.id)) throw FormatException('来源目录里栏目 ${c.id} 重复');
    }
    return SiteCatalog(channels);
  }

  static List<SiteChannel> _unit(Map<String, dynamic> json) {
    final unitId = _string(json, 'id', 'units[]');
    final where = 'units[$unitId]';
    final systemName = _string(json, 'system', where);
    final system = SiteSystem.values.where((s) => s.name == systemName).firstOrNull;
    if (system == null) throw FormatException('$where 的 system「$systemName」不认识');
    final base = Uri.parse(_string(json, 'base', where));
    if (!base.path.endsWith('/')) {
      throw FormatException('$where 的 base 要以斜杠结尾，否则栏目路径会解析到上一级');
    }
    final unitName = _string(json, 'name', where);
    final template = SiteTemplate._fromJson(_map(json['template'], '$where.template'));
    return [
      for (final c in _list(json, 'channels', where))
        SiteChannel._fromJson(
          _map(c, '$where.channels[]'),
          unitId: unitId,
          unitName: unitName,
          system: system,
          base: base,
          template: template,
        ),
    ];
  }
}

/// 建站系统。决定列表页怎么翻页，见 `site_list.dart`。
enum SiteSystem {
  /// 全校九成官网用的这一套。第 1 页是 `index.htm`，第 n 页是同目录下的
  /// `index{n-1}.htm`。
  gpowersoft,

  /// 博达 VSB（研究生院、学工部等）。第 1 页是栏目自己的 `.htm`，往后的页号是
  /// 倒着编的（共 112 页的栏目，第 2 页是 `tzgg/111.htm`），只能顺着页里的
  /// 「下页」链接走。
  vsb,
}

/// 列表页上怎么认出条目、标题与日期。都是 CSS 选择器。
///
/// 同一个站各栏目的列表页用的是同一套模板，所以目录里按站写一份。
class SiteTemplate {
  const SiteTemplate({required this.item, required this.title, required this.date});

  /// 每一条。可以本身就是链接（`<a>`），否则取其中第一个链接。
  final String item;

  /// 条目内的标题。
  final String title;

  /// 条目内的日期，一个或几个。几个时按顺序拼起来再认：有的模板把日与年月分开
  /// 放（公管学院是 `<b>20</b><p>2026-07</p>`），写成 `[".time p", ".time b"]`
  /// 拼出「2026-07 20」。
  final List<String> date;

  factory SiteTemplate._fromJson(Map<String, dynamic> json) {
    const where = 'template';
    final date = _list(json, 'date', where);
    if (date.isEmpty || date.any((d) => d is! String || d.isEmpty)) {
      throw const FormatException('template.date 要是非空的选择器列表');
    }
    return SiteTemplate(
      item: _string(json, 'item', where),
      title: _string(json, 'title', where),
      date: date.cast<String>(),
    );
  }
}

/// 官网上的一个栏目，如信息学院的「学院公告」。
class SiteChannel {
  const SiteChannel({
    required this.id,
    required this.unitName,
    required this.name,
    required this.system,
    required this.first,
    required this.template,
  });

  /// 全局唯一的 id：单位 id 加栏目 id，如 `info.xygg`。
  final String id;

  /// 单位名，如「信息学院」。
  final String unitName;

  /// 栏目名，如「学院公告」。
  final String name;

  final SiteSystem system;

  /// 栏目第一页的地址。往后的页怎么找由 [system] 定。
  final Uri first;

  final SiteTemplate template;

  NewsSource get source =>
      NewsSource(kind: NewsSourceKind.site, id: id, unit: unitName, name: name);

  factory SiteChannel._fromJson(
    Map<String, dynamic> json, {
    required String unitId,
    required String unitName,
    required SiteSystem system,
    required Uri base,
    required SiteTemplate template,
  }) {
    final where = 'units[$unitId].channels[]';
    final list = _string(json, 'list', where);
    if (!list.endsWith('.htm') || list.startsWith('/')) {
      throw FormatException('$where 的 list「$list」要是栏目第一页的相对路径（.htm）');
    }
    return SiteChannel(
      id: '$unitId.${_string(json, 'id', where)}',
      unitName: unitName,
      name: _string(json, 'name', where),
      system: system,
      first: base.resolve(list),
      template: template,
    );
  }
}

String _string(Map<String, dynamic> json, String key, String where) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw FormatException('$where 缺少 $key，或它不是非空字符串：$value');
  }
  return value;
}

List<dynamic> _list(Map<String, dynamic> json, String key, String where) {
  final value = json[key];
  if (value is! List) throw FormatException('$where 的 $key 不是数组：$value');
  return value;
}

Map<String, dynamic> _map(Object? value, String where) {
  if (value is! Map<String, dynamic>) throw FormatException('$where 不是对象：$value');
  return value;
}
