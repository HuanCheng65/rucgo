/// 站点目录：学校各单位管什么、网站在哪、能不能站内搜索、通知列表在哪。
///
/// 打包在 assets/agent/site_directory.json。以后由更新渠道下发新版，[SiteDirectory.parse]
/// 读的就是那份 JSON。
library;

import 'dart:convert';

/// 目录里的一个单位。
class SiteEntry {
  const SiteEntry({
    required this.id,
    required this.name,
    required this.aka,
    required this.kind,
    required this.home,
    required this.does,
    required this.topics,
    required this.siteIds,
    required this.searchNote,
    required this.notices,
    required this.columns,
    required this.contacts,
    required this.links,
    required this.forms,
    required this.caveats,
    required this.parent,
    required this.related,
  });

  final String id;
  final String name;
  final List<String> aka;
  final String kind;
  final Uri home;
  final String does;
  final List<String> topics;

  /// 全站搜索里这个单位的站点编号，新旧站都有时都在。为空表示不在全站搜索里。
  final List<String> siteIds;
  final String? searchNote;
  final Uri? notices;
  final List<String> columns;
  final List<String> contacts;
  final Map<String, String> links;
  final List<String> forms;
  final List<String> caveats;

  /// 上级单位与相关单位的 id。
  final String? parent;
  final List<String> related;

  /// 这个单位能用的网址：首页、通知列表、相关入口。
  Iterable<Uri> get urls sync* {
    yield home;
    if (notices != null) yield notices!;
    for (final v in links.values) {
      if (Uri.tryParse(v) case final Uri u when u.hasScheme) yield u;
    }
  }
}

class SiteDirectory {
  SiteDirectory(this.entries) : _byId = {for (final e in entries) e.id: e};

  /// 读目录 JSON。缺必填字段、类型不对时抛 [FormatException] 并写明是哪一条：目录是人审
  /// 过的数据，有错要看得见。`review` 只给人看，不读。
  factory SiteDirectory.parse(String source) {
    final json = jsonDecode(source);
    if (json is! List) throw const FormatException('站点目录应是一个数组');
    return SiteDirectory([for (final (i, e) in json.indexed) _entry(i, e)]);
  }

  final List<SiteEntry> entries;
  final Map<String, SiteEntry> _byId;

  SiteEntry? operator [](String id) => _byId[id];

  /// 写进工具说明的简版：每个单位一行，只有编号、名称和别名（管什么由 [inCharge] 按问题给），按文件里的顺序。工具说明是请求前缀的一部分，同
  /// 一份目录每次生成的字节都一样。
  String get brief => [
        for (final e in entries) '${e.id} ${e.name}${e.aka.isEmpty ? '' : '（${e.aka.take(3).join('、')}）'}',
      ].join('\n');

  /// 可能负责 [query] 这件事的单位，最像的在前，至多 [limit] 个。按名称、别名、常见事项和职责
  /// 里的字面匹配；一个词都对不上的不给。
  List<SiteEntry> inCharge(String query, {int limit = 3}) {
    final words = {for (final w in query.toLowerCase().split(RegExp(r'\s+'))) if (w.runes.length > 1) w};
    bool either(String a, String b) => a.contains(b) || (a.runes.length > 1 && b.contains(a));
    int score(SiteEntry e) {
      var s = 0;
      for (final w in words) {
        final names = [e.name, ...e.aka].map((n) => n.toLowerCase());
        final topics = e.topics.map((t) => t.toLowerCase());
        if (names.any((n) => either(n, w))) s += 4;
        if (topics.contains(w)) {
          s += 4;
        } else if (topics.any((t) => either(t, w))) {
          s += 3;
        }
        if (e.does.toLowerCase().contains(w)) s += 1;
      }
      return s;
    }

    final ranked = [
      for (final (i, e) in entries.indexed)
        if (score(e) case final s when s > 0) (e, s, i),
    ]..sort((a, b) => a.$2 != b.$2 ? b.$2.compareTo(a.$2) : a.$3.compareTo(b.$3));
    return [for (final (e, _, _) in ranked.take(limit)) e];
  }

  /// 读 `目录:<id>` 时给的详细条目。
  String detail(SiteEntry e) {
    final search = e.siteIds.isNotEmpty
        ? '可以站内搜索 campus_search(site: "${e.id}")'
        : '不在全站搜索中，查看通知列表或栏目页';
    return [
      '${e.name} · ${e.kind} · ${e.home}',
      if (e.aka.isNotEmpty) '也叫：${e.aka.join('、')}',
      '管什么：${e.does}',
      if (e.topics.isNotEmpty) '常见事项：${e.topics.join('、')}',
      '怎么查：$search${e.searchNote == null ? '' : '；${e.searchNote}'}',
      if (e.notices != null) '通知列表：${e.notices}',
      if (e.columns.isNotEmpty) '栏目：${e.columns.join('、')}',
      if (e.forms.isNotEmpty) '常用表格：${e.forms.join('、')}',
      if (e.contacts.isNotEmpty) '电话：${e.contacts.join('；')}',
      if (e.links.isNotEmpty) '相关入口：${[for (final MapEntry(:key, :value) in e.links.entries) '$key $value'].join('；')}',
      if (e.parent case final String p) '上级单位：${_name(p)}',
      if (e.related.isNotEmpty) '相关单位：${e.related.map(_name).join('、')}',
      if (e.caveats.isNotEmpty) '注意：${e.caveats.join('；')}',
    ].join('\n');
  }

  String _name(String id) => _byId[id] == null ? id : '$id ${_byId[id]!.name}';
}

SiteEntry _entry(int index, Object? raw) {
  if (raw is! Map<String, dynamic>) throw FormatException('站点目录第 ${index + 1} 条不是对象');
  final where = '站点目录第 ${index + 1} 条（${raw['id']}）';
  T need<T>(String key) {
    final v = raw[key];
    if (v is! T) throw FormatException('$where的 $key 应是 $T，实际是 ${v.runtimeType}');
    return v;
  }

  List<String> strings(String key) {
    final v = raw[key];
    if (v == null) return const [];
    if (v is! List || v.any((s) => s is! String)) throw FormatException('$where的 $key 应是字符串数组');
    return v.cast<String>();
  }

  Uri url(String key, String text) {
    final u = Uri.tryParse(text);
    if (u == null || !u.hasScheme || u.host.isEmpty) throw FormatException('$where的 $key 不是完整网址：$text');
    return u;
  }

  final search = raw['search'];
  if (search is! Map<String, dynamic>) throw FormatException('$where的 search 应是对象');
  final ids = search['siteIDs'];
  if (ids is! List || ids.any((s) => s is! String)) throw FormatException('$where的 search.siteIDs 应是字符串数组');
  final links = raw['links'];
  if (links != null && (links is! Map || links.values.any((v) => v is! String))) {
    throw FormatException('$where的 links 应是名称到网址的对象');
  }
  final notices = raw['notices'];
  if (notices != null && notices is! String) throw FormatException('$where的 notices 应是网址');
  return SiteEntry(
    id: need<String>('id'),
    name: need<String>('name'),
    aka: strings('aka'),
    kind: need<String>('kind'),
    home: url('home', need<String>('home')),
    does: need<String>('does'),
    topics: strings('topics'),
    siteIds: ids.cast<String>(),
    searchNote: search['note'] as String?,
    notices: notices == null ? null : url('notices', notices as String),
    columns: strings('columns'),
    contacts: strings('contacts'),
    links: links == null ? const {} : (links as Map).cast<String, String>(),
    forms: strings('forms'),
    caveats: strings('caveats'),
    parent: raw['parent'] as String?,
    related: strings('related'),
  );
}
